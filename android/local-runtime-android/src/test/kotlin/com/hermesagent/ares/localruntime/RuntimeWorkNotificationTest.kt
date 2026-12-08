package com.hermesagent.ares.localruntime

import android.app.Notification
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.pm.ServiceInfo
import org.robolectric.RuntimeEnvironment
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class RuntimeWorkNotificationTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    @Test
    fun persistentNotificationSaysHermesIsWorkingAndIsOngoing() {
        val n = RuntimeWorkNotification.build(context, "Cloud reply in progress")
        assertEquals("Hermes is working", n.extras.getCharSequence(Notification.EXTRA_TITLE).toString())
        assertEquals("Cloud reply in progress", n.extras.getCharSequence(Notification.EXTRA_TEXT).toString())
        assertTrue((n.flags and Notification.FLAG_ONGOING_EVENT) != 0)
        assertEquals(RuntimeWorkNotification.CHANNEL_ID, n.channelId)
        val nm = context.getSystemService(NotificationManager::class.java)
        val channel = nm.getNotificationChannel(RuntimeWorkNotification.CHANNEL_ID)
        assertNotNull("channel created before posting", channel)
        assertEquals(NotificationManager.IMPORTANCE_LOW, channel.importance)
    }

    @Test
    fun serviceIsDeclaredAsSpecialUseForegroundServiceInPrivateProcess() {
        val info = context.packageManager.getServiceInfo(
            ComponentName(context, LocalRuntimeService::class.java), 0,
        )
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE, info.foregroundServiceType)
        assertTrue(info.processName.endsWith(":local_hermes"))
        assertTrue(!info.exported)
    }
}
