package com.hermesagent.hermes_android

import android.app.Activity
import android.os.Handler
import android.os.Looper
import com.hermesagent.ares.phoneuse.PhoneUseHostApi
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

/**
 * Flutter channel `com.hermesagent.ares/phone_use` (Settings → Phone use and the
 * NextGen `client.tool` broker). Available in every non-parked Android build
 * (Play, GitHub, F-Droid, local-runtime); parked Automotive builds report
 * `supported: false`.
 */
internal object PhoneUseHost {
    const val CHANNEL = "com.hermesagent.ares/phone_use"

    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "ares-phone-use-host").apply { isDaemon = true } }
    private val main = Handler(Looper.getMainLooper())

    fun install(activity: Activity, flutterEngine: FlutterEngine) {
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        if (BuildConfig.PARKED_AUTOMOTIVE) {
            channel.setMethodCallHandler { call, result ->
                if (call.method == "getStatus") result.success(mapOf("supported" to false)) else result.notImplemented()
            }
            return
        }
        val api = PhoneUseHostApi(activity.applicationContext)
        val activityRef = WeakReference(activity)

        channel.setMethodCallHandler { call, result ->
            val activityNow = activityRef.get()
            // Settings screens and the permission dialog belong on the UI thread.
            when (call.method) {
                "openAccessibilitySettings" -> {
                    result.success(runCatching { api.openAccessibilitySettings(activityNow) }.getOrDefault(false))
                    return@setMethodCallHandler
                }
                "openNotificationAccessSettings" -> {
                    result.success(runCatching { api.openNotificationAccessSettings(activityNow) }.getOrDefault(false))
                    return@setMethodCallHandler
                }
                "openAppSettings" -> {
                    result.success(runCatching { api.openAppSettings(activityNow) }.getOrDefault(false))
                    return@setMethodCallHandler
                }
                "requestPermission" -> {
                    result.success(
                        runCatching {
                            api.requestPermission(activityNow, call.argument<String>("group") ?: "")
                        }.getOrDefault(false),
                    )
                    return@setMethodCallHandler
                }
            }
            // Everything that touches files, providers or the accessibility tree runs off the UI thread.
            worker.execute {
                val reply = runCatching {
                    when (call.method) {
                        "getStatus" -> api.getStatus()
                        "saveSettings" -> api.saveSettings(
                            call.argument<Map<String, Any?>>("settings") ?: emptyMap(),
                        )
                        "readAudit" -> api.readAudit(call.argument<Int>("limit") ?: 100)
                        "clearAudit" -> api.clearAudit()
                        "execute" -> api.execute(
                            call.argument<String>("method") ?: "",
                            call.argument<Map<String, Any?>>("args"),
                            (call.argument<Number>("timeoutMs") ?: 15000).toLong(),
                        )
                        else -> NOT_IMPLEMENTED
                    }
                }
                main.post {
                    reply.fold(
                        onSuccess = { if (it === NOT_IMPLEMENTED) result.notImplemented() else result.success(it) },
                        onFailure = { result.error("phone_use_failed", (it.cause ?: it).javaClass.simpleName, null) },
                    )
                }
            }
        }
    }

    private val NOT_IMPLEMENTED = Any()
}
