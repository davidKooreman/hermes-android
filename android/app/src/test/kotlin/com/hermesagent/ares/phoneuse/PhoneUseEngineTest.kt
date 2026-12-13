package com.hermesagent.ares.phoneuse

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PhoneUseEngineTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val own = "com.hermesagent.ares.localdebug"
    private val allOn = PhoneUseSettings(masterEnabled = true, enabled = PhoneCategory.entries.toSet())

    private fun engine(device: FakePhoneDevice, settings: PhoneUseSettings = allOn, audit: PhoneAuditLog? = null) =
        PhoneUseEngine(own, { settings }, device, audit, clock = { 1_000L })

    private fun args(vararg pairs: Pair<String, Any?>) = JSONObject().apply { pairs.forEach { put(it.first, it.second) } }

    @Test
    fun playBuildRefusesEveryScreenToolAndKeepsTheRest() {
        val dev = FakePhoneDevice()
        val e = PhoneUseEngine(own, { allOn }, dev, null, clock = { 1_000L }, screenAvailable = false)
        val screen = PhoneTool.entries.filter {
            it.category == PhoneCategory.SCREEN_READ || it.category == PhoneCategory.SCREEN_CONTROL
        }
        assertEquals(7, screen.size)
        for (tool in screen) {
            val r = e.handle(tool.wire, args("element_id" to "e1", "x" to 1, "y" to 1, "text" to "x", "action" to "home", "direction" to "down"))
            assertFalse("${tool.wire} must be refused", r.getBoolean("ok"))
            assertEquals(tool.wire, "phone_unavailable", r.getString("error"))
        }
        val status = e.handle("status", args())
        assertFalse(status.getBoolean("screen_available"))
        assertFalse(status.getBoolean("accessibility_connected"))
        assertTrue(e.handle("clipboard_read", args()).optString("error") != "phone_unavailable")
    }

    @Test
    fun masterOffRefusesEveryToolExceptStatusAndNeverTouchesDevice() {
        val dev = FakePhoneDevice()
        val e = engine(dev, PhoneUseSettings(masterEnabled = false, enabled = PhoneCategory.entries.toSet()))
        for (tool in PhoneTool.entries.filter { it != PhoneTool.STATUS }) {
            val r = e.handle(tool.wire, args("element_id" to "e1", "x" to 1, "y" to 1, "text" to "x", "app" to "Clock", "url" to "https://a.b", "number" to "123", "action" to "home", "direction" to "down", "kind" to "show", "query" to "a"))
            assertFalse("${tool.wire} must be refused", r.getBoolean("ok"))
            assertEquals("phone_use_disabled", r.getString("error"))
        }
        assertTrue("refused calls must not reach the device: ${dev.calls}", dev.calls.isEmpty())
        val status = e.handle("status", JSONObject())
        assertTrue(status.getBoolean("ok"))
        assertFalse(status.getBoolean("master_enabled"))
    }

    @Test
    fun categoryToggleIsIndependent() {
        val dev = FakePhoneDevice().apply { nodes = listOf(UiNode("e1", "com.android.settings", text = "Wi-Fi", clickable = true, bounds = Bounds(0, 0, 100, 100))) }
        val e = engine(dev, PhoneUseSettings(masterEnabled = true, enabled = setOf(PhoneCategory.SCREEN_READ)))
        assertTrue(e.handle("screen_read", JSONObject()).getBoolean("ok"))
        val tap = e.handle("tap", args("element_id" to "e1"))
        assertFalse(tap.getBoolean("ok"))
        assertEquals("category_disabled", tap.getString("error"))
        assertTrue(dev.calls.none { it.startsWith("click") })
    }

    @Test
    fun tapOnPasswordFieldIsRefused() {
        val dev = FakePhoneDevice().apply {
            nodes = listOf(UiNode("e7", "com.android.settings", className = "android.widget.EditText", editable = true, password = true, bounds = Bounds(0, 0, 50, 50)))
        }
        val r = engine(dev).handle("tap", args("element_id" to "e7"))
        assertFalse(r.getBoolean("ok"))
        assertEquals("password_field_blocked", r.getString("error"))
        assertTrue(dev.calls.isEmpty())
    }

    @Test
    fun typeIntoFocusedPasswordFieldIsRefusedAndNormalFieldWorksWithoutAuditingText() {
        val audit = PhoneAuditLog(tmp.newFile("audit.jsonl"))
        val dev = FakePhoneDevice().apply { focused = UiNode("e2", "com.android.settings", editable = true, focused = true, password = true) }
        val refused = engine(dev, audit = audit).handle("type", args("text" to "hunter2"))
        assertEquals("password_field_blocked", refused.getString("error"))
        assertTrue(dev.calls.isEmpty())

        dev.focused = UiNode("e3", "com.android.settings", editable = true, focused = true)
        val ok = engine(dev, audit = audit).handle("type", args("text" to "secret-ish words"))
        assertTrue(ok.toString(), ok.getBoolean("ok"))
        assertEquals(listOf("setText:e3"), dev.calls)
        val logged = audit.tail(10).joinToString("\n") { it.toString() }
        assertFalse("typed text must never be written to the audit log", logged.contains("secret-ish") || logged.contains("hunter2"))
        assertTrue(logged.contains("password_field_blocked"))
    }

    @Test
    fun typeIntoIdentifiedPasswordElementIsRefused() {
        val dev = FakePhoneDevice().apply { nodes = listOf(UiNode("e9", "com.android.settings", editable = true, password = true)) }
        val r = engine(dev).handle("type", args("element_id" to "e9", "text" to "x"))
        assertEquals("password_field_blocked", r.getString("error"))
        assertTrue(dev.calls.isEmpty())
    }

    @Test
    fun actingOrReadingInsideAresIsRefused() {
        val dev = FakePhoneDevice().apply {
            foreground = own
            nodes = listOf(UiNode("e1", own, text = "Approve", clickable = true, bounds = Bounds(0, 0, 100, 100)))
        }
        val e = engine(dev)
        for (wire in listOf("screen_read", "screenshot", "tap", "swipe", "scroll")) {
            val r = e.handle(wire, args("element_id" to "e1", "x1" to 1, "y1" to 1, "x2" to 5, "y2" to 5, "direction" to "down"))
            assertEquals("$wire inside Ares", "self_app_blocked", r.optString("error"))
        }
        assertEquals("self_app_blocked", e.handle("navigate", args("action" to "back")).getString("error"))
        assertEquals("self_app_blocked", e.handle("type", args("text" to "yes")).getString("error"))
        assertTrue(dev.calls.toString(), dev.calls.isEmpty())
        // Leaving Ares (home) is allowed.
        assertTrue(e.handle("navigate", args("action" to "home")).getBoolean("ok"))
        assertEquals(listOf("global:home"), dev.calls)
    }

    @Test
    fun coordinateTapOverAresWindowIsRefusedEvenWhenAnotherAppIsForeground() {
        val dev = FakePhoneDevice().apply {
            foreground = "com.android.deskclock"
            windowPackageAt = { _, y -> if (y < 200) own else "com.android.deskclock" }
        }
        val e = engine(dev)
        assertEquals("self_app_blocked", e.handle("tap", args("x" to 10, "y" to 100)).getString("error"))
        assertTrue(e.handle("tap", args("x" to 10, "y" to 900)).getBoolean("ok"))
        assertEquals(listOf("tapAt:10,900"), dev.calls)
    }

    @Test
    fun elementIdFromAresNodeIsRefusedWhenForegroundDiffers() {
        val dev = FakePhoneDevice().apply { nodes = listOf(UiNode("e4", own, clickable = true)) }
        assertEquals("self_app_blocked", engine(dev).handle("tap", args("element_id" to "e4")).getString("error"))
    }

    @Test
    fun openAppRefusesAresAndPermissionControllerButOpensOthers() {
        val dev = FakePhoneDevice().apply {
            apps = mapOf(
                "Ares" to AppTarget(own, "Ares Local Test"),
                "Permissions" to AppTarget("com.google.android.permissioncontroller", "Permission controller"),
                "Clock" to AppTarget("com.google.android.deskclock", "Clock"),
            )
        }
        val e = engine(dev)
        assertEquals("self_app_blocked", e.handle("open_app", args("app" to "Ares")).getString("error"))
        assertEquals("protected_app_blocked", e.handle("open_app", args("app" to "Permissions")).getString("error"))
        val ok = e.handle("open_app", args("app" to "Clock"))
        assertTrue(ok.toString(), ok.getBoolean("ok"))
        assertEquals("com.google.android.deskclock", ok.getString("package"))
        assertEquals(listOf("launch:com.google.android.deskclock"), dev.calls)
        assertEquals("app_not_found", e.handle("open_app", args("app" to "Nope")).getString("error"))
    }

    @Test
    fun smsAndCallAreDraftsOnly() {
        val dev = FakePhoneDevice()
        val e = engine(dev)
        assertTrue(e.handle("sms_draft", args("to" to "+61 400 000 000", "body" to "running late")).getBoolean("ok"))
        assertTrue(e.handle("call_draft", args("number" to "+61400000000")).getBoolean("ok"))
        assertEquals(listOf("android.intent.action.SENDTO", "android.intent.action.DIAL"), dev.intents.map { it.action })
        assertTrue(dev.intents[0].data!!.startsWith("smsto:"))
        assertEquals("running late", dev.intents[0].extras["sms_body"])
        assertEquals("invalid_argument", e.handle("call_draft", args("number" to "*#06#; rm -rf")).getString("error"))
    }

    @Test
    fun openUrlOnlyAllowsWebSchemes() {
        val dev = FakePhoneDevice()
        val e = engine(dev)
        for (bad in listOf("javascript:alert(1)", "intent://x#Intent;end", "file:///sdcard/x", "content://x/y", "tel:123")) {
            assertEquals(bad, "invalid_argument", e.handle("open_url", args("url" to bad)).getString("error"))
        }
        assertTrue(e.handle("open_url", args("url" to "https://example.com/a?b=1")).getBoolean("ok"))
        assertEquals(1, dev.intents.size)
        assertEquals("android.intent.action.VIEW", dev.intents[0].action)
    }

    @Test
    fun settingsReportApprovalRequirementPerTool() {
        val s = allOn.copy(allowWithoutAsking = setOf(PhoneCategory.ALARMS))
        val r = engine(FakePhoneDevice(), s).handle("get_settings", JSONObject())
        val req = r.getJSONObject("requires_approval")
        assertTrue(req.getBoolean("phone_tap"))
        assertFalse(req.getBoolean("phone_alarm"))
        assertFalse(req.getBoolean("phone_screen_read"))
        assertTrue(r.getJSONObject("settings").getBoolean("master_enabled"))
    }

    @Test
    fun accessibilityNotEnabledIsReportedForScreenTools() {
        val dev = FakePhoneDevice().apply { connected = false }
        val r = engine(dev).handle("screen_read", JSONObject())
        assertEquals("accessibility_not_enabled", r.getString("error"))
    }

    @Test
    fun screenshotRequiresApi30() {
        val dev = FakePhoneDevice().apply { sdk = 29 }
        assertEquals("unsupported_android_version", engine(dev).handle("screenshot", JSONObject()).getString("error"))
        dev.sdk = 35
        val ok = engine(dev).handle("screenshot", args("max_dimension" to 5000))
        assertTrue(ok.getBoolean("ok"))
        assertEquals("QUJD", ok.getString("image_base64"))
        assertEquals(listOf("screenshot:1280"), dev.calls) // clamped
    }

    @Test
    fun alarmUsesAlarmClockIntentsWithUiShown() {
        val dev = FakePhoneDevice()
        val e = engine(dev)
        assertTrue(e.handle("alarm", args("kind" to "alarm", "hour" to 7, "minute" to 30, "label" to "Gym")).getBoolean("ok"))
        assertTrue(e.handle("alarm", args("kind" to "timer", "seconds" to 300)).getBoolean("ok"))
        assertEquals("invalid_argument", e.handle("alarm", args("kind" to "alarm", "hour" to 25, "minute" to 0)).getString("error"))
        assertEquals(listOf("android.intent.action.SET_ALARM", "android.intent.action.SET_TIMER"), dev.intents.map { it.action })
        assertEquals(false, dev.intents[0].extras["android.intent.extra.alarm.SKIP_UI"])
    }

    @Test
    fun unknownMethodAndAuditOfRefusals() {
        val audit = PhoneAuditLog(tmp.newFile("a.jsonl"))
        val e = engine(FakePhoneDevice(), PhoneUseSettings(), audit)
        assertEquals("unknown_method", e.handle("format_disk", JSONObject()).getString("error"))
        e.handle("tap", args("x" to 1, "y" to 1))
        val last = audit.tail(1).single()
        assertEquals("phone_tap", last.getString("tool"))
        assertEquals("phone_use_disabled", last.getString("result"))
        assertFalse(last.getBoolean("allowed"))
        assertNotNull(last.opt("ts"))
    }

    @Test
    fun calendarCreateAcceptsPhoneLocalTimesAndReadUsesDaysAhead() {
        val saved = java.util.TimeZone.getDefault()
        java.util.TimeZone.setDefault(java.util.TimeZone.getTimeZone("Australia/Sydney"))
        try {
            val dev = FakePhoneDevice()
            val e = engine(dev)
            val r = e.handle("calendar_create", args("title" to "Lunch", "start_local" to "2026-12-07T12:00"))
            assertTrue(r.toString(), r.getBoolean("ok"))
            // 2026-12-07 12:00 AEDT (+11:00) = 01:00Z
            assertEquals(1796605200000L, dev.intents.last().extras["beginTime"])
            assertEquals(1796605200000L + 3600_000L, dev.intents.last().extras["endTime"])
            assertEquals("invalid_argument", e.handle("calendar_create", args("title" to "x", "start_local" to "tomorrow")).getString("error"))
            assertTrue(e.handle("calendar_read", args("days_ahead" to 2)).getBoolean("ok"))
            assertEquals("calendar:1000-${1000L + 2 * 86_400_000L}", dev.calls.last())
        } finally {
            java.util.TimeZone.setDefault(saved)
        }
    }

    @Test
    fun clipboardWriteAuditsLengthOnly() {
        val audit = PhoneAuditLog(tmp.newFile("c.jsonl"))
        val dev = FakePhoneDevice()
        assertTrue(engine(dev, audit = audit).handle("clipboard_write", args("text" to "top secret note")).getBoolean("ok"))
        assertEquals("top secret note", dev.clipboard)
        assertFalse(audit.tail(5).toString().contains("top secret"))
    }
}
