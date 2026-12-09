package local.continuity

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.provider.ContactsContract.CommonDataKinds.Email
import android.provider.ContactsContract.CommonDataKinds.Phone
import android.provider.ContactsContract.CommonDataKinds.StructuredName
import android.provider.ContactsContract.Contacts
import android.provider.ContactsContract.Data
import java.io.IOException
import java.security.MessageDigest

internal fun canReadPhoneContacts(context: Context): Boolean =
    context.checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

internal fun readPhoneContacts(context: Context): List<Wire.Contact> {
    data class Row(val key: String, var name: String, val phones: MutableSet<String> = linkedSetOf(),
                   val emails: MutableSet<String> = linkedSetOf(), var detailBytes: Int = 0)

    val resolver = context.contentResolver
    val rows = linkedMapOf<Long, Row>()
    resolver.query(Contacts.CONTENT_URI, arrayOf(Contacts._ID, Contacts.LOOKUP_KEY,
        Contacts.DISPLAY_NAME_PRIMARY, Contacts.DISPLAY_NAME_ALTERNATIVE),
        null, null, null)?.use { cursor ->
        while (cursor.moveToNext()) {
            if (Thread.currentThread().isInterrupted) throw InterruptedException()
            val id = cursor.getLong(0)
            val key = cursor.getString(1)?.takeIf { it.isNotEmpty() } ?: "contact-id:$id"
            val name = cursor.getString(2).orEmpty().boundedContactText(512)
                .ifEmpty { cursor.getString(3).orEmpty().boundedContactText(512) }
            rows[id] = Row(key, name)
            if (rows.size > 50_000) throw IOException("Contacts exceed sync limit")
        }
    } ?: throw IOException("Contacts are unavailable")

    resolver.query(Data.CONTENT_URI, arrayOf(Data.CONTACT_ID, Data.MIMETYPE, Data.DATA1),
        "${Data.MIMETYPE} IN (?, ?, ?)",
        arrayOf(Phone.CONTENT_ITEM_TYPE, Email.CONTENT_ITEM_TYPE, StructuredName.CONTENT_ITEM_TYPE), null)?.use { cursor ->
        while (cursor.moveToNext()) {
            if (Thread.currentThread().isInterrupted) throw InterruptedException()
            val row = rows[cursor.getLong(0)] ?: continue
            val mimeType = cursor.getString(1)
            if (mimeType == StructuredName.CONTENT_ITEM_TYPE) {
                if (row.name.isEmpty()) row.name = cursor.getString(2).orEmpty().boundedContactText(512)
                continue
            }
            if (row.phones.size + row.emails.size >= 32) continue
            val value = cursor.getString(2).orEmpty().boundedContactText(256)
            if (value.isEmpty()) continue
            val length = value.toByteArray(Charsets.UTF_8).size
            if (row.detailBytes + length > 4_096) continue
            val details = if (mimeType == Phone.CONTENT_ITEM_TYPE) row.phones else row.emails
            if (details.add(value)) row.detailBytes += length
        }
    } ?: throw IOException("Contact details are unavailable")

    val digest = MessageDigest.getInstance("SHA-256")
    return rows.values.filter { it.name.isNotEmpty() || it.phones.isNotEmpty() || it.emails.isNotEmpty() }.map { row ->
        Wire.Contact(Wire.hex(digest.digest(row.key.toByteArray(Charsets.UTF_8))), row.name,
            row.phones.toList(), row.emails.toList())
    }
}

private fun String.boundedContactText(maxBytes: Int): String {
    val clean = filterNot(Char::isISOControl).trim()
    val bytes = clean.toByteArray(Charsets.UTF_8)
    if (bytes.size <= maxBytes) return clean
    var end = maxBytes
    while (bytes[end].toInt() and 0xc0 == 0x80) end--
    return String(bytes, 0, end, Charsets.UTF_8)
}
