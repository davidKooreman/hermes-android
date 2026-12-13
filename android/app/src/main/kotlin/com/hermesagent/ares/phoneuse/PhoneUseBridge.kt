package com.hermesagent.ares.phoneuse

import com.hermesagent.hermes_android.BuildConfig
import android.content.Context
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/**
 * Process-local executor for phone-use calls, used by [PhoneUseHostApi] (the
 * Flutter channel in the main app process). Each call is one `client.tool`
 * request from Hermes, on this phone or a remote server, that the Dart broker
 * already approved or found allowed.
 *
 * Every call runs through [PhoneUseEngine] (settings re-read from disk, policy,
 * audit) on a small worker pool and is bounded by a timeout, so a stuck gesture
 * or provider query can never block the channel or the agent's request forever.
 */
object PhoneUseBridge {
    @Volatile
    private var appContext: Context? = null

    private val pool = Executors.newFixedThreadPool(2) { r -> Thread(r, "ares-phone-use").apply { isDaemon = true } }

    const val MIN_TIMEOUT_MS = 500L
    const val MAX_TIMEOUT_MS = 30_000L

    @JvmStatic
    fun attach(context: Context) {
        if (appContext == null) appContext = context.applicationContext
    }

    @JvmStatic
    fun isReachable(): Boolean = appContext != null

    @JvmStatic
    fun phoneUseDir(context: Context): File = PhoneUseSettingsStore.dirFor(context.filesDir)

    private fun engine(ctx: Context): PhoneUseEngine {
        val dir = phoneUseDir(ctx)
        val store = PhoneUseSettingsStore(dir)
        return PhoneUseEngine(
            ownPackage = ctx.packageName,
            settings = { store.load() },
            device = AndroidPhoneDevice(ctx),
            audit = PhoneAuditLog(File(dir, PhoneAuditLog.FILE_NAME)),
            screenAvailable = !BuildConfig.PLAY_BUILD,
        )
    }

    /** Synchronous call; returns a JSON string, never throws. */
    @JvmStatic
    fun call(method: String, argsJson: String?, timeoutMs: Long): String {
        val ctx = appContext ?: return err("bridge_not_attached", "Phone-use bridge is not attached in this process.")
        val args = try {
            if (argsJson.isNullOrBlank()) JSONObject() else JSONObject(argsJson)
        } catch (_: Exception) {
            return err("invalid_argument", "Arguments must be a JSON object.")
        }
        val future = pool.submit<String> { engine(ctx).handle(method, args).toString() }
        return try {
            future.get(timeoutMs.coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS), TimeUnit.MILLISECONDS)
        } catch (_: TimeoutException) {
            future.cancel(true)
            err("timeout", "The phone did not answer within ${timeoutMs}ms.")
        } catch (e: ExecutionException) {
            err("internal_error", (e.cause ?: e).javaClass.simpleName)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            err("interrupted", "Phone call interrupted.")
        }
    }

    private fun err(code: String, message: String) =
        JSONObject().put("ok", false).put("error", code).put("message", message).toString()
}
