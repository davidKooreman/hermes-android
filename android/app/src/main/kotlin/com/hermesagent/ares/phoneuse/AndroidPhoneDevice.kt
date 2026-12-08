package com.hermesagent.ares.phoneuse

import android.Manifest
import android.app.Notification
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import android.provider.ContactsContract
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Real [PhoneDevice]: screen operations go through [PhoneAccessibilityService];
 * integrations use intents/content providers gated by runtime permissions the
 * user grants from Ares → Settings → Phone use. No permission is ever requested
 * from here (this runs in the background `:local_hermes` process).
 */
class AndroidPhoneDevice(private val context: Context) : PhoneDevice {
    private val main = Handler(Looper.getMainLooper())
    private val a11y: PhoneAccessibilityService? get() = PhoneAccessibilityService.instance

    override fun accessibilityConnected() = a11y != null
    override fun notificationListenerConnected() = PhoneNotificationListener.instance != null
    override fun sdkInt() = Build.VERSION.SDK_INT

    override fun foregroundPackage(): String? = a11y?.foregroundPackage()
    override fun snapshot(): ScreenSnapshot? = a11y?.snapshot()
    override fun nodeById(id: String): UiNode? = a11y?.nodeById(id)
    override fun focusedInput(): UiNode? = a11y?.focusedInput()
    override fun packageAt(x: Int, y: Int): String? = a11y?.packageAt(x, y)
    override fun click(id: String, longPress: Boolean) = a11y?.click(id, longPress) ?: false
    override fun tapAt(x: Int, y: Int, longPress: Boolean) = a11y?.tapAt(x, y, longPress) ?: false
    override fun setText(id: String?, text: String) = a11y?.setText(id, text) ?: false
    override fun swipe(x1: Int, y1: Int, x2: Int, y2: Int, durationMs: Long) = a11y?.swipe(x1, y1, x2, y2, durationMs) ?: false
    override fun scroll(id: String?, direction: String) = a11y?.scroll(id, direction) ?: false
    override fun globalAction(action: String) = a11y?.globalAction(action) ?: false
    override fun screenshot(maxDimension: Int): PhoneScreenshot =
        a11y?.screenshot(maxDimension) ?: PhoneScreenshot(false, error = "accessibility_not_enabled")

    private fun granted(permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun launchContext(): Context = a11y ?: context

    // ------------------------------------------------------------------ apps & intents

    override fun resolveApp(query: String): AppTarget? {
        val pm = context.packageManager
        val q = query.trim()
        if (q.contains('.') && !q.contains(' ')) {
            if (pm.getLaunchIntentForPackage(q) != null) {
                val label = runCatching { pm.getApplicationLabel(pm.getApplicationInfo(q, 0)).toString() }.getOrDefault(q)
                return AppTarget(q, label)
            }
        }
        val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = runCatching { pm.queryIntentActivities(launcher, 0) }.getOrDefault(emptyList())
            .map { AppTarget(it.activityInfo.packageName, it.loadLabel(pm).toString()) }
            .distinctBy { it.packageName }
        return apps.firstOrNull { it.label.equals(q, ignoreCase = true) }
            ?: apps.firstOrNull { it.label.startsWith(q, ignoreCase = true) }
            ?: apps.firstOrNull { it.label.contains(q, ignoreCase = true) }
    }

    override fun launchApp(packageName: String): DeviceResult {
        val intent = context.packageManager.getLaunchIntentForPackage(packageName)
            ?: return DeviceResult.fail("app_not_found", "$packageName has no launcher activity.")
        return start(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    override fun startIntent(spec: IntentSpec): DeviceResult {
        val intent = Intent(spec.action)
        spec.data?.let { intent.data = Uri.parse(it) }
        spec.categories.forEach { intent.addCategory(it) }
        spec.packageName?.let { intent.setPackage(it) }
        for ((k, v) in spec.extras) {
            when (v) {
                is String -> intent.putExtra(k, v)
                is Int -> intent.putExtra(k, v)
                is Long -> intent.putExtra(k, v)
                is Boolean -> intent.putExtra(k, v)
                null -> Unit
                else -> intent.putExtra(k, v.toString())
            }
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return start(intent).let { if (it.ok) DeviceResult.ok(JSONObject().put("intent", spec.describe())) else it }
    }

    private fun start(intent: Intent): DeviceResult = try {
        launchContext().startActivity(intent)
        DeviceResult.ok()
    } catch (_: ActivityNotFoundException) {
        DeviceResult.fail("no_app_for_intent", "No installed app can handle this action.")
    } catch (e: SecurityException) {
        DeviceResult.fail("security_error", "Android refused to start the activity: ${e.message ?: ""}".take(200))
    }

    // ------------------------------------------------------------------ providers

    override fun calendarEvents(fromMs: Long, toMs: Long, limit: Int): DeviceResult {
        if (!granted(Manifest.permission.READ_CALENDAR)) {
            return DeviceResult.fail("permission_missing", "Calendar permission not granted. Grant it in Ares → Settings → Phone use.")
        }
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().also {
            ContentUris.appendId(it, fromMs)
            ContentUris.appendId(it, toMs)
        }.build()
        val proj = arrayOf(
            CalendarContract.Instances.TITLE,
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END,
            CalendarContract.Instances.ALL_DAY,
            CalendarContract.Instances.EVENT_LOCATION,
            CalendarContract.Instances.CALENDAR_DISPLAY_NAME,
        )
        val events = JSONArray()
        context.contentResolver.query(uri, proj, null, null, "${CalendarContract.Instances.BEGIN} ASC")?.use { c ->
            while (c.moveToNext() && events.length() < limit) {
                events.put(
                    JSONObject()
                        .put("title", c.getString(0)?.take(200) ?: "")
                        .put("start_ms", c.getLong(1))
                        .put("end_ms", c.getLong(2))
                        .put("all_day", c.getInt(3) == 1)
                        .put("location", c.getString(4)?.take(200) ?: "")
                        .put("calendar", c.getString(5) ?: ""),
                )
            }
        }
        return DeviceResult.ok(JSONObject().put("events", events).put("from_ms", fromMs).put("to_ms", toMs))
    }

    override fun contacts(query: String, limit: Int): DeviceResult {
        if (!granted(Manifest.permission.READ_CONTACTS)) {
            return DeviceResult.fail("permission_missing", "Contacts permission not granted. Grant it in Ares → Settings → Phone use.")
        }
        val byName = LinkedHashMap<String, JSONObject>()
        val phoneUri = Uri.withAppendedPath(ContactsContract.CommonDataKinds.Phone.CONTENT_FILTER_URI, Uri.encode(query))
        context.contentResolver.query(
            phoneUri,
            arrayOf(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME, ContactsContract.CommonDataKinds.Phone.NUMBER),
            null, null, null,
        )?.use { c ->
            while (c.moveToNext() && byName.size < limit) {
                val name = c.getString(0) ?: continue
                val entry = byName.getOrPut(name) { JSONObject().put("name", name).put("phones", JSONArray()).put("emails", JSONArray()) }
                c.getString(1)?.let { entry.getJSONArray("phones").put(it) }
            }
        }
        val emailUri = Uri.withAppendedPath(ContactsContract.CommonDataKinds.Email.CONTENT_FILTER_URI, Uri.encode(query))
        context.contentResolver.query(
            emailUri,
            arrayOf(ContactsContract.CommonDataKinds.Email.DISPLAY_NAME_PRIMARY, ContactsContract.CommonDataKinds.Email.ADDRESS),
            null, null, null,
        )?.use { c ->
            while (c.moveToNext()) {
                val name = c.getString(0) ?: continue
                if (!byName.containsKey(name) && byName.size >= limit) continue
                val entry = byName.getOrPut(name) { JSONObject().put("name", name).put("phones", JSONArray()).put("emails", JSONArray()) }
                c.getString(1)?.let { entry.getJSONArray("emails").put(it) }
            }
        }
        return DeviceResult.ok(JSONObject().put("contacts", JSONArray(byName.values.toList())))
    }

    override fun lastLocation(): DeviceResult {
        val fine = granted(Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = granted(Manifest.permission.ACCESS_COARSE_LOCATION)
        if (!fine && !coarse) {
            return DeviceResult.fail("permission_missing", "Location permission not granted. Grant it in Ares → Settings → Phone use.")
        }
        val lm = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        var best: Location? = null
        for (p in runCatching { lm.getProviders(true) }.getOrDefault(emptyList())) {
            val l = try { lm.getLastKnownLocation(p) } catch (_: SecurityException) { null } ?: continue
            val cur = best
            if (cur == null || l.time > cur.time) best = l
        }
        val loc = best ?: return DeviceResult.fail("location_unavailable", "No recent location is known on this device.")
        // Coarse-only grants get ~1 km precision even if a provider returned more.
        fun r(v: Double) = if (fine) v else Math.round(v * 100.0) / 100.0
        return DeviceResult.ok(
            JSONObject()
                .put("latitude", r(loc.latitude))
                .put("longitude", r(loc.longitude))
                .put("accuracy_m", if (fine) loc.accuracy.toDouble() else maxOf(loc.accuracy.toDouble(), 1000.0))
                .put("time_ms", loc.time)
                .put("age_s", (System.currentTimeMillis() - loc.time) / 1000)
                .put("provider", loc.provider ?: "")
                .put("precision", if (fine) "fine" else "coarse"),
        )
    }

    override fun notifications(limit: Int): DeviceResult {
        val listener = PhoneNotificationListener.instance
            ?: return DeviceResult.fail("notification_access_not_granted", "Notification access not granted.")
        val pm = context.packageManager
        val items = JSONArray()
        val sbns = runCatching { listener.activeNotifications }.getOrNull().orEmpty().sortedByDescending { it.postTime }
        for (sbn in sbns) {
            if (items.length() >= limit) break
            if (PhonePolicy.isSelfPackage(sbn.packageName, context.packageName)) continue
            val n = sbn.notification ?: continue
            if (n.visibility == Notification.VISIBILITY_SECRET) continue
            val extras = n.extras
            val label = runCatching { pm.getApplicationLabel(pm.getApplicationInfo(sbn.packageName, 0)).toString() }.getOrDefault(sbn.packageName)
            items.put(
                JSONObject()
                    .put("package", sbn.packageName)
                    .put("app", label)
                    .put("title", extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.take(200) ?: "")
                    .put("text", extras?.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.take(400) ?: "")
                    .put("posted_ms", sbn.postTime)
                    .put("ongoing", sbn.isOngoing),
            )
        }
        return DeviceResult.ok(JSONObject().put("notifications", items))
    }

    // ------------------------------------------------------------------ clipboard

    private fun <T> onMain(timeoutMs: Long = 3000, block: () -> T): T? {
        if (Looper.myLooper() == Looper.getMainLooper()) return block()
        val ref = AtomicReference<T?>()
        val latch = CountDownLatch(1)
        main.post {
            try { ref.set(block()) } finally { latch.countDown() }
        }
        latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        return ref.get()
    }

    override fun clipboardRead(): DeviceResult {
        val text = onMain {
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()
        }
        return if (text == null) {
            DeviceResult.ok(
                JSONObject().put("text", JSONObject.NULL).put(
                    "note",
                    "Clipboard is empty or unreadable: Android 10+ only lets the foreground app read it, so open Ares first.",
                ),
            )
        } else {
            DeviceResult.ok(JSONObject().put("text", text.take(10000)).put("length", text.length))
        }
    }

    override fun clipboardWrite(text: String): DeviceResult {
        val done = onMain {
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("Ares", text))
            true
        }
        return if (done == true) DeviceResult.ok(JSONObject().put("length", text.length)) else DeviceResult.fail("clipboard_failed", "Could not write the clipboard.")
    }
}
