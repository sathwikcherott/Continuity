package local.continuity

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import android.provider.MediaStore.Files.FileColumns
import android.provider.MediaStore.MediaColumns
import android.util.Size
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.IOException
import java.util.Base64
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ExecutorService
import java.util.concurrent.Semaphore

internal fun canBrowsePhotos(context: Context) = listOf(
    Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO,
    Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED
).any { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

internal class WirelessPhotos(private val context: Context, private val reader: ExecutorService) {
    private val slots = Semaphore(6)
    private val replies = ArrayBlockingQueue<Wire.Message>(6)
    @Volatile private var closed = false

    fun request(id: String, payload: String, save: (Uri, String?) -> Boolean) {
        if (!slots.tryAcquire()) throw IOException("Too many photo requests")
        reader.execute {
            if (closed) {
                slots.release()
                return@execute
            }
            val reply = try {
                if (canBrowsePhotos(context)) handle(id, JSONObject(payload), save) else status("denied")
            } catch (_: SecurityException) {
                status("denied")
            } catch (_: Exception) {
                status("failed")
            }
            if (closed || !replies.offer(Wire.Message("photos-result", text = "$id\n$reply"))) {
                slots.release()
            }
        }
    }

    fun flush(output: DataOutputStream) {
        repeat(6) {
            val reply = replies.poll() ?: return
            slots.release()
            Wire.write(output, if (canBrowsePhotos(context)) reply else {
                val (id, _) = requireNotNull(Wire.splitSmsFrame(reply.text))
                Wire.Message("photos-result", text = "$id\n${status("denied")}")
            })
        }
    }

    fun close() { closed = true }

    private fun handle(id: String, request: JSONObject, save: (Uri, String?) -> Boolean): JSONObject {
        return when (request.getString("action")) {
            "list" -> list(request.getString("album"), request.getInt("offset"))
            "thumbnail", "preview" -> {
                val item = request.getString("item")
                val uri = itemUri(item) ?: return status("failed")
                val large = request.getString("action") == "preview"
                if (large && item.endsWith(":v")) return status("failed")
                thumbnail(uri, large)
            }
            "save", "video" -> {
                val key = request.getString("item")
                val preview = request.getString("action") == "video"
                if (preview && !key.endsWith(":v")) return status("failed")
                val uri = itemUri(key) ?: return status("failed")
                if (!isReadable(uri)) status("denied")
                else status(if (save(uri, id.takeIf { preview })) "queued" else "busy")
            }
            else -> status("failed")
        }
    }

    private fun list(album: String, offset: Int): JSONObject {
        if (offset !in 0..1_000_000) return status("failed")
        val scope = when (album) {
            "all" -> ""
            "camera" -> " AND ${MediaColumns.RELATIVE_PATH} LIKE 'DCIM/Camera/%'"
            "screenshots" -> " AND (${MediaColumns.RELATIVE_PATH} LIKE 'Pictures/Screenshots/%' OR ${MediaColumns.RELATIVE_PATH} LIKE 'DCIM/Screenshots/%')"
            else -> return status("failed")
        }
        val items = JSONArray()
        val pageSize = 24
        val query = Bundle().apply {
            putString(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION,
                "${FileColumns.MEDIA_TYPE} IN (?, ?)$scope")
            putStringArray(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                arrayOf(FileColumns.MEDIA_TYPE_IMAGE.toString(), FileColumns.MEDIA_TYPE_VIDEO.toString()))
            putString(android.content.ContentResolver.QUERY_ARG_SQL_SORT_ORDER,
                "${MediaColumns.DATE_ADDED} DESC, ${MediaColumns._ID} DESC")
            putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, pageSize + 1)
            putInt(android.content.ContentResolver.QUERY_ARG_OFFSET, offset)
        }
        val projection = arrayOf(MediaColumns._ID, MediaColumns.VOLUME_NAME, FileColumns.MEDIA_TYPE,
            MediaColumns.DISPLAY_NAME, MediaColumns.SIZE, MediaColumns.WIDTH, MediaColumns.HEIGHT)
        var consumed = 0
        val more = context.contentResolver.query(MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL),
            projection, query, null)?.use { rows ->
            while (consumed < pageSize && rows.moveToNext()) {
                consumed++
                val volume = rows.getString(1) ?: continue
                val name = rows.getString(3)?.takeIf(Wire::validFilename) ?: continue
                val video = rows.getInt(2) == FileColumns.MEDIA_TYPE_VIDEO
                items.put(JSONObject().apply {
                    put("id", "$volume:${rows.getLong(0)}:${if (video) "v" else "i"}")
                    put("name", name)
                    put("video", video)
                    put("size", rows.getLong(4).coerceAtLeast(0L))
                    put("width", rows.getInt(5).coerceAtLeast(0))
                    put("height", rows.getInt(6).coerceAtLeast(0))
                })
            }
            rows.moveToNext()
        } ?: return status("failed")
        return status("ok").put("items", items).apply { if (more) put("next", offset + consumed) }
    }

    private fun itemUri(key: String): Uri? {
        val (volume, id, type) = key.split(':').takeIf { it.size == 3 } ?: return null
        if (!volume.matches(Regex("[a-zA-Z0-9_-]{1,64}"))) return null
        val row = id.toLongOrNull()?.takeIf { it > 0 } ?: return null
        val collection = when (type) {
            "v" -> MediaStore.Video.Media.getContentUri(volume)
            "i" -> MediaStore.Images.Media.getContentUri(volume)
            else -> return null
        }
        return ContentUris.withAppendedId(collection, row)
    }

    private fun isReadable(uri: Uri): Boolean =
        context.contentResolver.query(uri, arrayOf(MediaColumns._ID), null, null, null)
            ?.use { it.moveToFirst() } == true

    private fun thumbnail(uri: Uri, large: Boolean): JSONObject {
        val sizes = if (large) listOf(640, 384) else listOf(192)
        for (size in sizes) {
            val bitmap = context.contentResolver.loadThumbnail(uri, Size(size, size), null)
            try {
                val output = ByteArrayOutputStream()
                for (quality in listOf(75, 55, 35)) {
                    output.reset()
                    if (bitmap.compress(Bitmap.CompressFormat.JPEG, quality, output) && output.size() <= 16_000) {
                        return status("ok").put("thumbnail", Base64.getEncoder().encodeToString(output.toByteArray()))
                    }
                }
            } finally {
                bitmap.recycle()
            }
        }
        return status("failed")
    }

    private fun status(value: String) = JSONObject().put("status", value)
}
