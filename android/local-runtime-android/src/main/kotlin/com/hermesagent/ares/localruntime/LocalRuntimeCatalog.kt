package com.hermesagent.ares.localruntime

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.StatFs
import java.io.File

/**
 * Allow-listed on-device model specifications and verified runtime provenance.
 * Optional companion artifacts reuse the same downloader and integrity marker
 * machinery by projecting each artifact to a [PinnedLocalModel] download target.
 *
 * All filesystem paths are derived natively from [Context.getFilesDir]; Dart
 * never supplies filesystem paths, URLs, or commands.
 */
data class PinnedLocalModel(
    val id: String,
    val displayName: String,
    val filename: String,
    val repository: String,
    val revision: String,
    val downloadUrl: String,
    val expectedBytes: Long,
    val expectedSha256: String,
    val license: String,
    val fp16KvBytesAt4096: Long,
    val estimatedMinRuntimeRamBytes: Long,
    val capabilityLabel: String = "Basic chat only",
    val description: String = "Small default model with a 2–4K context, non-thinking replies and no tools.",
    val minimumTotalRamBytes: Long = 2_000_000_000L,
    val ramRequirementLabel: String = "2 GB+",
    val recommendedRamLabel: String = "4 GB recommended",
    val accelerationDescription: String = "Standard llama.cpp decode; physical-device performance is unverified.",
    val experimental: Boolean = true,
    val supportsTools: Boolean = false,
    val maxContextLength: Int = 4096,
    val decodeBackend: String = "llama.cpp",
    val draftFilename: String? = null,
    val draftDownloadUrl: String? = null,
    val draftExpectedBytes: Long = 0L,
    val draftExpectedSha256: String = "",
    val supersededArtifactFilenames: Set<String> = emptySet(),
) {
    val totalDownloadBytes: Long get() = expectedBytes + draftExpectedBytes
    val hasDraftModel: Boolean get() = !draftFilename.isNullOrBlank()

    fun downloadTargets(): List<PinnedLocalModel> {
        val draft = draftArtifact()
        return if (draft == null) listOf(this) else listOf(this, draft)
    }

    fun draftArtifact(): PinnedLocalModel? {
        val name = draftFilename ?: return null
        val url = draftDownloadUrl ?: return null
        require(draftExpectedBytes > 0L && draftExpectedSha256.length == 64)
        return copy(
            filename = name,
            downloadUrl = url,
            expectedBytes = draftExpectedBytes,
            expectedSha256 = draftExpectedSha256,
            draftFilename = null,
            draftDownloadUrl = null,
            draftExpectedBytes = 0L,
            draftExpectedSha256 = "",
            supersededArtifactFilenames = emptySet(),
        )
    }
}

object LocalRuntimeCatalog {
    const val HERMES_FORK_COMMIT = "dc723f2eb5654229d6c9c0cbd9a4ce9f709bfcc9"
    const val HERMES_FORK_SHORT = "dc723f2e"
    const val HERMES_UPSTREAM_BASE_COMMIT = "13bed071c448c7b2d63a89cc1db1eae2005aaf35"
    const val HERMES_UPSTREAM_BASE_SHORT = "13bed071"
    const val HERMES_FORK_BRANCH = "feat/ares-mobile-full"
    const val LLAMA_CPP_COMMIT = "1579b02545274244eb159d204218d8dfab37baf0"

    const val DEFAULT_MODEL_ID = "qwen3-0.6b-q8_0"
    const val QWEN4_TARKH_96E_MODEL_ID = "qwen4-35b-a3b-tarkh-96e"
    const val GEMMA4_E2B_MODEL_ID = "gemma-4-e2b-qat-mtp"

    // Exact verified pin from android/local-runtime/llama.lock.json.
    val QWEN3_0_6B_Q8_0 = PinnedLocalModel(
        id = DEFAULT_MODEL_ID,
        displayName = "Qwen3 0.6B (Q8_0)",
        filename = "Qwen3-0.6B-Q8_0.gguf",
        repository = "https://huggingface.co/Qwen/Qwen3-0.6B-GGUF",
        revision = "23749fefcc72300e3a2ad315e1317431b06b590a",
        downloadUrl = "https://huggingface.co/Qwen/Qwen3-0.6B-GGUF/resolve/23749fefcc72300e3a2ad315e1317431b06b590a/Qwen3-0.6B-Q8_0.gguf",
        expectedBytes = 639_446_688L,
        expectedSha256 = "9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031",
        license = "Apache-2.0",
        fp16KvBytesAt4096 = 469_762_048L,
        // Observed emulator peak VmHWM was ~1.81 GiB at 4096 ctx (~1.5 GiB at 2048 ctx).
        // Never equate 639 MB weight file size with total runtime RAM!
        estimatedMinRuntimeRamBytes = 1_600_000_000L,
    )

    /**
     * Google's QAT build of Gemma 4 E2B (unsloth UD-Q4_K_XL) with
     * unsloth's Gemma 4 assistant MTP head as the draft. The JNI links the draft context to
     * the target (ctx_other), which the assistant head needs. Image input needs mtmd, which
     * the phone engine does not build, so this runs text and tools only on the phone.
     */
    val GEMMA4_E2B_QAT_MTP = PinnedLocalModel(
        id = GEMMA4_E2B_MODEL_ID,
        displayName = "Gemma 4 E2B (QAT + MTP)",
        filename = "gemma-4-E2B-it-qat-UD-Q4_K_XL.gguf",
        repository = "https://huggingface.co/unsloth/gemma-4-E2B-it-qat-GGUF",
        revision = "66a399f68ddd113b06dff02fca9523e55465d11d",
        downloadUrl = "https://huggingface.co/unsloth/gemma-4-E2B-it-qat-GGUF/resolve/66a399f68ddd113b06dff02fca9523e55465d11d/gemma-4-E2B-it-qat-UD-Q4_K_XL.gguf",
        expectedBytes = 2_620_370_976L,
        expectedSha256 = "e531007218dfab990486a5de7676a6932d6ea8dea233d1f698d7c21cf8a16889",
        license = "Apache-2.0",
        // Measured with llama.cpp: 24 MiB for the shared full-attention cache plus 12 MiB
        // for the 512-token sliding window at 4096 ctx (f16).
        fp16KvBytesAt4096 = 37_748_736L,
        // The 2-bit mobile build (2.04 GiB) emitted a valid Hermes tool call in 3/24 runs; this
        // 4-bit build did in 24/24. It maps ~0.4 GiB more, so the estimate grows by that much.
        estimatedMinRuntimeRamBytes = 3_950_000_000L,
        capabilityLabel = "Tools enabled",
        description = "Google's mobile QAT build of Gemma 4 E2B with its MTP drafter. 2.44 GiB verified download, 32K context and tools.",
        minimumTotalRamBytes = 5_500_000_000L,
        ramRequirementLabel = "6 GB+",
        recommendedRamLabel = "8 GB recommended",
        accelerationDescription = "Native two-token MTP from unsloth's Gemma 4 assistant head (Q4_0, 59 MB). Phone speed, acceptance rate and thermals are not yet verified.",
        supportsTools = true,
        maxContextLength = 32_768,
        decodeBackend = "llama.cpp + native MTP",
        draftFilename = "mtp-gemma-4-E2B-it-Q4_0.gguf",
        draftDownloadUrl = "https://huggingface.co/unsloth/gemma-4-E2B-it-qat-GGUF/resolve/66a399f68ddd113b06dff02fca9523e55465d11d/MTP/mtp-gemma-4-E2B-it-Q4_0.gguf",
        draftExpectedBytes = 59_235_648L,
        draftExpectedSha256 = "586f2460b909008640981ec34060aa864e03c144fbabfb3173c4335087e4aae0",
    )

    /**
     * Community Tarkh target plus Qwen's updated December 7 MTP companion.
     * This is NOT the Tarkh-only qwen4-dflash2-q4.pack. The Q4_K GGUF uses
     * upstream COMMON_SPECULATIVE_TYPE_DRAFT_MTP with a bounded two-token draft.
     */
    val QWEN4_35B_A3B_TARKH_96E = PinnedLocalModel(
        id = QWEN4_TARKH_96E_MODEL_ID,
        displayName = "Qwen4 35B A3B 96E (Tarkh + MTP)",
        filename = "Qwen4-35B-A3B-Tarkh-Mobile-96E-Turbo-Q4Core-Q2-PV.gguf",
        repository = "https://huggingface.co/RTorney/Qwen4-35B-A3B-Tarkh-Mobile-GGUF",
        revision = "862d684cd1fb8bce5a48425a6f4df164539a695e",
        downloadUrl = "https://huggingface.co/RTorney/Qwen4-35B-A3B-Tarkh-Mobile-GGUF/resolve/862d684cd1fb8bce5a48425a6f4df164539a695e/Qwen4-35B-A3B-Tarkh-Mobile-96E-Turbo-Q4Core-Q2-PV.gguf",
        expectedBytes = 10_842_199_232L,
        expectedSha256 = "ce2f417e7ca77ffd2042bb2b5da385d7d936d0ab7861dcd3637a2bdc5b821c5c",
        license = "Apache-2.0",
        // Approximation from the publisher's 60.5 MB FP16 KV measurement at 2048 ctx.
        fp16KvBytesAt4096 = 121_000_000L,
        // Publisher reports 4.74 GiB active target memory. The updated Q4_K
        // companion is larger than the old Q4_0 draft; retain broad headroom for
        // full embedded Hermes, Flutter and Android rather than equating file size with RSS.
        estimatedMinRuntimeRamBytes = 9_000_000_000L,
        capabilityLabel = "Tools enabled",
        description = "Experimental tool-capable option with a 64K context and updated native two-token MTP Q4_K. 11.57 GiB verified download; 12 GB+ RAM minimum, 16 GB recommended. Physical-device speed and memory remain unverified.",
        // ActivityManager reports below a device's marketed 12 GB capacity.
        minimumTotalRamBytes = 11_000_000_000L,
        ramRequirementLabel = "12 GB+",
        recommendedRamLabel = "16 GB recommended",
        accelerationDescription = "Updated December 7 native two-token MTP Q4_K. Phone speed, thermals and Android memory retention are not yet verified.",
        supportsTools = true,
        maxContextLength = 65_536,
        decodeBackend = "llama.cpp + native MTP Q4_K",
        draftFilename = "mtp-Qwen4-35B-A3B-Q4_K.gguf",
        draftDownloadUrl = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/400b9113d44de8dfb8541a690aebbeaf8f597d3b/MTP/mtp-Qwen4-35B-A3B-Q4_K.gguf",
        draftExpectedBytes = 1_578_429_920L,
        draftExpectedSha256 = "7f8c0bb48b83d2cb25bc97d1106c6d751a8be588ef8dd4a109b18b15e86e33aa",
        supersededArtifactFilenames = setOf("mtp-Qwen4-35B-A3B-Q4_0.gguf"),
    )

    /** Official OpenBMB Q4_K_M target with its matching native DSpark companion. */
    val MINICPM5_15B_A2_5B_Q4_K_M = PinnedLocalModel(
        id = "minicpm5-15b-a2.5b-q4-k-m",
        displayName = "MiniCPM5 15B A2.5B (Q4_K_M)",
        filename = "MiniCPM5-15B-A2.5B-Q4_K_M.gguf",
        repository = "https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF",
        revision = "9f0e57b2c67d789c4d746ea10090653fa37886c9",
        downloadUrl = "https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF/resolve/9f0e57b2c67d789c4d746ea10090653fa37886c9/MiniCPM5-15B-A2.5B-Q4_K_M.gguf",
        expectedBytes = 9_115_883_936L,
        expectedSha256 = "658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523",
        license = "Apache-2.0",
        // 28 layers * 2 KV * 2 heads * 128 dims * 2 bytes * 4096 tokens.
        fp16KvBytesAt4096 = 117_440_512L,
        // 8.49 GiB weights + ~1.75 GiB 64K FP16 KV + DSpark + Hermes/Flutter headroom.
        estimatedMinRuntimeRamBytes = 13_000_000_000L,
        capabilityLabel = "Tools enabled",
        description = "Official OpenBMB Q4_K_M + DSpark. 9.29 GiB combined download, 64K context and tools. OpenBMB's separate 3 GB LES runtime claim does not apply here.",
        minimumTotalRamBytes = 15_000_000_000L,
        ramRequirementLabel = "16 GB+",
        recommendedRamLabel = "24 GB recommended for tool workloads",
        accelerationDescription = "Native two-token DSpark. Phone speed, acceptance rate, thermals and Android memory retention are not yet verified.",
        supportsTools = true,
        maxContextLength = 65_536,
        decodeBackend = "llama.cpp + native DSpark",
        draftFilename = "MiniCPM5-15B-A2.5B-DSpark.gguf",
        draftDownloadUrl = "https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-DSpark-GGUF/resolve/fbb7871fae0a29ca526185497e6aafe15e024e99/MiniCPM5-15B-A2.5B-DSpark.gguf",
        draftExpectedBytes = 862_445_472L,
        draftExpectedSha256 = "13841d58795d722acfe260b30f8ef2bcd7dfa83709309287d399bb7ecd46df9e",
    )

    /** CPU-compatible GGUF alternative to the incompatible 5 GB kaiPTQ release. */
    val INKLING2_MINI_DONDON_Q2_K_XXS = PinnedLocalModel(
        id = "inkling-2-mini-dondon-q2-k-xxs",
        displayName = "Inkling 2 Mini Q2_K_XXS + DSpark",
        filename = "Inkling-2-Mini-dondon-Q2_K_XXS.gguf",
        repository = "https://huggingface.co/kaitchup/Inkling-2-Mini-dondon-GGUF",
        revision = "3979ca364825c630e076fffd7593e363960b4f3f",
        downloadUrl = "https://huggingface.co/kaitchup/Inkling-2-Mini-dondon-GGUF/resolve/3979ca364825c630e076fffd7593e363960b4f3f/Inkling-2-Mini-dondon-Q2_K_XXS.gguf",
        expectedBytes = 6_482_438_688L,
        expectedSha256 = "6544363539ea3ada86eab7ddb0f51e327c9104a32185b5b1b028551bdfbffe12",
        license = "Apache-2.0",
        // Approximation: eight full-attention visits at 4096 plus sliding-window state.
        fp16KvBytesAt4096 = 301_989_888L,
        estimatedMinRuntimeRamBytes = 11_500_000_000L,
        capabilityLabel = "Tools enabled",
        description = "Experimental low-bit GGUF, not the incompatible 5 GB kaiPTQ file. 6.51 GiB target + mainline DSpark download, 64K tools. Author reports 81.1% GPQA versus 86.4% BF16.",
        minimumTotalRamBytes = 11_000_000_000L,
        ramRequirementLabel = "12 GB+",
        recommendedRamLabel = "16 GB recommended",
        accelerationDescription = "Native two-token DSpark with the current mainline-layout drafter. Phone speed, acceptance rate, thermals and memory retention are unverified.",
        supportsTools = true,
        maxContextLength = 65_536,
        decodeBackend = "llama.cpp + native DSpark",
        draftFilename = "dspark-Inkling-2-Mini-Q8_0.gguf",
        draftDownloadUrl = "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/8078d149286eec7193795413b9e0643da6d11fa1/dspark-Inkling-2-Mini-Q8_0.gguf",
        draftExpectedBytes = 503_889_952L,
        draftExpectedSha256 = "3da00cf7c31bbe5662b3c0d373ecf782d74d32ef43990acc158ce60c2add72e0",
    )

    val MODELS: List<PinnedLocalModel> = listOf(
        QWEN3_0_6B_Q8_0,
        GEMMA4_E2B_QAT_MTP,
        QWEN4_35B_A3B_TARKH_96E,
        MINICPM5_15B_A2_5B_Q4_K_M,
        INKLING2_MINI_DONDON_Q2_K_XXS,
    )

    fun modelById(modelId: String?): PinnedLocalModel? =
        if (modelId == null) QWEN3_0_6B_Q8_0 else MODELS.firstOrNull { it.id == modelId }

    /**
     * Choose a safe context window based on observed device RAM.
     * On lower-memory devices (<= 4.5 GiB total RAM or < 2.2 GiB available RAM),
     * default to 2048 context (supported by fork 838c44a9's bounded zero-tool floor);
     * otherwise use 4096 from the A5/A6 proof.
     */
    fun recommendedContextLength(totalRamBytes: Long, availableRamBytes: Long): Int {
        val fourPointFiveGiB = 4_831_838_208L
        val twoPointTwoGiB = 2_362_232_012L
        return if (totalRamBytes > fourPointFiveGiB && availableRamBytes > twoPointTwoGiB) 4096 else 2048
    }

    fun recommendedContextLength(model: PinnedLocalModel, totalRamBytes: Long, availableRamBytes: Long): Int =
        if (model.supportsTools) model.maxContextLength else recommendedContextLength(totalRamBytes, availableRamBytes)

    fun recommendedThreads(): Int {
        val cores = Runtime.getRuntime().availableProcessors()
        return when {
            cores >= 6 -> 4
            cores >= 4 -> 2
            else -> 2
        }
    }

    /** Require all artifact sizes + 300 MiB headroom for safe download & staging. */
    fun requiredFreeStorageBytes(model: PinnedLocalModel): Long =
        model.totalDownloadBytes + 300L * 1024L * 1024L
}

class LocalRuntimePaths(private val filesDir: File) {
    val modelsDir: File get() = File(filesDir, "local-models")
    val runtimeRoot: File get() = File(filesDir, "local-hermes")
    val hermesHomeDir: File get() = File(runtimeRoot, "home")
    val snapshotsDir: File get() = File(runtimeRoot, "snapshots")
    val bundleDir: File get() = File(runtimeRoot, "bundle")

    fun modelFile(model: PinnedLocalModel): File = File(modelsDir, model.filename)
    fun draftModelFile(model: PinnedLocalModel): File? = model.draftArtifact()?.let { modelFile(it) }
    fun modelPartialFile(model: PinnedLocalModel): File = File(modelsDir, "${model.filename}.part")
    fun modelMetaFile(model: PinnedLocalModel): File = File(modelsDir, "${model.filename}.part.meta.json")
    fun modelVerifiedMarker(model: PinnedLocalModel): File = File(modelsDir, "${model.filename}.verified.sha256")
}

data class DevicePreflight(
    val supported: Boolean,
    val unsupportedReason: String?,
    val abi: String,
    val apiLevel: Int,
    val totalRamBytes: Long,
    val availableRamBytes: Long,
    val freeStorageBytes: Long,
    val recommendedContextLength: Int,
    val recommendedThreads: Int,
    val storageSufficient: Boolean,
    val memorySufficient: Boolean,
)

object DevicePreflightProbe {
    fun probe(
        context: Context,
        model: PinnedLocalModel = LocalRuntimeCatalog.QWEN3_0_6B_Q8_0,
    ): DevicePreflight {
        val abis = Build.SUPPORTED_ABIS ?: emptyArray()
        val hasArm64 = abis.contains("arm64-v8a")
        val primaryAbi = abis.firstOrNull() ?: "unknown"
        val apiLevel = Build.VERSION.SDK_INT

        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val memInfo = ActivityManager.MemoryInfo()
        if (am != null) am.getMemoryInfo(memInfo)
        val totalRam = memInfo.totalMem
        val availRam = memInfo.availMem

        val freeStorage = try {
            StatFs(context.filesDir.absolutePath).availableBytes
        } catch (_: Throwable) {
            0L
        }

        val unsupportedReason = when {
            !hasArm64 -> "unsupported_abi"
            apiLevel < 24 -> "unsupported_api"
            else -> null
        }
        return DevicePreflight(
            supported = unsupportedReason == null,
            unsupportedReason = unsupportedReason,
            abi = primaryAbi,
            apiLevel = apiLevel,
            totalRamBytes = totalRam,
            availableRamBytes = availRam,
            freeStorageBytes = freeStorage,
            recommendedContextLength = LocalRuntimeCatalog.recommendedContextLength(model, totalRam, availRam),
            recommendedThreads = LocalRuntimeCatalog.recommendedThreads(),
            storageSufficient = freeStorage >= LocalRuntimeCatalog.requiredFreeStorageBytes(model),
            memorySufficient = totalRam >= model.minimumTotalRamBytes,
        )
    }
}
