package com.hermesagent.ares.localruntime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class LocalRuntimeSecurityAndCatalogTest {

    @Test
    fun messengerSenderUidAuthenticationRejectsForeignAndUnknownUids() {
        assertTrue(LocalRuntimeService.isAuthorizedCaller(sendingUid = 10245, myUid = 10245))
        assertFalse(LocalRuntimeService.isAuthorizedCaller(sendingUid = 10246, myUid = 10245))
        assertFalse(LocalRuntimeService.isAuthorizedCaller(sendingUid = -1, myUid = 10245))
        assertFalse(LocalRuntimeService.isAuthorizedCaller(sendingUid = 0, myUid = 10245))
    }

    @Test
    fun catalogRejectsArbitraryModelIdsAndPaths() {
        assertNotNull(LocalRuntimeCatalog.modelById(LocalRuntimeCatalog.DEFAULT_MODEL_ID))
        assertNotNull(LocalRuntimeCatalog.modelById(null))
        assertNull(LocalRuntimeCatalog.modelById("../../etc/passwd"))
        assertNull(LocalRuntimeCatalog.modelById("https://evil.example/model.gguf"))
        assertNull(LocalRuntimeCatalog.modelById("other-model"))
    }

    @Test
    fun catalogPinsBasicQwen3AndToolCapableQwen4WithMtpCompanion() {
        val basic = LocalRuntimeCatalog.QWEN3_0_6B_Q8_0
        val qwen4 = LocalRuntimeCatalog.QWEN4_35B_A3B_TARKH_96E
        val mini = LocalRuntimeCatalog.MINICPM5_15B_A2_5B_Q4_K_M
        val inkling = LocalRuntimeCatalog.INKLING2_MINI_DONDON_Q2_K_XXS
        val gemma = LocalRuntimeCatalog.GEMMA4_E2B_QAT_MTP
        assertEquals(listOf(basic, gemma, qwen4, mini, inkling), LocalRuntimeCatalog.MODELS)
        assertEquals(basic, LocalRuntimeCatalog.modelById(null))
        assertEquals(qwen4, LocalRuntimeCatalog.modelById(qwen4.id))
        assertFalse(basic.supportsTools)
        assertEquals("Basic chat only", basic.capabilityLabel)
        assertTrue(qwen4.supportsTools)
        assertEquals("Tools enabled", qwen4.capabilityLabel)
        assertEquals(65_536, qwen4.maxContextLength)
        assertEquals(65_536, LocalRuntimeCatalog.recommendedContextLength(qwen4, 12_000_000_000L, 4_000_000_000L))
        assertEquals(10_842_199_232L, qwen4.expectedBytes)
        assertEquals("ce2f417e7ca77ffd2042bb2b5da385d7d936d0ab7861dcd3637a2bdc5b821c5c", qwen4.expectedSha256)
        assertEquals(1_578_429_920L, qwen4.draftExpectedBytes)
        assertEquals("7f8c0bb48b83d2cb25bc97d1106c6d751a8be588ef8dd4a109b18b15e86e33aa", qwen4.draftExpectedSha256)
        assertTrue(qwen4.draftDownloadUrl!!.contains("400b9113d44de8dfb8541a690aebbeaf8f597d3b"))
        assertEquals(setOf("mtp-Qwen4-35B-A3B-Q4_0.gguf"), qwen4.supersededArtifactFilenames)
        assertEquals(2, qwen4.downloadTargets().size)
        assertEquals(qwen4.expectedBytes + qwen4.draftExpectedBytes, qwen4.totalDownloadBytes)
        assertTrue(qwen4.downloadUrl.contains(qwen4.revision))
        assertTrue(qwen4.draftArtifact()!!.supersededArtifactFilenames.isEmpty())
        assertEquals(mini, LocalRuntimeCatalog.modelById(mini.id))
        assertTrue(mini.supportsTools)
        assertTrue(mini.hasDraftModel)
        assertEquals(65_536, mini.maxContextLength)
        assertEquals(15_000_000_000L, mini.minimumTotalRamBytes)
        assertEquals("16 GB+", mini.ramRequirementLabel)
        assertEquals(9_115_883_936L, mini.expectedBytes)
        assertEquals("658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523", mini.expectedSha256)
        assertTrue(mini.downloadUrl.contains(mini.revision))
        assertEquals(862_445_472L, mini.draftExpectedBytes)
        assertEquals("13841d58795d722acfe260b30f8ef2bcd7dfa83709309287d399bb7ecd46df9e", mini.draftExpectedSha256)
        assertTrue(inkling.supportsTools)
        assertTrue(inkling.hasDraftModel)
        assertEquals(6_482_438_688L, inkling.expectedBytes)
        assertEquals("6544363539ea3ada86eab7ddb0f51e327c9104a32185b5b1b028551bdfbffe12", inkling.expectedSha256)
        assertEquals(503_889_952L, inkling.draftExpectedBytes)
        assertEquals("3da00cf7c31bbe5662b3c0d373ecf782d74d32ef43990acc158ce60c2add72e0", inkling.draftExpectedSha256)
        assertEquals(6_986_328_640L, inkling.totalDownloadBytes)
        assertEquals(gemma, LocalRuntimeCatalog.modelById(gemma.id))
        assertTrue(gemma.supportsTools)
        assertTrue(gemma.hasDraftModel)
        assertEquals(32_768, gemma.maxContextLength)
        assertEquals("6 GB+", gemma.ramRequirementLabel)
        assertEquals(2_620_370_976L, gemma.expectedBytes)
        assertEquals("e531007218dfab990486a5de7676a6932d6ea8dea233d1f698d7c21cf8a16889", gemma.expectedSha256)
        assertEquals(59_235_648L, gemma.draftExpectedBytes)
        assertEquals("586f2460b909008640981ec34060aa864e03c144fbabfb3173c4335087e4aae0", gemma.draftExpectedSha256)
        assertTrue(gemma.downloadUrl.contains(gemma.revision))
        assertTrue(gemma.draftDownloadUrl!!.contains(gemma.revision))
        assertEquals(2, gemma.downloadTargets().size)
    }

    @Test
    fun contextLengthDefaultsTo2048OnLowerMemoryAnd4096OnHighMemory() {
        val gib = 1024L * 1024L * 1024L
        // 2.5 GiB emulator / 4 GiB phone -> safe 2048 context.
        assertEquals(2048, LocalRuntimeCatalog.recommendedContextLength(3L * gib, 1500L * 1024L * 1024L))
        assertEquals(2048, LocalRuntimeCatalog.recommendedContextLength(4L * gib, 2L * gib))
        // 8 GiB phone with plenty of available RAM -> 4096 context from proof.
        assertEquals(4096, LocalRuntimeCatalog.recommendedContextLength(8L * gib, 4L * gib))
    }

    @Test
    fun nativePathsStayStrictlyInsideAppPrivateFilesDir() {
        val filesDir = File("/data/user/0/com.hermesagent.ares.localdebug/files")
        val paths = LocalRuntimePaths(filesDir)
        val model = LocalRuntimeCatalog.QWEN3_0_6B_Q8_0
        assertTrue(paths.modelFile(model).path.startsWith(filesDir.path))
        assertTrue(paths.hermesHomeDir.path.startsWith(filesDir.path))
        assertTrue(paths.snapshotsDir.path.startsWith(filesDir.path))
    }

    @Test
    fun contentRangeValidatorRejectsMalformedOrMismatchedRanges() {
        assertTrue(LocalModelDownloader.validateContentRange("bytes 100-199/200", 100, 200, "100"))
        assertFalse(LocalModelDownloader.validateContentRange("bytes 50-199/200", 100, 200, "150"))
        assertFalse(LocalModelDownloader.validateContentRange("bytes 100-199/201", 100, 200, "100"))
        assertFalse(LocalModelDownloader.validateContentRange("bytes 100-199/200", 100, 200, "99"))
        assertFalse(LocalModelDownloader.validateContentRange("invalid", 100, 200, "100"))
    }
}
