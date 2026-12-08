package com.hermesagent.ares.phoneuse

import android.service.notification.NotificationListenerService

/**
 * Optional, opt-in notification reader. The user grants "Notification access"
 * to Ares in Android settings; nothing is buffered or persisted — the bridge
 * reads `activeNotifications` on demand when the agent calls
 * phone_notifications_read (and only if the notifications category is on).
 * Runs in `:local_hermes`, next to the bridge.
 */
class PhoneNotificationListener : NotificationListenerService() {
    companion object {
        @Volatile
        var instance: PhoneNotificationListener? = null
            private set
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
        PhoneUseBridge.attach(applicationContext)
    }

    override fun onListenerDisconnected() {
        instance = null
        super.onListenerDisconnected()
    }

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }
}
