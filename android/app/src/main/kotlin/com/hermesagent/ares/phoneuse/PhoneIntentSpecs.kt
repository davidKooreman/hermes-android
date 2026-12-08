package com.hermesagent.ares.phoneuse

import java.net.URLEncoder

/**
 * Pure intent descriptions for the integration tools. Each one leaves the
 * final decision to the user, in another app's UI:
 * - SMS/calls are composer/dialer DRAFTS (ACTION_SENDTO / ACTION_DIAL). There is
 *   no SmsManager, ACTION_CALL, or SEND_SMS/CALL_PHONE permission anywhere.
 * - Calendar events use ACTION_INSERT, so the Calendar app asks the user to save.
 * - Alarms/timers always show the Clock UI (SKIP_UI=false).
 * Literal action strings keep this JVM-testable without android.jar.
 */
object PhoneIntentSpecs {
    const val ACTION_SENDTO = "android.intent.action.SENDTO"
    const val ACTION_DIAL = "android.intent.action.DIAL"
    const val ACTION_INSERT = "android.intent.action.INSERT"
    const val ACTION_VIEW = "android.intent.action.VIEW"
    const val ACTION_SET_ALARM = "android.intent.action.SET_ALARM"
    const val ACTION_SET_TIMER = "android.intent.action.SET_TIMER"
    const val ACTION_SHOW_ALARMS = "android.intent.action.SHOW_ALARMS"
    const val CALENDAR_EVENTS_URI = "content://com.android.calendar/events"

    private const val EXTRA_HOUR = "android.intent.extra.alarm.HOUR"
    private const val EXTRA_MINUTES = "android.intent.extra.alarm.MINUTES"
    private const val EXTRA_MESSAGE = "android.intent.extra.alarm.MESSAGE"
    private const val EXTRA_LENGTH = "android.intent.extra.alarm.LENGTH"
    private const val EXTRA_SKIP_UI = "android.intent.extra.alarm.SKIP_UI"

    private val PHONE_CHARS = Regex("^[0-9+() .\\-]{1,40}$")

    /** Digits plus formatting only: no USSD (*, #), separators or text. */
    fun isValidNumber(number: String?): Boolean = number != null && PHONE_CHARS.matches(number) && number.any { it.isDigit() }

    private fun enc(s: String): String = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

    fun smsDraft(to: String?, body: String?): IntentSpec {
        val extras = mutableMapOf<String, Any?>()
        if (!body.isNullOrEmpty()) extras["sms_body"] = body
        return IntentSpec(ACTION_SENDTO, data = "smsto:" + enc(to?.trim().orEmpty()), extras = extras)
    }

    fun callDraft(number: String): IntentSpec = IntentSpec(ACTION_DIAL, data = "tel:" + enc(number.trim()))

    fun calendarInsert(title: String, beginMs: Long, endMs: Long, allDay: Boolean, location: String?, description: String?): IntentSpec {
        val extras = mutableMapOf<String, Any?>("title" to title, "beginTime" to beginMs, "endTime" to endMs, "allDay" to allDay)
        if (!location.isNullOrBlank()) extras["eventLocation"] = location
        if (!description.isNullOrBlank()) extras["description"] = description
        return IntentSpec(ACTION_INSERT, data = CALENDAR_EVENTS_URI, extras = extras)
    }

    fun setAlarm(hour: Int, minute: Int, message: String?): IntentSpec {
        val extras = mutableMapOf<String, Any?>(EXTRA_HOUR to hour, EXTRA_MINUTES to minute, EXTRA_SKIP_UI to false)
        if (!message.isNullOrBlank()) extras[EXTRA_MESSAGE] = message
        return IntentSpec(ACTION_SET_ALARM, extras = extras)
    }

    fun setTimer(seconds: Int, message: String?): IntentSpec {
        val extras = mutableMapOf<String, Any?>(EXTRA_LENGTH to seconds, EXTRA_SKIP_UI to false)
        if (!message.isNullOrBlank()) extras[EXTRA_MESSAGE] = message
        return IntentSpec(ACTION_SET_TIMER, extras = extras)
    }

    fun showAlarms(): IntentSpec = IntentSpec(ACTION_SHOW_ALARMS)

    /** Only plain http(s) URLs; intent:, javascript:, file:, content:, tel: etc. return null. */
    fun viewUrl(url: String): IntentSpec? {
        val trimmed = url.trim()
        val scheme = trimmed.substringBefore(':', "").lowercase()
        if (scheme != "http" && scheme != "https") return null
        if (!trimmed.substring(scheme.length).startsWith("://") || trimmed.length <= scheme.length + 3) return null
        if (trimmed.any { it.isWhitespace() || it.code < 0x20 }) return null
        return IntentSpec(ACTION_VIEW, data = trimmed, categories = setOf("android.intent.category.BROWSABLE"))
    }
}
