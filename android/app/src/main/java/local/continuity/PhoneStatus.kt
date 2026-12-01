package local.continuity

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager

internal fun readPhoneState(context: Context): Wire.PhoneState {
    val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
    val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
    val percentage = if (scale > 0 && level in 0..scale) {
        ((level.toLong() * 100 + scale / 2) / scale).toInt()
    } else null
    val power = battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0
    val status = battery?.getIntExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_UNKNOWN)
    val manager = context.getSystemService(NotificationManager::class.java)
    val dnd = when (manager.currentInterruptionFilter) {
        NotificationManager.INTERRUPTION_FILTER_ALL -> false
        NotificationManager.INTERRUPTION_FILTER_PRIORITY,
        NotificationManager.INTERRUPTION_FILTER_ALARMS,
        NotificationManager.INTERRUPTION_FILTER_NONE -> true
        else -> null
    }
    return Wire.PhoneState(percentage, power and BatteryManager.BATTERY_PLUGGED_USB != 0,
        status == BatteryManager.BATTERY_STATUS_CHARGING, status == BatteryManager.BATTERY_STATUS_FULL,
        dnd, manager.isNotificationPolicyAccessGranted)
}

internal fun setPhoneDoNotDisturb(context: Context, enabled: Boolean): String {
    val manager = context.getSystemService(NotificationManager::class.java)
    if (!manager.isNotificationPolicyAccessGranted) return "denied"
    return try {
        manager.setInterruptionFilter(if (enabled) NotificationManager.INTERRUPTION_FILTER_PRIORITY
            else NotificationManager.INTERRUPTION_FILTER_ALL)
        if (enabled) "on" else "off"
    } catch (_: SecurityException) {
        "denied"
    } catch (_: IllegalArgumentException) {
        "failed"
    }
}
