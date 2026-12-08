package com.hermesagent.ares.localruntime

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.os.Build

/** Persistent "Hermes is working" notification for the runtime foreground service. */
object RuntimeWorkNotification {
    const val CHANNEL_ID = "hermes_runtime_work"
    const val NOTIFICATION_ID = 0x4845
    const val TITLE = "Hermes is working"

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Hermes background work", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shown while on-device Hermes finishes cloud replies, scheduled jobs or tasks in the background."
                setShowBadge(false)
            },
        )
    }

    @Suppress("DEPRECATION")
    fun build(context: Context, text: String): Notification {
        ensureChannel(context)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            Notification.Builder(context)
        }
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        if (launch != null) {
            builder.setContentIntent(
                PendingIntent.getActivity(
                    context, 0, launch,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
        }
        return builder
            .setSmallIcon(R.drawable.ic_stat_ares_runtime)
            .setContentTitle(TITLE)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .build()
    }
}
