package com.hermesagent.ares.phoneuse

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class PhoneUsePolicyPartsTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val own = "com.hermesagent.ares.localdebug"

    // ---- settings ----

    @Test
    fun settingsDefaultToEverythingOffAndMalformedInputFailsClosed() {
        val d = PhoneUseSettings()
        assertFalse(d.masterEnabled)
        assertTrue(d.enabled.isEmpty())
        for (bad in listOf(null, "", "not json", "[]", "{\"master_enabled\":\"true\",\"categories\":{\"screen_read\":1}}")) {
            val s = PhoneUseSettings.fromJson(bad)
            assertFalse("$bad", s.masterEnabled)
            assertTrue("$bad", s.enabled.isEmpty())
        }
    }

    @Test
    fun settingsRoundTripAndCategoryNeedsMaster() {
        val s = PhoneUseSettings(true, setOf(PhoneCategory.CALENDAR, PhoneCategory.SCREEN_READ), setOf(PhoneCategory.CALENDAR))
        val back = PhoneUseSettings.fromJson(s.toJson().toString())
        assertEquals(s, back)
        assertTrue(back.categoryEnabled(PhoneCategory.CALENDAR))
        assertFalse(back.copy(masterEnabled = false).categoryEnabled(PhoneCategory.CALENDAR))
        assertFalse(back.requiresApproval(PhoneTool.CALENDAR_CREATE))
        assertTrue(back.requiresApproval(PhoneTool.TAP))
        assertFalse(back.requiresApproval(PhoneTool.SCREEN_READ))
    }

    @Test
    fun settingsStoreIsAtomicAndReadsFresh() {
        val store = PhoneUseSettingsStore(File(tmp.root, "phone_use"))
        assertEquals(PhoneUseSettings(), store.load())
        store.save(
            PhoneUseSettings(
                masterEnabled = true,
                enabled = setOf(PhoneCategory.ALARMS),
                disclosuresAccepted = setOf("accessibility", "calendar"),
            ),
        )
        val loaded = store.load()
        assertTrue(loaded.categoryEnabled(PhoneCategory.ALARMS))
        assertEquals(setOf("accessibility", "calendar"), loaded.disclosuresAccepted)
        // A second store instance (= the other process) sees the write.
        assertTrue(PhoneUseSettingsStore(File(tmp.root, "phone_use")).load().masterEnabled)
        assertFalse(File(tmp.root, "phone_use").listFiles()!!.any { it.name.endsWith(".tmp") })
        // Clearing consent persists cleanly.
        store.save(loaded.copy(disclosuresAccepted = emptySet()))
        assertTrue(store.load().disclosuresAccepted.isEmpty())
    }

    @Test
    fun disclosuresParsingFailsClosedAndIgnoresUnknownKeys() {
        val bad = """{"master_enabled":true,"disclosures_accepted":{"accessibility":"true","calendar":1,"contacts":true,"unknown":true}}"""
        val parsed = PhoneUseSettings.fromJson(bad)
        assertEquals(setOf("contacts"), parsed.disclosuresAccepted)
    }

    // ---- policy ----

    @Test
    fun selfPackageDetectionCoversAllAresVariants() {
        assertTrue(PhonePolicy.isSelfPackage(own, own))
        assertTrue(PhonePolicy.isSelfPackage("com.hermesagent.hermes_android", own))
        assertTrue(PhonePolicy.isSelfPackage("com.hermesagent.ares.localdebug:local_hermes", own))
        assertFalse(PhonePolicy.isSelfPackage("com.android.settings", own))
        assertFalse(PhonePolicy.isSelfPackage(null, own))
        assertTrue(PhonePolicy.isProtectedPackage("com.android.permissioncontroller"))
        assertTrue(PhonePolicy.isProtectedPackage("com.google.android.packageinstaller"))
        assertFalse(PhonePolicy.isProtectedPackage("com.android.deskclock"))
    }

    @Test
    fun policyOrderMasterThenCategoryThenTarget() {
        val on = PhoneUseSettings(true, PhoneCategory.entries.toSet())
        assertEquals("phone_use_disabled", PhonePolicy.decide(PhoneTool.TAP, PhoneUseSettings(), own, TargetContext(own, true)).code)
        assertEquals("category_disabled", PhonePolicy.decide(PhoneTool.TAP, on.copy(enabled = emptySet()), own, TargetContext(own)).code)
        assertEquals("self_app_blocked", PhonePolicy.decide(PhoneTool.TAP, on, own, TargetContext(own, true)).code)
        assertEquals("password_field_blocked", PhonePolicy.decide(PhoneTool.TYPE, on, own, TargetContext("com.x", true)).code)
        assertEquals("protected_app_blocked", PhonePolicy.decide(PhoneTool.TAP, on, own, TargetContext("com.android.permissioncontroller")).code)
        assertTrue(PhonePolicy.decide(PhoneTool.TAP, on, own, TargetContext("com.x")).allowed)
        assertTrue(PhonePolicy.decide(PhoneTool.STATUS, PhoneUseSettings(), own).allowed)
    }

    // ---- screen summary ----

    @Test
    fun summaryRedactsPasswordsDropsAresNodesAndListsActions() {
        val snap = ScreenSnapshot(
            "com.android.settings",
            listOf(
                UiNode("e1", "com.android.settings", "android.widget.TextView", text = "Network & internet", bounds = Bounds(0, 100, 1080, 200), clickable = true),
                UiNode("e2", "com.android.settings", "android.widget.EditText", text = "hunter2", hint = "Password", editable = true, password = true, bounds = Bounds(0, 300, 1080, 400)),
                UiNode("e3", own, "android.widget.Button", text = "Approve", clickable = true, bounds = Bounds(0, 500, 100, 600)),
                UiNode("e4", "com.android.settings", "android.widget.ScrollView", scrollable = true, bounds = Bounds(0, 0, 1080, 2000)),
                UiNode("e5", "com.android.settings", "android.view.View", bounds = Bounds(0, 0, 10, 10)), // empty, not interesting
            ),
            1080, 2400,
        )
        val out = ScreenSummary.summarize(snap, own)
        val text = out.toString()
        assertEquals("com.android.settings", out.getString("package"))
        assertFalse(text.contains("hunter2"))
        assertFalse(text.contains("Approve"))
        assertTrue(text.contains(ScreenSummary.PASSWORD_PLACEHOLDER))
        val els = out.getJSONArray("elements")
        val ids = (0 until els.length()).map { els.getJSONObject(it).getString("id") }
        assertEquals(listOf("e1", "e2", "e4"), ids)
        val e1 = els.getJSONObject(0)
        assertEquals(listOf(540, 150), listOf(e1.getJSONArray("center").getInt(0), e1.getJSONArray("center").getInt(1)))
        assertEquals("click", e1.getJSONArray("actions").getString(0))
        assertTrue(els.getJSONObject(1).getBoolean("password"))
        assertEquals("scroll", els.getJSONObject(2).getJSONArray("actions").getString(0))
    }

    @Test
    fun summaryTruncatesLongTextAndElementCount() {
        val nodes = (1..300).map { UiNode("e$it", "p", text = "x".repeat(500), clickable = true, bounds = Bounds(0, it, 10, it + 1)) }
        val out = ScreenSummary.summarize(ScreenSnapshot("p", nodes), own, maxElements = 50, maxText = 40)
        assertEquals(50, out.getJSONArray("elements").length())
        assertTrue(out.getBoolean("truncated"))
        assertTrue(out.getJSONArray("elements").getJSONObject(0).getString("text").length <= 41)
    }

    // ---- intents ----

    @Test
    fun intentSpecsAreUserConfirmedDrafts() {
        val sms = PhoneIntentSpecs.smsDraft("+1 555 0100", "hi")
        assertEquals("android.intent.action.SENDTO", sms.action)
        assertEquals("smsto:%2B1%20555%200100", sms.data)
        assertEquals("android.intent.action.DIAL", PhoneIntentSpecs.callDraft("555").action)
        val cal = PhoneIntentSpecs.calendarInsert("Dentist", 1000L, 2000L, false, "Main St", null)
        assertEquals("android.intent.action.INSERT", cal.action)
        assertEquals("content://com.android.calendar/events", cal.data)
        assertEquals(1000L, cal.extras["beginTime"])
        assertEquals(2000L, cal.extras["endTime"])
        assertEquals("Dentist", cal.extras["title"])
        val alarm = PhoneIntentSpecs.setAlarm(6, 5, "Up")
        assertEquals(6, alarm.extras["android.intent.extra.alarm.HOUR"])
        assertEquals(5, alarm.extras["android.intent.extra.alarm.MINUTES"])
        assertEquals(false, alarm.extras["android.intent.extra.alarm.SKIP_UI"])
        assertEquals(90, PhoneIntentSpecs.setTimer(90, null).extras["android.intent.extra.alarm.LENGTH"])
        assertNull(PhoneIntentSpecs.viewUrl("javascript:x"))
        assertEquals("https://a.example/", PhoneIntentSpecs.viewUrl("https://a.example/")!!.data)
    }

    // ---- audit ----

    @Test
    fun auditLogKeepsNewestEntriesBounded() {
        val log = PhoneAuditLog(File(tmp.root, "audit.jsonl"), maxEntries = 10)
        repeat(25) { log.append(JSONObject().put("n", it)) }
        val tail = log.tail(100)
        assertTrue(tail.size <= 20) // compaction may lag up to 2x
        assertEquals(24, tail.last().getInt("n"))
        assertEquals(listOf(22, 23, 24), log.tail(3).map { it.getInt("n") })
        log.clear()
        assertTrue(log.tail(5).isEmpty())
    }
}
