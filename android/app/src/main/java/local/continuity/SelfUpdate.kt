package local.continuity

import android.app.Application
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

internal data class UpdateIdentity(val name: String, val version: Long, val signers: Set<String>) {
    fun accepts(candidate: UpdateIdentity): Boolean =
        candidate.name == name && candidate.version > version &&
            signers.isNotEmpty() && candidate.signers == signers
}

private fun PackageInfo.identity() = UpdateIdentity(
    packageName, longVersionCode,
    signingInfo?.apkContentsSigners.orEmpty().map { it.toCharsString() }.toSet()
)

internal class SelfUpdate(private val app: Application) {
    private val prefs = app.getSharedPreferences("continuity-trust", Context.MODE_PRIVATE)
    private val manager = app.packageManager
    private val installer = manager.packageInstaller
    private val active = AtomicBoolean()
    private val sessionKey = "selfUpdateSession"
    private val enabledKey = "selfUpdateEnabled"
    var enabled by mutableStateOf(prefs.getBoolean(enabledKey, false))
        private set
    var allowed by mutableStateOf(manager.canRequestPackageInstalls())
        private set
    var status by mutableStateOf<String?>(null)
        private set
    var confirmation by mutableStateOf<Intent?>(null)
        private set

    fun refreshPermission() {
        allowed = manager.canRequestPackageInstalls()
    }

    fun configure(value: Boolean) {
        refreshPermission()
        enabled = value && allowed
        prefs.edit().putBoolean(enabledKey, enabled).apply()
        status = null
        if (!enabled) clearSession()
    }

    private fun clearSession() {
        val id = prefs.getInt(sessionKey, -1)
        prefs.edit().remove(sessionKey).apply()
        confirmation = null
        if (id >= 0) runCatching { installer.abandonSession(id) }
    }

    // Called only by the authenticated file-end handler, after the transfer digest matched.
    fun received(name: String, uri: Uri, expected: String, peer: String) {
        if (!enabled || !name.endsWith(".apk", true) || !active.compareAndSet(false, true)) return
        thread(name = "Continuity APK check") {
            try {
                if (!trusted(peer)) return@thread
                val copy = File.createTempFile("update-", ".apk", app.cacheDir)
                try {
                    val digest = MessageDigest.getInstance("SHA-256")
                    requireNotNull(app.contentResolver.openInputStream(uri)).use { input ->
                        copy.outputStream().use { output ->
                            val buffer = ByteArray(128 * 1024)
                            var total = 0L
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                total += n
                                require(total <= 256L * 1024 * 1024)
                                digest.update(buffer, 0, n)
                                output.write(buffer, 0, n)
                            }
                        }
                    }
                    // The public download could have changed. Inspect and install only this private snapshot.
                    if (Wire.hex(digest.digest()) != expected) return@thread
                    val flags = PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong())
                    val candidate = manager.getPackageArchiveInfo(copy.path, flags) ?: return@thread
                    val current = manager.getPackageInfo(app.packageName, flags)
                    if (!current.identity().accepts(candidate.identity())) return@thread
                    if (!manager.canRequestPackageInstalls()) {
                        report("Allow installs from Continuity in Device details to receive updates.")
                        return@thread
                    }
                    stage(copy, peer)
                } finally {
                    copy.delete()
                }
            } catch (_: Exception) {
                report("Automatic update unavailable. The APK is in Transfers.")
            } finally {
                active.set(false)
            }
        }
    }

    private fun trusted(peer: String) = prefs.getBoolean(enabledKey, false) &&
        prefs.getString("macPinV1", null) == peer

    private fun report(message: String) {
        app.mainExecutor.execute { if (enabled) status = message }
    }

    private fun stage(copy: File, peer: String) {
        if (!trusted(peer)) return
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(app.packageName)
            setSize(copy.length())
            setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                session.openWrite("base.apk", 0, copy.length()).use { output ->
                    copy.inputStream().use { it.copyTo(output, 128 * 1024) }
                    session.fsync(output)
                }
            }
            app.mainExecutor.execute {
                if (!trusted(peer) || !manager.canRequestPackageInstalls()) {
                    runCatching { installer.abandonSession(id) }
                    return@execute
                }
                clearSession()
                prefs.edit().putInt(sessionKey, id).apply()
                try {
                    // PackageInstaller fills in the status extras. Keep the mutable callback explicit and private.
                    val callback = Intent(app, UpdateReceiver::class.java).setAction("local.continuity.UPDATE_RESULT")
                    val result = PendingIntent.getBroadcast(app, id, callback, PendingIntent.FLAG_MUTABLE)
                    installer.openSession(id).use { it.commit(result.intentSender) }
                    status = "Installing Continuity update…"
                } catch (_: Exception) {
                    clearSession()
                    status = "Couldn’t start the update. Open the APK in Transfers."
                }
            }
        } catch (error: Exception) {
            runCatching { installer.abandonSession(id) }
            throw error
        }
    }

    fun result(intent: Intent) {
        val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        if (id < 0 || id != prefs.getInt(sessionKey, -1)) return
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                confirmation = intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                status = "Android needs approval to finish the Continuity update."
            }
            PackageInstaller.STATUS_SUCCESS -> replaced()
            else -> {
                clearSession()
                status = "Update didn’t finish. You can retry from Transfers."
            }
        }
    }

    fun replaced() {
        prefs.edit().remove(sessionKey).apply()
        confirmation = null
        status = "Continuity updated."
    }
}

class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val phone = (context.applicationContext as ContinuityApplication).phone
        when (intent.action) {
            Intent.ACTION_MY_PACKAGE_REPLACED -> {
                phone.updates.replaced()
                phone.ensureLinkService()
            }
            "local.continuity.UPDATE_RESULT" -> phone.updates.result(intent)
        }
    }
}
