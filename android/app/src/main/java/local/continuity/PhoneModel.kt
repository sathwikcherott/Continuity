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

internal data class TransferRecord(val name: String, val sent: Boolean, val completedAt: Long)
internal data class ChatMessage(val id: String, val text: String, val outgoing: Boolean, val time: Long)
private const val ChatHistoryLimit = 200

internal class PhoneModel(private val app: Application) {
    private val prefs = app.getSharedPreferences("continuity-trust", Application.MODE_PRIVATE)
    private val link = PhoneConnection(app)
    private val trustLock = Any()
    private var run: PhoneConnection.Run? = null
    private var generation = 0
    private val peerKey = "macPinV1"
    private val macNameKey = "macNameV1"
    private val routeKey = "macRouteV1"
    private val clipboardKey = "receiveMacClipboardV1"
    private val darkThemeKey = "darkThemeV1"
    private val transferHistoryKey = "transferHistoryV1"
    private val chatHistoryKey = "chatHistoryV1"
    private val notificationsKey = "notificationMirrorV1"
    private var clipboardServiceActive = false
    private var clipboardServiceStarting = false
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
    val canCancelFile get() = sendingFile && cancelAvailable && !cancelling && sendProgress?.finishing != true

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
        setClipboardEnabled(false)
        setNotificationsEnabled(false)
        val removed = synchronized(trustLock) {
            generation++
            prefs.edit().remove(peerKey).remove(routeKey).remove(macNameKey).remove(chatHistoryKey).commit()
        }
        run?.stop()
        run = null
        connected = false
        paired = !removed && prefs.contains(peerKey)
        if (!paired) macName = null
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
        manualMacAddress = ""
        status = if (paired) "Could not remove saved pairing. Try again." else "Pair with your Mac"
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
        clipboardRequested = enabled
        clipboardError = null
        prefs.edit().putBoolean(clipboardKey, enabled).apply()
        if (enabled) {
            ensureClipboardService()
        } else {
            run?.receiveClipboard = false
            if (clipboardServiceActive) app.stopService(Intent(app, ClipboardLinkService::class.java))
        }
    }

    fun setDarkThemeEnabled(enabled: Boolean) {
        darkTheme = enabled
        prefs.edit().putBoolean(darkThemeKey, enabled).apply()
    }

    fun ensureClipboardService() {
        if (!paired || !clipboardRequested || clipboardServiceActive || clipboardServiceStarting) return
        clipboardServiceStarting = true
        try {
            app.startForegroundService(Intent(app, ClipboardLinkService::class.java))
        } catch (_: RuntimeException) {
            clipboardServiceFailed()
        }
    }

    fun clipboardServiceChanged(active: Boolean) {
        clipboardServiceStarting = false
        clipboardServiceActive = active
        run?.receiveClipboard = active && clipboardRequested
    }

    fun clipboardServiceFailed() {
        clipboardServiceStarting = false
        setClipboardEnabled(false)
        clipboardError = "Could not keep clipboard sync running. Try turning it on again."
    }

    private fun receiveClipboard(text: String) {
        if (!connected || !clipboardRequested || !clipboardServiceActive) return
        val clip = ClipData.newPlainText("Continuity", text)
        clip.description.extras = PersistableBundle().apply {
            putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
        }
        try {
            app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        } catch (_: SecurityException) {
            clipboardError = "Android blocked a clipboard update. Open Continuity and try a new copy."
        }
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
        sendProgress = PhoneConnection.Progress(0, null)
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
        val current = synchronized(trustLock) { ++generation }
        run?.stop()
        connected = false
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
                    notificationsSupported = false
                    updateNotificationLink()
                    fileLimit = null
                    cancelAvailable = false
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
            ready = { files, cancel, name, notifications ->
                update {
                    paired = true
                    pairing = false
                    manualMacAddress = route?.encode() ?: manualMacAddress
                    connected = true
                    notificationsSupported = notifications
                    updateNotificationLink()
                    if (name != null && name != macName) {
                        macName = name
                        prefs.edit().putString(macNameKey, name).apply()
                    }
                    fileLimit = files
                    cancelAvailable = cancel
                    status = "Mac connected"
                    setClipboardEnabled(true)
                }
            },
            received = { value -> update { appendChat(value, outgoing = false) } },
            clipboardReceived = { value -> update { receiveClipboard(value) } },
            fileReceived = { name -> update {
                receivedFile = name
                receiveFileError = null
                recordTransfer(name, sent = false)
            } },
            fileReceiveFailed = { error -> update { receiveFileError = error } },
            fileSent = { value -> update {
                if (value == "File saved on Mac.") outgoingName?.let { recordTransfer(it, sent = true) }
                sendingFile = false
                cancelling = false
                outgoing = null
                outgoingName = null
                sendProgress = null
                fileStatus = value
            } },
            sendProgress = { progress -> update {
                if (sendingFile) {
                    sendProgress = progress
                    if (progress.finishing && !cancelling) fileStatus = "Waiting for the Mac to save…"
                }
            } },
            receiveProgress = { progress -> update {
                receiveProgress = progress
                if (progress?.bytes == 0L) receiveFileError = null
            } }
        )).also { it.receiveClipboard = clipboardServiceActive && clipboardRequested }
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
            TransferRecord(item.getString("name"), item.getBoolean("sent"), item.getLong("completedAt"))
        }
    }.getOrDefault(emptyList())

    private fun recordTransfer(name: String, sent: Boolean) {
        val updated = (listOf(TransferRecord(name, sent, System.currentTimeMillis())) + recentTransfers).take(5)
        recentTransfers = updated
        val encoded = JSONArray().apply {
            updated.forEach { put(JSONObject().apply {
                put("name", it.name)
                put("sent", it.sent)
                put("completedAt", it.completedAt)
            }) }
        }
        prefs.edit().putString(transferHistoryKey, encoded.toString()).apply()
    }
}
