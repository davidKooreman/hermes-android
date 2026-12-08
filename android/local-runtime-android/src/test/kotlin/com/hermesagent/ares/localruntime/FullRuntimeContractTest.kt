package com.hermesagent.ares.localruntime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FullRuntimeContractTest {
    @Test
    fun fullProfileIsNotTextOnly() {
        val flags = FullRuntimeContract.profileFlags
        assertEquals(false, flags["basicChatTextOnly"])
        assertEquals("mobile-full", flags["profile"])
        assertEquals(true, flags["backgroundSupported"])
    }

    @Test
    fun vertexAzureAndMcpNativeDependenciesAreDeclaredAvailable() {
        assertEquals(
            listOf("openai", "anthropic", "mistralai", "boto3", "google-auth", "azure-identity"),
            FullRuntimeContract.bundledProviderSdks,
        )
        assertTrue(FullRuntimeContract.unavailableProviderSdks.isEmpty())
    }

    @Test
    fun backgroundEnabledReplyCarriesOkAndEnabledOnTopOfStatus() {
        val status = mapOf("runtimeState" to "running", "backgroundEnabled" to true, "backgroundWorkCount" to 0)
        val on = FullRuntimeContract.backgroundEnabledReply(status, enabled = true)
        assertEquals(true, on["ok"])
        assertEquals(true, on["enabled"])
        assertEquals("running", on["runtimeState"])
        val off = FullRuntimeContract.backgroundEnabledReply(status + ("backgroundEnabled" to false), enabled = false)
        assertEquals(true, off["ok"])
        assertFalse(off["enabled"] as Boolean)
        assertTrue(off.containsKey("backgroundWorkCount"))
    }

    @Test
    fun startModelPathIsEmptyUntilTheVerifiedGgufExists() {
        assertEquals("", LocalRuntimeService.modelPathForStart(false, "/private/model.gguf"))
        assertEquals("/private/model.gguf", LocalRuntimeService.modelPathForStart(true, "/private/model.gguf"))
    }
}
