package local.continuity

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.SystemClock
import android.text.format.Formatter
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.UUID

internal const val OPEN_TRANSFERS = "local.continuity.OPEN_TRANSFERS"

internal class NotificationThrottle {
    private var last: Long? = null

    fun shouldPost(now: Long, finishing: Boolean): Boolean {
        if (!finishing && last?.let { now - it < 650 } == true) return false
        last = now
        return true
    }

    fun reset() { last = null }
}

// Owned by the application model, so transfers keep reporting when the activity is closed.
internal class TransferNotifications(private val app: Context) {
    private val manager = app.getSystemService(NotificationManager::class.java)
    private val open = PendingIntent.getActivity(app, 42,
        Intent(app, MainActivity::class.java).setAction(OPEN_TRANSFERS)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    private val channel = "continuity-transfers"
    var enabled by mutableStateOf(false)
        private set

    val upload = Direction(true)
    val download = Direction(false)

    init {
        manager.createNotificationChannel(NotificationChannel(channel, "File transfers",
            NotificationManager.IMPORTANCE_LOW).apply {
            description = "Live progress, completion and failed transfers"
            setShowBadge(false)
        })
        // A killed process cannot resume a partial transfer.
        clear(ongoingOnly = true)
        refresh()
    }

    fun refresh() {
        enabled = manager.areNotificationsEnabled() &&
            manager.getNotificationChannel(channel)?.importance != NotificationManager.IMPORTANCE_NONE
        if (enabled) {
            upload.repost()
            download.repost()
        }
    }

    fun clear(ongoingOnly: Boolean = false) {
        upload.reset()
        download.reset()
        runCatching {
            manager.activeNotifications.filter {
                it.notification.channelId == channel && (!ongoingOnly || it.isOngoing)
            }.forEach { manager.cancel(it.tag, it.id) }
        }
    }

    fun interrupted() {
        upload.interrupt()
        download.interrupt()
    }

    inner class Direction(private val sending: Boolean) {
        private val throttle = NotificationThrottle()
        private var latest: PhoneConnection.Progress? = null
        private var tag = UUID.randomUUID().toString()

        fun reset() {
            latest = null
            throttle.reset()
            tag = UUID.randomUUID().toString()
        }

        fun repost() {
            throttle.reset()
            latest?.let { progress(it) }
        }

        fun progress(value: PhoneConnection.Progress) {
            latest = value
            if (!enabled || !throttle.shouldPost(SystemClock.elapsedRealtime(), value.finishing)) return
            val percent = value.fraction?.let { (it * 100).toInt().coerceIn(0, 100) }
            val title = when {
                value.finishing -> "Waiting for Mac to save"
                sending -> "Sending to Mac"
                else -> "Receiving from Mac"
            }
            val bytes = Formatter.formatShortFileSize(app, value.bytes)
            val amount = value.total?.let { "$bytes of ${Formatter.formatShortFileSize(app, it)}" } ?: bytes
            val speed = value.bytesPerSecond?.takeIf { it > 0 && !value.finishing }
                ?.let { " · ${Formatter.formatShortFileSize(app, it.toLong())}/s" }.orEmpty()
            post {
                setSmallIcon(if (sending) android.R.drawable.stat_sys_upload else android.R.drawable.stat_sys_download)
                setContentTitle(value.name ?: title)
                setSubText(if (percent != null && !value.finishing) "$title · $percent%" else title)
                setContentText(amount + speed)
                setCategory(Notification.CATEGORY_PROGRESS)
                setProgress(100, percent ?: 0, percent == null || value.finishing)
                setOngoing(true)
                setShowWhen(false)
            }
        }

        fun interrupt() {
            if (latest != null) finish("Transfer interrupted")
        }

        fun finish(title: String, detail: String? = null, success: Boolean = false) {
            if (enabled) post {
                setSmallIcon(when {
                    !success -> android.R.drawable.stat_notify_error
                    sending -> android.R.drawable.stat_sys_upload_done
                    else -> android.R.drawable.stat_sys_download_done
                })
                setContentTitle(title)
                setContentText(detail ?: latest?.name ?: "Tap to view transfers")
                setAutoCancel(true)
            }
            reset()
        }

        private fun post(configure: Notification.Builder.() -> Unit) {
            // Notification permission can change while a file is in flight.
            if (app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
            try {
                val notification = Notification.Builder(app, channel)
                    .setContentIntent(open)
                    .setOnlyAlertOnce(true)
                    .setVisibility(Notification.VISIBILITY_PRIVATE)
                    .apply(configure)
                    .build()
                manager.notify(tag, 2042, notification)
            } catch (_: SecurityException) {
                enabled = false
            }
        }
    }
}
