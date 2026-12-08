package com.hermesagent.ares.phoneuse

import org.json.JSONArray
import org.json.JSONObject

/**
 * Phone-use capability categories. Each is individually toggled by the user in
 * Ares Settings → Phone use; all are OFF by default, behind a master toggle
 * that is also OFF by default.
 */
enum class PhoneCategory(val key: String) {
    SCREEN_READ("screen_read"),
    SCREEN_CONTROL("screen_control"),
    APPS("apps"),
    CALENDAR("calendar"),
    CONTACTS("contacts"),
    MESSAGING("messaging"),
    ALARMS("alarms"),
    LOCATION("location"),
    NOTIFICATIONS("notifications"),
    CLIPBOARD("clipboard"),
    ;

    companion object {
        fun fromKey(key: String?): PhoneCategory? = entries.firstOrNull { it.key == key }
    }
}

/**
 * Every bridge method. The Hermes tool name is `phone_<wire>`. [category] is
 * null only for [STATUS], which reports state and never touches the device.
 * [stateChanging] tools require Hermes human approval unless the user enabled
 * "allow without asking" for that category.
 */
enum class PhoneTool(val wire: String, val category: PhoneCategory?, val stateChanging: Boolean) {
    STATUS("status", null, false),
    SCREEN_READ("screen_read", PhoneCategory.SCREEN_READ, false),
    SCREENSHOT("screenshot", PhoneCategory.SCREEN_READ, false),
    TAP("tap", PhoneCategory.SCREEN_CONTROL, true),
    TYPE("type", PhoneCategory.SCREEN_CONTROL, true),
    SWIPE("swipe", PhoneCategory.SCREEN_CONTROL, true),
    SCROLL("scroll", PhoneCategory.SCREEN_CONTROL, true),
    NAVIGATE("navigate", PhoneCategory.SCREEN_CONTROL, true),
    OPEN_APP("open_app", PhoneCategory.APPS, true),
    OPEN_URL("open_url", PhoneCategory.APPS, true),
    CALENDAR_READ("calendar_read", PhoneCategory.CALENDAR, false),
    CALENDAR_CREATE("calendar_create", PhoneCategory.CALENDAR, true),
    CONTACTS_SEARCH("contacts_search", PhoneCategory.CONTACTS, false),
    SMS_DRAFT("sms_draft", PhoneCategory.MESSAGING, true),
    CALL_DRAFT("call_draft", PhoneCategory.MESSAGING, true),
    ALARM("alarm", PhoneCategory.ALARMS, true),
    LOCATION("location", PhoneCategory.LOCATION, false),
    NOTIFICATIONS_READ("notifications_read", PhoneCategory.NOTIFICATIONS, false),
    CLIPBOARD_READ("clipboard_read", PhoneCategory.CLIPBOARD, false),
    CLIPBOARD_WRITE("clipboard_write", PhoneCategory.CLIPBOARD, true),
    ;

    val toolName: String get() = "phone_$wire"

    companion object {
        fun fromWire(wire: String?): PhoneTool? = entries.firstOrNull { it.wire == wire || it.toolName == wire }
    }
}

/** User-controlled phone-use settings. Defaults are fail-closed: everything off. */
data class PhoneUseSettings(
    val masterEnabled: Boolean = false,
    val enabled: Set<PhoneCategory> = emptySet(),
    val allowWithoutAsking: Set<PhoneCategory> = emptySet(),
    val disclosuresAccepted: Set<String> = emptySet(),
) {
    fun categoryEnabled(category: PhoneCategory): Boolean = masterEnabled && category in enabled

    /** True when a call to [tool] must go through the Hermes approval gate. */
    fun requiresApproval(tool: PhoneTool): Boolean {
        if (!tool.stateChanging) return false
        val category = tool.category ?: return true
        return category !in allowWithoutAsking
    }

    fun toJson(): JSONObject {
        val cats = JSONObject()
        val allow = JSONObject()
        for (c in PhoneCategory.entries) {
            cats.put(c.key, c in enabled)
            allow.put(c.key, c in allowWithoutAsking)
        }
        val disclosures = JSONObject()
        for (k in DISCLOSURE_KEYS) {
            disclosures.put(k, k in disclosuresAccepted)
        }
        return JSONObject()
            .put("version", 1)
            .put("master_enabled", masterEnabled)
            .put("categories", cats)
            .put("allow_without_asking", allow)
            .put("disclosures_accepted", disclosures)
    }

    companion object {
        val DISCLOSURE_KEYS: List<String> = listOf(
            "accessibility",
            "notifications",
            "calendar",
            "contacts",
            "location",
        )

        /** Unknown keys are ignored; anything malformed yields fail-closed defaults. */
        fun fromJson(raw: String?): PhoneUseSettings {
            if (raw.isNullOrBlank()) return PhoneUseSettings()
            return try {
                val obj = JSONObject(raw)
                PhoneUseSettings(
                    // Literal JSON true only: optBoolean would coerce the string "true".
                    masterEnabled = obj.opt("master_enabled") == true,
                    enabled = parseFlags(obj.optJSONObject("categories")),
                    allowWithoutAsking = parseFlags(obj.optJSONObject("allow_without_asking")),
                    disclosuresAccepted = parseDisclosures(obj.optJSONObject("disclosures_accepted")),
                )
            } catch (_: Exception) {
                PhoneUseSettings()
            }
        }

        private fun parseFlags(obj: JSONObject?): Set<PhoneCategory> {
            if (obj == null) return emptySet()
            val out = mutableSetOf<PhoneCategory>()
            for (c in PhoneCategory.entries) {
                // Only a literal JSON true enables a category ("true" strings, 1, etc. do not).
                if (obj.opt(c.key) == true) out += c
            }
            return out
        }

        private fun parseDisclosures(obj: JSONObject?): Set<String> {
            if (obj == null) return emptySet()
            val out = mutableSetOf<String>()
            for (k in DISCLOSURE_KEYS) {
                if (obj.opt(k) == true) out += k
            }
            return out
        }
    }
}

/** Integer rectangle (screen pixels). */
data class Bounds(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    val centerX: Int get() = (left + right) / 2
    val centerY: Int get() = (top + bottom) / 2
    val isEmpty: Boolean get() = right <= left || bottom <= top
    fun contains(x: Int, y: Int): Boolean = x in left until right && y in top until bottom
    fun toJson(): JSONArray = JSONArray().put(left).put(top).put(right).put(bottom)
}

/** Platform-independent copy of an accessibility node. */
data class UiNode(
    val id: String,
    val packageName: String?,
    val className: String? = null,
    val text: String? = null,
    val contentDescription: String? = null,
    val viewId: String? = null,
    val hint: String? = null,
    val bounds: Bounds = Bounds(0, 0, 0, 0),
    val clickable: Boolean = false,
    val longClickable: Boolean = false,
    val editable: Boolean = false,
    val scrollable: Boolean = false,
    val checkable: Boolean = false,
    val checked: Boolean = false,
    val focused: Boolean = false,
    val password: Boolean = false,
    val enabled: Boolean = true,
    val selected: Boolean = false,
)

data class ScreenSnapshot(val foregroundPackage: String?, val nodes: List<UiNode>, val screenWidth: Int = 0, val screenHeight: Int = 0)

data class PhoneScreenshot(val ok: Boolean, val mimeType: String = "image/jpeg", val base64: String = "", val width: Int = 0, val height: Int = 0, val error: String? = null)

data class AppTarget(val packageName: String, val label: String)

/** Pure description of an Android Intent; converted to a real Intent only by the Android device layer. */
data class IntentSpec(
    val action: String,
    val data: String? = null,
    val extras: Map<String, Any?> = emptyMap(),
    val categories: Set<String> = emptySet(),
    val packageName: String? = null,
) {
    fun describe(): JSONObject = JSONObject().put("action", action).put("data", data ?: JSONObject.NULL)
}

/** Result of a device operation that may be refused by missing runtime permission or capability. */
data class DeviceResult(val ok: Boolean, val error: String? = null, val message: String? = null, val data: JSONObject = JSONObject()) {
    companion object {
        fun ok(data: JSONObject = JSONObject()) = DeviceResult(true, data = data)
        fun fail(error: String, message: String) = DeviceResult(false, error, message)
    }
}

/**
 * Everything the engine needs from Android. The real implementation is
 * [AndroidPhoneDevice]; JVM tests use a fake. Keeping this seam is what lets
 * the safety policy be tested without a device.
 */
interface PhoneDevice {
    fun accessibilityConnected(): Boolean
    fun notificationListenerConnected(): Boolean
    fun foregroundPackage(): String?
    fun snapshot(): ScreenSnapshot?
    /** Node from the most recent [snapshot], refreshed; null if unknown or stale. */
    fun nodeById(id: String): UiNode?
    fun focusedInput(): UiNode?
    /** Package of the topmost window containing the point, or null. */
    fun packageAt(x: Int, y: Int): String?
    fun click(id: String, longPress: Boolean): Boolean
    fun tapAt(x: Int, y: Int, longPress: Boolean): Boolean
    fun setText(id: String?, text: String): Boolean
    fun swipe(x1: Int, y1: Int, x2: Int, y2: Int, durationMs: Long): Boolean
    fun scroll(id: String?, direction: String): Boolean
    fun globalAction(action: String): Boolean
    fun screenshot(maxDimension: Int): PhoneScreenshot
    fun resolveApp(query: String): AppTarget?
    fun launchApp(packageName: String): DeviceResult
    fun startIntent(spec: IntentSpec): DeviceResult
    fun calendarEvents(fromMs: Long, toMs: Long, limit: Int): DeviceResult
    fun contacts(query: String, limit: Int): DeviceResult
    fun lastLocation(): DeviceResult
    fun notifications(limit: Int): DeviceResult
    fun clipboardRead(): DeviceResult
    fun clipboardWrite(text: String): DeviceResult
    fun sdkInt(): Int
}
