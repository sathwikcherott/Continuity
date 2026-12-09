package local.continuity

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Telephony.Sms
import com.google.gson.GsonBuilder
import java.io.DataOutputStream
import java.io.IOException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Future

internal data class SmsDraft(val address: String, val body: String) {
    fun intent() = Intent(Intent.ACTION_SENDTO, Uri.fromParts("smsto", address, null))
        .putExtra("sms_body", body)

    companion object {
        fun parse(value: String): SmsDraft? {
            val split = value.indexOf('\n')
            if (split !in 1..40) return null
            val address = value.substring(0, split)
            val body = value.substring(split + 1)
            if (!address.any { it in '0'..'9' } ||
                address.any { it !in '0'..'9' && it !in " ()+-" } ||
                body.isBlank() || body.toByteArray(Charsets.UTF_8).size > Wire.textLimit
            ) return null
            return SmsDraft(address, body)
        }
    }
}

internal fun hasSmsAccess(context: Context): Boolean =
    context.checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED

internal class SmsSync(private val context: Context, private val reader: ExecutorService) {
    private val gson = GsonBuilder().disableHtmlEscaping().create()
    private var pending: Future<List<Wire.Message>>? = null
    private var frames: Iterator<Wire.Message>? = null

    @Synchronized fun request() {
        if (pending != null || frames != null) return
        pending = reader.submit<List<Wire.Message>> {
            if (!hasSmsAccess(context)) return@submit listOf(Wire.Message("sms-denied"))
            try {
                readMessages()
            } catch (_: SecurityException) {
                listOf(Wire.Message("sms-denied"))
            } catch (_: RuntimeException) {
                listOf(Wire.Message("sms-error"))
            } catch (_: IOException) {
                listOf(Wire.Message("sms-error"))
            }
        }
    }

    @Synchronized fun flush(output: DataOutputStream) {
        val request = pending
        if (request?.isDone == true) {
            frames = request.get().iterator()
            pending = null
        }
        val available = frames ?: return
        if (!hasSmsAccess(context)) {
            frames = null
            Wire.write(output, Wire.Message("sms-denied"))
            return
        }
        repeat(8) {
            if (!available.hasNext()) {
                frames = null
                return
            }
            Wire.write(output, available.next())
        }
        if (!available.hasNext()) frames = null
    }

    @Synchronized fun close() {
        pending?.cancel(true)
        pending = null
        frames = null
    }

    private fun readMessages(): List<Wire.Message> {
        data class Item(val id: Long, val thread: Long, val address: String,
                        val body: String, val date: Long, val outgoing: Boolean)

        val messages = mutableListOf<Wire.Message>()
        val columns = arrayOf(Sms._ID, Sms.THREAD_ID, Sms.ADDRESS, Sms.BODY, Sms.DATE, Sms.TYPE)
        context.contentResolver.query(Sms.CONTENT_URI, columns,
            "${Sms.TYPE} IN (?, ?)", arrayOf(Sms.MESSAGE_TYPE_INBOX.toString(), Sms.MESSAGE_TYPE_SENT.toString()),
            "${Sms.DATE} DESC, ${Sms._ID} DESC")?.use { cursor ->
            while (messages.size < 150 && cursor.moveToNext() && !Thread.currentThread().isInterrupted) {
                val address = cursor.getString(2).orEmpty().filterNot(Char::isISOControl).trim()
                val body = cursor.getString(3).orEmpty().take(1024)
                if (address.isEmpty() || address.toByteArray(Charsets.UTF_8).size > 255 ||
                    body.isEmpty() || cursor.getLong(0) <= 0 || cursor.getLong(1) <= 0 || cursor.getLong(4) < 0) continue
                val row = Item(cursor.getLong(0), cursor.getLong(1), address, body, cursor.getLong(4),
                    cursor.getInt(5) == Sms.MESSAGE_TYPE_SENT)
                val frame = Wire.Message("sms-item", text = gson.toJson(row))
                if (frame.valid()) messages.add(frame)
            }
        } ?: throw IOException("SMS provider unavailable")
        messages.add(Wire.Message("sms-end"))
        return messages
    }
}
