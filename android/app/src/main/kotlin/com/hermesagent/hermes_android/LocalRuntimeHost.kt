package com.hermesagent.hermes_android

import android.app.Activity
import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Optional local-runtime bridge host inside `:app`.
 *
 * When [BuildConfig.LOCAL_RUNTIME_ENABLED] is false (normal remote-only, Play,
 * Automotive, and release builds), this installs only a lightweight capability
 * stub so no Chaquopy, Python, or native inference classes are required or
 * linked into the APK.
 *
 * When enabled, delegates to `com.hermesagent.ares.localruntime.LocalRuntimeBridge`
 * without introducing any Flutter SDK dependency into `:local-runtime-android`.
 */
internal interface LocalRuntimeBridgeHandle {
    fun onTrimMemory(level: Int)
    fun detach(isFinishing: Boolean)
}

internal object LocalRuntimeHost {
    const val METHOD_CHANNEL = "com.hermesagent.ares/local_runtime"
    const val EVENT_CHANNEL = "com.hermesagent.ares/local_runtime_events"
    private const val BRIDGE_CLASS = "com.hermesagent.ares.localruntime.LocalRuntimeBridge"

    @Volatile
    private var sharedBridge: Any? = null

    fun install(activity: Activity, flutterEngine: FlutterEngine): LocalRuntimeBridgeHandle {
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        if (!BuildConfig.LOCAL_RUNTIME_ENABLED) {
            return installUnsupportedStub(messenger)
        }
        return try {
            val clazz = Class.forName(BRIDGE_CLASS)
            val bridge = synchronized(this) {
                sharedBridge ?: clazz.getConstructor(Context::class.java)
                    .newInstance(activity.applicationContext)
                    .also { sharedBridge = it }
            }
            EnabledHandle(clazz, bridge, messenger)
        } catch (t: Throwable) {
            installUnsupportedStub(messenger, reason = "plugin_load_failed:${t.javaClass.simpleName}")
        }
    }

    private fun installUnsupportedStub(
        messenger: BinaryMessenger,
        reason: String = "build_disabled",
    ): LocalRuntimeBridgeHandle {
        val channel = MethodChannel(messenger, METHOD_CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getCapabilities" -> result.success(
                    mapOf(
                        "supported" to false,
                        "buildEnabled" to BuildConfig.LOCAL_RUNTIME_ENABLED,
                        "reason" to reason,
                    ),
                )
                "getStatus" -> result.success(
                    mapOf(
                        "supported" to false,
                        "runtimeState" to "unsupported",
                        "downloadState" to "idle",
                    ),
                )
                else -> result.error(
                    "unsupported",
                    "On-device local Hermes runtime is not enabled in this build.",
                    null,
                )
            }
        }
        return object : LocalRuntimeBridgeHandle {
            override fun onTrimMemory(level: Int) = Unit
            override fun detach(isFinishing: Boolean) {
                channel.setMethodCallHandler(null)
            }
        }
    }

    private class EnabledHandle(
        private val clazz: Class<*>,
        private val bridge: Any,
        messenger: BinaryMessenger,
    ) : LocalRuntimeBridgeHandle {
        private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
        private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
        private var eventSink: EventChannel.EventSink? = null

        init {
            eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    val listener: (Map<String, Any?>) -> Unit = { payload ->
                        eventSink?.success(payload)
                    }
                    setEventListener(listener)
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    setEventListener(null)
                }
            })

            methodChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getCapabilities" -> {
                        val map = clazz.getMethod("getCapabilities").invoke(bridge)
                        result.success(map)
                    }
                    "getStatus" -> {
                        val map = clazz.getMethod("getStatus").invoke(bridge)
                        result.success(map)
                    }
                    "selectModel" -> {
                        val modelId = call.argument<String>("modelId")
                        val map = clazz.getMethod("selectModel", String::class.java).invoke(bridge, modelId)
                        result.success(map)
                    }
                    "startDownload" -> {
                        val modelId = call.argument<String>("modelId")
                        val cb: (Map<String, Any?>) -> Unit = { payload -> result.success(payload) }
                        clazz.getMethod("startDownload", String::class.java, Function1::class.java)
                            .invoke(bridge, modelId, cb)
                    }
                    "pauseDownload" -> {
                        val map = clazz.getMethod("pauseDownload").invoke(bridge)
                        result.success(map)
                    }
                    "cancelDownload" -> {
                        val map = clazz.getMethod("cancelDownload").invoke(bridge)
                        result.success(map)
                    }
                    "deleteModel" -> {
                        val modelId = call.argument<String>("modelId")
                        val cb: (Map<String, Any?>) -> Unit = { payload -> result.success(payload) }
                        clazz.getMethod("deleteModel", String::class.java, Function1::class.java)
                            .invoke(bridge, modelId, cb)
                    }
                    "startRuntime" -> {
                        val modelId = call.argument<String>("modelId")
                        val cb: (Map<String, Any?>) -> Unit = { payload -> result.success(payload) }
                        clazz.getMethod("startRuntime", String::class.java, Function1::class.java)
                            .invoke(bridge, modelId, cb)
                    }
                    "stopRuntime" -> {
                        val cb: (Map<String, Any?>) -> Unit = { payload -> result.success(payload) }
                        clazz.getMethod("stopRuntime", Function1::class.java)
                            .invoke(bridge, cb)
                    }
                    // Full mobile runtime (docs/ng-mobile-full-runtime.md).
                    "runtimeCapabilities" -> {
                        result.success(clazz.getMethod("runtimeCapabilities").invoke(bridge))
                    }
                    "setBackgroundEnabled" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        result.success(
                            clazz.getMethod("setBackgroundEnabled", Boolean::class.javaPrimitiveType)
                                .invoke(bridge, enabled),
                        )
                    }
                    "setBackgroundWork" -> {
                        result.success(
                            clazz.getMethod(
                                "setBackgroundWork",
                                String::class.java,
                                Boolean::class.javaPrimitiveType,
                                String::class.java,
                            ).invoke(
                                bridge,
                                call.argument<String>("workId"),
                                call.argument<Boolean>("active") ?: false,
                                call.argument<String>("label"),
                            ),
                        )
                    }
                    "unloadLocalModel", "loadLocalModel" -> {
                        val cb: (Map<String, Any?>) -> Unit = { payload -> result.success(payload) }
                        clazz.getMethod(call.method, Function1::class.java).invoke(bridge, cb)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        private fun setEventListener(listener: ((Map<String, Any?>) -> Unit)?) {
            runCatching {
                clazz.getMethod("setEventListener", Function1::class.java)
                    .invoke(bridge, listener)
            }
        }

        override fun onTrimMemory(level: Int) {
            runCatching {
                clazz.getMethod("onTrimMemory", Int::class.javaPrimitiveType)
                    .invoke(bridge, level)
            }
        }

        override fun detach(isFinishing: Boolean) {
            methodChannel.setMethodCallHandler(null)
            eventChannel.setStreamHandler(null)
            eventSink = null
            setEventListener(null)
            runCatching {
                clazz.getMethod("detach", Boolean::class.javaPrimitiveType)
                    .invoke(bridge, isFinishing)
            }
        }
    }
}
