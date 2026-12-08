package com.hermesagent.ares.phoneuse

import java.io.File

/**
 * File-backed settings shared between Ares processes. The main process (Flutter
 * Settings page) writes; the `:local_hermes` bridge re-reads on every call, so a
 * toggle takes effect immediately with no IPC. Writes are atomic (temp+rename).
 * SharedPreferences is deliberately avoided because it is not multi-process safe.
 */
class PhoneUseSettingsStore(private val dir: File) {
    private val file: File get() = File(dir, FILE_NAME)

    fun load(): PhoneUseSettings {
        val f = file
        if (!f.isFile) return PhoneUseSettings()
        return PhoneUseSettings.fromJson(runCatching { f.readText(Charsets.UTF_8) }.getOrNull())
    }

    @Synchronized
    fun save(settings: PhoneUseSettings) {
        dir.mkdirs()
        val tmp = File(dir, "$FILE_NAME.${System.nanoTime()}.tmp")
        tmp.writeText(settings.toJson().toString(), Charsets.UTF_8)
        if (!tmp.renameTo(file)) {
            file.writeText(tmp.readText(Charsets.UTF_8), Charsets.UTF_8)
            tmp.delete()
        }
    }

    companion object {
        const val FILE_NAME = "settings.json"

        /** Shared directory under the app's private filesDir (same for every process). */
        fun dirFor(filesDir: File): File = File(filesDir, "phone_use")
    }
}
