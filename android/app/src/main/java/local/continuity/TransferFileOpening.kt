package local.continuity

import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.MediaStore.Downloads
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.IOException

internal suspend fun openTransferFile(context: Context, transfer: TransferRecord): String? {
    if (transfer.sent && transfer.uri == null) return "This older entry only saved the file name. Open the original from My Files."
    val resolver = context.contentResolver
    val intent = withContext(Dispatchers.IO) {
        try {
            val uri = transfer.uri ?: findLegacyDownload(resolver, transfer) ?: return@withContext null
            if (uri.scheme != ContentResolver.SCHEME_CONTENT) return@withContext null
            resolver.openFileDescriptor(uri, "r")?.use { } ?: return@withContext null
            // Some document providers report transferred APKs as ZIP or generic binary data.
            val type = if (transfer.name.endsWith(".apk", ignoreCase = true)) {
                "application/vnd.android.package-archive"
            } else {
                resolver.getType(uri)?.takeUnless { it == "application/octet-stream" }
                    ?: IncomingFile.mimeType(transfer.name) ?: "application/octet-stream"
            }
            Intent(Intent.ACTION_VIEW).setDataAndType(uri, type)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: IOException) {
            null
        } catch (_: SecurityException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        }
    } ?: return "This file is missing or Continuity can no longer access it."

    return try {
        context.startActivity(intent)
        null
    } catch (_: ActivityNotFoundException) {
        "No app on this phone can open this file type."
    } catch (_: SecurityException) {
        "Android blocked opening this file. Try opening it in My Files."
    }
}

private fun findLegacyDownload(resolver: ContentResolver, transfer: TransferRecord): Uri? {
    val collection = Downloads.EXTERNAL_CONTENT_URI
    val completedAt = transfer.completedAt / 1_000
    // Old history only stored the name and time. Avoid opening a different download with the same name.
    val extensionStart = transfer.name.lastIndexOf('.').takeIf { it > 0 } ?: transfer.name.length
    val stem = Regex.escape(transfer.name.substring(0, extensionStart))
    val extension = Regex.escape(transfer.name.substring(extensionStart))
    val filename = Regex("$stem(?: \\([0-9]+\\))?$extension")
    return resolver.query(
        collection,
        arrayOf(Downloads._ID, Downloads.DISPLAY_NAME),
        "${Downloads.RELATIVE_PATH} = ? AND " +
            "${Downloads.IS_PENDING} = 0 AND ${Downloads.DATE_MODIFIED} BETWEEN ? AND ?",
        arrayOf(IncomingFile.downloadsPath, (completedAt - 120).toString(), (completedAt + 120).toString()),
        null
    )?.use { cursor ->
        var match: Uri? = null
        while (cursor.moveToNext()) {
            if (!filename.matches(cursor.getString(1))) continue
            if (match != null) return@use null
            match = ContentUris.withAppendedId(collection, cursor.getLong(0))
        }
        match
    }
}
