package com.hermesagent.ares.localruntime

import android.app.Service
import android.content.ComponentCallbacks2
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Message
import android.os.Messenger
import android.os.Process
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream

/**
 * Private, non-exported worker service running in isolated process `:local_hermes`.
 *
 * Security invariants:
 * - Authenticates EVERY Messenger message via `msg.sendingUid` (NEVER `Binder.getCallingUid()`,
 *   which does not reflect the original IPC caller inside an async `Handler`).
 * - Derives ALL filesystem paths natively from `applicationContext.filesDir`; never accepts
 *   arbitrary filesystem paths, URLs, or commands over IPC.
 * - Contains zero test-only process-kill hooks or mock/deterministic servers.
 * - Releases native llama.cpp weights/KV cache on `onTrimMemory` (model only: Hermes keeps
 *   serving cloud work) and fully on `onDestroy`.
 * - Foreground service (type specialUse) ONLY while Dart reports active cloud/cron work.
 */
class LocalRuntimeService : Service() {

    companion object {
        const val MSG_START_RUNTIME = 1
        const val MSG_STOP_RUNTIME = 2
        const val MSG_STATUS = 3
        const val MSG_UNLOAD_MEMORY_PRESSURE = 4
        /** Unload ONLY the local llama.cpp model (app backgrounded); Hermes keeps running. */
        const val MSG_UNLOAD_LOCAL_MODEL = 5
        /** Reload the pinned local model (app visible again). */
        const val MSG_LOAD_LOCAL_MODEL = 6

        /** startForegroundService actions (same-package only; the service is not exported). */
        const val ACTION_ENTER_FOREGROUND = "com.hermesagent.ares.localruntime.ENTER_FOREGROUND"
        const val ACTION_EXIT_FOREGROUND = "com.hermesagent.ares.localruntime.EXIT_FOREGROUND"
        const val EXTRA_NOTIFICATION_TEXT = "notification_text"

        const val KEY_MODEL_ID = "model_id"
        const val KEY_N_CTX = "n_ctx"
        const val KEY_N_THREADS = "n_threads"
        const val KEY_GENERATION = "generation"

        const val KEY_RESULT_JSON = "result_json"
        const val KEY_WORKER_PID = "worker_pid"

        private const val ASSET_PREFIX = "local-runtime"
        private const val ARCHIVE_NAME = "hermes-mobile-runtime.tgz"
        private const val MANIFEST_NAME = "hermes-mobile-runtime.manifest.json"

        /**
         * Messenger stamps `msg.sendingUid = Binder.getCallingUid()` synchronously on the
         * Binder thread before enqueuing onto the async HandlerThread. Reject any unknown
         * (`< 0`) or foreign UID.
         */
        internal fun isAuthorizedCaller(sendingUid: Int, myUid: Int): Boolean =
            sendingUid >= 0 && sendingUid == myUid

        internal fun modelPathForStart(installed: Boolean, path: String): String =
            if (installed) path else ""
    }

    private lateinit var workerThread: HandlerThread
    private lateinit var workerHandler: Handler
    private lateinit var messenger: Messenger

    override fun onCreate() {
        super.onCreate()
        workerThread = HandlerThread("ares-local-hermes-worker").apply { start() }
        workerHandler = object : Handler(workerThread.looper) {
            override fun handleMessage(msg: Message) {
                if (!isAuthorizedCaller(msg.sendingUid, Process.myUid())) {
                    return
                }
                val replyTo = msg.replyTo
                val generation = msg.data?.getLong(KEY_GENERATION, 0L) ?: 0L
                val resultJson = try {
                    handleAuthorizedMessage(msg)
                } catch (t: Throwable) {
                    JSONObject()
                        .put("ok", false)
                        .put("error_code", t.javaClass.simpleName)
                        .put("error", t.message ?: "Local worker failure")
                        .toString()
                }
                if (replyTo != null) {
                    val reply = Message.obtain(null, msg.what).apply {
                        data = Bundle().apply {
                            putString(KEY_RESULT_JSON, resultJson)
                            putInt(KEY_WORKER_PID, Process.myPid())
                            putLong(KEY_GENERATION, generation)
                        }
                    }
                    runCatching { replyTo.send(reply) }
                }
            }
        }
        messenger = Messenger(workerHandler)
    }

    private fun handleAuthorizedMessage(msg: Message): String {
        val paths = LocalRuntimePaths(applicationContext.filesDir)
        return when (msg.what) {
            MSG_START_RUNTIME -> {
                val modelId = msg.data?.getString(KEY_MODEL_ID) ?: LocalRuntimeCatalog.DEFAULT_MODEL_ID
                val model = LocalRuntimeCatalog.modelById(modelId)
                    ?: return JSONObject()
                        .put("ok", false)
                        .put("error_code", "unknown_model")
                        .put("error", "Unsupported local model id.")
                        .toString()

                val downloader = LocalModelDownloader(paths)
                val modelInstalled = downloader.verifyInstalledModel(model)

                val preflight = DevicePreflightProbe.probe(applicationContext, model)
                val requestedCtx = msg.data?.getInt(KEY_N_CTX, preflight.recommendedContextLength)
                    ?: preflight.recommendedContextLength
                val safeCtx = if (model.supportsTools) {
                    model.maxContextLength
                } else if (requestedCtx >= 4096) {
                    4096
                } else {
                    2048
                }
                val requestedThreads = msg.data?.getInt(KEY_N_THREADS, preflight.recommendedThreads)
                    ?: preflight.recommendedThreads
                val safeThreads = requestedThreads.coerceIn(1, 4)

                ensurePython()
                val sourceDir = ensureHermesSnapshotExtracted(paths)
                val mod = Python.getInstance().getModule("ares_local_runtime.runtime_service")
                // All paths derived natively (never from IPC): the python3 launcher lives in
                // nativeLibraryDir (exec-allowed), its CPython home is extracted from the APK.
                val appInfo = applicationContext.applicationInfo
                val tmpDir = File(applicationContext.cacheDir, "hermes-tmp").apply { mkdirs() }
                mod.callAttr(
                    "start_local_hermes",
                    paths.hermesHomeDir.absolutePath,
                    sourceDir,
                    modelPathForStart(modelInstalled, paths.modelFile(model).absolutePath),
                    model.id,
                    safeCtx,
                    safeThreads,
                    appInfo.nativeLibraryDir ?: "",
                    appInfo.sourceDir ?: "",
                    tmpDir.absolutePath,
                    paths.draftModelFile(model)?.absolutePath ?: "",
                    model.supportsTools,
                ).toString()
            }

            MSG_STOP_RUNTIME -> {
                if (!Python.isStarted()) {
                    JSONObject().put("ok", true).put("was_running", false).toString()
                } else {
                    val mod = Python.getInstance().getModule("ares_local_runtime.runtime_service")
                    mod.callAttr("stop_local_hermes").toString()
                }
            }

            MSG_UNLOAD_MEMORY_PRESSURE -> {
                if (!Python.isStarted()) {
                    JSONObject().put("ok", true).put("was_running", false).toString()
                } else {
                    val mod = Python.getInstance().getModule("ares_local_runtime.runtime_service")
                    mod.callAttr("unload_model_for_memory_pressure").toString()
                }
            }

            MSG_UNLOAD_LOCAL_MODEL -> {
                if (!Python.isStarted()) {
                    JSONObject().put("ok", true).put("was_loaded", false).toString()
                } else {
                    Python.getInstance().getModule("ares_local_runtime.runtime_service")
                        .callAttr("unload_local_model", "background").toString()
                }
            }

            MSG_LOAD_LOCAL_MODEL -> {
                if (!Python.isStarted()) {
                    JSONObject().put("ok", false).put("error_code", "not_running").toString()
                } else {
                    val model = LocalRuntimeCatalog.QWEN3_0_6B_Q8_0
                    val installed = LocalModelDownloader(paths).verifyInstalledModel(model)
                    Python.getInstance().getModule("ares_local_runtime.runtime_service")
                        .callAttr(
                            "ensure_local_model_loaded",
                            modelPathForStart(installed, paths.modelFile(model).absolutePath),
                        ).toString()
                }
            }

            MSG_STATUS -> {
                if (!Python.isStarted()) {
                    JSONObject()
                        .put("ok", true)
                        .put("running", false)
                        .put("model_loaded", false)
                        .put("port", 0)
                        .toString()
                } else {
                    val mod = Python.getInstance().getModule("ares_local_runtime.runtime_service")
                    mod.callAttr("get_runtime_status").toString()
                }
            }

            else -> JSONObject().put("ok", false).put("error_code", "unknown_message").toString()
        }
    }

    private fun ensurePython() {
        if (!Python.isStarted()) {
            Python.start(AndroidPlatform(applicationContext))
        }
    }

    private fun ensureHermesSnapshotExtracted(paths: LocalRuntimePaths): String {
        val bundleDir = paths.bundleDir.apply { mkdirs() }
        val manifestFile = File(bundleDir, MANIFEST_NAME)
        val archiveFile = File(bundleDir, ARCHIVE_NAME)

        copyAssetIfChanged("$ASSET_PREFIX/$MANIFEST_NAME", manifestFile)
        copyAssetIfChanged("$ASSET_PREFIX/$ARCHIVE_NAME", archiveFile)

        val mod = Python.getInstance().getModule("ares_local_runtime.runtime_service")
        val raw = mod.callAttr(
            "extract_hermes_snapshot",
            archiveFile.absolutePath,
            manifestFile.absolutePath,
            paths.snapshotsDir.absolutePath,
        ).toString()
        val parsed = JSONObject(raw)
        if (!parsed.optBoolean("ok", false)) {
            throw IllegalStateException("Hermes snapshot extraction failed")
        }
        return parsed.getString("source_dir")
    }

    private fun copyAssetIfChanged(assetPath: String, dest: File) {
        // JSON notices/manifests may be aapt-compressed: openFd only works for
        // uncompressed assets. Stream both files; Python verifies the archive
        // digest before extraction (and reuses its verified snapshot marker).
        val tmp = File(dest.parentFile, "${dest.name}.tmp")
        applicationContext.assets.open(assetPath).use { input ->
            FileOutputStream(tmp).use { output ->
                input.copyTo(output, bufferSize = 256 * 1024)
                output.flush()
            }
        }
        if (dest.exists()) dest.delete()
        if (!tmp.renameTo(dest)) {
            tmp.delete()
            throw IllegalStateException("Could not stage runtime asset ${dest.name}")
        }
    }

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL ||
            level == ComponentCallbacks2.TRIM_MEMORY_COMPLETE
        ) {
            workerHandler.post {
                if (Python.isStarted()) {
                    runCatching {
                        Python.getInstance()
                            .getModule("ares_local_runtime.runtime_service")
                            .callAttr("unload_model_for_memory_pressure")
                    }
                }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder = messenger.binder

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_ENTER_FOREGROUND -> {
                val text = intent.getStringExtra(EXTRA_NOTIFICATION_TEXT)
                    ?: BackgroundWorkPolicy.DEFAULT_TEXT
                val notification = RuntimeWorkNotification.build(this, text)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    startForeground(
                        RuntimeWorkNotification.NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
                    )
                } else {
                    startForeground(RuntimeWorkNotification.NOTIFICATION_ID, notification)
                }
            }
            ACTION_EXIT_FOREGROUND -> {
                exitForeground()
                // Drop only the started state; an active Messenger binding keeps Hermes alive.
                stopSelf()
            }
        }
        // Never resurrect after process death: Dart re-starts the runtime explicitly.
        return START_NOT_STICKY
    }

    private fun exitForeground() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    override fun onDestroy() {
        if (Python.isStarted()) {
            runCatching {
                Python.getInstance()
                    .getModule("ares_local_runtime.runtime_service")
                    .callAttr("stop_local_hermes")
            }
        }
        workerThread.quitSafely()
        super.onDestroy()
    }
}
