package local.continuity

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.telephony.SmsManager
import android.telephony.SubscriptionManager

private const val directSmsKey = "directSending"

private fun smsPreferences(context: Context) = context.getSharedPreferences("continuity-sms", Context.MODE_PRIVATE)

internal fun setDirectSmsEnabled(context: Context, enabled: Boolean) {
    smsPreferences(context).edit().putBoolean(directSmsKey, enabled).apply()
}

internal fun canSendDirectSms(context: Context): Boolean =
    smsPreferences(context).getBoolean(directSmsKey, false) &&
        context.checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED

// Invoked on the main thread. A single request spans all parts of one SMS.
internal class DirectSmsSender(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var sending = false

    fun send(id: String, draft: SmsDraft, reply: (String) -> Unit) {
        if (!canSendDirectSms(context)) { reply("denied"); return }
        if (sending) { reply("busy"); return }
        val subscription = SubscriptionManager.getDefaultSmsSubscriptionId()
        if (!SubscriptionManager.isValidSubscriptionId(subscription)) { reply("no-sim"); return }
        val manager = context.getSystemService(SmsManager::class.java)?.createForSubscriptionId(subscription)
        if (manager == null) { reply("no-sim"); return }
        val parts = try {
            manager.divideMessage(draft.body)
        } catch (_: RuntimeException) {
            reply("failed")
            return
        }
        if (parts.isEmpty()) { reply("failed"); return }

        val action = "${context.packageName}.SMS_SENT.$id"
        val intent = Intent(action).setPackage(context.packageName)
        val callbacks = ArrayList(parts.indices.map { index ->
            PendingIntent.getBroadcast(context, index, Intent(intent).putExtra("part", index),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT)
        })
        val completed = BooleanArray(parts.size)
        var confirmed = 0
        var succeeded = 0
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val index = intent.getIntExtra("part", -1)
                if (index !in completed.indices || completed[index]) return
                completed[index] = true
                confirmed++
                if (resultCode == Activity.RESULT_OK) succeeded++
                if (confirmed == completed.size) finish(when (succeeded) {
                    completed.size -> "sent"
                    0 -> "failed"
                    else -> "partial"
                })
            }

            val timeout = Runnable { finish("unknown") }

            fun finish(status: String) {
                main.removeCallbacks(timeout)
                context.unregisterReceiver(this)
                callbacks.forEach { it.cancel() }
                sending = false
                reply(status)
            }
        }

        try {
            context.registerReceiver(receiver, IntentFilter(action), Context.RECEIVER_NOT_EXPORTED)
        } catch (_: RuntimeException) {
            callbacks.forEach { it.cancel() }
            reply("failed")
            return
        }
        sending = true
        main.postDelayed(receiver.timeout, 45_000)
        try {
            val address = draft.address.filter { it == '+' || it in '0'..'9' }
            if (parts.size == 1) manager.sendTextMessage(address, null, parts[0], callbacks[0], null)
            else manager.sendMultipartTextMessage(address, null, parts, callbacks, null)
        } catch (_: SecurityException) {
            receiver.finish("denied")
        } catch (_: RuntimeException) {
            receiver.finish("failed")
        }
    }
}
