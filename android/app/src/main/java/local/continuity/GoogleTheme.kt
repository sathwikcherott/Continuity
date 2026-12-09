package local.continuity

import android.app.Activity
import android.view.WindowInsetsController
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal object GoogleColors {
    val LightPrimary = Color(0xFF0B57D0)
    val LightOnPrimary = Color(0xFFFFFFFF)
    val LightPrimaryContainer = Color(0xFFD3E3FD)
    val LightOnPrimaryContainer = Color(0xFF041E49)
    val LightSecondary = Color(0xFF00639B)
    val LightSecondaryContainer = Color(0xFFC2E7FF)
    val LightOnSecondaryContainer = Color(0xFF001D35)
    val LightBackground = Color(0xFFF8F9FA)
    val LightSurface = Color(0xFFFFFFFF)
    val LightSurfaceTonal = Color(0xFFE9EEF6)
    val LightOnSurface = Color(0xFF1F1F1F)
    val LightOnSurfaceVariant = Color(0xFF444746)
    val LightOutline = Color(0xFF747775)
    val LightOutlineVariant = Color(0xFFC4C7C5)
    val LightError = Color(0xFFB3261E)
    val LightErrorContainer = Color(0xFFF9DEDC)
    val LightOnErrorContainer = Color(0xFF410E0B)

    val DarkPrimary = Color(0xFFA8C7FA)
    val DarkOnPrimary = Color(0xFF062E6F)
    val DarkPrimaryContainer = Color(0xFF004A77)
    val DarkOnPrimaryContainer = Color(0xFFC2E7FF)
    val DarkSecondary = Color(0xFF7FCFFF)
    val DarkSecondaryContainer = Color(0xFF25374E)
    val DarkOnSecondaryContainer = Color(0xFFD3E3FD)
    val DarkBackground = Color(0xFF131314)
    val DarkSurface = Color(0xFF1E1F20)
    val DarkSurfaceTonal = Color(0xFF282A2C)
    val DarkOnSurface = Color(0xFFE3E3E3)
    val DarkOnSurfaceVariant = Color(0xFFC4C7C5)
    val DarkOutline = Color(0xFF8E918F)
    val DarkOutlineVariant = Color(0xFF444746)
    val DarkError = Color(0xFFF2B8B5)
    val DarkErrorContainer = Color(0xFF8C1D18)
    val DarkOnErrorContainer = Color(0xFFF9DEDC)
}

internal fun googleColorScheme(dark: Boolean): ColorScheme = if (dark) {
    darkColorScheme(
        primary = GoogleColors.DarkPrimary,
        onPrimary = GoogleColors.DarkOnPrimary,
        primaryContainer = GoogleColors.DarkPrimaryContainer,
        onPrimaryContainer = GoogleColors.DarkOnPrimaryContainer,
        secondary = GoogleColors.DarkSecondary,
        secondaryContainer = GoogleColors.DarkSecondaryContainer,
        onSecondaryContainer = GoogleColors.DarkOnSecondaryContainer,
        background = GoogleColors.DarkBackground,
        onBackground = GoogleColors.DarkOnSurface,
        surface = GoogleColors.DarkSurface,
        onSurface = GoogleColors.DarkOnSurface,
        surfaceVariant = GoogleColors.DarkSurfaceTonal,
        onSurfaceVariant = GoogleColors.DarkOnSurfaceVariant,
        outline = GoogleColors.DarkOutline,
        outlineVariant = GoogleColors.DarkOutlineVariant,
        error = GoogleColors.DarkError,
        errorContainer = GoogleColors.DarkErrorContainer,
        onErrorContainer = GoogleColors.DarkOnErrorContainer
    )
} else {
    lightColorScheme(
        primary = GoogleColors.LightPrimary,
        onPrimary = GoogleColors.LightOnPrimary,
        primaryContainer = GoogleColors.LightPrimaryContainer,
        onPrimaryContainer = GoogleColors.LightOnPrimaryContainer,
        secondary = GoogleColors.LightSecondary,
        secondaryContainer = GoogleColors.LightSecondaryContainer,
        onSecondaryContainer = GoogleColors.LightOnSecondaryContainer,
        background = GoogleColors.LightBackground,
        onBackground = GoogleColors.LightOnSurface,
        surface = GoogleColors.LightSurface,
        onSurface = GoogleColors.LightOnSurface,
        surfaceVariant = GoogleColors.LightSurfaceTonal,
        onSurfaceVariant = GoogleColors.LightOnSurfaceVariant,
        outline = GoogleColors.LightOutline,
        outlineVariant = GoogleColors.LightOutlineVariant,
        error = GoogleColors.LightError,
        errorContainer = GoogleColors.LightErrorContainer,
        onErrorContainer = GoogleColors.LightOnErrorContainer
    )
}

internal enum class GoogleTone { Neutral, Primary, Connected, Warning, Error }

@Composable
internal fun googleToneColors(tone: GoogleTone): Pair<Color, Color> {
    val colors = MaterialTheme.colorScheme
    val isDark = colors.background.red < 0.5f
    return when (tone) {
        GoogleTone.Neutral -> colors.surfaceVariant to colors.onSurfaceVariant
        GoogleTone.Primary -> colors.primaryContainer to colors.onPrimaryContainer
        GoogleTone.Connected -> if (isDark) {
            Color(0xFF0F5223) to Color(0xFF6DD58C)
        } else {
            Color(0xFFC4EED0) to Color(0xFF146C2E)
        }
        GoogleTone.Warning -> if (isDark) {
            Color(0xFF563000) to Color(0xFFFDD663)
        } else {
            Color(0xFFFEEFC3) to Color(0xFFB06000)
        }
        GoogleTone.Error -> colors.errorContainer to colors.error
    }
}

@Composable
internal fun GoogleSystemBars(dark: Boolean) {
    val view = LocalView.current
    SideEffect {
        val window = (view.context as Activity).window
        val barColor = if (dark) GoogleColors.DarkBackground else GoogleColors.LightBackground
        val argb = barColor.toArgb()
        window.statusBarColor = argb
        window.navigationBarColor = argb
        val appearance = if (dark) 0 else {
            WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
        }
        window.insetsController?.setSystemBarsAppearance(
            appearance,
            WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
        )
    }
}

@Composable
internal fun GoogleStatusPill(
    text: String,
    tone: GoogleTone,
    modifier: Modifier = Modifier,
    showDot: Boolean = true
) {
    val (bg, fg) = googleToneColors(tone)
    Surface(
        modifier = modifier,
        shape = CircleShape,
        color = bg
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            if (showDot) {
                Box(Modifier.size(7.dp).background(fg, CircleShape))
            }
            Text(
                text = text,
                color = fg,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
internal fun GoogleIconBadge(
    icon: DashboardIcon,
    tone: GoogleTone = GoogleTone.Primary,
    size: Dp = 40.dp,
    iconSize: Dp = 20.dp,
    circular: Boolean = true
) {
    val (bg, fg) = googleToneColors(tone)
    Box(
        modifier = Modifier
            .size(size)
            .background(bg, if (circular) CircleShape else RoundedCornerShape(12.dp)),
        contentAlignment = Alignment.Center
    ) {
        DashboardSymbol(icon, fg, Modifier.size(iconSize))
    }
}

@Composable
internal fun GoogleCard(
    modifier: Modifier = Modifier,
    prominent: Boolean = false,
    tonal: Boolean = false,
    cornerRadius: Dp = 22.dp,
    content: @Composable ColumnScope.() -> Unit
) {
    val colors = MaterialTheme.colorScheme
    val container = if (tonal) colors.surfaceVariant else colors.surface
    val border = if (prominent) {
        BorderStroke(1.5.dp, colors.primary.copy(alpha = 0.48f))
    } else {
        BorderStroke(1.dp, colors.outlineVariant.copy(alpha = if (tonal) 0.25f else 0.55f))
    }
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(cornerRadius),
        color = container,
        border = border
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 18.dp, vertical = 16.dp),
            content = content
        )
    }
}

@Composable
internal fun GoogleSectionLabel(title: String, modifier: Modifier = Modifier) {
    Text(
        text = title,
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.2.sp,
        color = MaterialTheme.colorScheme.primary,
        modifier = modifier.padding(horizontal = 4.dp).semantics { heading() }
    )
}
