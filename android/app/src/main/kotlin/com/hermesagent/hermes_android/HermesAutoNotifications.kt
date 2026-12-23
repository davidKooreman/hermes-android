package com.hermesagent.hermes_android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import androidx.core.app.RemoteInput
import org.json.JSONObject
import java.util.UUID

/** Phone conversations, with Android Auto extensions only outside Play. Tokens contain no credentials.
 * Action text and provenance use the existing Keystore-sealed native store.
 * No Activity, microphone, TTS, boot listener, sticky service or raw network client. */
internal object HermesAutoNotifications {
    const val REPLY = "com.hermesagent.hermes_android.AUTO_REPLY"
    const val READ = "com.hermesagent.hermes_android.AUTO_READ"
    const val OPEN = "com.hermesagent.hermes_android.AUTO_OPEN"
    private const val RECORDS = "auto_notifications"
    private const val CHANNEL = "hermes_auto_messaging"
    // Channels cannot be raised from DEFAULT to HIGH once created, so the
    // car conversation channel uses its own id with IMPORTANCE_HIGH.
    private const val CAR_CHANNEL = "hermes_auto_car_v2"
    private const val OPEN_TTL_SECONDS = 7L * 24 * 3600
    private fun now() = System.currentTimeMillis() / 1000
    private fun manager(c: Context) = c.getSystemService(NotificationManager::class.java)
    private fun policy(c: Context): Boolean {
        if (!manager(c).areNotificationsEnabled()) return false
        val raw = c.getSharedPreferences("FlutterSharedPreferences", 0).getString("flutter.hermes_notification_prefs", null)
        val prefs = if (raw == null) JSONObject() else runCatching { JSONObject(raw) }.getOrNull() ?: return false
        return prefs.optBoolean("enabled", true) && (prefs.optJSONObject("kinds")?.optBoolean("turnDone", true) != false)
    }
    /** The user's "Android Auto message notifications" switch (default on).
     * Play phone builds carry no car extensions and keep phone conversations. */
    fun carEnabled(c: Context): Boolean = BuildConfig.PLAY_BUILD || runCatching {
        c.getSharedPreferences("FlutterSharedPreferences", 0).getBoolean(ENABLED_KEY, true)
    }.getOrDefault(true)
    const val ENABLED_KEY = "flutter.ares_android_auto_notifications"
    /** Created eagerly when the path is enabled, not only on the first post. */
    fun ensureChannel(c: Context, label: String?): Boolean {
        if (!carEnabled(c)) return false
        if (Build.VERSION.SDK_INT >= 26) manager(c).createNotificationChannel(NotificationChannel(
            CAR_CHANNEL, label?.takeIf { it.isNotBlank() } ?: "Ares conversations", NotificationManager.IMPORTANCE_HIGH))
        return true
    }
    private fun records(state: JSONObject) = state.optJSONObject(RECORDS) ?: JSONObject().also { state.put(RECORDS, it) }
    private fun account(c: Context, row: JSONObject) =
        MobilePushBridge.autoAccountCurrent(c, row.optString("connectionId"), row.optJSONObject("metadata"))
    /** Reply/read authority: short-lived, so a delayed automatic action cannot replay. */
    private fun valid(c: Context, row: JSONObject) = row.optLong("expires") > now() && policy(c) && account(c, row)
    /** A body tap only navigates (Dart re-verifies the account and the chat), so it
     * stays usable while the notification is plausibly still in the shade. Before,
     * a tap more than 30 minutes after the reply silently opened the last chat. */
    private fun openValid(c: Context, row: JSONObject) =
        maxOf(row.optLong("expires"), row.optLong("openExpires")) > now() && account(c, row)
    private fun opening(row: JSONObject) = row.optString("kind") == "open"
    private fun usable(c: Context, row: JSONObject) = if (opening(row)) openValid(c, row) else valid(c, row)
    private fun lastUse(row: JSONObject) =
        if (row.optString("status") == "issued" || opening(row)) maxOf(row.optLong("expires"), row.optLong("openExpires"))
        else row.optLong("expires")

    fun ticket(c: Context, args: Map<*, *>): Long? = synchronized(MobilePushBridge) {
        val metadata = args["metadata"] as? Map<*, *> ?: return null
        if (!MobilePushBridge.autoAccountCurrent(c, args["connectionId"] as? String ?: return null, JSONObject(metadata))) return null
        MobilePushStore.read(c).optLong("auto_epoch")
    }
    fun post(c: Context, args: Map<*, *>): Boolean = synchronized(MobilePushBridge) {
        val connection = args["connectionId"] as? String ?: return false
        val session = args["sessionId"] as? String ?: return false
        val binding = args["binding"] as? String ?: return false
        val metadata = args["metadata"] as? Map<*, *> ?: return false
        val id = (args["id"] as? Number)?.toInt() ?: return false
        if (id !in 0x10000000..0x1fffffff || !session.matches(Regex("[A-Za-z0-9_.:@-]{1,200}")) ||
            session == "__new__" || binding.isEmpty() || !policy(c) || !carEnabled(c) ||
            !MobilePushBridge.autoAccountCurrent(c, connection, JSONObject(metadata))) return false
        val token = UUID.randomUUID().toString()
        val state = MobilePushStore.read(c)
        if ((args["ticket"] as? Number)?.toLong() != state.optLong("auto_epoch")) return false
        val rows = records(state)
        rows.keys().asSequence().toList().forEach { key ->
            val old = rows.getJSONObject(key)
            if (lastUse(old) <= now() || old.optInt("id") == id) rows.remove(key)
        }
        // Bound sealed storage; expiry/single-use prevent delayed automatic replay.
        while (rows.length() >= 64) rows.remove(rows.keys().next())
        rows.put(token, JSONObject().put("connectionId", connection).put("sessionId", session)
            .put("binding", binding).put("metadata", JSONObject(metadata)).put("id", id)
            .put("expires", now() + 1800).put("openExpires", now() + OPEN_TTL_SECONDS).put("status", "issued"))
        MobilePushStore.write(c, state) // write authority BEFORE exposing PendingIntents
        val mutable = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
        fun action(kind: String, flags: Int) = PendingIntent.getBroadcast(c, 0,
            Intent(c, if (BuildConfig.PLAY_BUILD) PhoneMessageReceiver::class.java else AutoMessageReceiver::class.java)
                .setAction(kind).setData(Uri.parse("ares-auto://action/$token")),
            PendingIntent.FLAG_UPDATE_CURRENT or flags)
        val replyLabel = (args["replyLabel"] as? String) ?: "Reply"
        val readLabel = (args["readLabel"] as? String) ?: "Mark as read"
        val userLabel = (args["userLabel"] as? String) ?: "You"
        val remote = RemoteInput.Builder("reply").setLabel(replyLabel).build()
        val reply = action(REPLY, mutable)
        val read = action(READ, PendingIntent.FLAG_IMMUTABLE)
        val open = PendingIntent.getActivity(c, 0,
            Intent(c, MainActivity::class.java).setAction(OPEN).setData(Uri.parse("ares-auto://action/$token")),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val title = (args["title"] as? String).orEmpty().take(256)
        val body = (args["body"] as? String).orEmpty().take(16000)
        ensureChannel(c, args["channelLabel"] as? String)
        // Car head units truncate a single long message, so split on word
        // boundaries and post the answer as consecutive bubbles instead.
        val chunks = splitForCar(body)
        val assistant = Person.Builder().setName("Ares").setKey("assistant").build()
        val style = NotificationCompat.MessagingStyle(Person.Builder().setName(userLabel).build())
            .setConversationTitle(title).setGroupConversation(false)
        val now = System.currentTimeMillis()
        chunks.forEachIndexed { i, chunk -> style.addMessage(chunk, now + i, assistant) }
        val replyAction = NotificationCompat.Action.Builder(android.R.drawable.ic_btn_speak_now, replyLabel, reply)
            .addRemoteInput(remote).setAllowGeneratedReplies(true).setShowsUserInterface(false)
            .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY).build()
        val readAction = NotificationCompat.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel, readLabel, read)
            .setShowsUserInterface(false).setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_MARK_AS_READ).build()
        val notification = NotificationCompat.Builder(c, CAR_CHANNEL).setSmallIcon(R.drawable.ic_stat_mobile_push)
            .setContentTitle(title).setContentText(chunks.first()).setStyle(style).setContentIntent(open)
            .setCategory(Notification.CATEGORY_MESSAGE).setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setAutoCancel(true).addAction(replyAction).addAction(readAction)
        // Play keeps ordinary phone conversations/actions, never car extensions.
        if (!BuildConfig.PLAY_BUILD) {
            val car = NotificationCompat.CarExtender.UnreadConversation.Builder("Ares")
                .apply { chunks.forEach { addMessage(it) } }
                .setReadPendingIntent(read).setReplyAction(reply, remote).setLatestTimestamp(System.currentTimeMillis()).build()
            notification.extend(NotificationCompat.CarExtender().setUnreadConversation(car))
        }
        manager(c).notify(id, notification.build())
        true
    }

    /**
     * Persistent "Quick chat" entry: tap opens a new chat, reply starts one by voice.
     */
    fun showNewChatEntry(c: Context, args: Map<*, *>): Boolean {
        if (!policy(c)) return false
        val connectionJson = (args["connectionJson"] as? String).orEmpty()
        ensureChannel(c, null)
        val tapIntent = PendingIntent.getActivity(c, 3,
            Intent(c, MainActivity::class.java)
                .setAction("com.hermesagent.hermes_android.action.NEW_CHAT")
                .putExtra("new_chat", true)
                .putExtra("connection_json", connectionJson),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val replyIntent = Intent(c, MainActivity::class.java)
            .setAction("com.hermesagent.hermes_android.action.VOICE_REPLY")
            .putExtra("session_id", "__new__")
            .putExtra("voice_reply", "")
            .putExtra("connection_json", connectionJson)
        val reply = PendingIntent.getActivity(c, 4, replyIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0))
        val remote = RemoteInput.Builder("reply").setLabel("Voice reply").build()
        val replyAction = NotificationCompat.Action.Builder(android.R.drawable.ic_btn_speak_now, "Reply", reply)
            .addRemoteInput(remote).setAllowGeneratedReplies(false).setShowsUserInterface(false)
            .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY).build()
        val title = "Quick chat"
        val body = "Tap or speak to start a new chat"
        val user = Person.Builder().setName("You").setKey("user").build()
        val ares = Person.Builder().setName(title).setKey("hermes").setImportant(true).build()
        val style = NotificationCompat.MessagingStyle(user)
            .setConversationTitle(title)
            .addMessage(NotificationCompat.MessagingStyle.Message(body, System.currentTimeMillis(), ares))
            .setGroupConversation(false)
        val car = NotificationCompat.CarExtender.UnreadConversation.Builder(title)
            .addMessage(body).setReadPendingIntent(tapIntent).setReplyAction(reply, remote)
            .setLatestTimestamp(System.currentTimeMillis()).build()
        manager(c).notify(0x0A11CE, NotificationCompat.Builder(c, CAR_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_mobile_push)
            .setContentTitle(title).setContentText(body).setStyle(style).setContentIntent(tapIntent)
            .setAutoCancel(false).setOngoing(true).setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .addAction(replyAction)
            .extend(NotificationCompat.CarExtender().setUnreadConversation(car)).build())
        return true
    }

    /**
     * Posts an assistant answer as a car-compliant conversation notification
     * without the token round-trip. Used by the headless Android Auto reply
     * path: the reply action opens MainActivity with ACTION_VOICE_REPLY.
     */
    fun postAssistant(c: Context, args: Map<*, *>): Boolean {
        if (!policy(c)) return false
        val session = (args["sessionId"] as? String)?.takeIf { it.isNotEmpty() } ?: return false
        val title = (args["title"] as? String).orEmpty().take(256).ifEmpty { "Ares" }
        val body = (args["body"] as? String).orEmpty().take(16000)
        if (body.isEmpty()) return false
        val id = (session.hashCode() and 0x0fffffff) or 0x10000000
        val replyLabel = (args["replyLabel"] as? String) ?: "Reply"
        val readLabel = (args["readLabel"] as? String) ?: "Mark as read"
        val userLabel = (args["userLabel"] as? String) ?: "You"
        val connectionJson = args["connectionJson"] as? String
        ensureChannel(c, null)
        val remote = RemoteInput.Builder("reply").setLabel(replyLabel).build()
        val replyIntent = Intent(c, MainActivity::class.java)
            .setAction("com.hermesagent.hermes_android.action.VOICE_REPLY")
            .putExtra("session_id", session)
            .putExtra("voice_reply", "")
        if (connectionJson != null) replyIntent.putExtra("connection_json", connectionJson)
        val reply = PendingIntent.getActivity(c, id, replyIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0))
        val open = PendingIntent.getActivity(c, id + 1,
            Intent(c, MainActivity::class.java).putExtra("session_id", session),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val chunks = splitForCar(body)
        val assistantPerson = Person.Builder().setName("Ares").setKey("assistant").build()
        val style = NotificationCompat.MessagingStyle(Person.Builder().setName(userLabel).build())
            .setConversationTitle(title).setGroupConversation(false)
        val baseTime = System.currentTimeMillis()
        chunks.forEachIndexed { i, chunk -> style.addMessage(chunk, baseTime + i, assistantPerson) }
        val replyAction = NotificationCompat.Action.Builder(android.R.drawable.ic_btn_speak_now, replyLabel, reply)
            .addRemoteInput(remote).setAllowGeneratedReplies(true).setShowsUserInterface(false)
            .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY).build()
        val readAction = NotificationCompat.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel, readLabel, open)
            .setShowsUserInterface(false).setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_MARK_AS_READ).build()
        val car = NotificationCompat.CarExtender.UnreadConversation.Builder("Ares")
            .apply { chunks.forEach { addMessage(it) } }
            .setReadPendingIntent(open).setReplyAction(reply, remote).setLatestTimestamp(System.currentTimeMillis()).build()
        // The persistent "Quick chat" entry is superseded once a real answer exists.
        manager(c).cancel(0x0A11CE)
        manager(c).notify(id, NotificationCompat.Builder(c, CAR_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_mobile_push)
            .setContentTitle(title).setContentText(chunks.first()).setStyle(style).setContentIntent(open)
            .setCategory(Notification.CATEGORY_MESSAGE).setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setShowWhen(true).setWhen(System.currentTimeMillis()).setOnlyAlertOnce(false)
            .setAutoCancel(true).addAction(replyAction).addAction(readAction)
            .extend(NotificationCompat.CarExtender().setUnreadConversation(car)).build())
        return true
    }

    /** Splits an answer into car-sized chunks without breaking words. */
    private fun splitForCar(text: String, limit: Int = 350): List<String> {
        val clean = text.replace("\r\n", "\n").trim()
        if (clean.length <= limit) return listOf(clean)
        val out = mutableListOf<String>()
        val current = StringBuilder()
        for (word in clean.split(' ')) {
            if (current.isNotEmpty() && current.length + 1 + word.length > limit) {
                out.add(current.toString())
                current.clear()
            }
            if (current.isNotEmpty()) current.append(' ')
            current.append(word)
        }
        if (current.isNotEmpty()) out.add(current.toString())
        return out.ifEmpty { listOf(clean.take(limit)) }
    }

    fun receive(c: Context, intent: Intent): Unit = synchronized(MobilePushBridge) {
        if (intent.action !in listOf(REPLY, READ, OPEN)) return
        val token = intent.data?.takeIf { it.scheme == "ares-auto" && it.host == "action" }?.lastPathSegment ?: return
        val state = MobilePushStore.read(c)
        val row = records(state).optJSONObject(token) ?: return
        if (row.optString("status") != "issued") return
        if (if (intent.action == OPEN) !openValid(c, row) else !valid(c, row)) return
        val text = if (intent.action == REPLY) RemoteInput.getResultsFromIntent(intent)?.getCharSequence("reply")?.toString() else null
        if (intent.action == REPLY && (text.isNullOrBlank() || text.length > 16000)) return
        row.put("status", "pending").put("kind", when (intent.action) { REPLY -> "reply"; READ -> "read"; else -> "open" })
        if (text != null) row.put("text", text)
        MobilePushStore.write(c, state)
        manager(c).cancel(row.getInt("id"))
        AutoMessagingPlugin.changed()
    }
    fun claim(c: Context): Map<String, Any?>? = synchronized(MobilePushBridge) {
        val state = MobilePushStore.read(c)
        val rows = records(state)
        for (token in rows.keys()) {
            val row = rows.getJSONObject(token)
            if (row.optString("status") != "pending" || !usable(c, row)) continue
            val result = mapOf("token" to token, "connectionId" to row.getString("connectionId"),
                "sessionId" to row.getString("sessionId"), "binding" to row.getString("binding"),
                "kind" to row.getString("kind"), "text" to row.optString("text"))
            // Lost acknowledgement is intentionally not retried: delivery is uncertain.
            row.put("status", "claimed").remove("text")
            MobilePushStore.write(c, state)
            return result
        }
        null
    }
    fun current(c: Context, token: String): Boolean = synchronized(MobilePushBridge) {
        val row = records(MobilePushStore.read(c)).optJSONObject(token) ?: return false
        row.optString("status") == "claimed" && usable(c, row)
    }
    fun cancel(c: Context, id: Int): Unit = synchronized(MobilePushBridge) {
        val state = MobilePushStore.read(c); val rows = records(state)
        // Invalidate outstanding post tickets before cleanup, even if this ID
        // has not reached notify() yet. Existing sibling records remain valid.
        state.put("auto_epoch", state.optLong("auto_epoch") + 1)
        // A body tap the user already made is not outstanding notification
        // authority: the posted record is gone and only the open waits for
        // Dart. Cleaning up this ID (NextGen clears its reply notifications as
        // the app resumes, i.e. right after the tap) must not revoke it, or
        // the app comes forward on the last-open chat. Account mutations,
        // expiry and cancelAll still invalidate it.
        rows.keys().asSequence().toList().forEach { key ->
            val row = rows.getJSONObject(key)
            if (row.optInt("id") == id && !tappedOpen(row)) rows.remove(key)
        }
        MobilePushStore.write(c, state)
        manager(c).cancel(id)
    }
    private fun tappedOpen(row: JSONObject) = row.optString("kind") == "open" &&
        row.optString("status") in setOf("pending", "claimed")
    fun finish(c: Context, token: String) = synchronized(MobilePushBridge) {
        val state = MobilePushStore.read(c); records(state).remove(token); MobilePushStore.write(c, state)
    }
    fun invalidate(c: Context, ids: Set<String>? = null) = synchronized(MobilePushBridge) {
        val state = MobilePushStore.read(c); val rows = records(state)
        state.put("auto_epoch", state.optLong("auto_epoch") + 1)
        val cancelled = mutableListOf<Int>()
        rows.keys().asSequence().toList().forEach { key ->
            val row = rows.getJSONObject(key)
            if (ids == null || row.optString("connectionId") in ids) { cancelled.add(row.optInt("id")); rows.remove(key) }
        }
        MobilePushStore.write(c, state) // durable revocation before fallible display cleanup
        cancelled.forEach { manager(c).cancel(it) }
    }
}

/** Play-only phone component; identical sealed reply/read validation.
 * Never launches the UI or starts a Flutter isolate. A sealed pending action waits
 * for ordinary foreground startup, subject to the same expiry/revocation checks. */
class PhoneMessageReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) { runCatching { HermesAutoNotifications.receive(context, intent) } }
}

class AutoMessageReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) { runCatching { HermesAutoNotifications.receive(context, intent) } }
}
