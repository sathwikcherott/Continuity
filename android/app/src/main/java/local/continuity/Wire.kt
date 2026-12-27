package local.continuity

import com.google.gson.GsonBuilder
import com.google.gson.JsonObject
import com.google.gson.Strictness
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.InetAddress
import java.util.Base64

// Independent of service readiness. Concurrent edits at the same revision favor privacy.
internal data class ClipboardSetting(val enabled: Boolean, val revision: Long) {
    fun supersedes(other: ClipboardSetting): Boolean =
        revision > other.revision || (revision == other.revision && !enabled && other.enabled)
}

internal object Wire {
    const val version = 1
    const val serviceType = "_privcont._tcp"
    const val frameLimit = 32_768
    const val textLimit = 4_096
    const val legacyFileLimit = 16L * 1024 * 1024
    // File sizes are carried as signed 64-bit byte counts. The transfer format has no
    // artificial per-file ceiling; the receiving filesystem and its free space decide.
    const val fileLimit = Long.MAX_VALUE
    const val binaryChunkLimit = 256 * 1024
    const val chunkLimit = 12 * 1024
    private val gson = GsonBuilder().setStrictness(Strictness.STRICT).create()
    private val hexPattern = Regex("[0-9a-f]{64}")
    private val offerPattern = Regex("privcont://pair/1/([0-9a-f]{64})/([0-9a-f]{64})(?:/([0-9.]{7,15})/([0-9]{1,5}))?")

    data class Route(val address: InetAddress, val port: Int) {
        fun encode() = "${address.hostAddress}/$port"

        companion object {
            fun parse(value: String): Route? {
                val parts = value.split('/')
                if (parts.size != 2) return null
                val octets = parts[0].split('.').map { part ->
                    part.toIntOrNull()?.takeIf { it in 0..255 && it.toString() == part } ?: return null
                }
                if (octets.size != 4) return null
                val (a, b) = octets
                if (a != 10 && !(a == 172 && b in 16..31) && !(a == 192 && b == 168)) return null
                val port = parts[1].toIntOrNull()?.takeIf { it in 1..65535 && it.toString() == parts[1] } ?: return null
                return Route(InetAddress.getByAddress(octets.map(Int::toByte).toByteArray()), port)
            }
        }
    }

    data class Offer(val pin: String, val token: String, val route: Route?) {
        companion object {
            fun parse(input: String): Offer? {
                val match = offerPattern.matchEntire(input.trim()) ?: return null
                val route = match.groups[3]?.let { Route.parse("${it.value}/${match.groupValues[4]}") ?: return null }
                return Offer(match.groupValues[1], match.groupValues[2], route)
            }
        }
    }

    const val notificationIconLimit = 8_192

    data class MirroredNotification(
        val id: String, val app: String, val title: String?, val body: String?, val icon: String? = null
    ) {
        fun valid() = id.matches(idPattern) && validDeviceName(app) &&
            (title == null || validNotificationText(title, 640)) &&
            (body == null || validNotificationText(body, 2_048)) &&
            (icon == null || (icon.length in 1..10_924 && runCatching {
                java.util.Base64.getDecoder().decode(icon).size in 1..notificationIconLimit
            }.getOrDefault(false)))
    }

    private fun validNotificationText(value: String, limit: Int) =
        value.toByteArray(Charsets.UTF_8).size in 1..limit && Charsets.UTF_8.newEncoder().canEncode(value)

    data class Contact(val id: String, val name: String, val phones: List<String>, val emails: List<String>) {
        fun valid() = id.matches(hexPattern) && name.utf8Length() <= 512 &&
            phones.size + emails.size <= 32 && (phones + emails).all { it.utf8Length() in 1..256 } &&
            (phones + emails).sumOf { it.utf8Length() } <= 4_096

        private fun String.utf8Length() = toByteArray(Charsets.UTF_8).size
    }

    data class PhoneState(
        val batteryLevel: Int?, val usbPowered: Boolean, val charging: Boolean,
        val batteryFull: Boolean, val dndEnabled: Boolean?, val dndAllowed: Boolean,
        val soundMode: String? = null
    )

    data class Message(
        val type: String, val token: String? = null, val text: String? = null,
        val fileId: String? = null, val files: Boolean? = null,
        val fileCancel: Boolean? = null, val fileSize: Long? = null, val clipboard: Boolean? = null,
        val largeFiles: Boolean? = null, val macName: String? = null, val galaxyM34: Boolean? = null,
        val phoneName: String? = null, val notifications: Boolean? = null,
        val notification: MirroredNotification? = null, val deviceControls: Boolean? = null,
        val phoneState: PhoneState? = null, val contacts: Boolean? = null, val contact: Contact? = null, val sms: Boolean? = null, val smsDirect: Boolean? = null, val photos: Boolean? = null, val filePreview: Boolean? = null, val mirror: Boolean? = null,
        val clipboardUpload: Boolean? = null, val clipboardSync: Boolean? = null, val storage: Boolean? = null
    ) {
        fun valid(): Boolean {
            if (clipboardSync != null && (clipboard != true || type !in setOf("pair", "resume", "ready"))) return false
            if (clipboardUpload != null && (clipboard != true || type !in setOf("pair", "resume", "ready"))) return false
            if (deviceControls != null && type !in setOf("pair", "resume", "ready")) return false
            if (mirror != null && type !in setOf("pair", "resume", "ready")) return false
            if (storage != null && (files != true || type !in setOf("pair", "resume", "ready"))) return false
            if (photos != null && type !in setOf("pair", "resume", "ready")) return false
            if (sms != null && type !in setOf("pair", "resume", "ready")) return false
            if (smsDirect != null && (sms != true || type !in setOf("pair", "resume", "ready"))) return false
            if (contacts != null && type !in setOf("pair", "resume", "ready")) return false
            if (contact != null && type != "contact") return false
            if (phoneState != null && type != "phone-state") return false
            if (notifications != null && type !in setOf("pair", "resume", "ready", "notification-state")) return false
            if (notification != null && type != "notification") return false
            if (macName != null && (type != "ready" || !validDeviceName(macName))) return false
            if (phoneName != null && ((type != "pair" && type != "resume") || !validDeviceName(phoneName))) return false
            if (galaxyM34 != null && type != "pair" && type != "resume") return false
            if (filePreview != null && (type != "file-start" || !filePreview)) return false
            if (type.startsWith("file-")) {
                if (token != null || files != null || fileCancel != null || clipboard != null || largeFiles != null ||
                    fileId == null || !fileId.matches(idPattern) || text == null) return false
                if (fileSize != null && (type != "file-start" || fileSize !in 0..fileLimit)) return false
                return when (type) {
                    "file-start" -> validFilename(text)
                    "file-chunk" -> chunk(text) != null
                    "file-end" -> hexPattern.matches(text)
                    "file-cancel" -> text == "cancelled"
                    "file-result" -> text in setOf("saved", "failed", "cancelled")
                    else -> false
                }
            }
            if (type in setOf("clipboard-start", "clipboard-chunk", "clipboard-end")) {
                if (token != null || files != null || fileCancel != null || clipboard != null || largeFiles != null ||
                    fileSize != null || fileId == null || !fileId.matches(idPattern)) return false
                return when (type) {
                    "clipboard-start", "clipboard-end" -> text == null
                    "clipboard-chunk" -> text != null && chunk(text) != null
                    else -> false
                }
            }
            if (fileId != null || fileSize != null || ((fileCancel == true || largeFiles == true) && files != true) ||
                ((files != null || fileCancel != null || largeFiles != null) && type !in setOf("pair", "resume", "ready"))) return false
            if (clipboard != null && type !in setOf("pair", "resume", "ready", "clipboard-state", "clipboard-setting")) return false
            return when (type) {
            "mirror-status" -> token == null && text in setOf("sharing", "stopped")
            "mirror-stop" -> token == null && text == null
            "mirror-input" -> token == null && (text?.toByteArray(Charsets.UTF_8)?.size ?: 0) in 1..1024
            "photos-cancel-video" -> token == null && text?.matches(idPattern) == true
            "photos-access" -> token == null && text in setOf("allowed", "denied")
            "storage-request", "storage-result" -> {
                val (id, payload) = splitSmsFrame(text) ?: return false
                token == null && id.matches(idPattern) && payload.toByteArray().size in 1..16000
            }
            "photos-request", "photos-result" -> {
                val (id, payload) = splitSmsFrame(text) ?: return false
                token == null && id.matches(idPattern) &&
                    payload.toByteArray(Charsets.UTF_8).size in 1..(if (type == "photos-request") 512 else 24_000)
            }
            "sms-request", "sms-end", "sms-denied", "sms-error" -> token == null && text == null
            "sms-send-access" -> token == null && text in setOf("allowed", "denied")
            "sms-send", "sms-result" -> {
                val (id, payload) = splitSmsFrame(text) ?: return false
                token == null && id.matches(idPattern) &&
                    if (type == "sms-send") SmsDraft.parse(payload) != null
                    else payload in setOf("sent", "denied", "no-sim", "failed", "partial", "unknown", "busy")
            }
            "sms-compose" -> token == null && text != null && SmsDraft.parse(text) != null
            "sms-item" -> token == null && text != null && text.toByteArray(Charsets.UTF_8).size in 1..8192
            "contact" -> contact?.valid() == true && token == null && text == null
            "contacts-access" -> token == null && (text == "allowed" || text == "denied")
            "contacts-request", "contacts-begin", "contacts-end", "contacts-error" -> token == null && text == null
            "phone-state" -> phoneState != null && (phoneState.batteryLevel == null || phoneState.batteryLevel in 0..100) &&
                token == null && text == null
            "dnd-set" -> token == null && (text == "on" || text == "off")
            "dnd-result" -> token == null && text in setOf("on", "off", "denied", "failed")
            "sound-set" -> token == null && text in setOf("sound", "vibrate", "mute")
            "sound-result" -> token == null && text in setOf("sound", "vibrate", "mute", "denied", "failed")
            "notification-state" -> notifications != null && token == null && text == null
            "notification" -> notification?.valid() == true && token == null && text == null
            "clipboard-setting" -> clipboard != null && token == null && text != null &&
                text.length in 1..15 && text.all { it in '0'..'9' }
            "clipboard-state" -> clipboard != null && token == null && text == null && files == null && fileCancel == null
            "clipboard-result" -> token == null && text in setOf("copied", "disabled", "failed")
            "pair" -> token?.let(hexPattern::matches) == true && text == null
            "resume", "ready", "ping", "pong" -> token == null && text == null
            "text", "clipboard" -> token == null && text?.let {
                it.toByteArray(Charsets.UTF_8).size in 1..textLimit && Charsets.UTF_8.newEncoder().canEncode(it)
            } == true
            else -> false
            }
        }
    }

    fun splitSmsFrame(text: String?): Pair<String, String>? {
        if (text == null || text.length <= 33 || text[32] != '\n') return null
        val id = text.substring(0, 32)
        return id to text.substring(33)
    }

    private val idPattern = Regex("[0-9a-f]{32}")

    fun validDeviceName(name: String) = name.isNotBlank() &&
        name.toByteArray(Charsets.UTF_8).size in 1..255 && Charsets.UTF_8.newEncoder().canEncode(name) &&
        name.none { it.isISOControl() || it == '\u2028' || it == '\u2029' }

    fun validFilename(name: String) = name.isNotBlank() && name.first() != '.' &&
        name.toByteArray(Charsets.UTF_8).size in 1..180 && Charsets.UTF_8.newEncoder().canEncode(name) &&
        name.none { it in "/\\:" || it.isISOControl() || Character.getType(it) == Character.FORMAT.toInt() }

    fun chunk(value: String): ByteArray? {
        if (value.length !in 4..(chunkLimit * 4 / 3)) return null
        val bytes = runCatching { Base64.getDecoder().decode(value) }.getOrNull() ?: return null
        return bytes.takeIf { it.size in 1..chunkLimit && Base64.getEncoder().encodeToString(it) == value }
    }

    fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it.toInt() and 255) }

    fun serviceName(pin: String) = "continuity-" + pin.take(32)

    fun pinBytes(value: String): ByteArray {
        require(hexPattern.matches(value))
        return ByteArray(32) { index -> value.substring(index * 2, index * 2 + 2).toInt(16).toByte() }
    }

    fun read(input: DataInputStream): Message = readMessage(input, input.readInt())

    fun readBinaryChunk(input: DataInputStream, header: Int): ByteArray {
        val size = header and Int.MAX_VALUE
        if (header >= 0 || size !in 1..binaryChunkLimit) throw IOException("Invalid binary chunk length")
        return ByteArray(size).also { input.readFully(it) }
    }

    const val mirrorFrameLimit = 256 * 1024

    fun writeMirrorFrame(output: DataOutputStream, bytes: ByteArray) {
        require(bytes.size in 1..mirrorFrameLimit)
        output.writeInt(bytes.size or 0xc0000000.toInt())
        output.write(bytes)
        output.flush()
    }

    fun writeBinaryChunk(output: DataOutputStream, bytes: ByteArray, count: Int) {
        require(count in 1..minOf(bytes.size, binaryChunkLimit))
        output.writeInt(count or Int.MIN_VALUE)
        output.write(bytes, 0, count)
        output.flush()
    }

    fun readMessage(input: DataInputStream, size: Int): Message {
        if (size !in 1..frameLimit) throw IOException("Invalid frame length")
        val bytes = ByteArray(size)
        input.readFully(bytes)
        val payload = Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString()
        val json = gson.fromJson(payload, JsonObject::class.java) ?: throw IOException("Missing message")
        if (json.get("v")?.toString() != version.toString()) throw IOException("Unsupported protocol version")
        val type = json.string("type") ?: throw IOException("Missing message type")
        val fileSize = json.get("fileSize")?.takeUnless { it.isJsonNull }?.let {
            if (!it.isJsonPrimitive || !it.asJsonPrimitive.isNumber) throw IOException("Invalid file size")
            it.toString().toLongOrNull() ?: throw IOException("Invalid file size")
        }
        val notification = json.get("notification")?.takeUnless { it.isJsonNull }?.let {
            if (!it.isJsonObject) throw IOException("Invalid notification")
            val record = it.asJsonObject
            MirroredNotification(record.string("id") ?: throw IOException("Missing notification ID"),
                record.string("app") ?: throw IOException("Missing notification app"),
                record.string("title"), record.string("body"), record.string("icon"))
        }
        val phoneState = json.get("phoneState")?.takeUnless { it.isJsonNull }?.let {
            if (!it.isJsonObject) throw IOException("Invalid phone state")
            val state = it.asJsonObject
            val level = state.get("batteryLevel")?.takeUnless { value -> value.isJsonNull }?.let { value ->
                if (!value.isJsonPrimitive || !value.asJsonPrimitive.isNumber) throw IOException("Invalid battery level")
                value.toString().toIntOrNull() ?: throw IOException("Invalid battery level")
            }
            PhoneState(level, state.boolean("usbPowered") ?: throw IOException("Missing USB power state"),
                state.boolean("charging") ?: throw IOException("Missing charge state"),
                state.boolean("batteryFull") ?: throw IOException("Missing full state"),
                state.boolean("dndEnabled"), state.boolean("dndAllowed") ?: throw IOException("Missing DND permission"),
                state.string("soundMode")?.takeIf { it in setOf("sound", "vibrate", "mute") })
        }
        val contact = json.get("contact")?.takeUnless { it.isJsonNull }?.let {
            if (!it.isJsonObject) throw IOException("Invalid contact")
            val row = it.asJsonObject
            fun values(key: String): List<String> {
                val array = row.get(key)?.takeIf { value -> value.isJsonArray }?.asJsonArray
                    ?: throw IOException("Missing contact details")
                if (array.size() > 32) throw IOException("Too many contact details")
                return array.map { value ->
                    if (!value.isJsonPrimitive || !value.asJsonPrimitive.isString) throw IOException("Invalid contact detail")
                    value.asString
                }
            }
            Contact(row.string("id") ?: throw IOException("Missing contact ID"),
                row.string("name") ?: throw IOException("Missing contact name"), values("phones"), values("emails"))
        }
        val message = Message(type, json.string("token"), json.string("text"), json.string("fileId"),
            json.boolean("files"), json.boolean("fileCancel"), fileSize, json.boolean("clipboard"),
            json.boolean("largeFiles"), json.string("macName"), json.boolean("galaxyM34"), json.string("phoneName"),
            json.boolean("notifications"), notification, json.boolean("deviceControls"), phoneState, json.boolean("contacts"), contact, json.boolean("sms"), json.boolean("smsDirect"), json.boolean("photos"), json.boolean("filePreview"), json.boolean("mirror"), json.boolean("clipboardUpload"), json.boolean("clipboardSync"), json.boolean("storage"))
        if (!message.valid()) throw IOException("Invalid message")
        return message
    }

    fun write(output: DataOutputStream, message: Message) {
        require(message.valid())
        val json = JsonObject().apply {
            addProperty("v", version)
            addProperty("type", message.type)
            message.token?.let { addProperty("token", it) }
            message.text?.let { addProperty("text", it) }
            message.fileId?.let { addProperty("fileId", it) }
            message.files?.let { addProperty("files", it) }
            message.fileCancel?.let { addProperty("fileCancel", it) }
            message.fileSize?.let { addProperty("fileSize", it) }
            message.clipboard?.let { addProperty("clipboard", it) }
            message.clipboardSync?.let { addProperty("clipboardSync", it) }
            message.clipboardUpload?.let { addProperty("clipboardUpload", it) }
            message.largeFiles?.let { addProperty("largeFiles", it) }
            message.macName?.let { addProperty("macName", it) }
            message.galaxyM34?.let { addProperty("galaxyM34", it) }
            message.phoneName?.let { addProperty("phoneName", it) }
            message.notifications?.let { addProperty("notifications", it) }
            message.deviceControls?.let { addProperty("deviceControls", it) }
            message.contacts?.let { addProperty("contacts", it) }
            message.sms?.let { addProperty("sms", it) }
            message.filePreview?.let { addProperty("filePreview", it) }
            message.mirror?.let { addProperty("mirror", it) }
            message.storage?.let { addProperty("storage", it) }
            message.photos?.let { addProperty("photos", it) }
            message.smsDirect?.let { addProperty("smsDirect", it) }
            message.contact?.let { add("contact", gson.toJsonTree(it)) }
            message.phoneState?.let { state ->
                add("phoneState", JsonObject().apply {
                    state.batteryLevel?.let { addProperty("batteryLevel", it) }
                    addProperty("usbPowered", state.usbPowered)
                    addProperty("charging", state.charging)
                    addProperty("batteryFull", state.batteryFull)
                    state.dndEnabled?.let { addProperty("dndEnabled", it) }
                    addProperty("dndAllowed", state.dndAllowed)
                    state.soundMode?.let { addProperty("soundMode", it) }
                })
            }
            message.notification?.let { item ->
                add("notification", JsonObject().apply {
                    addProperty("id", item.id)
                    addProperty("app", item.app)
                    item.title?.let { addProperty("title", it) }
                    item.body?.let { addProperty("body", it) }
                    item.icon?.let { addProperty("icon", it) }
                })
            }
        }
        val payload = gson.toJson(json).toByteArray(Charsets.UTF_8)
        // Android's JSON encoder may escape each ASCII control character as six bytes.
        if (payload.size > frameLimit) throw IOException("Encoded message exceeds frame length")
        output.writeInt(payload.size)
        output.write(payload)
        output.flush()
    }

    private fun JsonObject.boolean(key: String): Boolean? {
        val value = get(key)?.takeUnless { it.isJsonNull } ?: return null
        if (!value.isJsonPrimitive || !value.asJsonPrimitive.isBoolean) throw IOException("Invalid capability")
        return value.asBoolean
    }

    private fun JsonObject.string(key: String): String? {
        val value = get(key) ?: return null
        if (value.isJsonNull) return null
        if (!value.isJsonPrimitive || !value.asJsonPrimitive.isString) throw IOException("Invalid field")
        return value.asString
    }
}
