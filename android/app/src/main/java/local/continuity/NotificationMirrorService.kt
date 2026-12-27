package local.continuity

import android.app.KeyguardManager
import android.app.Notification
import android.app.Person
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.LauncherApps
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Bundle
import android.os.Parcelable
import android.util.LruCache
import java.io.ByteArrayOutputStream
import java.util.Base64
import android.os.Process
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.telecom.TelecomManager
import java.security.MessageDigest

internal enum class PreviewMode { SKIP, PUBLIC_ONLY, FULL }

internal fun previewMode(visibility: Int, locked: Boolean, showLockedPreviews: Boolean): PreviewMode =
    when {
        visibility == Notification.VISIBILITY_SECRET -> PreviewMode.SKIP
        !locked || visibility == Notification.VISIBILITY_PUBLIC -> PreviewMode.FULL
        visibility == Notification.VISIBILITY_PRIVATE && showLockedPreviews -> PreviewMode.FULL
        else -> PreviewMode.PUBLIC_ONLY
    }

class NotificationMirrorService : NotificationListenerService() {
    private val icons = LruCache<String, String>(64)
    private val phone get() = (application as ContinuityApplication).phone
    private val redactedCalls = LruCache<String, Boolean>(16)
    private val missedCallPattern = Regex("""(?:\d+\s+)?missed calls?[.!]?""", RegexOption.IGNORE_CASE)
    private var observingUnlock = false
    private val unlockReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action != Intent.ACTION_USER_PRESENT || !phone.canMirrorNotifications ||
                getSystemService(KeyguardManager::class.java).isDeviceLocked) return
            val pending = redactedCalls.snapshot().keys
            redactedCalls.evictAll()
            if (pending.isEmpty()) return
            runCatching { activeNotifications }.getOrNull().orEmpty()
                .filter { it.key in pending }
                .forEach(::onNotificationPosted)
        }
    }

    override fun onListenerConnected() {
        phone.notificationListenerChanged(true)
        if (!observingUnlock) {
            registerReceiver(unlockReceiver, IntentFilter(Intent.ACTION_USER_PRESENT), Context.RECEIVER_NOT_EXPORTED)
            observingUnlock = true
        }
    }

    override fun onListenerDisconnected() {
        phone.notificationListenerChanged(false)
    }

    override fun onDestroy() {
        if (observingUnlock) unregisterReceiver(unlockReceiver)
        phone.notificationListenerChanged(false)
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        if (!phone.canMirrorNotifications || sbn.packageName == packageName || sbn.user != Process.myUserHandle()) return
        val posted = sbn.notification
        if (sbn.isOngoing || posted.flags and Notification.FLAG_GROUP_SUMMARY != 0) return

        val locked = getSystemService(KeyguardManager::class.java).isDeviceLocked
        val mode = previewMode(posted.visibility, locked, phone.showLockedPreviews)
        val visible = when (mode) {
            PreviewMode.SKIP -> return
            PreviewMode.PUBLIC_ONLY -> posted.publicVersion
            PreviewMode.FULL -> posted
        }
        val extras = visible?.extras
        val message = extras?.getParcelableArray(Notification.EXTRA_MESSAGES, Parcelable::class.java)?.let { messages ->
            runCatching { Notification.MessagingStyle.Message.getMessagesFromBundleArray(messages) }
                .getOrNull()?.lastOrNull()
        }
        val messageText = message?.text.notificationText(2_048)
        val sender = message?.senderPerson?.name.notificationText(640)
        val conversation = extras?.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE).notificationText(640)
        var title = (if (messageText != null) conversation ?: sender else null)
            ?: extras?.getCharSequence(Notification.EXTRA_TITLE).notificationText(640)
        var body = when {
            messageText != null && conversation != null && sender != null && conversation != sender ->
                "$sender: $messageText".notificationText(2_048)
            messageText != null -> messageText
            else -> extras?.getCharSequence(Notification.EXTRA_BIG_TEXT).notificationText(2_048)
                ?: extras?.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)?.joinToString("\n").notificationText(2_048)
                ?: extras?.getCharSequence(Notification.EXTRA_TEXT).notificationText(2_048)
        }
        val appLabel = runCatching {
            packageManager.getApplicationLabel(packageManager.getApplicationInfo(sbn.packageName, 0))
        }.getOrNull().plainText(64)?.replace('\n', ' ')?.replace('\t', ' ')
            ?.takeIf(Wire::validDeviceName) ?: sbn.packageName
        val status = listOf(body, title).firstOrNull { it != null && missedCallLabel(it) }
        val missedCall = posted.category == Notification.CATEGORY_MISSED_CALL ||
            (status != null && isPhoneNotification(sbn.packageName))
        if (missedCall) {
            if (mode == PreviewMode.PUBLIC_ONLY) redactedCalls.put(sbn.key, true)
            else redactedCalls.remove(sbn.key)
            val caller = missedCaller(extras, appLabel, title, body)
            if (caller != null) {
                title = caller
                body = status?.takeUnless { it.equals(caller, ignoreCase = true) }
                    ?: body?.takeUnless { it.equals(caller, ignoreCase = true) || it.equals(appLabel, ignoreCase = true) }
                    ?: "Missed call"
            }
        }
        val key = Wire.hex(MessageDigest.getInstance("SHA-256").digest(sbn.key.toByteArray())).take(32)
        phone.mirrorNotification(Wire.MirroredNotification(
            id = key,
            app = appLabel,
            title = title,
            body = body,
            icon = appIcon(sbn)
        ))
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        redactedCalls.remove(sbn.key)
    }

    private fun isPhoneNotification(source: String): Boolean =
        source in setOf("com.android.server.telecom", "com.samsung.android.dialer", "com.samsung.android.incallui",
            "com.android.dialer", "com.google.android.dialer") ||
            source == runCatching { getSystemService(TelecomManager::class.java)?.defaultDialerPackage }.getOrNull()

    private fun missedCaller(extras: Bundle?, app: String, title: String?, body: String?): String? {
        if (extras == null) return null
        fun specific(value: CharSequence?) = value.notificationText(640)?.takeUnless {
            it.equals(app, ignoreCase = true) || it.equals("Phone", ignoreCase = true) || missedCallLabel(it)
        }
        val person = runCatching {
            extras.getParcelable(Notification.EXTRA_CALL_PERSON, Person::class.java)
                ?: extras.getParcelableArrayList(Notification.EXTRA_PEOPLE_LIST, Person::class.java)?.singleOrNull()
        }.getOrNull()
        val number = person?.uri?.let(Uri::parse)?.takeIf { it.scheme.equals("tel", ignoreCase = true) }
            ?.schemeSpecificPart
        return specific(person?.name) ?: specific(title) ?: specific(number)
            ?: specific(extras.getCharSequence(Notification.EXTRA_TITLE_BIG))
            ?: specific(extras.getCharSequence(Notification.EXTRA_TEXT))
            ?: specific(body)
    }

    private fun missedCallLabel(value: String): Boolean = missedCallPattern.matches(value)

    private fun appIcon(sbn: StatusBarNotification): String? {
        val name = sbn.packageName
        val style = resources.configuration.uiMode
        val cacheKey = "$name:$style"
        icons.get(cacheKey)?.let { return it }

        // Ask Android for the launcher artwork rather than using the notification's status-bar glyph.
        val drawable = runCatching {
            getSystemService(LauncherApps::class.java)?.getActivityList(name, sbn.user)?.firstOrNull()?.getBadgedIcon(0)
        }.getOrNull() ?: runCatching { packageManager.getApplicationIcon(name) }.getOrNull()
            ?: return null
        return runCatching {
            val size = 48
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val output = ByteArrayOutputStream()
            drawable.setBounds(0, 0, size, size)
            drawable.draw(Canvas(bitmap))
            if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, output) || output.size() > Wire.notificationIconLimit) {
                null
            } else {
                Base64.getEncoder().encodeToString(output.toByteArray()).also { icons.put(cacheKey, it) }
            }
        }.getOrNull()
    }

    private fun CharSequence?.plainText(limit: Int): String? {
        val value = this?.take(limit)?.filter { !it.isISOControl() || it == '\n' || it == '\t' } ?: return null
        val complete = if (value.lastOrNull()?.isHighSurrogate() == true) value.dropLast(1) else value
        return complete.toString().trim().takeIf { it.isNotEmpty() }
    }

    private fun CharSequence?.notificationText(byteLimit: Int): String? {
        val value = plainText(byteLimit) ?: return null
        val bytes = value.toByteArray(Charsets.UTF_8)
        if (bytes.size <= byteLimit) return value

        // Back up to a UTF-8 character boundary so the existing wire limit still applies.
        var end = byteLimit
        while ((bytes[end].toInt() and 0xC0) == 0x80) end--
        return String(bytes, 0, end, Charsets.UTF_8).trimEnd().takeIf { it.isNotEmpty() }
    }
}
