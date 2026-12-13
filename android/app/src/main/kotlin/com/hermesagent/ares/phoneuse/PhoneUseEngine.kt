package com.hermesagent.ares.phoneuse

import org.json.JSONArray
import org.json.JSONObject

/**
 * Pure dispatch + safety core for every phone-use bridge call.
 *
 * For each call: unknown method → error; master/category policy (before any
 * device access) → resolve the real target (foreground app, window under a
 * coordinate, node package, password flag) → policy again with the target →
 * execute → audit. All results are JSON objects with `ok` and, on failure,
 * `error` (stable code) + `message` (model/user readable).
 *
 * The audit log never receives typed text, message bodies, clipboard contents
 * or search queries; only lengths, counts, ids and packages.
 */
class PhoneUseEngine(
    private val ownPackage: String,
    private val settings: () -> PhoneUseSettings,
    private val device: PhoneDevice,
    private val audit: PhoneAuditLog?,
    private val clock: () -> Long = System::currentTimeMillis,
    /** False in the Google Play build, which ships without the accessibility service. */
    private val screenAvailable: Boolean = true,
) {
    private class Refusal(val code: String, override val message: String) : RuntimeException(message)

    private val screenTools = setOf(
        PhoneTool.SCREEN_READ, PhoneTool.SCREENSHOT, PhoneTool.TAP, PhoneTool.TYPE,
        PhoneTool.SWIPE, PhoneTool.SCROLL, PhoneTool.NAVIGATE,
    )

    fun handle(method: String, args: JSONObject): JSONObject {
        if (method == "get_settings") return settingsReport()
        val tool = PhoneTool.fromWire(method)
            ?: return error("unknown_method", "Unknown phone-use method '$method'.")
        if (tool == PhoneTool.STATUS) return status()

        val s = settings()
        val detail = JSONObject()
        var targetPackage: String? = null
        val result: JSONObject = try {
            if (tool in screenTools && !screenAvailable) {
                throw Refusal(
                    "phone_unavailable",
                    "Reading and controlling the screen are not included in this version of Ares.",
                )
            }
            refuseIf(PhonePolicy.decide(tool, s, ownPackage))
            if (tool in screenTools && !device.accessibilityConnected()) {
                throw Refusal(
                    "accessibility_not_enabled",
                    "The Ares phone-use accessibility service is not enabled. Ask the user to turn on " +
                        "Ares Local Test in Android Settings → Accessibility (Ares → Settings → Phone use explains how).",
                )
            }
            execute(tool, s, args, detail) { targetPackage = it }
        } catch (r: Refusal) {
            error(r.code, r.message)
        } catch (e: Exception) {
            error("internal_error", "${e.javaClass.simpleName}: ${e.message ?: ""}".take(300))
        }
        record(tool, result, targetPackage, detail)
        return result
    }

    // ------------------------------------------------------------------ dispatch

    private fun execute(
        tool: PhoneTool,
        s: PhoneUseSettings,
        args: JSONObject,
        detail: JSONObject,
        target: (String?) -> Unit,
    ): JSONObject {
        fun check(pkg: String?, password: Boolean = false) {
            target(pkg)
            refuseIf(PhonePolicy.decide(tool, s, ownPackage, TargetContext(pkg, password)))
        }
        return when (tool) {
            PhoneTool.STATUS -> status()

            PhoneTool.SCREEN_READ -> {
                val fg = device.foregroundPackage()
                check(fg)
                val snap = device.snapshot() ?: throw Refusal("screen_unavailable", "Could not read the screen right now.")
                check(snap.foregroundPackage ?: fg)
                val maxElements = args.optInt("max_elements", 120).coerceIn(10, 300)
                val summary = ScreenSummary.summarize(snap, ownPackage, maxElements = maxElements)
                detail.put("elements", summary.optJSONArray("elements")?.length() ?: 0)
                summary.put("ok", true)
            }

            PhoneTool.SCREENSHOT -> {
                if (device.sdkInt() < 30) {
                    throw Refusal("unsupported_android_version", "Screenshots need Android 11 (API 30) or newer.")
                }
                check(device.foregroundPackage())
                val maxDim = args.optInt("max_dimension", 1024).coerceIn(256, 1280)
                val shot = device.screenshot(maxDim)
                if (!shot.ok) throw Refusal(shot.error ?: "screenshot_failed", "Screenshot failed: ${shot.error ?: "unknown"}")
                detail.put("width", shot.width).put("height", shot.height)
                ok().put("image_base64", shot.base64).put("mime_type", shot.mimeType)
                    .put("width", shot.width).put("height", shot.height)
                    .put("package", device.foregroundPackage() ?: JSONObject.NULL)
            }

            PhoneTool.TAP -> {
                val longPress = args.optBoolean("long_press", false)
                val id = args.optString("element_id", "").takeIf { it.isNotBlank() }
                val fg = device.foregroundPackage()
                if (id != null) {
                    check(fg)
                    val node = nodeOrRefuse(id)
                    check(node.packageName, node.password)
                    detail.put("element_id", id)
                    if (!device.click(id, longPress)) throw Refusal("action_failed", "The element could not be tapped.")
                    ok().put("tapped", id).put("package", node.packageName ?: JSONObject.NULL)
                } else {
                    val x = intArg(args, "x", 0, 20000)
                    val y = intArg(args, "y", 0, 20000)
                    check(fg)
                    check(device.packageAt(x, y))
                    detail.put("x", x).put("y", y)
                    if (!device.tapAt(x, y, longPress)) throw Refusal("action_failed", "The tap gesture was not dispatched.")
                    ok().put("tapped", JSONArray().put(x).put(y))
                }
            }

            PhoneTool.TYPE -> {
                val text = args.optString("text", "")
                if (text.isEmpty() || text.length > 2000) throw Refusal("invalid_argument", "'text' must be 1-2000 characters.")
                val id = args.optString("element_id", "").takeIf { it.isNotBlank() }
                check(device.foregroundPackage())
                val node = if (id != null) nodeOrRefuse(id) else device.focusedInput()
                    ?: throw Refusal("no_focused_field", "No text field is focused. Tap a field first or pass element_id.")
                check(node.packageName, node.password)
                if (!node.editable) throw Refusal("not_editable", "Element ${node.id} is not an editable text field.")
                detail.put("element_id", node.id).put("text_length", text.length)
                if (!device.setText(node.id, text)) throw Refusal("action_failed", "Could not set the text.")
                ok().put("typed_chars", text.length).put("element_id", node.id)
            }

            PhoneTool.SWIPE -> {
                val x1 = intArg(args, "x1", 0, 20000)
                val y1 = intArg(args, "y1", 0, 20000)
                val x2 = intArg(args, "x2", 0, 20000)
                val y2 = intArg(args, "y2", 0, 20000)
                val duration = args.optLong("duration_ms", 300L).coerceIn(50L, 3000L)
                check(device.foregroundPackage())
                check(device.packageAt(x1, y1))
                check(device.packageAt(x2, y2))
                detail.put("from", JSONArray().put(x1).put(y1)).put("to", JSONArray().put(x2).put(y2))
                if (!device.swipe(x1, y1, x2, y2, duration)) throw Refusal("action_failed", "The swipe gesture was not dispatched.")
                ok()
            }

            PhoneTool.SCROLL -> {
                val direction = args.optString("direction", "")
                if (direction !in setOf("up", "down", "left", "right")) {
                    throw Refusal("invalid_argument", "'direction' must be up, down, left or right.")
                }
                val id = args.optString("element_id", "").takeIf { it.isNotBlank() }
                check(device.foregroundPackage())
                if (id != null) check(nodeOrRefuse(id).packageName)
                detail.put("direction", direction)
                if (!device.scroll(id, direction)) throw Refusal("action_failed", "Nothing scrollable responded.")
                ok().put("direction", direction)
            }

            PhoneTool.NAVIGATE -> {
                val action = args.optString("action", "")
                if (action !in setOf("back", "home", "recents", "notifications", "quick_settings")) {
                    throw Refusal("invalid_argument", "'action' must be back, home, recents, notifications or quick_settings.")
                }
                // Back acts inside the current app; the others leave it (always allowed).
                if (action == "back") check(device.foregroundPackage())
                detail.put("action", action)
                if (!device.globalAction(action)) throw Refusal("action_failed", "The system action was rejected.")
                ok().put("action", action)
            }

            PhoneTool.OPEN_APP -> {
                val query = args.optString("app", "").trim()
                if (query.isEmpty() || query.length > 200) throw Refusal("invalid_argument", "'app' must be an app label or package name.")
                val app = device.resolveApp(query) ?: throw Refusal("app_not_found", "No launchable app matches '$query'.")
                check(app.packageName)
                detail.put("package", app.packageName)
                passthrough(device.launchApp(app.packageName)).put("package", app.packageName).put("label", app.label)
            }

            PhoneTool.OPEN_URL -> {
                val url = args.optString("url", "")
                val spec = PhoneIntentSpecs.viewUrl(url)
                    ?: throw Refusal("invalid_argument", "Only http:// and https:// URLs can be opened.")
                detail.put("host", url.substringAfter("://").substringBefore('/').substringBefore('?').take(100))
                passthrough(device.startIntent(spec))
            }

            PhoneTool.CALENDAR_READ -> {
                val now = clock()
                val days = if (args.has("days_ahead")) intArg(args, "days_ahead", 1, 366) else 7
                val from = args.optLong("from_ms", now)
                val to = args.optLong("to_ms", from + days * 86_400_000L)
                if (to < from || to - from > 366L * 24 * 3600 * 1000) throw Refusal("invalid_argument", "Range must be 0-366 days.")
                passthrough(device.calendarEvents(from, to, args.optInt("limit", 25).coerceIn(1, 100)))
            }

            PhoneTool.CALENDAR_CREATE -> {
                val title = args.optString("title", "").trim()
                if (title.isEmpty() || title.length > 300) throw Refusal("invalid_argument", "'title' is required (max 300 chars).")
                val start = timeArg(args, "start") ?: throw Refusal("invalid_argument", "'start' is required.")
                val end = timeArg(args, "end") ?: (start + 3600_000L)
                if (end < start) throw Refusal("invalid_argument", "'end' must not be before 'start'.")
                val spec = PhoneIntentSpecs.calendarInsert(
                    title, start, end, args.optBoolean("all_day", false),
                    args.optString("location", "").take(300), args.optString("description", "").take(2000),
                )
                detail.put("start_ms", start)
                passthrough(device.startIntent(spec)).put("needs_user_confirmation", true)
                    .put("note", "Calendar opened with the event pre-filled; the user must tap Save.")
            }

            PhoneTool.CONTACTS_SEARCH -> {
                val q = args.optString("query", "").trim()
                if (q.isEmpty() || q.length > 100) throw Refusal("invalid_argument", "'query' is required (max 100 chars).")
                detail.put("query_length", q.length)
                passthrough(device.contacts(q, args.optInt("limit", 10).coerceIn(1, 25)))
            }

            PhoneTool.SMS_DRAFT -> {
                val to = args.optString("to", "").trim()
                val body = args.optString("body", "")
                val recipients = to.split(',', ';').map { it.trim() }.filter { it.isNotEmpty() }
                if (recipients.any { !PhoneIntentSpecs.isValidNumber(it) }) {
                    throw Refusal("invalid_argument", "'to' must be phone numbers (digits, spaces, +, -, parentheses).")
                }
                if (body.length > 2000) throw Refusal("invalid_argument", "'body' max 2000 chars.")
                detail.put("recipients", recipients.size).put("body_length", body.length)
                passthrough(device.startIntent(PhoneIntentSpecs.smsDraft(recipients.joinToString(","), body)))
                    .put("sent", false).put("note", "Messaging app opened with a draft; the user must press Send.")
            }

            PhoneTool.CALL_DRAFT -> {
                val number = args.optString("number", "").trim()
                if (!PhoneIntentSpecs.isValidNumber(number)) throw Refusal("invalid_argument", "'number' must be a phone number.")
                passthrough(device.startIntent(PhoneIntentSpecs.callDraft(number)))
                    .put("calling", false).put("note", "Dialer opened with the number; the user must press Call.")
            }

            PhoneTool.ALARM -> {
                val label = args.optString("label", "").take(100).ifBlank { null }
                val spec = when (args.optString("kind", "alarm")) {
                    "alarm" -> PhoneIntentSpecs.setAlarm(intArg(args, "hour", 0, 23), intArg(args, "minute", 0, 59), label)
                    "timer" -> PhoneIntentSpecs.setTimer(intArg(args, "seconds", 1, 86400), label)
                    "show" -> PhoneIntentSpecs.showAlarms()
                    else -> throw Refusal("invalid_argument", "'kind' must be alarm, timer or show.")
                }
                detail.put("kind", args.optString("kind", "alarm"))
                passthrough(device.startIntent(spec))
            }

            PhoneTool.LOCATION -> passthrough(device.lastLocation())

            PhoneTool.NOTIFICATIONS_READ -> {
                if (!device.notificationListenerConnected()) {
                    throw Refusal(
                        "notification_access_not_granted",
                        "Notification access is not granted to Ares. The user can grant it from Ares → Settings → Phone use.",
                    )
                }
                passthrough(device.notifications(args.optInt("limit", 20).coerceIn(1, 50)))
            }

            PhoneTool.CLIPBOARD_READ -> passthrough(device.clipboardRead())

            PhoneTool.CLIPBOARD_WRITE -> {
                val text = args.optString("text", "")
                if (text.isEmpty() || text.length > 10000) throw Refusal("invalid_argument", "'text' must be 1-10000 characters.")
                detail.put("text_length", text.length)
                passthrough(device.clipboardWrite(text))
            }
        }
    }

    // ------------------------------------------------------------------ helpers

    private fun refuseIf(d: PolicyDecision) {
        if (!d.allowed) throw Refusal(d.code, d.message)
    }

    private fun nodeOrRefuse(id: String): UiNode = device.nodeById(id)
        ?: throw Refusal("stale_element", "Element '$id' is not on the current screen. Call phone_screen_read again.")

    /** `<key>_ms` (epoch) or `<key>_local` ("yyyy-MM-ddTHH:mm" in the phone's time zone); null if absent. */
    private fun timeArg(args: JSONObject, key: String): Long? {
        if (args.has("${key}_ms") && !args.isNull("${key}_ms")) {
            return args.optLong("${key}_ms", Long.MIN_VALUE).takeIf { it != Long.MIN_VALUE }
                ?: throw Refusal("invalid_argument", "'${key}_ms' must be epoch milliseconds.")
        }
        val local = args.optString("${key}_local", "").trim()
        if (local.isEmpty()) return null
        val m = Regex("^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2})").find(local)
            ?: throw Refusal("invalid_argument", "'$key' must look like 2026-12-07T09:30.")
        val (y, mo, d, h, mi) = m.destructured
        val cal = java.util.Calendar.getInstance()
        cal.isLenient = false
        cal.clear()
        cal.set(y.toInt(), mo.toInt() - 1, d.toInt(), h.toInt(), mi.toInt(), 0)
        return try {
            cal.timeInMillis
        } catch (_: IllegalArgumentException) {
            throw Refusal("invalid_argument", "'$key' is not a valid date/time.")
        }
    }

    private fun intArg(args: JSONObject, key: String, min: Int, max: Int): Int {
        if (!args.has(key) || args.isNull(key)) throw Refusal("invalid_argument", "'$key' is required.")
        val v = args.opt(key)
        val n = when (v) {
            is Number -> v.toDouble()
            is String -> v.toDoubleOrNull()
            else -> null
        } ?: throw Refusal("invalid_argument", "'$key' must be a number.")
        if (n % 1.0 != 0.0 || n < min || n > max) throw Refusal("invalid_argument", "'$key' must be an integer in $min..$max.")
        return n.toInt()
    }

    private fun passthrough(r: DeviceResult): JSONObject {
        if (!r.ok) throw Refusal(r.error ?: "action_failed", r.message ?: "The action failed.")
        val out = JSONObject(r.data.toString())
        out.put("ok", true)
        return out
    }

    private fun ok(): JSONObject = JSONObject().put("ok", true)

    private fun error(code: String, message: String): JSONObject =
        JSONObject().put("ok", false).put("error", code).put("message", message)

    private fun status(): JSONObject {
        val s = settings()
        val enabled = JSONArray()
        PhoneCategory.entries.filter { s.categoryEnabled(it) }.forEach { enabled.put(it.key) }
        return ok()
            .put("master_enabled", s.masterEnabled)
            .put("enabled_categories", enabled)
            .put("screen_available", screenAvailable)
            .put("accessibility_connected", screenAvailable && device.accessibilityConnected())
            .put("notification_listener_connected", device.notificationListenerConnected())
            .put("sdk_int", device.sdkInt())
            .put("foreground_package", if (s.masterEnabled) device.foregroundPackage() ?: JSONObject.NULL else JSONObject.NULL)
    }

    private fun settingsReport(): JSONObject {
        val s = settings()
        val req = JSONObject()
        for (t in PhoneTool.entries) req.put(t.toolName, s.requiresApproval(t))
        return ok().put("settings", s.toJson()).put("requires_approval", req)
    }

    private fun record(tool: PhoneTool, result: JSONObject, targetPackage: String?, detail: JSONObject) {
        val log = audit ?: return
        val allowed = result.optBoolean("ok", false)
        runCatching {
            log.append(
                JSONObject()
                    .put("ts", clock())
                    .put("tool", tool.toolName)
                    .put("category", tool.category?.key ?: JSONObject.NULL)
                    .put("state_changing", tool.stateChanging)
                    .put("allowed", allowed)
                    .put("result", if (allowed) "ok" else result.optString("error", "error"))
                    .put("target_package", targetPackage ?: JSONObject.NULL)
                    .put("detail", detail),
            )
        }
    }
}
