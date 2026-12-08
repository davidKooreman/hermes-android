package com.hermesagent.ares.phoneuse

import org.json.JSONArray
import org.json.JSONObject

/** Records every call so tests can assert a refused action never reached the device. */
class FakePhoneDevice : PhoneDevice {
    var connected = true
    var listenerConnected = false
    var foreground: String? = "com.android.settings"
    var nodes: List<UiNode> = emptyList()
    var focused: UiNode? = null
    var windowPackageAt: (Int, Int) -> String? = { _, _ -> foreground }
    var apps: Map<String, AppTarget> = emptyMap()
    var clipboard: String? = null
    var sdk = 35
    val calls = mutableListOf<String>()
    val intents = mutableListOf<IntentSpec>()

    override fun accessibilityConnected() = connected
    override fun notificationListenerConnected() = listenerConnected
    override fun foregroundPackage() = foreground
    override fun snapshot(): ScreenSnapshot? = if (!connected) null else ScreenSnapshot(foreground, nodes, 1080, 2400)
    override fun nodeById(id: String): UiNode? = nodes.firstOrNull { it.id == id }
    override fun focusedInput(): UiNode? = focused
    override fun packageAt(x: Int, y: Int): String? = windowPackageAt(x, y)
    override fun click(id: String, longPress: Boolean): Boolean { calls += "click:$id"; return true }
    override fun tapAt(x: Int, y: Int, longPress: Boolean): Boolean { calls += "tapAt:$x,$y"; return true }
    override fun setText(id: String?, text: String): Boolean { calls += "setText:${id ?: "focused"}"; return true }
    override fun swipe(x1: Int, y1: Int, x2: Int, y2: Int, durationMs: Long): Boolean { calls += "swipe:$x1,$y1,$x2,$y2"; return true }
    override fun scroll(id: String?, direction: String): Boolean { calls += "scroll:${id ?: "-"}:$direction"; return true }
    override fun globalAction(action: String): Boolean { calls += "global:$action"; return true }
    override fun screenshot(maxDimension: Int): PhoneScreenshot { calls += "screenshot:$maxDimension"; return PhoneScreenshot(true, base64 = "QUJD", width = 540, height = 1200) }
    override fun resolveApp(query: String): AppTarget? = apps[query] ?: apps.values.firstOrNull { it.packageName == query }
    override fun launchApp(packageName: String): DeviceResult { calls += "launch:$packageName"; return DeviceResult.ok() }
    override fun startIntent(spec: IntentSpec): DeviceResult { calls += "intent:${spec.action}"; intents += spec; return DeviceResult.ok() }
    override fun calendarEvents(fromMs: Long, toMs: Long, limit: Int): DeviceResult {
        calls += "calendar:$fromMs-$toMs"
        return DeviceResult.ok(JSONObject().put("events", JSONArray()))
    }
    override fun contacts(query: String, limit: Int) = DeviceResult.ok(JSONObject().put("contacts", JSONArray()))
    override fun lastLocation() = DeviceResult.fail("permission_missing", "Location permission not granted")
    override fun notifications(limit: Int) = DeviceResult.ok(JSONObject().put("notifications", JSONArray()))
    override fun clipboardRead() = DeviceResult.ok(JSONObject().put("text", clipboard ?: JSONObject.NULL))
    override fun clipboardWrite(text: String): DeviceResult { calls += "clipboardWrite"; clipboard = text; return DeviceResult.ok() }
    override fun sdkInt() = sdk
}
