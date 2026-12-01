package local.continuity

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.OpenableColumns
import android.provider.Settings
import java.security.MessageDigest
import java.util.Base64
import java.util.UUID
import java.util.concurrent.atomic.AtomicReference
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket

internal class PhoneConnection(private val context: Context) {
    private val discovery = Discovery(context)
    private val worker = Executors.newSingleThreadExecutor()
    private val writer = Executors.newSingleThreadScheduledExecutor()
    private val contactReader = Executors.newSingleThreadExecutor()

    data class Progress(
        val bytes: Long,
        val total: Long?,
        val finishing: Boolean = false,
        val name: String? = null,
        val bytesPerSecond: Double? = null,
        val updatedAtMs: Long = 0L
    ) {
        val fraction: Float?
            get() = total?.takeIf { it > 0 }?.let { (bytes.toDouble() / it).coerceIn(0.0, 1.0).toFloat() }

        val estimatedSeconds: Long?
            get() {
                val rate = bytesPerSecond ?: return null
                val remaining = (total ?: return null) - bytes
                if (finishing || remaining <= 0 || rate <= 0) return null
                return kotlin.math.ceil(remaining / rate).toLong()
            }
    }

    class OutgoingFile(val uri: Uri) {
        private enum class Phase { SENDING, CANCELLED, FINISHING }
        private val phase = AtomicReference(Phase.SENDING)
        fun cancel() = phase.compareAndSet(Phase.SENDING, Phase.CANCELLED)
        fun finish() = phase.compareAndSet(Phase.SENDING, Phase.FINISHING)
        val cancelled get() = phase.get() == Phase.CANCELLED
    }

    data class Events(
        val status: (String) -> Unit,
        val ready: (Long?, Boolean, String?, Boolean) -> Unit,
        val received: (String) -> Unit,
        val clipboardReceived: (String) -> Unit,
        val fileReceived: (String) -> Unit,
        val fileReceiveFailed: (String) -> Unit,
        val fileSent: (String) -> Unit,
        val sendProgress: (Progress) -> Unit,
        val receiveProgress: (Progress?) -> Unit
    )

    fun start(pin: String, token: String?, route: Wire.Route?, preferRoute: Boolean,
              onPaired: () -> Boolean, events: Events): Run {
        val run = Run()
        run.future = worker.submit {
            try {
                val tls = TlsIdentity.context(TlsIdentity.load(resuming = token == null), pin)
                reconnect(run, tls, pin, token, route, preferRoute, onPaired, events)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            } catch (_: Exception) {
                if (!run.stopped) events.status("Could not load the phone’s secure identity.")
            }
        }
        return run
    }

    private fun reconnect(
        run: Run, tls: SSLContext, pin: String, token: String?, route: Wire.Route?, preferRoute: Boolean,
        onPaired: () -> Boolean, events: Events
    ) {
        val deadline = SystemClock.elapsedRealtime() + 120_000
        var pendingToken = token
        var delay = 1_000L
        while (!run.stopped) {
            if (pendingToken != null && SystemClock.elapsedRealtime() >= deadline) {
                events.status("Pairing expired. Generate a new code on your Mac.")
                return
            }
            events.status(if (pendingToken == null) "Looking for your Mac…" else "Looking for your Mac to pair…")
            try {
                val usb = if (pendingToken == null) try {
                    connectAddress(run, tls, Socket(), InetAddress.getByName("127.0.0.1"), 54522)
                } catch (error: IOException) {
                    run.resetSocket()
                    if (run.stopped) throw error
                    null
                } else null
                val socket = usb ?: if (preferRoute && route != null) {
                    try {
                        connectAddress(run, tls, Socket(), route.address, route.port)
                    } catch (error: IOException) {
                        if (run.stopped) throw error
                        connectDiscovered(run, tls, pin)
                    }
                } else {
                    try {
                        connectDiscovered(run, tls, pin)
                    } catch (error: IOException) {
                        if (route == null || run.stopped) throw error
                        connectAddress(run, tls, Socket(), route.address, route.port)
                    }
                }
                val input = DataInputStream(socket.inputStream)
                val output = DataOutputStream(socket.outputStream)
                val offer = pendingToken
                val isGalaxyM34 = Build.MANUFACTURER.equals("samsung", ignoreCase = true) &&
                    Build.MODEL.startsWith("SM-M346", ignoreCase = true)
                val deviceName = runCatching {
                    Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
                }.getOrNull()?.trim()?.takeIf(Wire::validDeviceName)
                val modelName = if (isGalaxyM34) "Galaxy M34 5G" else Build.MODEL.trim()
                Wire.write(output, Wire.Message(
                    type = if (offer == null) "resume" else "pair",
                    token = offer,
                    files = true,
                    fileCancel = true,
                    clipboard = true,
                    largeFiles = true,
                    galaxyM34 = true.takeIf { isGalaxyM34 },
                    phoneName = deviceName ?: modelName.takeIf(Wire::validDeviceName),
                    notifications = true,
                    deviceControls = true,
                    contacts = true
                ))
                val ready = Wire.read(input)
                if (ready.type != "ready") throw IOException("Mac did not authorize the session")
                if (offer != null) {
                    if (!onPaired()) return
                    pendingToken = null
                }
                delay = 1_000L
                val largeFiles = ready.largeFiles == true
                val fileLimit = if (ready.files == true) {
                    if (largeFiles) Wire.fileLimit else Wire.legacyFileLimit
                } else null
                events.ready(fileLimit, ready.fileCancel == true, ready.macName, ready.notifications == true)
                exchange(run, socket, input, output, events, fileLimit, largeFiles, ready.fileCancel == true,
                    ready.clipboard == true, ready.notifications == true, ready.deviceControls == true, ready.contacts == true)
            } catch (error: InterruptedException) {
                throw error
            } catch (_: Exception) {
                if (!run.stopped) events.status("Connection lost or unavailable. Retrying…")
            } finally {
                run.resetSocket()
            }
            if (run.stopped) return
            Thread.sleep(delay)
            delay = (delay * 2).coerceAtMost(30_000L)
        }
    }

    private fun connectDiscovered(run: Run, tls: SSLContext, pin: String): SSLSocket {
        val service = discovery.resolve(pin)
        var lastFailure: IOException? = null
        for (address in service.hostAddresses.take(8)) {
            val raw = service.network?.socketFactory?.createSocket() ?: Socket()
            try {
                return connectAddress(run, tls, raw, address, service.port)
            } catch (error: IOException) {
                lastFailure = error
                run.resetSocket()
                if (run.stopped) throw InterruptedException()
            }
        }
        throw lastFailure ?: IOException("No reachable Bonjour address")
    }

    private fun connectAddress(run: Run, tls: SSLContext, raw: Socket, address: InetAddress, port: Int): SSLSocket {
        run.attach(raw)
        raw.connect(InetSocketAddress(address, port), 3_000)
        raw.tcpNoDelay = true
        val secure = tls.socketFactory.createSocket(raw, address.hostAddress, port, true) as SSLSocket
        run.attach(secure)
        secure.enabledProtocols = arrayOf("TLSv1.3")
        secure.soTimeout = 8_000
        secure.startHandshake()
        return secure
    }

    private fun exchange(
        run: Run, socket: SSLSocket, input: DataInputStream, output: DataOutputStream, events: Events,
        fileLimit: Long?, largeFiles: Boolean, fileCancel: Boolean, clipboardSupported: Boolean,
        notificationsSupported: Boolean, deviceControls: Boolean, contactsSupported: Boolean
    ) {
        socket.soTimeout = 40_000
        var incoming: IncomingFile? = null
        var lastReceiveUpdate = 0L
        var receiveRate = TransferRate(0L)
        val pendingReceipt = AtomicReference<PendingReceipt?>(null)
        val replies = ArrayBlockingQueue<Wire.Message>(8)
        var lastPing = SystemClock.elapsedRealtime()
        var advertisedClipboard = false
        var advertisedNotifications: Boolean? = null
        var advertisedPhoneState: Wire.PhoneState? = null
        var nextPhoneStateCheck = 0L
        val contactsSync = if (contactsSupported) ContactSync(context, contactReader) else null
        fun heartbeat() {
            if (SystemClock.elapsedRealtime() - lastPing >= 15_000) {
                Wire.write(output, Wire.Message("ping"))
                lastPing = SystemClock.elapsedRealtime()
            }
        }
        fun flushControls() {
            heartbeat()
            contactsSync?.flush(output)
            val now = SystemClock.elapsedRealtime()
            if (deviceControls && now >= nextPhoneStateCheck) {
                nextPhoneStateCheck = now + 2_000
                val state = readPhoneState(context)
                if (state != advertisedPhoneState) {
                    Wire.write(output, Wire.Message("phone-state", phoneState = state))
                    advertisedPhoneState = state
                }
            }
            val receiveClipboard = run.receiveClipboard
            if (clipboardSupported && receiveClipboard != advertisedClipboard) {
                Wire.write(output, Wire.Message("clipboard-state", clipboard = receiveClipboard))
                advertisedClipboard = receiveClipboard
            }
            for (index in 1..8) {
                val reply = replies.poll() ?: break
                Wire.write(output, reply)
            }
            if (notificationsSupported) {
                val enabled = run.mirrorNotifications
                if (enabled != advertisedNotifications) {
                    Wire.write(output, Wire.Message("notification-state", notifications = enabled))
                    advertisedNotifications = enabled
                }
                repeat(4) {
                    if (!run.mirrorNotifications || !enabled) return
                    val item = run.notificationOutbound.poll() ?: return
                    Wire.write(output, Wire.Message("notification", notification = item))
                }
            }
        }
        fun appendFileChunk(current: IncomingFile, bytes: ByteArray) {
            try {
                current.append(bytes)
            } catch (error: IOException) {
                events.fileReceiveFailed("Download stopped. Check available storage on your phone.")
                throw error
            }
            val now = SystemClock.elapsedRealtime()
            if (now - lastReceiveUpdate >= 100) {
                lastReceiveUpdate = now
                events.receiveProgress(Progress(current.size, current.total, name = current.name,
                    bytesPerSecond = receiveRate.sample(current.size, now), updatedAtMs = now))
            }
        }
        val writeTask = writer.scheduleWithFixedDelay({
            try {
                flushControls()
                for (index in 1..16) {
                    val text = run.outbound.poll() ?: break
                    Wire.write(output, Wire.Message("text", text = text))
                }
                val waiting = pendingReceipt.get()
                if (waiting != null && SystemClock.elapsedRealtime() >= waiting.expires) {
                    throw IOException("File receipt timed out")
                }
                if (fileLimit != null && waiting == null) {
                    run.fileOutbound.poll()?.let {
                        sendFile(it, output, pendingReceipt, events, fileLimit, largeFiles, ::flushControls)
                    }
                }
            } catch (_: Exception) {
                runCatching { socket.close() }
            }
        }, 0, 100, TimeUnit.MILLISECONDS)
        try {
            while (!run.stopped) {
                val header = input.readInt()
                if (header < 0) {
                    val current = incoming?.takeIf { largeFiles }
                        ?: throw IOException("Unexpected binary chunk")
                    appendFileChunk(current, Wire.readBinaryChunk(input, header))
                    continue
                }
                val message = Wire.readMessage(input, header)
                if (message.type.startsWith("file-") && fileLimit == null) throw IOException("Files not negotiated")
                when (message.type) {
                    "pong" -> Unit
                    "contacts-request" -> {
                        if (contactsSync == null) throw IOException("Contacts not negotiated")
                        contactsSync.request()
                    }
                    "dnd-set" -> {
                        if (!deviceControls) throw IOException("Phone controls not negotiated")
                        val result = setPhoneDoNotDisturb(context, message.text == "on")
                        if (!replies.offer(Wire.Message("dnd-result", text = result))) {
                            throw IOException("Device control replies are full")
                        }
                    }
                    "text" -> events.received(requireNotNull(message.text))
                    "clipboard" -> {
                        if (!clipboardSupported) throw IOException("Clipboard not negotiated")
                        if (run.receiveClipboard) events.clipboardReceived(requireNotNull(message.text))
                    }
                    "file-start" -> {
                        if (incoming != null) throw IOException("Overlapping files")
                        incoming = try {
                            IncomingFile.open(context.contentResolver, requireNotNull(message.fileId),
                                requireNotNull(message.text), message.fileSize, requireNotNull(fileLimit))
                        } catch (error: Exception) {
                            events.fileReceiveFailed("Could not create the download. Check access and free space.")
                            throw error
                        }
                        lastReceiveUpdate = SystemClock.elapsedRealtime()
                        receiveRate = TransferRate(lastReceiveUpdate)
                        events.receiveProgress(Progress(0, message.fileSize, name = incoming?.name,
                            updatedAtMs = lastReceiveUpdate))
                    }
                    "file-chunk" -> {
                        val current = incoming?.takeIf { !largeFiles && it.id == message.fileId }
                            ?: throw IOException("Unexpected legacy file chunk")
                        appendFileChunk(current, requireNotNull(Wire.chunk(requireNotNull(message.text))))
                    }
                    "file-cancel" -> {
                        if (!fileCancel || incoming?.id != message.fileId) throw IOException("Unexpected cancellation")
                        val current = requireNotNull(incoming)
                        current.close()
                        incoming = null
                        events.receiveProgress(null)
                        if (!replies.offer(Wire.Message("file-result", text = "cancelled", fileId = current.id))) {
                            throw IOException("Too many file replies")
                        }
                    }
                    "file-end" -> {
                        val current = incoming?.takeIf { it.id == message.fileId } ?: throw IOException("Unexpected file end")
                        val saved = runCatching {
                            current.use { it.complete(requireNotNull(message.text)) }
                        }.getOrDefault(false)
                        incoming = null
                        events.receiveProgress(null)
                        if (!replies.offer(Wire.Message("file-result", text = if (saved) "saved" else "failed", fileId = current.id))) {
                            throw IOException("Too many file replies")
                        }
                        if (saved) events.fileReceived(current.name)
                        else events.fileReceiveFailed("Could not verify or save the download.")
                    }
                    "file-result" -> {
                        val id = requireNotNull(message.fileId)
                        val receipt = pendingReceipt.get()
                        if (receipt == null || receipt.id != id || receipt.cancelled != (message.text == "cancelled")) {
                            throw IOException("Unexpected file receipt")
                        }
                        pendingReceipt.set(null)
                        events.fileSent(when (message.text) {
                            "saved" -> "File saved on Mac."
                            "cancelled" -> "Transfer cancelled."
                            else -> "The Mac could not save the file."
                        })
                    }
                    else -> throw IOException("Unexpected message from Mac")
                }
            }
        } finally {
            // Close the captured socket even if a scheduled write is already running.
            writeTask.cancel(false)
            runCatching { socket.close() }
            contactsSync?.close()
            runCatching { incoming?.close() }
        }
    }

    private data class PendingReceipt(val id: String, val expires: Long, val cancelled: Boolean)

    private fun sendFile(file: OutgoingFile, output: DataOutputStream, pendingReceipt: AtomicReference<PendingReceipt?>,
                         events: Events, limit: Long, binary: Boolean, flushControls: () -> Unit) {
        val resolver = context.contentResolver
        val uri = file.uri
        if (file.cancelled) {
            events.fileSent("Transfer cancelled.")
            return
        }
        val info = runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) null else cursor.getString(0)?.let { name ->
                    name to if (cursor.isNull(1)) null else cursor.getLong(1)
                }
            }
        }.getOrNull()
        if (info == null || !Wire.validFilename(info.first)) {
            events.fileSent("Could not read a valid file name.")
            return
        }
        if ((info.second ?: 0) > limit) {
            events.fileSent("Update Continuity on the Mac to send files over 16 MiB.")
            return
        }
        val input = runCatching { resolver.openInputStream(uri) }.getOrNull()
        if (input == null) {
            events.fileSent("Could not open the selected file.")
            return
        }
        input.use {
            val id = UUID.randomUUID().toString().replace("-", "")
            val hash = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(if (binary) Wire.binaryChunkLimit else Wire.chunkLimit)
            val total = info.second?.takeIf { it >= 0 }
            val name = info.first
            var size = 0L
            Wire.write(output, Wire.Message("file-start", text = name, fileId = id, fileSize = total))
            var lastUpdate = SystemClock.elapsedRealtime()
            val rate = TransferRate(lastUpdate)
            events.sendProgress(Progress(0, total, name = name, updatedAtMs = lastUpdate))
            while (!file.cancelled) {
                val count = it.read(buffer)
                if (count < 0) break
                if (count == 0) continue
                if (file.cancelled) break
                val ceiling = total ?: limit
                if (size > ceiling - count) throw IOException("File exceeds expected size")
                size += count
                hash.update(buffer, 0, count)
                if (binary) {
                    Wire.writeBinaryChunk(output, buffer, count)
                } else {
                    val encoded = Base64.getEncoder().encodeToString(buffer.copyOf(count))
                    Wire.write(output, Wire.Message("file-chunk", text = encoded, fileId = id))
                }
                val now = SystemClock.elapsedRealtime()
                if (now - lastUpdate >= 100) {
                    lastUpdate = now
                    events.sendProgress(Progress(size, total, name = name,
                        bytesPerSecond = rate.sample(size, now), updatedAtMs = now))
                }
                flushControls()
            }
            val finished = file.finish()
            pendingReceipt.set(PendingReceipt(id, SystemClock.elapsedRealtime() + 45_000, !finished))
            events.sendProgress(Progress(size, total, finishing = true, name = name))
            if (finished) {
                Wire.write(output, Wire.Message("file-end", text = Wire.hex(hash.digest()), fileId = id))
            } else {
                Wire.write(output, Wire.Message("file-cancel", text = "cancelled", fileId = id))
            }
        }
    }

    class Run {
        @Volatile var receiveClipboard = false
        @Volatile var mirrorNotifications = false
        @Volatile var stopped = false
            private set
        private var socket: Socket? = null
        val outbound = ArrayBlockingQueue<String>(16)
        val notificationOutbound = ArrayBlockingQueue<Wire.MirroredNotification>(16)
        val fileOutbound = ArrayBlockingQueue<OutgoingFile>(1)
        var future: java.util.concurrent.Future<*>? = null

        @Synchronized
        fun attach(value: Socket) {
            if (stopped) {
                runCatching { value.close() }
                throw InterruptedException()
            }
            socket = value
        }

        @Synchronized
        fun resetSocket() {
            runCatching { socket?.close() }
            socket = null
            outbound.clear()
            notificationOutbound.clear()
            fileOutbound.clear()
        }

        @Synchronized
        fun stop() {
            stopped = true
            future?.cancel(true)
            resetSocket()
        }
    }
}
