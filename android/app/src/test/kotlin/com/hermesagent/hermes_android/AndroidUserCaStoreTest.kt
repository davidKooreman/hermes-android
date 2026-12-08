package com.hermesagent.hermes_android

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.FlutterException
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayInputStream
import java.nio.ByteBuffer
import java.security.KeyStore
import java.security.KeyStoreException
import java.security.PublicKey
import java.security.cert.Certificate
import java.security.cert.CertificateEncodingException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.Collections
import java.util.Enumeration
import java.util.concurrent.Executor
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], manifest = Config.NONE)
class AndroidUserCaStoreTest {
    private class FakeMessenger : BinaryMessenger {
        val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()

        override fun send(channel: String, message: ByteBuffer?) {}

        override fun send(
            channel: String,
            message: ByteBuffer?,
            callback: BinaryMessenger.BinaryReply?,
        ) {
            callback?.reply(null)
        }

        override fun setMessageHandler(
            channel: String,
            handler: BinaryMessenger.BinaryMessageHandler?,
        ) {
            if (handler == null) handlers.remove(channel) else handlers[channel] = handler
        }
    }

    private class FakeCaStoreSource(
        private val entries: Map<String, () -> Certificate?>,
    ) : CaStoreSource {
        override fun aliases(): Enumeration<String> = Collections.enumeration(entries.keys)
        override fun getCertificate(alias: String): Certificate? = entries[alias]?.invoke()
    }

    private class NonX509Certificate : Certificate("NON_X509") {
        override fun getEncoded(): ByteArray = byteArrayOf(1, 2, 3)
        override fun verify(key: PublicKey?) {}
        override fun verify(key: PublicKey?, sigProvider: String?) {}
        override fun toString(): String = "NonX509Certificate"
        override fun getPublicKey(): PublicKey = throw UnsupportedOperationException()
    }

    private class Reply {
        var called = false
        var notImplemented = false
        var value: Any? = null
        var error: Throwable? = null
    }

    private fun invoke(
        messenger: FakeMessenger,
        method: String,
        args: Any? = null,
    ): Reply {
        val reply = Reply()
        val codec = StandardMethodCodec.INSTANCE
        val message = codec.encodeMethodCall(MethodCall(method, args)).apply { flip() }
        messenger.handlers.getValue(AndroidUserCaStore.CHANNEL_NAME).onMessage(message) { envelope ->
            reply.called = true
            if (envelope == null) {
                reply.notImplemented = true
            } else {
                try {
                    reply.value = codec.decodeEnvelope(envelope.apply { flip() })
                } catch (error: Throwable) {
                    reply.error = error
                }
            }
        }
        return reply
    }

    private fun parseX509(pem: String): X509Certificate =
        CertificateFactory.getInstance("X.509")
            .generateCertificate(ByteArrayInputStream(pem.toByteArray(Charsets.US_ASCII))) as X509Certificate

    private fun parseX509(pemBytes: ByteArray): X509Certificate =
        CertificateFactory.getInstance("X.509")
            .generateCertificate(ByteArrayInputStream(pemBytes)) as X509Certificate

    @Test
    fun returnsOnlyUserPrefixedX509EntriesAsPemAndExcludesSystemAndOtherAliases() {
        val certA = parseX509(FIXTURE_MTLS_CA_PEM)
        val certB = parseX509(FIXTURE_ANDROID_CA_PEM)
        val source = FakeCaStoreSource(
            linkedMapOf(
                "system:root1.0" to { certA },
                "USER:upper.0" to { certA },
                "user" to { certA },
                "myuser:fake.0" to { certA },
                "user:beta.0" to { certB },
                "user:alpha.0" to { certA },
            ),
        )

        val certs = AndroidUserCaStore.readUserCaCertificates(sourceLoader = { source })

        assertEquals(2, certs.size)
        val firstPem = String(certs[0], Charsets.US_ASCII)
        val secondPem = String(certs[1], Charsets.US_ASCII)
        assertTrue(firstPem.startsWith("-----BEGIN CERTIFICATE-----\n"))
        assertTrue(firstPem.endsWith("-----END CERTIFICATE-----\n"))
        assertTrue(secondPem.startsWith("-----BEGIN CERTIFICATE-----\n"))
        assertTrue(secondPem.endsWith("-----END CERTIFICATE-----\n"))

        // Sorted deterministically by alias: user:alpha.0 then user:beta.0.
        assertArrayEquals(certA.encoded, parseX509(certs[0]).encoded)
        assertArrayEquals(certB.encoded, parseX509(certs[1]).encoded)
    }

    @Test
    fun realJdkKeyStoreRoundTripFiltersUserAliases() {
        val certA = parseX509(FIXTURE_MTLS_CA_PEM)
        val certB = parseX509(FIXTURE_ANDROID_CA_PEM)
        val store = KeyStore.getInstance(KeyStore.getDefaultType()).apply { load(null) }
        store.setCertificateEntry("system:root.0", certA)
        store.setCertificateEntry("user:private.0", certB)

        val certs = AndroidUserCaStore.readUserCaCertificates(
            sourceLoader = { AndroidUserCaStore.keyStoreSource(store) },
        )

        assertEquals(1, certs.size)
        assertArrayEquals(certB.encoded, parseX509(certs.single()).encoded)
    }

    @Test
    fun emptyStoreOrSystemOnlyStoreReturnsEmptyList() {
        val empty = FakeCaStoreSource(emptyMap())
        assertEquals(
            emptyList<ByteArray>(),
            AndroidUserCaStore.readUserCaCertificates(sourceLoader = { empty }),
        )

        val certA = parseX509(FIXTURE_MTLS_CA_PEM)
        val systemOnly = FakeCaStoreSource(
            mapOf(
                "system:11111111.0" to { certA },
                "system:22222222.0" to { certA },
            ),
        )
        assertEquals(
            emptyList<ByteArray>(),
            AndroidUserCaStore.readUserCaCertificates(sourceLoader = { systemOnly }),
        )
    }

    @Test
    fun skipsMalformedNullNonX509ThrowingAndDuplicateEntriesSafely() {
        val certA = parseX509(FIXTURE_MTLS_CA_PEM)
        val certB = parseX509(FIXTURE_ANDROID_CA_PEM)
        var encodeCalls = 0
        val source = FakeCaStoreSource(
            linkedMapOf(
                "user:01-null.0" to { null },
                "user:02-throws.0" to { throw KeyStoreException("corrupt entry") },
                "user:03-nonx509.0" to { NonX509Certificate() },
                "user:04-bad-encoding.0" to { certA },
                "user:05-empty-der.0" to { certA },
                "user:06-valid-a.0" to { certA },
                "user:07-duplicate-a.0" to { certA },
                "user:08-valid-b.0" to { certB },
            ),
        )

        val certs = AndroidUserCaStore.readUserCaCertificates(
            sourceLoader = { source },
            derEncoder = { cert ->
                encodeCalls++
                when (encodeCalls) {
                    1 -> throw CertificateEncodingException("broken der")
                    2 -> ByteArray(0)
                    else -> cert.encoded
                }
            },
        )

        assertEquals(2, certs.size)
        assertArrayEquals(certA.encoded, parseX509(certs[0]).encoded)
        assertArrayEquals(certB.encoded, parseX509(certs[1]).encoded)
    }

    @Test
    fun enforcesMaxCertificatesSingleCertSizeAndTotalByteBounds() {
        val certA = parseX509(FIXTURE_MTLS_CA_PEM)

        // Single oversized certificate is skipped while valid certs still load.
        val oversizedSource = FakeCaStoreSource(
            linkedMapOf(
                "user:01-huge.0" to { certA },
                "user:02-valid.0" to { certA },
            ),
        )
        var oversizedStep = 0
        val afterOversized = AndroidUserCaStore.readUserCaCertificates(
            sourceLoader = { oversizedSource },
            derEncoder = { cert ->
                oversizedStep++
                if (oversizedStep == 1) {
                    ByteArray(AndroidUserCaStore.MAX_SINGLE_CERT_DER_BYTES + 1) { 0x30 }
                } else {
                    cert.encoded
                }
            },
        )
        assertEquals(1, afterOversized.size)
        assertArrayEquals(certA.encoded, parseX509(afterOversized.single()).encoded)

        // Count cap: more than MAX_CERTIFICATES distinct entries are bounded.
        val manyEntries = linkedMapOf<String, () -> Certificate?>()
        for (i in 0 until AndroidUserCaStore.MAX_CERTIFICATES + 12) {
            manyEntries["user:cert-${i.toString().padStart(3, '0')}.0"] = { certA }
        }
        var uniqueCounter = 0
        val countBounded = AndroidUserCaStore.readUserCaCertificates(
            sourceLoader = { FakeCaStoreSource(manyEntries) },
            derEncoder = {
                val id = uniqueCounter++
                byteArrayOf(0x30, 0x04, (id shr 8).toByte(), id.toByte())
            },
        )
        assertEquals(AndroidUserCaStore.MAX_CERTIFICATES, countBounded.size)

        // Total payload cap: cumulative PEM bytes never exceed MAX_TOTAL_PEM_BYTES.
        val largeEntries = linkedMapOf<String, () -> Certificate?>()
        for (i in 0 until 30) {
            largeEntries["user:big-${i.toString().padStart(2, '0')}.0"] = { certA }
        }
        var largeCounter = 0
        val totalBounded = AndroidUserCaStore.readUserCaCertificates(
            sourceLoader = { FakeCaStoreSource(largeEntries) },
            derEncoder = {
                val id = largeCounter++
                // 12 KiB DER -> ~16.6 KiB PEM; 30 entries would exceed 256 KiB total.
                ByteArray(12 * 1024) { idx -> if (idx == 0) 0x30 else (id + idx).toByte() }
            },
        )
        val totalBytes = totalBounded.sumOf { it.size }
        assertTrue(totalBounded.isNotEmpty())
        assertTrue(totalBounded.size < 30)
        assertTrue(totalBytes <= AndroidUserCaStore.MAX_TOTAL_PEM_BYTES)
    }

    @Test
    fun methodChannelReturnsCertsHandlesUnknownMethodSanitizesFailureAndClosesCleanly() {
        val certA = parseX509(FIXTURE_MTLS_CA_PEM)
        val messenger = FakeMessenger()
        var failStore = false
        val bridge = AndroidUserCaStore(
            messenger = messenger,
            worker = Executor { it.run() },
            shutdownWorkerOnClose = false,
            responder = { it.run() },
            sourceLoader = {
                if (failStore) throw SecurityException("sensitive-keystore-detail")
                FakeCaStoreSource(
                    mapOf(
                        "system:ignored.0" to { certA },
                        "user:trusted.0" to { certA },
                    ),
                )
            },
            derEncoder = { it.encoded },
        )

        val okReply = invoke(messenger, AndroidUserCaStore.METHOD_GET_CERTIFICATES)
        assertTrue(okReply.called)
        assertFalse(okReply.notImplemented)
        assertNull(okReply.error)
        val returned = okReply.value as List<*>
        assertEquals(1, returned.size)
        val pemBytes = returned.single() as ByteArray
        assertArrayEquals(certA.encoded, parseX509(pemBytes).encoded)

        val unknownReply = invoke(messenger, "getSystemCaCertificates")
        assertTrue(unknownReply.called)
        assertTrue(unknownReply.notImplemented)

        failStore = true
        val errorReply = invoke(messenger, AndroidUserCaStore.METHOD_GET_CERTIFICATES)
        assertTrue(errorReply.called)
        assertNotNull(errorReply.error)
        val flutterError = errorReply.error as FlutterException
        assertEquals(AndroidUserCaStore.ERROR_UNAVAILABLE, flutterError.code)
        assertFalse(flutterError.message.orEmpty().contains("sensitive-keystore-detail"))

        bridge.close()
        bridge.close()
        assertFalse(messenger.handlers.containsKey(AndroidUserCaStore.CHANNEL_NAME))
    }

    companion object {
        // Throwaway test CA fixtures copied from test/fixtures/mtls-ca-cert.pem
        // and test/fixtures/ca-cert.pem (no private keys, never real secrets).
        private const val FIXTURE_MTLS_CA_PEM =
            "-----BEGIN CERTIFICATE-----\n" +
                "MIIDDzCCAfegAwIBAgIUWRGsVTZdTItsJOdYmEdkXlAoUDAwDQYJKoZIhvcNAQEL\n" +
                "BQAwHjEcMBoGA1UEAwwTSGVybWVzIG1UTFMgVGVzdCBDQTAeFw0yNjEwMjIwMDAw\n" +
                "MDBaFw0zNjEwMTkwMDAwMDBaMB4xHDAaBgNVBAMME0hlcm1lcyBtVExTIFRlc3Qg\n" +
                "Q0EwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQDZrudqqbIiUCHR37Ky\n" +
                "iSkLDt8jU4j2598xHVyhVyQiND0kA31WsRQAfu6PElAxf5DjP5v0NI1AWB5N2Aw2\n" +
                "/SVmmRFus7y4pMuPE+4sjIzjr46SM/J4Q1byqmOUXGBZ7jprtdsFamaiyR0IZ0bE\n" +
                "K000rrZA7YHQpsXavZYKJfgfLlJzSnt0ZaSpyyy8FN017ImdvDnFhsJ5Znb3Kg3d\n" +
                "rfhmvGz2j9yaqX0e5GCkYQqqOP104GLeSgIeXns/ugCoxq3+VG1FwjTpd4Yhgh0D\n" +
                "eFc+5Exs5rRrj8q+8xYyD1U529HYmbrVjfkTMgO0+Ub63RnKhisWHjVV+l+786Mi\n" +
                "trozAgMBAAGjRTBDMBIGA1UdEwEB/wQIMAYBAf8CAQAwDgYDVR0PAQH/BAQDAgEG\n" +
                "MB0GA1UdDgQWBBSr4nexgy5CojmzI+bmi0uEhcvpHjANBgkqhkiG9w0BAQsFAAOC\n" +
                "AQEAtD59+blZnDlmoQEChQ2L9RRYEdSusV2F/K123hcEaVAPaDcdHcjOT45GXhjs\n" +
                "btAG/sSZLREW1weFyHa/oZuK5FF/V8QM+ZsSjaJy+nkJ2sDfjiqUVVa5jCYMkjvB\n" +
                "XpNDvgju4fSCy2BJX7yWWGCXcEegMXt4c1/oz+68d82qs2Hk5aAidZGe8ghWVRfm\n" +
                "iNmlQwtuMAjFU6PxHpbOgynht2wb4dQB6SX66sjTsZwhTnVbCkEnGwO2K164n+QS\n" +
                "uh+1scx9K5wowUCp7ofWplS07Mh5zM7fL6nIls63dBKnjEe8FrKzB4ndd0eJFyUI\n" +
                "GR0btUzJIykI6eojH0UPa9gDqg==\n" +
                "-----END CERTIFICATE-----\n"

        private const val FIXTURE_ANDROID_CA_PEM =
            "-----BEGIN CERTIFICATE-----\n" +
                "MIIDIzCCAgugAwIBAgIUKz53GAP74kzNnh/NZn6gylFbLZUwDQYJKoZIhvcNAQEL\n" +
                "BQAwITEfMB0GA1UEAwwWSGVybWVzIEFuZHJvaWQgVGVzdCBDQTAeFw0yNjEwMjIy\n" +
                "MTMyMTNaFw0zNjEwMTkyMTMyMTNaMCExHzAdBgNVBAMMFkhlcm1lcyBBbmRyb2lk\n" +
                "IFRlc3QgQ0EwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQCweKOU3G4E\n" +
                "c/71PTUHcPZlieiNfwvuP+YZjTD6WJnBWyeiBf4XqH1D626MqDW7GDIjsEEbBXcp\n" +
                "XCDGwtGOui6mf671kK8ag94zaOVTIJ54tWd3412Mm4GZZ4mVFtGfoTa4wvxPEsBB\n" +
                "3nUMDMhjBtw+QFfZP+8qBVHoS0Y+vpQbWfK2FG71VW/X88b2j5t3+il93pIzFFpE\n" +
                "uJizDjGhcMe5hZQNLRNjpr1RqJGGNeCPVnOoDzZDsaPHBje/ZCEVh1l2+uSDKVGG\n" +
                "DGatdg9sQqelx/xxphmEDAIER7SMH2Y+dMOqHQHdggHS3+UJhzL1at3BOLcFevfZ\n" +
                "gDaU/XPq2GnBAgMBAAGjUzBRMB0GA1UdDgQWBBSfiD+F/bAfJe3YwRNyZC5hIxSr\n" +
                "CjAfBgNVHSMEGDAWgBSfiD+F/bAfJe3YwRNyZC5hIxSrCjAPBgNVHRMBAf8EBTAD\n" +
                "AQH/MA0GCSqGSIb3DQEBCwUAA4IBAQAh3packoxj8e0tA/RSYJaZohObl8rZPiNR\n" +
                "MrIU33bH4F/6iCyEtOOlKR8QEHcWHczj8RyYNGX41Lqb+4mQ/6AzhpkqLAOagDQ2\n" +
                "c6W6LgpzatVV53f4rKH6jjEyzcdLks02xo5htWhQsCTbcCwEnktWeZosxo/dsxLm\n" +
                "Jhigrn2xL+zz/xA+WZbZZDEoT0ZfgxF70vaR1GVX/K7ITtfxt3d94lI3JJc8YbFO\n" +
                "teD00F62s7BrkLQ+c+mnqIdAulx2DfYZNyZVBbnsVnJmOSOB6Z6bQ9KW2Y/boULQ\n" +
                "NW9msF97rpyfzH+0KDRO++J5spBfSqb7haGgxHl1w/Nj+K3woR39\n" +
                "-----END CERTIFICATE-----\n"
    }
}
