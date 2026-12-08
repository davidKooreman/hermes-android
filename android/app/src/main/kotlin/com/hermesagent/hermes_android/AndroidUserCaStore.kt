package com.hermesagent.hermes_android

import android.os.Handler
import android.os.Looper
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.security.cert.Certificate
import java.security.cert.CertificateEncodingException
import java.security.cert.X509Certificate
import java.util.Enumeration
import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal interface CaStoreSource {
    fun aliases(): Enumeration<String>
    fun getCertificate(alias: String): Certificate?
}

/**
 * Exposes user-installed Android CA certificates (`AndroidCAStore` entries with
 * the `user:` alias prefix) to Dart's `dart:io` `TlsClientFactory`.
 *
 * System roots (`system:*`) are intentionally excluded because `dart:io`
 * preserves system roots via `SecurityContext(withTrustedRoots: true)`. All
 * counts and byte sizes are strictly bounded before crossing the platform
 * channel.
 */
class AndroidUserCaStore internal constructor(
    messenger: BinaryMessenger,
    private val worker: Executor,
    private val shutdownWorkerOnClose: Boolean,
    private val responder: (Runnable) -> Unit,
    private val sourceLoader: () -> CaStoreSource,
    private val derEncoder: (X509Certificate) -> ByteArray,
) : AutoCloseable {

    constructor(messenger: BinaryMessenger) : this(
        messenger = messenger,
        worker = Executors.newSingleThreadExecutor(),
        shutdownWorkerOnClose = true,
        responder = mainLooperResponder(),
        sourceLoader = ::loadAndroidCaStore,
        derEncoder = { it.encoded ?: ByteArray(0) },
    )

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val closed = AtomicBoolean(false)

    init {
        channel.setMethodCallHandler { call, result ->
            if (closed.get()) {
                result.error("closed", "Android user CA channel is closed", null)
            } else if (call.method != METHOD_GET_CERTIFICATES) {
                result.notImplemented()
            } else {
                try {
                    worker.execute {
                        if (closed.get()) {
                            responder(Runnable {
                                result.error("closed", "Android user CA channel is closed", null)
                            })
                            return@execute
                        }
                        try {
                            val certs = readUserCaCertificates(
                                sourceLoader = sourceLoader,
                                derEncoder = derEncoder,
                            )
                            responder(Runnable { result.success(certs) })
                        } catch (_: Exception) {
                            // Never expose internal KeyStore or OS exception details.
                            responder(Runnable {
                                result.error(
                                    ERROR_UNAVAILABLE,
                                    "Unable to read Android user CA store",
                                    null,
                                )
                            })
                        }
                    }
                } catch (_: Exception) {
                    result.error(
                        ERROR_UNAVAILABLE,
                        "Unable to schedule Android user CA read",
                        null,
                    )
                }
            }
        }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        channel.setMethodCallHandler(null)
        if (shutdownWorkerOnClose) {
            (worker as? ExecutorService)?.shutdown()
        }
    }

    companion object {
        const val CHANNEL_NAME = "com.hermesagent.hermes_android/user_ca"
        const val METHOD_GET_CERTIFICATES = "getUserCaCertificates"
        const val ERROR_UNAVAILABLE = "user_ca_unavailable"
        const val USER_ALIAS_PREFIX = "user:"

        const val MAX_ALIASES_SCANNED = 4096
        const val MAX_CERTIFICATES = 64
        const val MAX_SINGLE_CERT_DER_BYTES = 16 * 1024
        const val MAX_SINGLE_CERT_PEM_BYTES = 24 * 1024
        const val MAX_TOTAL_PEM_BYTES = 256 * 1024

        private fun mainLooperResponder(): (Runnable) -> Unit {
            val main = Handler(Looper.getMainLooper())
            return { runnable -> main.post(runnable) }
        }

        internal fun loadAndroidCaStore(): CaStoreSource {
            val store = KeyStore.getInstance("AndroidCAStore")
            store.load(null)
            return keyStoreSource(store)
        }

        internal fun keyStoreSource(store: KeyStore): CaStoreSource = object : CaStoreSource {
            override fun aliases(): Enumeration<String> = store.aliases()
            override fun getCertificate(alias: String): Certificate? = store.getCertificate(alias)
        }

        internal fun readUserCaCertificates(
            sourceLoader: () -> CaStoreSource = ::loadAndroidCaStore,
            derEncoder: (X509Certificate) -> ByteArray = { it.encoded ?: ByteArray(0) },
        ): List<ByteArray> {
            val source = sourceLoader()
            val aliases = source.aliases()
            val userAliases = ArrayList<String>()
            var scanned = 0
            while (aliases.hasMoreElements() && scanned < MAX_ALIASES_SCANNED) {
                scanned++
                val alias: String? = try {
                    aliases.nextElement()
                } catch (_: Exception) {
                    null
                }
                if (alias != null && alias.startsWith(USER_ALIAS_PREFIX)) {
                    userAliases.add(alias)
                }
            }
            if (userAliases.isEmpty()) return emptyList()
            userAliases.sort()

            val certificates = ArrayList<ByteArray>()
            val seenPem = HashSet<String>()
            var totalBytes = 0
            for (alias in userAliases) {
                if (certificates.size >= MAX_CERTIFICATES) break
                val certificate = try {
                    source.getCertificate(alias)
                } catch (_: Exception) {
                    continue
                }
                if (certificate !is X509Certificate) continue
                val der = try {
                    derEncoder(certificate)
                } catch (_: CertificateEncodingException) {
                    continue
                } catch (_: Exception) {
                    continue
                }
                if (der.isEmpty() || der.size > MAX_SINGLE_CERT_DER_BYTES) continue
                val pemBytes = derToPemBytes(der)
                if (pemBytes.size > MAX_SINGLE_CERT_PEM_BYTES) continue
                if (totalBytes + pemBytes.size > MAX_TOTAL_PEM_BYTES) continue
                val pemKey = String(pemBytes, Charsets.US_ASCII)
                if (!seenPem.add(pemKey)) continue
                certificates.add(pemBytes)
                totalBytes += pemBytes.size
            }
            return certificates
        }

        internal fun derToPemBytes(der: ByteArray): ByteArray {
            val encoded = Base64.encodeToString(der, Base64.NO_WRAP)
            val builder = StringBuilder(encoded.length + encoded.length / 64 + 64)
            builder.append("-----BEGIN CERTIFICATE-----\n")
            var index = 0
            while (index < encoded.length) {
                val end = minOf(index + 64, encoded.length)
                builder.append(encoded, index, end)
                builder.append('\n')
                index = end
            }
            builder.append("-----END CERTIFICATE-----\n")
            return builder.toString().toByteArray(Charsets.US_ASCII)
        }
    }
}
