package com.hermesagent.ares.localruntime

/**
 * Pure lifecycle policy for the embedded runtime (no Android types; JVM-unit-tested).
 *
 * - Cloud-model turns, cron and other Hermes background work are registered by id via [setWork]
 *   (Dart: `setBackgroundWork`). While any is active, background is enabled and the runtime is
 *   running, [LocalRuntimeService] is held as a foreground service with the persistent
 *   "Hermes is working" notification, so Android neither freezes nor kills `:local_hermes`.
 * - The local llama.cpp model is foreground-only: whenever the app is not visible it is unloaded
 *   (Hermes and both loopback servers stay up) and it is reloaded when the app is visible again.
 * - With no active work, the pre-existing background stop behaviour remains allowed; with active
 *   work, critical trim-memory only unloads the model and never stops the runtime.
 * - Work ids expire after [maxWorkAgeMs] so a lost "inactive" call cannot pin a notification forever.
 */
class BackgroundWorkPolicy(
    private val clock: () -> Long = System::currentTimeMillis,
    private val maxWorkAgeMs: Long = DEFAULT_MAX_WORK_AGE_MS,
) {
    enum class TrimAction { STOP_RUNTIME, UNLOAD_MODEL_ONLY }

    data class Decision(
        val holdForegroundService: Boolean,
        val notificationText: String,
        val activeWorkCount: Int,
        val unloadLocalModel: Boolean,
        val reloadLocalModel: Boolean,
        val allowStopRuntimeOnBackground: Boolean,
    )

    private data class Work(val label: String?, val since: Long)

    private val lock = Any()
    private val work = LinkedHashMap<String, Work>()
    private var backgroundEnabled = true
    private var runtimeRunning = false
    private var appForeground = true

    fun setBackgroundEnabled(enabled: Boolean) = synchronized(lock) { backgroundEnabled = enabled }

    fun setRuntimeRunning(running: Boolean) = synchronized(lock) {
        runtimeRunning = running
        if (!running) work.clear()
    }

    fun setAppForeground(foreground: Boolean) = synchronized(lock) { appForeground = foreground }

    fun setWork(workId: String, active: Boolean, label: String? = null) = synchronized(lock) {
        if (workId.isBlank()) return@synchronized
        if (active) {
            work[workId] = Work(label?.takeIf { it.isNotBlank() }, clock())
        } else {
            work.remove(workId)
        }
    }

    fun isBackgroundEnabled(): Boolean = synchronized(lock) { backgroundEnabled }

    fun isAppForeground(): Boolean = synchronized(lock) { appForeground }

    private fun pruneLocked() {
        val now = clock()
        work.entries.removeAll { now - it.value.since > maxWorkAgeMs }
    }

    fun decide(): Decision = synchronized(lock) {
        pruneLocked()
        val active = work.isNotEmpty()
        Decision(
            holdForegroundService = backgroundEnabled && runtimeRunning && active,
            notificationText = work.values.lastOrNull { it.label != null }?.label ?: DEFAULT_TEXT,
            activeWorkCount = work.size,
            unloadLocalModel = runtimeRunning && !appForeground,
            reloadLocalModel = runtimeRunning && appForeground,
            allowStopRuntimeOnBackground = !active,
        )
    }

    fun onCriticalTrim(): TrimAction = synchronized(lock) {
        pruneLocked()
        if (work.isNotEmpty()) TrimAction.UNLOAD_MODEL_ONLY else TrimAction.STOP_RUNTIME
    }

    companion object {
        const val DEFAULT_MAX_WORK_AGE_MS = 6L * 60L * 60L * 1000L
        const val DEFAULT_TEXT = "Running a cloud task in the background"
    }
}
