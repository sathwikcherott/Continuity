package local.continuity

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.AudioManager
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.roundToInt

internal class MirrorLink {
    val id = UUID.randomUUID().toString()
    val frame = AtomicReference<ByteArray?>()
    @Volatile var sharing = false
    @Volatile var controls = false
    private val inputSlots = Semaphore(8)
    // Only inspected or changed on the main thread.
    var capture: ScreenMirrorService? = null

    fun stop() {
        val link = this
        main.post { link.capture?.stopSelf() }
    }

    fun input(message: String) {
        val link = this
        if (!sharing || !controls || !inputSlots.tryAcquire()) return
        main.post {
            try {
                val service = link.capture
                if (current.get() === link && sharing && controls && service != null) {
                    if (message == "volume-up" || message == "volume-down") {
                        runCatching {
                            service.getSystemService(AudioManager::class.java).adjustVolume(
                                if (message == "volume-up") AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER,
                                AudioManager.FLAG_SHOW_UI
                            )
                        }
                    } else {
                        runCatching { MirrorAccessService.instance?.applyInput(message, service.screenBounds()) }
                    }
                }
            } finally {
                inputSlots.release()
            }
        }
    }

    companion object {
        val current = AtomicReference<MirrorLink?>()
        val main = Handler(Looper.getMainLooper())
    }
}

class ScreenMirrorService : Service() {
    private var link: MirrorLink? = null
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    @Volatile private var reader: ImageReader? = null
    private var worker: HandlerThread? = null
    private var lastFrame = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") {
            stopSelf()
            return START_NOT_STICKY
        }
        if (projection != null) return START_NOT_STICKY
        val owner = MirrorLink.current.get()?.takeIf { it.id == intent?.getStringExtra("link") }
        val grant = intent?.getParcelableExtra("grant", Intent::class.java)
        if (owner == null || grant == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        val channel = "continuity_screen"
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(channel, "Screen sharing", NotificationManager.IMPORTANCE_LOW))
        val stop = Intent(this, ScreenMirrorService::class.java).setAction("stop")
        val stopAction = PendingIntent.getService(this, 0, stop, PendingIntent.FLAG_IMMUTABLE)
        startForeground(54523, Notification.Builder(this, channel)
            .setSmallIcon(android.R.drawable.ic_menu_camera)
            .setContentTitle("Sharing your screen with your Mac")
            .addAction(Notification.Action.Builder(null, "Stop sharing", stopAction).build())
            .setOngoing(true).build(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)

        try {
            link = owner
            owner.capture = this
            val thread = HandlerThread("Continuity screen frames").also { it.start() }
            worker = thread
            val media = getSystemService(MediaProjectionManager::class.java).getMediaProjection(android.app.Activity.RESULT_OK, grant)
            projection = media
            media.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() { stopSelf() }
                override fun onCapturedContentResize(width: Int, height: Int) {
                    val bounds = screenBounds()
                    owner.controls = (width == bounds.width() && height == bounds.height()) ||
                        (width == bounds.height() && height == bounds.width())
                    if (owner.sharing) runCatching { captureSize(width, height, Handler(thread.looper), owner) }
                        .onFailure { stopSelf() }
                }
            }, MirrorLink.main)
            val bounds = screenBounds()
            captureSize(bounds.width(), bounds.height(), Handler(thread.looper), owner)
            owner.controls = true
            owner.sharing = true
        } catch (_: Exception) {
            stopSelf()
        }
        return START_NOT_STICKY
    }

    internal fun screenBounds(): Rect = getSystemService(WindowManager::class.java).maximumWindowMetrics.bounds

    private fun captureSize(width: Int, height: Int, handler: Handler, owner: MirrorLink) {
        if (width <= 0 || height <= 0) return
        val scale = minOf(1.0, 1200.0 / maxOf(width, height))
        val w = (width * scale).roundToInt().coerceAtLeast(1)
        val h = (height * scale).roundToInt().coerceAtLeast(1)
        if (reader?.width == w && reader?.height == h) return
        val density = resources.displayMetrics.densityDpi
        val replacement = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2)
        var padded: Bitmap? = null
        var paddingBuffer: ByteBuffer? = null
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val bounds = Rect(0, 0, w, h)
        replacement.setOnImageAvailableListener({ source ->
            runCatching {
                source.acquireLatestImage()?.use { image ->
                    val now = SystemClock.elapsedRealtime()
                    if (!owner.sharing || MirrorLink.current.get() !== owner || source !== reader || now - lastFrame < 100) return@use
                    lastFrame = now
                    val plane = image.planes[0]
                    val stride = plane.rowStride / plane.pixelStride
                    val pixels = padded ?: Bitmap.createBitmap(stride, h, Bitmap.Config.ARGB_8888).also { padded = it }
                    val raw = plane.buffer
                    val input = if (raw.remaining() >= pixels.byteCount) raw else {
                        val paddedInput = paddingBuffer ?: ByteBuffer.allocateDirect(pixels.byteCount).also { paddingBuffer = it }
                        paddedInput.clear()
                        paddedInput.put(raw)
                        paddedInput.rewind()
                        paddedInput
                    }
                    pixels.copyPixelsFromBuffer(input)
                    canvas.drawBitmap(pixels, bounds, bounds, null)
                    val bytes = ByteArrayOutputStream()
                    if (bitmap.compress(Bitmap.CompressFormat.JPEG, 62, bytes) && bytes.size() <= Wire.mirrorFrameLimit) {
                        owner.frame.set(bytes.toByteArray())
                    }
                }
            }
        }, handler)
        val previous = reader
        reader = replacement
        val existing = display
        if (existing == null) {
            display = requireNotNull(projection).createVirtualDisplay("Continuity", w, h, density,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, replacement.surface, null, handler)
        } else {
            existing.resize(w, h, density)
            existing.surface = replacement.surface
        }
        previous?.close()
    }

    override fun onDestroy() {
        link?.let {
            it.sharing = false
            it.controls = false
            it.frame.set(null)
            if (it.capture === this) it.capture = null
        }
        display?.release()
        reader?.close()
        projection?.stop()
        worker?.quitSafely()
        super.onDestroy()
    }
}

class MirrorAccessService : AccessibilityService() {
    override fun onServiceConnected() { instance = this }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}
    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    internal fun applyInput(message: String, bounds: Rect) {
        val command = message.substringBefore(' ')
        val data = message.substringAfter(' ', "")
        when (command) {
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "lock" -> performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
            "volume-up", "volume-down" -> getSystemService(AudioManager::class.java).adjustVolume(
                if (command == "volume-up") AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI)
            "text", "delete" -> {
                val node = findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return
                if (!node.isEditable || node.isPassword) return
                val text = node.text?.toString().orEmpty()
                val start = node.textSelectionStart.takeIf { it in 0..text.length } ?: text.length
                val end = node.textSelectionEnd.takeIf { it in start..text.length } ?: start
                val updated = if (command == "delete") text.removeRange(if (start == end) maxOf(0, start - 1) else start, end)
                    else text.replaceRange(start, end, data)
                val args = Bundle().apply {
                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, updated)
                }
                node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
            }
            "tap", "swipe" -> {
                val coordinates = data.split(' ').map { it.toFloatOrNull()?.takeIf { value -> value in 0f..1f } ?: return }
                if (coordinates.size != (if (command == "tap") 2 else 4)) return
                fun x(index: Int) = bounds.left + coordinates[index] * (bounds.width() - 1)
                fun y(index: Int) = bounds.top + coordinates[index] * (bounds.height() - 1)
                val path = Path().apply {
                    moveTo(x(0), y(1))
                    if (command == "swipe") lineTo(x(2), y(3))
                }
                val stroke = GestureDescription.StrokeDescription(path, 0, if (command == "tap") 55 else 180)
                dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
            }
        }
    }

    companion object {
        internal var instance: MirrorAccessService? = null
    }
}
