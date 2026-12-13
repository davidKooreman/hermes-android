package com.hermesagent.ares.phoneuse

import com.hermesagent.hermes_android.BuildConfig
import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Main-process API behind Ares → Settings → Phone use. Called directly by
 * [com.hermesagent.hermes_android.PhoneUseHost] in `:app`.
 * Returns only plain Map/List/primitive values for StandardMessageCodec.
 *
 * It never enables anything on the user's behalf: accessibility and
 * notification access are opened in Android Settings for the user to toggle,
 * and runtime permissions use the system dialog.
 */
class PhoneUseHostApi(context: Context) {
    private val app = context.applicationContext
    private val dir = PhoneUseSettingsStore.dirFor(app.filesDir)
    private val store = PhoneUseSettingsStore(dir)
    private val audit = PhoneAuditLog(File(dir, PhoneAuditLog.FILE_NAME))

    private val a11yComponent = ComponentName(app, PhoneAccessibilityService::class.java)
    private val listenerComponent = ComponentName(app, PhoneNotificationListener::class.java)

    /** The Google Play build ships without the accessibility service, so it has no screen categories. */
    private val screenAvailable = !BuildConfig.PLAY_BUILD
    private val supportedCategories: List<PhoneCategory> = PhoneCategory.entries.filter {
        screenAvailable || (it != PhoneCategory.SCREEN_READ && it != PhoneCategory.SCREEN_CONTROL)
    }

    private fun enabledInSecureList(key: String, component: ComponentName): Boolean {
        val raw = Settings.Secure.getString(app.contentResolver, key) ?: return false
        return raw.split(':').any { entry ->
            val c = ComponentName.unflattenFromString(entry.trim())
            c != null && c.packageName == component.packageName && c.className == component.className
        }
    }

    private fun granted(p: String) = app.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    fun getStatus(): Map<String, Any?> = mapOf(
        "supported" to true,
        "sdkInt" to Build.VERSION.SDK_INT,
        "screenshotSupported" to (Build.VERSION.SDK_INT >= 30),
        "packageName" to app.packageName,
        "settings" to jsonToMap(store.load().toJson()),
        "supported_categories" to supportedCategories.map { it.key },
        "accessibilityEnabled" to (screenAvailable &&
            enabledInSecureList(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, a11yComponent)),
        "notificationAccessEnabled" to enabledInSecureList("enabled_notification_listeners", listenerComponent),
        "permissions" to mapOf(
            "calendar" to granted(Manifest.permission.READ_CALENDAR),
            "contacts" to granted(Manifest.permission.READ_CONTACTS),
            "location" to (granted(Manifest.permission.ACCESS_COARSE_LOCATION) || granted(Manifest.permission.ACCESS_FINE_LOCATION)),
            "locationFine" to granted(Manifest.permission.ACCESS_FINE_LOCATION),
        ),
    )

    /** Accepts the same shape as [PhoneUseSettings.toJson]; unknown keys are ignored. */
    fun saveSettings(settings: Map<String, Any?>): Map<String, Any?> {
        val before = store.load()
        val parsed = PhoneUseSettings.fromJson(JSONObject(settings).toString())
        store.save(parsed)
        runCatching {
            audit.append(
                JSONObject()
                    .put("ts", System.currentTimeMillis())
                    .put("tool", "settings")
                    .put("allowed", true)
                    .put("result", "ok")
                    .put(
                        "detail",
                        JSONObject()
                            .put("master_enabled", parsed.masterEnabled)
                            .put("was_master_enabled", before.masterEnabled)
                            .put("categories", JSONArray(parsed.enabled.map { it.key }.sorted()))
                            .put("allow_without_asking", JSONArray(parsed.allowWithoutAsking.map { it.key }.sorted()))
                            .put("disclosures_accepted", JSONArray(parsed.disclosuresAccepted.sorted())),
                    ),
            )
        }
        return getStatus()
    }

    fun readAudit(limit: Int): List<Map<String, Any?>> = audit.tail(limit.coerceIn(1, 500)).reversed().map { jsonToMap(it) }

    /**
     * Runs one phone tool (wire name, e.g. "tap") for an approved `client.tool` request.
     * Blocking; call it off the main thread. The engine re-checks every toggle and the
     * Ares/password/protected-app rules itself.
     */
    fun execute(method: String, args: Map<String, Any?>?, timeoutMs: Long): Map<String, Any?> {
        PhoneUseBridge.attach(app)
        val raw = PhoneUseBridge.call(method, JSONObject(args ?: emptyMap<String, Any?>()).toString(), timeoutMs)
        return runCatching { jsonToMap(JSONObject(raw)) }
            .getOrElse { mapOf("ok" to false, "error" to "bad_result", "message" to "Unreadable phone result") }
    }

    fun clearAudit(): Boolean {
        audit.clear()
        return true
    }

    fun openAccessibilitySettings(activity: Activity?): Boolean =
        screenAvailable && open(activity, Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))

    fun openNotificationAccessSettings(activity: Activity?): Boolean = open(
        activity,
        if (Build.VERSION.SDK_INT >= 30) {
            Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, listenerComponent.flattenToString())
        } else {
            Intent("android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS")
        },
    ) || open(activity, Intent("android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS"))

    fun openAppSettings(activity: Activity?): Boolean = open(
        activity,
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", app.packageName, null)),
    )

    /** Shows the system permission dialog; the Dart page re-reads status on resume. */
    fun requestPermission(activity: Activity?, group: String): Boolean {
        val perms = when (group) {
            "calendar" -> arrayOf(Manifest.permission.READ_CALENDAR)
            "contacts" -> arrayOf(Manifest.permission.READ_CONTACTS)
            "location" -> arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
            else -> return false
        }
        if (activity == null) return false
        activity.requestPermissions(perms, REQUEST_CODE)
        return true
    }

    private fun open(activity: Activity?, intent: Intent): Boolean = try {
        if (activity != null) {
            activity.startActivity(intent)
        } else {
            app.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        true
    } catch (_: Exception) {
        false
    }

    companion object {
        const val REQUEST_CODE = 0x5048 // "PH"

        fun jsonToMap(obj: JSONObject): Map<String, Any?> {
            val out = LinkedHashMap<String, Any?>()
            for (k in obj.keys()) out[k] = unwrap(obj.opt(k))
            return out
        }

        private fun unwrap(v: Any?): Any? = when (v) {
            null, JSONObject.NULL -> null
            is JSONObject -> jsonToMap(v)
            is JSONArray -> (0 until v.length()).map { unwrap(v.opt(it)) }
            else -> v
        }
    }
}
