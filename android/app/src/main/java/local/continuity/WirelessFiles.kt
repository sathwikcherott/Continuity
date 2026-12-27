package local.continuity

import android.content.Context
import android.os.Environment
import com.google.gson.GsonBuilder
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal fun filesEnabled(context: Context) = Environment.isExternalStorageManager() &&
    context.getSharedPreferences("continuity-trust", Context.MODE_PRIVATE).getBoolean("wirelessFiles", false)

internal fun enableFiles(context: Context, enabled: Boolean) {
    context.getSharedPreferences("continuity-trust", Context.MODE_PRIVATE).edit()
        .putBoolean("wirelessFiles", enabled).apply()
}

// Only resolve ordinary, visible children of primary shared storage. Never accept a URI from a peer.
internal class SharedStorage(private val root: File) {
    data class Entry(val name: String, val isDirectory: Boolean)

    fun resolve(path: List<String>): File {
        require(path.size <= 128)
        require(!(path.size >= 2 && path[0].equals("Android", true) && restricted(path[1])))
        var current = root.canonicalFile
        for (name in path) {
            require(Wire.validFilename(name))
            val child = File(current, name)
            require(child.canonicalFile == child && !Files.isSymbolicLink(child.toPath()))
            current = child
        }
        return current
    }

    private fun restricted(name: String) = name.equals("data", true) || name.equals("obb", true)

    fun list(path: List<String>, active: () -> Boolean = { true }, emit: (List<Entry>) -> Unit) {
        val directory = resolve(path).toPath()
        require(Files.isDirectory(directory, NOFOLLOW_LINKS))
        Files.newDirectoryStream(directory).use { children ->
            val batch = mutableListOf<Entry>()
            for (child in children) {
                check(active())
                val name = child.fileName.toString()
                if (path.singleOrNull().equals("Android", true) && restricted(name)) continue
                if (!Wire.validFilename(name)) continue
                val folder = Files.isDirectory(child, NOFOLLOW_LINKS)
                if (!folder && !Files.isRegularFile(child, NOFOLLOW_LINKS)) continue
                batch.add(Entry(name, folder))
                if (batch.size == 32) {
                    emit(batch.toList())
                    batch.clear()
                }
            }
            if (batch.isNotEmpty()) emit(batch)
        }
    }
}

// One bounded job per authenticated connection. No scans, watchers or listening ports while idle.
internal class WirelessFiles(private val context: Context, private val worker: Executor) {
    private val busy = AtomicBoolean()
    private val replies = ArrayBlockingQueue<Wire.Message>(8)
    @Volatile private var closed = false
    private val gson by lazy { GsonBuilder().disableHtmlEscaping().create() }
    private data class Request(val action: String, val path: List<String>)
    private data class Response(val status: String, val entries: List<SharedStorage.Entry>? = null)

    fun poll() = replies.poll()
    fun close() { closed = true; replies.clear() }

    fun request(id: String, payload: String, enqueue: (File) -> Boolean) {
        fun respond(status: String, entries: List<SharedStorage.Entry>? = null): Boolean {
            val json = gson.toJson(Response(status, entries))
            return !closed && replies.offer(Wire.Message("storage-result", text = "$id\n$json"), 2, TimeUnit.SECONDS)
        }
        if (!busy.compareAndSet(false, true)) {
            replies.offer(Wire.Message("storage-result", text = "$id\n{\"status\":\"busy\"}"))
            return
        }
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(60)
        worker.execute {
            try {
                if (closed || System.nanoTime() >= deadline) return@execute
                if (!filesEnabled(context)) {
                    respond("denied")
                    return@execute
                }
                val request = gson.fromJson(payload, Request::class.java)
                val storage = SharedStorage(Environment.getExternalStorageDirectory())
                when (request.action) {
                    "list" -> {
                        var count = 0
                        storage.list(request.path, active = { !closed && System.nanoTime() < deadline }) { entries ->
                            count += entries.size
                            check(count <= 50000 && filesEnabled(context) && respond("items", entries))
                        }
                        respond("done")
                    }
                    "copy" -> {
                        val file = storage.resolve(request.path)
                        require(Files.isRegularFile(file.toPath(), NOFOLLOW_LINKS))
                        if (!closed && !enqueue(file)) respond("busy")
                    }
                    else -> respond("failed")
                }
            } catch (_: Exception) {
                respond("failed")
            } finally {
                busy.set(false)
            }
        }
    }
}
