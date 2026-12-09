package local.continuity

import android.content.ContentResolver
import android.content.ContentValues
import android.net.Uri
import android.os.Environment
import android.os.StatFs
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import java.io.Closeable
import java.io.IOException
import java.io.OutputStream
import java.security.MessageDigest
import java.util.Locale

internal class IncomingFile(
    val id: String, val name: String, val total: Long?, private val limit: Long,
    private val destination: Destination, val uri: Uri? = null
) : Closeable {
    class Destination(val output: OutputStream, val publish: () -> Unit, val discard: () -> Unit)

    private val hash = MessageDigest.getInstance("SHA-256")
    private var published = false
    private var closed = false

    var size = 0L
        private set

    fun append(bytes: ByteArray) {
        check(!closed)
        if (bytes.size > (total ?: limit) - size) throw IOException("File exceeds size limit")
        destination.output.write(bytes)
        hash.update(bytes)
        size += bytes.size
    }

    fun complete(expected: String): Boolean {
        closeOutput()
        if ((total != null && total != size) || Wire.hex(hash.digest()) != expected) return false
        destination.publish()
        published = true
        return true
    }

    override fun close() {
        try { closeOutput() } finally { if (!published) destination.discard() }
    }

    private fun closeOutput() {
        if (!closed) {
            closed = true
            destination.output.close()
        }
    }

    companion object {
        private const val storageHeadroom = 1024L * 1024L
        val downloadsPath get() = "${Environment.DIRECTORY_DOWNLOADS}/Continuity/"

        fun mimeType(name: String): String? = MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase(Locale.ROOT))

        internal fun hasAvailableSpace(total: Long?, available: Long): Boolean =
            total == null || (available >= storageHeadroom && total <= available - storageHeadroom)

        fun open(resolver: ContentResolver, id: String, name: String, total: Long?, limit: Long): IncomingFile {
            if (!Wire.validFilename(name) || (total != null && total !in 0..limit)) {
                throw IOException("Invalid download metadata")
            }
            val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            val available = runCatching { StatFs(downloads.path).availableBytes }.getOrElse {
                throw IOException("Could not check available storage", it)
            }
            if (!hasAvailableSpace(total, available)) throw IOException("Not enough free storage")
            val type = mimeType(name) ?: "application/octet-stream"
            val pending = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, type)
                put(MediaStore.Downloads.RELATIVE_PATH, downloadsPath)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, pending)
                ?: throw IOException("Could not create download")
            val discard = { runCatching { resolver.delete(uri, null, null) }; Unit }
            try {
                val output = resolver.openOutputStream(uri)?.buffered(Wire.binaryChunkLimit)
                    ?: throw IOException("Could not open download")
                return IncomingFile(id, name, total, limit, Destination(output, publish = {
                    val ready = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
                    if (resolver.update(uri, ready, null, null) != 1) throw IOException("Could not publish download")
                }, discard = discard), uri)
            } catch (error: Exception) {
                discard()
                throw error
            }
        }
    }
}
