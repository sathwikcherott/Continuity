package local.continuity

import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder

class ContinuityApplication : Application() {
    internal val phone by lazy { PhoneModel(this) }
}

class ClipboardLinkService : Service() {
    private val phone get() = (application as ContinuityApplication).phone

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == stopAction) {
            phone.setClipboardEnabled(false)
        }
        return try {
            startForeground(notificationId, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            phone.refreshLinkNotification = {
                startForeground(notificationId, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            }
            val enabled = phone.paired
            phone.linkServiceChanged(enabled)
            if (enabled) {
                START_STICKY
            } else {
                stopSelf()
                START_NOT_STICKY
            }
        } catch (_: RuntimeException) {
            phone.linkServiceFailed()
            stopSelf()
            START_NOT_STICKY
        }
    }

    override fun onDestroy() {
        phone.refreshLinkNotification = null
        phone.linkServiceChanged(false)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun notification(): Notification {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(channelId, "Mac connection", NotificationManager.IMPORTANCE_LOW)
        )
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 1, Intent(this, javaClass).setAction(stopAction),
            PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, channelId)
            .setSmallIcon(android.R.drawable.ic_menu_share)
            .setContentTitle("Continuity")
            .setContentText("Keeping your paired Mac connection available")
            .setContentIntent(open)
            .setOngoing(true)
            .apply {
                if (phone.clipboardRequested) {
                    addAction(Notification.Action.Builder(null, "Turn off clipboard sharing", stop).build())
                }
            }
            .build()
    }

    private companion object {
        const val channelId = "continuity-link"
        const val notificationId = 2041
        const val stopAction = "local.continuity.STOP_CLIPBOARD"
    }
}
