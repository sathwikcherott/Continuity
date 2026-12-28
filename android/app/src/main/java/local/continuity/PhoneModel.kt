package local.continuity

import android.app.Application
import android.app.NotificationManager
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Intent
import android.os.PersistableBundle
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal data class TransferRecord(val name: String, val sent: Boolean, val completedAt: Long, val uri: Uri? = null)
internal data class ChatMessage(val id: String, val text: String, val outgoing: Boolean, val time: Long)
private const val ChatHistoryLimit = 200

internal class PhoneModel(private val app: Application) {
    private val prefs = app.getSharedPreferences("continuity-trust", Application.MODE_PRIVATE)
    val transfers = TransferNotifications(app)
    val updates = SelfUpdate(app)
    private val link = PhoneConnection(app)
    private val trustLock = Any()
    private var run: PhoneConnection.Run? = null
    private var generation = 0
    private val peerKey = "macPinV1"
    private val macNameKey = "macNameV1"
    private val routeKey = "macRouteV1"
    private val revisionKey = "clipboardRevisionV1"
    private var clipboardRevision = prefs.getLong(revisionKey, 0)
    private val clipboardSetting get() = ClipboardSetting(clipboardRequested, clipboardRevision)
    private val clipboardKey = "receiveMacClipboardV1"
    private val autoSendClipboardKey = "autoSendPhoneClipboardV1"
    private var clipboardFocus = false
    private var lastClipboardTimestamp = 0L
    var autoSendClipboard by mutableStateOf(prefs.getBoolean(autoSendClipboardKey, false))
        private set
    private val darkThemeKey = "darkThemeV1"
    private val transferHistoryKey = "transferHistoryV1"
    private val chatHistoryKey = "chatHistoryV1"
    private val lockedPreviewsKey = "lockedNotificationPreviewsV1"
    var showLockedPreviews by mutableStateOf(prefs.getBoolean(lockedPreviewsKey, false))
        private set
    private val notificationsKey = "notificationMirrorV1"
    var refreshLinkNotification: (() -> Unit)? = null
    private var linkServiceActive = false
    private var linkServiceStarting = false
    private var notificationListenerActive by mutableStateOf(false)

    var notificationsRequested by mutableStateOf(prefs.getBoolean(notificationsKey, false))
        private set
    var notificationAccess by mutableStateOf(false)
        private set
    var notificationsSupported by mutableStateOf(false)
        private set
    val canMirrorNotifications: Boolean
        get() = connected && notificationsRequested && notificationAccess && notificationListenerActive && notificationsSupported

    var clipboardRequested by mutableStateOf(prefs.getBoolean(clipboardKey, false))
        private set
    var clipboardError by mutableStateOf<String?>(null)
        private set
    var clipboardSendStatus by mutableStateOf<String?>(null)
        private set
    var sendingClipboard by mutableStateOf(false)
        private set
    private var clipboardUploadSupported = false
    private var selectedTextFeedback: ((String) -> Unit)? = null
    var darkTheme by mutableStateOf(prefs.getBoolean(darkThemeKey, true))
        private set

    var paired by mutableStateOf(false)
        private set
    var macName by mutableStateOf(prefs.getString(macNameKey, null))
        private set
    var connected by mutableStateOf(false)
        private set
    var pairing by mutableStateOf(false)
        private set
    var status by mutableStateOf("Pair with your Mac")
        private set
    var chatMessages by mutableStateOf(loadChat())
        private set
    var draft by mutableStateOf("")
    var pendingSmsDraft by mutableStateOf<SmsDraft?>(null)
        private set

    fun dismissSmsDraft() { pendingSmsDraft = null }

    var pairingCode by mutableStateOf("")
    var manualMacAddress by mutableStateOf(prefs.getString(routeKey, "") ?: "")
    var fileLimit by mutableStateOf<Long?>(null)
        private set
    val filesAvailable get() = fileLimit != null
    var sendingFile by mutableStateOf(false)
        private set
    var fileStatus by mutableStateOf<String?>(null)
        private set
    var receiveFileError by mutableStateOf<String?>(null)
        private set
    var receivedFile by mutableStateOf<String?>(null)
        private set
    var sharedFile by mutableStateOf<Uri?>(null)
        private set
    var sendProgress by mutableStateOf<PhoneConnection.Progress?>(null)
        private set
    var receiveProgress by mutableStateOf<PhoneConnection.Progress?>(null)
        private set
    var recentTransfers by mutableStateOf(loadTransferHistory())
        private set
    private var cancelAvailable by mutableStateOf(false)
    private var cancelling by mutableStateOf(false)
    private var outgoing: PhoneConnection.OutgoingFile? = null
    private var outgoingName: String? = null
    private var requestedSend = false
    val canCancelFile get() = sendingFile && !requestedSend && cancelAvailable && !cancelling && sendProgress?.finishing != true

    init {
        prefs.getString(peerKey, null)?.let {
            if (runCatching { Wire.pinBytes(it) }.isSuccess) {
                paired = true
                connect(it, route = prefs.getString(routeKey, null)?.let { value -> Wire.Route.parse(value) })
            }
        }
    }

    fun pair(input: String) {
        if (paired) return
        val offer = Wire.Offer.parse(input)
        if (offer == null) {
            status = "This is not a Continuity v1 pairing code."
            return
        }
        pairingCode = ""
        pairing = true
        connect(offer.pin, offer.token, offer.route)
    }

    fun forget() {
        transfers.clear()
        updates.configure(false)
        enableFiles(app, false)
        setDirectSmsEnabled(app, false)
        setAutoSendClipboardEnabled(false)
        applyClipboardSetting(ClipboardSetting(false, 0))
        finishSelectedTextCopy("The Mac pairing was removed.")
        updateLockedPreviews(false)
        setNotificationsEnabled(false)
        val removed = synchronized(trustLock) {
            generation++
            prefs.edit().remove(peerKey).remove(routeKey).remove(macNameKey).remove(chatHistoryKey).commit()
        }
        run?.stop()
        run = null
        connected = false
        sendingClipboard = false
        clipboardUploadSupported = false
        paired = !removed && prefs.contains(peerKey)
        if (!paired) {
            macName = null
            app.stopService(Intent(app, ClipboardLinkService::class.java))
        }
        pairing = false
        if (!paired) {
            chatMessages = emptyList()
            draft = ""
        }
        receivedFile = null
        receiveFileError = null
        fileStatus = null
        fileLimit = null
        sendingFile = false
        outgoing = null
        sendProgress = null
        receiveProgress = null
        cancelAvailable = false
        cancelling = false
        sharedFile = null
        pendingSmsDraft = null
        manualMacAddress = ""
        status = if (paired) "Could not remove saved pairing. Try again." else "Pair with your Mac"
        ClipboardTileService.refresh(app)
    }

    fun refreshNotificationAccess() {
        notificationAccess = app.getSystemService(NotificationManager::class.java)
            .isNotificationListenerAccessGranted(ComponentName(app, NotificationMirrorService::class.java))
        updateNotificationLink()
    }

    fun setNotificationsEnabled(enabled: Boolean) {
        if (enabled && !paired) return
        notificationsRequested = enabled
        prefs.edit().putBoolean(notificationsKey, enabled).apply()
        refreshNotificationAccess()
    }

    fun updateLockedPreviews(enabled: Boolean) {
        if (enabled && (!paired || !notificationsRequested)) return
        showLockedPreviews = enabled
        prefs.edit().putBoolean(lockedPreviewsKey, enabled).apply()
        if (!enabled) run?.notificationOutbound?.clear()
    }

    fun notificationListenerChanged(active: Boolean) {
        notificationListenerActive = active
        refreshNotificationAccess()
    }

    fun mirrorNotification(item: Wire.MirroredNotification) {
        if (!canMirrorNotifications || !item.valid()) return
        val queue = run?.notificationOutbound ?: return
        if (!queue.offer(item)) {
            queue.poll()
            queue.offer(item)
        }
    }

    private fun updateNotificationLink() {
        val current = run ?: return
        current.mirrorNotifications = canMirrorNotifications
        if (!current.mirrorNotifications) current.notificationOutbound.clear()
    }

    fun setClipboardEnabled(enabled: Boolean) {
        if (enabled && !paired) return
        if (enabled != clipboardRequested) applyClipboardSetting(ClipboardSetting(enabled, clipboardRevision + 1))
    }

    private fun applyClipboardSetting(setting: ClipboardSetting) {
        val enabled = setting.enabled
        clipboardRevision = setting.revision
        clipboardRequested = enabled
        run?.clipboardSetting = setting
        refreshLinkNotification?.invoke()
        clipboardError = null
        prefs.edit().putBoolean(clipboardKey, enabled).putLong(revisionKey, clipboardRevision).apply()
        if (enabled) {
            lastClipboardTimestamp = System.currentTimeMillis()
            run?.receiveClipboard = linkServiceActive
            ensureLinkService()
        } else {
            run?.receiveClipboard = false
            run?.clipboardOutbound?.clear()
            if (sendingClipboard) {
                sendingClipboard = false
                finishSelectedTextCopy("Clipboard sharing was turned off.")
            }
            clipboardSendStatus = null
        }
        ClipboardTileService.refresh(app)
    }

    fun setDarkThemeEnabled(enabled: Boolean) {
        darkTheme = enabled
        prefs.edit().putBoolean(darkThemeKey, enabled).apply()
    }

    fun ensureLinkService() {
        if (!paired || linkServiceActive || linkServiceStarting) return
        linkServiceStarting = true
        try {
            app.startForegroundService(Intent(app, ClipboardLinkService::class.java))
        } catch (_: android.app.ForegroundServiceStartNotAllowedException) {
            // Android may defer background startup until the activity next opens.
            linkServiceStarting = false
            run?.receiveClipboard = clipboardRequested
            clipboardError = "Open Continuity to keep the Mac connection running in the background."
        } catch (_: RuntimeException) {
            linkServiceFailed()
        }
    }

    fun linkServiceChanged(active: Boolean) {
        linkServiceStarting = false
        linkServiceActive = active
        if (active) clipboardError = null
        run?.receiveClipboard = active && clipboardRequested
    }

    fun linkServiceFailed() {
        linkServiceChanged(false)
        clipboardError = "Could not keep the Mac connection running. Reopen Continuity to retry."
    }

    private fun receiveClipboard(text: String) {
        if (!connected || !clipboardRequested || run?.receiveClipboard != true) return
        val clip = ClipData.newPlainText("Continuity", text)
        clip.description.extras = PersistableBundle().apply {
            putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
        }
        try {
            app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        } catch (_: SecurityException) {
            clipboardError = "Android blocked a clipboard update. Open Continuity and try a new copy."
        } catch (_: RuntimeException) {
            clipboardError = "This clipboard text is larger than Android allows in system clipboard."
        }
    }

    fun setAutoSendClipboardEnabled(enabled: Boolean) {
        autoSendClipboard = enabled
        lastClipboardTimestamp = System.currentTimeMillis()
        prefs.edit().putBoolean(autoSendClipboardKey, enabled).apply()
    }

    fun clipboardFocusChanged(focused: Boolean) {
        clipboardFocus = focused
        sendNewClipboardIfFocused()
    }

    fun sendNewClipboardIfFocused() {
        if (clipboardFocus && autoSendClipboard && clipboardUploadSupported) {
            sendClipboard(automatic = true)
        }
    }

    fun sendClipboard() = sendClipboard(automatic = false)

    private fun sendClipboard(automatic: Boolean) {
        if (!connected || !clipboardRequested || sendingClipboard) return
        if (!clipboardUploadSupported) {
            clipboardSendStatus = "Update Continuity on your Mac to send your phone clipboard."
            return
        }
        val clip = try {
            app.getSystemService(ClipboardManager::class.java).primaryClip
        } catch (_: SecurityException) {
            null
        }
        val timestamp = clip?.description?.timestamp ?: 0L
        if (automatic && timestamp <= lastClipboardTimestamp) return
        if (clip?.description?.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE) == true) {
            if (!automatic) clipboardSendStatus = "Protected clipboard contents stay on your phone."
            return
        }
        val text = clip?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.text?.toString()
        if (text.isNullOrEmpty() || text.startsWith("privcont://pair/") ||
            !Charsets.UTF_8.newEncoder().canEncode(text)) {
            if (!automatic) clipboardSendStatus = "Copy plain text and try again."
            return
        }
        if (enqueueClipboard(text)) lastClipboardTimestamp = maxOf(lastClipboardTimestamp, timestamp)
    }

    fun copySelectedTextToMac(text: String?, feedback: (String) -> Unit) {
        when {
            !connected -> feedback("Connect Continuity to your Mac first.")
            !clipboardRequested -> feedback("Turn on Clip in Continuity first.")
            !clipboardUploadSupported -> feedback("Update Continuity on your Mac to use Copy to Mac.")
            sendingClipboard -> feedback("A clipboard send is already in progress. Try again shortly.")
            text.isNullOrBlank() || text.startsWith("privcont://pair/") ||
                !Charsets.UTF_8.newEncoder().canEncode(text) -> feedback("Select plain text.")
            enqueueClipboard(text) -> selectedTextFeedback = feedback
            else -> feedback("Couldn’t send the selected text. Try again.")
        }
    }

    private fun enqueueClipboard(text: String): Boolean {
        sendingClipboard = run?.enqueueClipboard(text) == true
        clipboardSendStatus = if (sendingClipboard) "Sending clipboard…" else "Couldn’t send the clipboard. Try again."
        return sendingClipboard
    }

    private fun finishSelectedTextCopy(message: String) {
        val feedback = selectedTextFeedback
        selectedTextFeedback = null
        feedback?.invoke(message)
    }

    fun send() {
        val message = draft
        if (!connected || message.isBlank() || !Wire.Message("text", text = message).valid()) return
        if (run?.outbound?.offer(message) == true) {
            appendChat(message, outgoing = true)
            draft = ""
        }
    }

    fun reconnectUsingManualAddress() {
        if (!paired) return
        val route = Wire.Route.parse(manualMacAddress.trim())
        if (route == null) {
            status = "Enter the Mac address as 192.168.x.x/port."
            return
        }
        if (!prefs.edit().putString(routeKey, route.encode()).commit()) {
            status = "Could not save the Mac address. Try again."
            return
        }
        manualMacAddress = route.encode()
        connect(requireNotNull(prefs.getString(peerKey, null)), route = route, preferRoute = true)
    }

    fun sendFile(uri: Uri): Boolean {
        if (!connected || !filesAvailable || sendingFile) return false
        val file = PhoneConnection.OutgoingFile(uri)
        if (run?.fileOutbound?.offer(file) != true) return false
        outgoing = file
        outgoingName = displayName(uri)
        sendingFile = true
        sendProgress = PhoneConnection.Progress(0, null, name = outgoingName)
        fileStatus = "Sending file…"
        return true
    }

    fun cancelFile() {
        if (canCancelFile && outgoing?.cancel() == true) {
            cancelling = true
            fileStatus = "Cancelling transfer…"
        }
    }

    fun showSharedFile(uri: Uri) { sharedFile = uri }
    fun dismissSharedFile() { sharedFile = null }
    fun sendSharedFile() { sharedFile?.let { if (sendFile(it)) dismissSharedFile() } }

    private fun connect(pin: String, token: String? = null, route: Wire.Route? = null,
                        preferRoute: Boolean = false) {
        transfers.interrupted()
        val current = synchronized(trustLock) { ++generation }
        run?.stop()
        connected = false
        sendingClipboard = false
        finishSelectedTextCopy("Connection changed. Try Copy to Mac again.")
        clipboardSendStatus = null
        clipboardUploadSupported = false
        fun update(action: () -> Unit) = app.mainExecutor.execute {
            if (current == generation) action()
        }
        run = link.start(pin, token, route, preferRoute, onPaired = {
            val committed = synchronized(trustLock) {
                current == generation && prefs.edit().putString(peerKey, pin).putString(routeKey, route?.encode()).commit()
            }
            if (!committed) update {
                pairing = false
                status = "Could not save pairing. Try the same code again."
            }
            committed
        }, events = PhoneConnection.Events(
            status = { value ->
                update {
                    connected = false
                    clipboardUploadSupported = false
                    if (sendingClipboard) {
                        sendingClipboard = false
                        clipboardSendStatus = "Connection interrupted. Send your clipboard again after reconnecting."
                        finishSelectedTextCopy("Connection interrupted. Try Copy to Mac again.")
                    }
                    pendingSmsDraft = null
                    notificationsSupported = false
                    updateNotificationLink()
                    fileLimit = null
                    cancelAvailable = false
                    transfers.interrupted()
                    requestedSend = false
                    receiveProgress = null
                    if (sendingFile) {
                        sendingFile = false
                        cancelling = false
                        outgoing = null
                        outgoingName = null
                        sendProgress = null
                        fileStatus = "Transfer interrupted. Check Downloads on the Mac before retrying."
                    }
                    status = value
                    if (value.startsWith("Pairing expired") || value.startsWith("Could not load")) {
                        pairing = false
                    }
                }
            },
            ready = { files, cancel, name, notifications, clipboardUpload ->
                update {
                    val wasPaired = paired
                    paired = true
                    pairing = false
                    manualMacAddress = route?.encode() ?: manualMacAddress
                    connected = true
                    clipboardUploadSupported = clipboardUpload
                    lastClipboardTimestamp = System.currentTimeMillis()
                    notificationsSupported = notifications
                    updateNotificationLink()
                    if (name != null && name != macName) {
                        macName = name
                        prefs.edit().putString(macNameKey, name).apply()
                    }
                    fileLimit = files
                    cancelAvailable = cancel
                    status = "Mac connected"
                    if (!wasPaired || !prefs.contains(clipboardKey)) {
                        applyClipboardSetting(ClipboardSetting(true, 0))
                    } else {
                        ensureLinkService()
                    }
                }
            },
            received = { value -> update { appendChat(value, outgoing = false) } },
            composeSms = { draft -> update { if (pendingSmsDraft == null) pendingSmsDraft = draft } },
            clipboardSetting = { remote -> update {
                if (remote.supersedes(clipboardSetting)) applyClipboardSetting(remote)
            } },
            clipboardReceived = { value -> update { receiveClipboard(value) } },
            clipboardResult = { result -> update {
                if (sendingClipboard) {
                    sendingClipboard = false
                    val message = when (result) {
                        "copied" -> "Ready to paste on your Mac."
                        "disabled" -> "Turn on clipboard sharing in Continuity on your Mac."
                        else -> "The Mac couldn’t update its clipboard. Try again."
                    }
                    clipboardSendStatus = message.takeIf { clipboardRequested }
                    finishSelectedTextCopy(message)
                    sendNewClipboardIfFocused()
                }
            } },
            fileReceived = { name, uri, digest -> update {
                receivedFile = name
                receiveFileError = null
                transfers.download.finish("Download complete", name, success = true)
                recordTransfer(name, sent = false, uri = uri)
                updates.received(name, uri, digest, pin)
            } },
            fileReceiveFailed = { error -> update {
                receiveFileError = error
                transfers.download.finish(if (error == "Transfer cancelled.") "Download cancelled" else "Download failed", error)
            } },
            fileSent = { value, requested -> update {
                val saved = value == "File saved on Mac."
                if (saved) transfers.upload.finish("Sent to Mac", success = true)
                else transfers.upload.finish(if (value == "Transfer cancelled.") "Upload cancelled" else "Upload failed", value)
                requestedSend = false
                if (requested && outgoing != null) {
                    sendProgress = PhoneConnection.Progress(0, null, name = outgoingName)
                    fileStatus = "Sending file…"
                    return@update
                }
                if (saved && !requested) {
                    val file = outgoing
                    val name = outgoingName
                    if (file != null && name != null) recordTransfer(name, sent = true, uri = file.uri)
                }
                sendingFile = false
                cancelling = false
                outgoing = null
                outgoingName = null
                sendProgress = null
                fileStatus = value
            } },
            sendProgress = { progress, requested -> update {
                if (sendingFile || requested) {
                    requestedSend = requested
                    sendingFile = true
                    if (requested) fileStatus = "Sending file…"
                    transfers.upload.progress(progress)
                    sendProgress = progress
                    if (progress.finishing && !cancelling) fileStatus = "Waiting for the Mac to save…"
                }
            } },
            receiveProgress = { progress -> update {
                receiveProgress = progress
                if (progress != null) transfers.download.progress(progress)
                if (progress?.bytes == 0L) receiveFileError = null
            } }
        )).also {
            it.clipboardSetting = if (paired && prefs.contains(clipboardKey)) clipboardSetting else null
            it.receiveClipboard = linkServiceActive && clipboardRequested
        }
    }

    private fun displayName(uri: Uri): String = runCatching {
        app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
    }.getOrNull()?.takeIf { it.isNotBlank() } ?: "File"

    private fun loadChat(): List<ChatMessage> = runCatching {
        val array = JSONArray(prefs.getString(chatHistoryKey, "[]"))
        (maxOf(0, array.length() - ChatHistoryLimit) until array.length()).map { index ->
            val item = array.getJSONObject(index)
            ChatMessage(item.getString("id"), item.getString("text"), item.getBoolean("outgoing"), item.getLong("time"))
        }
    }.getOrDefault(emptyList())

    private fun appendChat(text: String, outgoing: Boolean) {
        val message = ChatMessage(UUID.randomUUID().toString(), text, outgoing, System.currentTimeMillis())
        chatMessages = (chatMessages + message).takeLast(ChatHistoryLimit)
        val encoded = JSONArray()
        for (entry in chatMessages) {
            encoded.put(JSONObject().apply {
                put("id", entry.id)
                put("text", entry.text)
                put("outgoing", entry.outgoing)
                put("time", entry.time)
            })
        }
        prefs.edit().putString(chatHistoryKey, encoded.toString()).apply()
    }

    private fun loadTransferHistory(): List<TransferRecord> = runCatching {
        val array = JSONArray(prefs.getString(transferHistoryKey, "[]"))
        List(array.length()) { index ->
            val item = array.getJSONObject(index)
            TransferRecord(item.getString("name"), item.getBoolean("sent"), item.getLong("completedAt"),
                item.optString("uri").takeIf { it.isNotEmpty() }?.let(Uri::parse))
        }
    }.getOrDefault(emptyList())

    private fun recordTransfer(name: String, sent: Boolean, uri: Uri) {
        if (sent) {
            // The document picker can grant ongoing access. Some share sources only grant temporary access.
            runCatching { app.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }
        val history = listOf(TransferRecord(name, sent, System.currentTimeMillis(), uri)) + recentTransfers
        val updated = history.take(20)
        recentTransfers = updated
        val encoded = JSONArray().apply {
            updated.forEach { put(JSONObject().apply {
                put("name", it.name)
                put("sent", it.sent)
                put("completedAt", it.completedAt)
                it.uri?.let { uri -> put("uri", uri.toString()) }
            }) }
        }
        prefs.edit().putString(transferHistoryKey, encoded.toString()).apply()
        history.drop(updated.size).filter { it.sent }.mapNotNull { it.uri }.distinct().forEach { oldUri ->
            if (updated.none { it.sent && it.uri == oldUri }) {
                runCatching { app.contentResolver.releasePersistableUriPermission(oldUri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
            }
        }
    }
}
