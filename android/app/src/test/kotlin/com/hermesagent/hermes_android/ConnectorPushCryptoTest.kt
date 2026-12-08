package com.hermesagent.hermes_android

import android.util.Base64
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * Cross-language proof: FIXTURE was produced by hermes-mobile-app-connector 2.0.2's own
 * push/privacy.py `protect()` (fixed test preview key bytes 0..31, install key
 * "test-install-key-0123456789abcdefghijklmnop"). The phone must open it bit-for-bit.
 */
@RunWith(RobolectricTestRunner::class)
class ConnectorPushCryptoTest {
    private val key = Base64.decode("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=", Base64.DEFAULT)
    private val installId = "e2982f9f672214373de70be33996829b834305a835030b6c369c6fb031df9025"
    private val sealed =
        "cUgsnn50IUWlgghRO0NnW9h6iirsURJVzKYc7yK+Ic9fUNxYvWNXTs8OPLk2eTggLK6clXfvwJKeHV5j7/2w0tnVGgzzDvFiAcHW" +
        "6KNN5AALdpyJOj/oLBErMozzTU3fZUI3pdeIN7vec2Qjxyg6rVaYU4iEDLhDDidGlXPg4XM3YxPpvCwZz2K22B7W4J47d4hoxJJk" +
        "53QjhE0kk02YVwLvzFyz4wyiPbx6f/T/LnIF9SR/n+tFiakOaZR3FyUqCtcZhMERnK9lYt5rsEEZOtkXYYqT6TJ6qdvlfn/0hOow" +
        "QsgHKLTcwMOwNA=="

    @Test
    fun opensTheConnectorsRealSealedPreview() {
        val preview = ConnectorPush.decryptPreview(key, sealed, installId)!!
        assertEquals("Fix the flaky test", preview.getString("title"))
        assertEquals("Ares", preview.getString("subtitle"))
        assertEquals("Done — all 18 tests pass. ✓", preview.getString("body"))
        assertEquals("sess-42", preview.getString("thread_id"))
        val meta: JSONObject = preview.getJSONObject("hermes")
        assertEquals("sess-42", meta.getString("session_id"))
        assertEquals("default", meta.getString("profile"))
    }

    @Test
    fun wrongInstallIdFailsAuthenticationInsteadOfShowingText() {
        // AAD binds the preview to its install: another install's id must not open it.
        assertNull(ConnectorPush.decryptPreview(key, sealed, "0".repeat(64)))
    }

    @Test
    fun wrongKeyOrTamperedDataFails() {
        val wrong = ByteArray(32) { 9 }
        assertNull(ConnectorPush.decryptPreview(wrong, sealed, installId))
        val raw = Base64.decode(sealed, Base64.DEFAULT)
        raw[20] = (raw[20].toInt() xor 1).toByte()
        assertNull(ConnectorPush.decryptPreview(key, Base64.encodeToString(raw, Base64.NO_WRAP), installId))
    }
}
