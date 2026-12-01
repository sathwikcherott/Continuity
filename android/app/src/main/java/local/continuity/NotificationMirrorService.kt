package local.continuity

import android.app.KeyguardManager
import android.app.Notification
import android.os.Process
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import java.security.MessageDigest

class NotificationMirrorService : NotificationListenerService() {
    private val phone get() = (application as ContinuityApplication).phone

    override fun onListenerConnected() {
        phone.notificationListenerChanged(true)
    }

    override fun onListenerDisconnected() {
        phone.notificationListenerChanged(false)
    }

    override fun onDestroy() {
        phone.notificationListenerChanged(false)
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        if (!phone.canMirrorNotifications || sbn.packageName == packageName || sbn.user != Process.myUserHandle()) return
        val posted = sbn.notification
        if (sbn.isOngoing || posted.flags and Notification.FLAG_GROUP_SUMMARY != 0 ||
            posted.visibility == Notification.VISIBILITY_SECRET) return

        val locked = getSystemService(KeyguardManager::class.java).isDeviceLocked
        val visible = if (locked && posted.visibility != Notification.VISIBILITY_PUBLIC) posted.publicVersion else posted
        val extras = visible?.extras
        val appLabel = runCatching {
            packageManager.getApplicationLabel(packageManager.getApplicationInfo(sbn.packageName, 0))
        }.getOrNull().plainText(64)?.replace('\n', ' ')?.replace('\t', ' ')
            ?.takeIf(Wire::validDeviceName) ?: sbn.packageName
        val key = Wire.hex(MessageDigest.getInstance("SHA-256").digest(sbn.key.toByteArray())).take(32)
        phone.mirrorNotification(Wire.MirroredNotification(
            id = key,
            app = appLabel,
            title = extras?.getCharSequence(Notification.EXTRA_TITLE).plainText(160),
            body = (extras?.getCharSequence(Notification.EXTRA_BIG_TEXT)
                ?: extras?.getCharSequence(Notification.EXTRA_TEXT)).plainText(512)
        ))
    }

    private fun CharSequence?.plainText(limit: Int): String? {
        val value = this?.take(limit)?.filter { !it.isISOControl() || it == '\n' || it == '\t' } ?: return null
        val complete = if (value.lastOrNull()?.isHighSurrogate() == true) value.dropLast(1) else value
        return complete.toString().trim().takeIf { it.isNotEmpty() }
    }
}
