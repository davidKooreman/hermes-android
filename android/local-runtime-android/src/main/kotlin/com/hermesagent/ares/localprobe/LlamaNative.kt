package com.hermesagent.ares.localprobe

/**
 * Thread-safe JNI facade over bundled `libares_llama.so` (upstream llama.cpp CPU NEON).
 *
 * Package name `com.hermesagent.ares.localprobe` is intentionally preserved to match the
 * verified JNI symbol table exported by `libares_llama.so`.
 *
 * All JSON payloads cross JNI as standard RFC 3629 UTF-8 byte arrays (never ART Modified UTF-8)
 * so multi-byte characters and 4-byte supplementary Unicode (emoji, CJK) are preserved losslessly.
 */
object LlamaNative {
    @Volatile
    private var loadedLib: Boolean = false

    private fun ensureLibraryLoaded() {
        if (!loadedLib) {
            synchronized(this) {
                if (!loadedLib) {
                    System.loadLibrary("ares_llama")
                    loadedLib = true
                }
            }
        }
    }

    @JvmStatic
    private external fun nativeInit(): ByteArray

    @JvmStatic
    private external fun nativeLoadModel(
        modelPathUtf8: ByteArray,
        draftModelPathUtf8: ByteArray,
        nCtx: Int,
        nBatch: Int,
        nThreads: Int,
    ): ByteArray

    @JvmStatic
    private external fun nativeModelInfo(): ByteArray

    @JvmStatic
    private external fun nativeFormatChat(
        messagesJsonUtf8: ByteArray,
        enableThinking: Boolean,
    ): ByteArray

    @JvmStatic
    private external fun nativeBeginGeneration(
        messagesJsonUtf8: ByteArray,
        maxTokens: Int,
        outputReserve: Int,
        temperature: Float,
        topP: Float,
        enableThinking: Boolean,
        seed: Int,
        stopsJsonUtf8: ByteArray,
    ): ByteArray

    @JvmStatic
    private external fun nativeNextDelta(): ByteArray

    @JvmStatic
    private external fun nativeEndGeneration(): ByteArray

    @JvmStatic
    private external fun nativeCancel()

    @JvmStatic
    private external fun nativeUnload(): ByteArray

    @JvmStatic
    fun init(): String {
        ensureLibraryLoaded()
        return String(nativeInit(), Charsets.UTF_8)
    }

    @JvmStatic
    fun loadModel(
        modelPath: String,
        draftModelPath: String = "",
        nCtx: Int = 2048,
        nBatch: Int = 256,
        nThreads: Int = 2,
    ): String {
        ensureLibraryLoaded()
        return String(
            nativeLoadModel(
                modelPath.toByteArray(Charsets.UTF_8),
                draftModelPath.toByteArray(Charsets.UTF_8),
                nCtx,
                nBatch,
                nThreads,
            ),
            Charsets.UTF_8,
        )
    }

    @JvmStatic
    fun modelInfo(): String {
        ensureLibraryLoaded()
        return String(nativeModelInfo(), Charsets.UTF_8)
    }

    @JvmStatic
    fun formatChat(messagesJson: String, enableThinking: Boolean = false): String {
        ensureLibraryLoaded()
        return String(
            nativeFormatChat(messagesJson.toByteArray(Charsets.UTF_8), enableThinking),
            Charsets.UTF_8,
        )
    }

    @JvmStatic
    fun beginGeneration(
        messagesJson: String,
        maxTokens: Int = 256,
        outputReserve: Int = 64,
        temperature: Float = 0.2f,
        topP: Float = 0.9f,
        enableThinking: Boolean = false,
        seed: Int = -1,
        stopsJson: String = "[]",
    ): String {
        ensureLibraryLoaded()
        return String(
            nativeBeginGeneration(
                messagesJson.toByteArray(Charsets.UTF_8),
                maxTokens,
                outputReserve,
                temperature,
                topP,
                enableThinking,
                seed,
                stopsJson.toByteArray(Charsets.UTF_8),
            ),
            Charsets.UTF_8,
        )
    }

    @JvmStatic
    fun nextDelta(): String {
        ensureLibraryLoaded()
        return String(nativeNextDelta(), Charsets.UTF_8)
    }

    @JvmStatic
    fun endGeneration(): String {
        ensureLibraryLoaded()
        return String(nativeEndGeneration(), Charsets.UTF_8)
    }

    @JvmStatic
    fun cancel() {
        ensureLibraryLoaded()
        nativeCancel()
    }

    @JvmStatic
    fun unload(): String {
        ensureLibraryLoaded()
        return String(nativeUnload(), Charsets.UTF_8)
    }
}
