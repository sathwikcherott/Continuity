package local.continuity

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private val cardShape = RoundedCornerShape(24.dp)
private val rowShape = RoundedCornerShape(20.dp)

@Composable
internal fun DashboardHeader(
    status: String,
    connected: Boolean,
    openAppearance: () -> Unit,
    content: @Composable () -> Unit = {}
) {
    val colors = MaterialTheme.colorScheme
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(
                Modifier
                    .size(40.dp)
                    .background(colors.primary, RoundedCornerShape(13.dp)),
                contentAlignment = Alignment.Center
            ) {
                DashboardSymbol(DashboardIcon.Devices, colors.onPrimary, Modifier.size(21.dp))
            }
            Column(Modifier.weight(1f)) {
                Text(
                    "Continuity",
                    modifier = Modifier.semantics { heading() },
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 22.sp,
                    lineHeight = 26.sp,
                    color = colors.onBackground
                )
                Text(
                    "Local companion",
                    style = MaterialTheme.typography.labelMedium,
                    color = colors.onSurfaceVariant
                )
            }
            GoogleStatusPill(
                text = status,
                tone = if (connected) GoogleTone.Connected else GoogleTone.Neutral
            )
            IconButton(
                onClick = openAppearance,
                modifier = Modifier.size(44.dp).semantics { contentDescription = "Appearance" }
            ) {
                Box(
                    Modifier
                        .size(38.dp)
                        .background(colors.surfaceVariant, CircleShape),
                    contentAlignment = Alignment.Center
                ) {
                    DashboardSymbol(DashboardIcon.Settings, colors.onSurfaceVariant, Modifier.size(19.dp))
                }
            }
        }

        Surface(
            modifier = Modifier.fillMaxWidth(),
            color = colors.surface,
            shape = cardShape,
            border = BorderStroke(1.dp, colors.outlineVariant.copy(alpha = 0.55f))
        ) {
            Column(
                Modifier.fillMaxWidth().padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                content()
            }
        }
    }
}

@Composable
internal fun DashboardConnection(name: String, connected: Boolean, status: String, openDevice: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Surface(
        onClick = openDevice,
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = colors.surfaceVariant.copy(alpha = 0.72f)
    ) {
        Row(
            Modifier.heightIn(min = 60.dp).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            MacDeviceArtwork(Modifier.size(36.dp).clip(RoundedCornerShape(8.dp)))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(name, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleMedium)
                Text(
                    if (connected) "Device details & permissions" else status,
                    color = colors.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall
                )
            }
            Box(
                Modifier.size(30.dp).background(colors.surface, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                DashboardSymbol(DashboardIcon.Chevron, colors.onSurfaceVariant, Modifier.size(16.dp))
            }
        }
    }
}

@Composable
internal fun DashboardControls(
    clipboardEnabled: Boolean,
    toggleClipboard: () -> Unit,
    notificationsEnabled: Boolean,
    toggleNotifications: () -> Unit
) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        DashboardToggle("Clipboard", DashboardIcon.Clipboard, clipboardEnabled, Modifier.weight(1f), toggleClipboard)
        DashboardToggle("Alerts", DashboardIcon.Bell, notificationsEnabled, Modifier.weight(1f), toggleNotifications)
    }
}

@Composable
internal fun DashboardSendFile(enabled: Boolean, send: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Button(
        onClick = send,
        enabled = enabled,
        modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp),
        shape = CircleShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = colors.primary,
            contentColor = colors.onPrimary,
            disabledContainerColor = colors.surfaceVariant,
            disabledContentColor = colors.onSurfaceVariant.copy(alpha = 0.55f)
        )
    ) {
        DashboardSymbol(
            DashboardIcon.Send,
            if (enabled) colors.onPrimary else colors.onSurfaceVariant.copy(alpha = 0.55f),
            Modifier.size(19.dp)
        )
        Spacer(Modifier.width(10.dp))
        Text("Send file", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, textAlign = TextAlign.Center)
    }
}

@Composable
private fun DashboardToggle(
    label: String,
    icon: DashboardIcon,
    checked: Boolean,
    modifier: Modifier,
    action: () -> Unit
) {
    val colors = MaterialTheme.colorScheme
    val container = if (checked) colors.primaryContainer else colors.surfaceVariant.copy(alpha = 0.65f)
    val content = if (checked) colors.onPrimaryContainer else colors.onSurfaceVariant
    val shape = RoundedCornerShape(18.dp)
    Surface(
        modifier = modifier.clip(shape).toggleable(value = checked, role = Role.Switch) { action() },
        shape = shape,
        color = container,
        border = BorderStroke(1.dp, if (checked) colors.primary.copy(alpha = 0.25f) else colors.outlineVariant.copy(alpha = 0.35f))
    ) {
        Row(
            Modifier.heightIn(min = 60.dp).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Box(
                Modifier
                    .size(34.dp)
                    .background(if (checked) colors.primary else colors.surface, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                DashboardSymbol(icon, if (checked) colors.onPrimary else colors.onSurfaceVariant, Modifier.size(17.dp))
            }
            Column {
                Text(label, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold, color = content)
                Text(
                    if (checked) "On" else "Off",
                    style = MaterialTheme.typography.labelSmall,
                    color = content.copy(alpha = 0.78f)
                )
            }
        }
    }
}

@Composable
internal fun DashboardPageLink(title: String, description: String, icon: DashboardIcon, action: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Surface(
        onClick = action,
        modifier = Modifier.fillMaxWidth(),
        shape = rowShape,
        color = colors.surface,
        border = BorderStroke(1.dp, colors.outlineVariant.copy(alpha = 0.55f))
    ) {
        Row(
            Modifier.padding(horizontal = 16.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            GoogleIconBadge(icon = icon, tone = GoogleTone.Primary, size = 40.dp, iconSize = 19.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleSmall)
                Text(description, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
            }
            DashboardSymbol(DashboardIcon.Chevron, colors.onSurfaceVariant, Modifier.size(18.dp))
        }
    }
}

internal enum class DashboardIcon {
    Devices, Clipboard, Send, Bell, Message, Settings, Chevron,
    ArrowBack, ArrowUp, ArrowDown, QrCode, ScreenShare, PhotoLibrary, Contacts, Sms, Moon, Wifi, Shield
}

@Composable
internal fun DashboardSymbol(icon: DashboardIcon, color: Color, modifier: Modifier = Modifier.size(21.dp)) {
    Canvas(modifier) {
        val scale = size.minDimension / 24f
        val stroke = 1.8f * scale
        fun point(x: Float, y: Float) = Offset(x * scale, y * scale)
        fun line(x: Float, y: Float, endX: Float, endY: Float) {
            drawLine(color, point(x, y), point(endX, endY), stroke, StrokeCap.Round)
        }
        fun rect(x: Float, y: Float, w: Float, h: Float, radius: Float = 2f) {
            drawRoundRect(
                color, point(x, y), Size(w * scale, h * scale),
                CornerRadius(radius * scale), style = Stroke(stroke)
            )
        }
        fun arc(x: Float, y: Float, w: Float, h: Float, start: Float, sweep: Float) {
            drawArc(
                color, start, sweep, false, point(x, y), Size(w * scale, h * scale),
                style = Stroke(stroke, cap = StrokeCap.Round)
            )
        }
        when (icon) {
            DashboardIcon.Devices -> {
                rect(2f, 5f, 13f, 10f); line(1f, 18f, 13f, 18f); rect(16f, 9f, 6f, 11f)
            }
            DashboardIcon.Clipboard -> {
                rect(5f, 5f, 14f, 16f); rect(9f, 3f, 6f, 4f, 1.2f); line(9f, 12f, 15f, 12f); line(9f, 16f, 13f, 16f)
            }
            DashboardIcon.Send -> {
                line(3f, 4f, 21f, 12f); line(21f, 12f, 3f, 20f); line(3f, 20f, 6f, 12f)
                line(6f, 12f, 3f, 4f); line(6f, 12f, 21f, 12f)
            }
            DashboardIcon.Bell -> {
                arc(6f, 4f, 12f, 12f, 180f, 180f); line(6f, 10f, 6f, 14f); line(18f, 10f, 18f, 14f)
                line(6f, 14f, 4f, 17f); line(18f, 14f, 20f, 17f); line(4f, 17f, 20f, 17f)
                arc(9f, 17f, 6f, 5f, 20f, 140f)
            }
            DashboardIcon.Message -> {
                rect(3f, 4f, 18f, 13f); line(7f, 17f, 7f, 21f); line(7f, 21f, 12f, 17f)
                line(8f, 9f, 16f, 9f); line(8f, 12f, 13f, 12f)
            }
            DashboardIcon.Settings -> {
                line(4f, 7f, 20f, 7f); line(4f, 17f, 20f, 17f)
                drawCircle(color, 2.5f * scale, point(9f, 7f))
                drawCircle(color, 2.5f * scale, point(15f, 17f))
            }
            DashboardIcon.Chevron -> { line(9f, 5f, 16f, 12f); line(16f, 12f, 9f, 19f) }
            DashboardIcon.ArrowBack -> {
                line(19f, 12f, 5f, 12f); line(11f, 6f, 5f, 12f); line(5f, 12f, 11f, 18f)
            }
            DashboardIcon.ArrowUp -> {
                line(12f, 19f, 12f, 5f); line(6f, 11f, 12f, 5f); line(12f, 5f, 18f, 11f)
            }
            DashboardIcon.ArrowDown -> {
                line(12f, 5f, 12f, 19f); line(6f, 13f, 12f, 19f); line(12f, 19f, 18f, 13f)
            }
            DashboardIcon.QrCode -> {
                rect(3f, 3f, 7f, 7f, 1.5f); rect(14f, 3f, 7f, 7f, 1.5f); rect(3f, 14f, 7f, 7f, 1.5f)
                rect(14f, 14f, 3f, 3f, 0.8f); line(20f, 14f, 20f, 20f); line(14f, 20f, 18f, 20f)
            }
            DashboardIcon.ScreenShare -> {
                rect(3f, 4f, 18f, 13f); line(8f, 20f, 16f, 20f); line(12f, 17f, 12f, 20f)
                line(9f, 12f, 12f, 9f); line(12f, 9f, 15f, 12f); line(12f, 9f, 12f, 14f)
            }
            DashboardIcon.PhotoLibrary -> {
                rect(4f, 4f, 16f, 16f); line(5f, 17f, 10f, 12f); line(10f, 12f, 14f, 15f)
                line(14f, 15f, 17f, 13f); line(17f, 13f, 19f, 16f)
                drawCircle(color, 1.8f * scale, point(9f, 9f))
            }
            DashboardIcon.Contacts -> {
                drawCircle(color, 3.3f * scale, point(12f, 8.5f), style = Stroke(stroke))
                arc(5f, 14.5f, 14f, 10f, 190f, 160f)
            }
            DashboardIcon.Sms -> {
                rect(3f, 4f, 18f, 14f); line(7f, 9f, 17f, 9f); line(7f, 13f, 13f, 13f)
            }
            DashboardIcon.Moon -> {
                arc(5f, 4f, 14f, 16f, 65f, 230f)
                arc(9f, 6f, 10f, 12f, 85f, 170f)
            }
            DashboardIcon.Wifi -> {
                arc(3f, 7f, 18f, 14f, 215f, 110f)
                arc(6.5f, 11f, 11f, 9f, 215f, 110f)
                drawCircle(color, 1.5f * scale, point(12f, 18f))
            }
            DashboardIcon.Shield -> {
                line(12f, 3f, 5f, 6f); line(5f, 6f, 5f, 12f); line(5f, 12f, 12f, 21f)
                line(12f, 3f, 19f, 6f); line(19f, 6f, 19f, 12f); line(19f, 12f, 12f, 21f)
                line(9f, 12f, 11f, 14f); line(11f, 14f, 15f, 10f)
            }
        }
    }
}
