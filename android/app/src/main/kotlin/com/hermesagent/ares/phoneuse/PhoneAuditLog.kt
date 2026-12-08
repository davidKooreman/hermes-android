package com.hermesagent.ares.phoneuse

import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile

/**
 * Append-only JSON-lines audit of phone actions, shared across Ares processes:
 * the `:local_hermes` bridge appends, and the main-process Settings page reads/clears.
 * Cross-process safety uses an OS file lock on a sidecar lock file.
 * Entries never contain typed text, message bodies or clipboard contents —
 * only lengths/counts (enforced by [PhoneUseEngine]).
 */
class PhoneAuditLog(private val file: File, private val maxEntries: Int = 500) {
    private val lockFile = File(file.parentFile, file.name + ".lock")

    private fun <T> locked(block: () -> T): T {
        file.parentFile?.mkdirs()
        RandomAccessFile(lockFile, "rw").use { raf ->
            val lock = raf.channel.lock()
            try {
                return block()
            } finally {
                lock.release()
            }
        }
    }

    fun append(entry: JSONObject) {
        val line = entry.toString().replace("\n", " ") + "\n"
        locked {
            FileOutputStream(file, true).use { it.write(line.toByteArray(Charsets.UTF_8)) }
            // Compact lazily: let it grow to 2x before rewriting the newest maxEntries.
            val lines = file.readLines(Charsets.UTF_8).filter { it.isNotBlank() }
            if (lines.size > maxEntries * 2) writeAtomically(lines.takeLast(maxEntries))
        }
    }

    fun tail(limit: Int): List<JSONObject> = locked {
        if (!file.isFile) {
            emptyList()
        } else {
            file.readLines(Charsets.UTF_8)
                .filter { it.isNotBlank() }
                .takeLast(limit.coerceAtLeast(0))
                .mapNotNull { runCatching { JSONObject(it) }.getOrNull() }
        }
    }

    fun clear() {
        locked { if (file.exists()) file.delete() }
    }

    private fun writeAtomically(lines: List<String>) {
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.writeText(lines.joinToString("\n", postfix = "\n"), Charsets.UTF_8)
        if (!tmp.renameTo(file)) {
            file.writeText(tmp.readText(Charsets.UTF_8), Charsets.UTF_8)
            tmp.delete()
        }
    }

    companion object {
        const val FILE_NAME = "audit.jsonl"
    }
}
