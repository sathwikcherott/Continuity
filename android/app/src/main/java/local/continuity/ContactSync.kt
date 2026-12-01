package local.continuity

import android.content.Context
import java.io.DataOutputStream
import java.util.concurrent.ExecutorService
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicBoolean

internal class ContactSync(private val context: Context, private val reader: ExecutorService) {
    private val requested = AtomicBoolean(true)
    private var advertisedAccess: Boolean? = null
    private var reading: Future<List<Wire.Contact>>? = null
    private var sending: Iterator<Wire.Contact>? = null
    private var closed = false

    fun request() { requested.set(true) }

    @Synchronized
    fun flush(output: DataOutputStream) {
        if (closed) return
        val allowed = canReadPhoneContacts(context)
        if (allowed != advertisedAccess) {
            advertisedAccess = allowed
            Wire.write(output, Wire.Message("contacts-access", text = if (allowed) "allowed" else "denied"))
            if (allowed) request()
        }
        if (!allowed) {
            reading?.cancel(true)
            reading = null
            sending = null
            return
        }

        val pending = reading
        if (pending?.isDone == true) {
            reading = null
            val contacts = runCatching { pending.get() }.getOrNull()
            if (contacts == null) {
                Wire.write(output, Wire.Message("contacts-error"))
            } else {
                Wire.write(output, Wire.Message("contacts-begin"))
                sending = contacts.iterator()
            }
        }

        val batch = sending
        if (batch != null) {
            repeat(24) {
                if (!batch.hasNext()) {
                    Wire.write(output, Wire.Message("contacts-end"))
                    sending = null
                    return
                }
                Wire.write(output, Wire.Message("contact", contact = batch.next()))
            }
        } else if (reading == null && requested.getAndSet(false)) {
            reading = reader.submit<List<Wire.Contact>> { readPhoneContacts(context) }
        }
    }

    @Synchronized
    fun close() {
        closed = true
        reading?.cancel(true)
        reading = null
        sending = null
    }
}
