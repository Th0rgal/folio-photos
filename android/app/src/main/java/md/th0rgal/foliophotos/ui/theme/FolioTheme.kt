package md.th0rgal.foliophotos.ui.theme

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp
import md.th0rgal.foliophotos.R

val FolioDisplaySerif = FontFamily(
    Font(R.font.orb_michelangelus_regular, FontWeight.Normal),
    Font(R.font.orb_michelangelus_bold, FontWeight.Bold),
)

val FolioBodySans = FontFamily(
    Font(R.font.orb_ibm_plex_sans_regular, FontWeight.Normal),
    Font(R.font.orb_ibm_plex_sans_medium, FontWeight.Medium),
    Font(R.font.orb_ibm_plex_sans_bold, FontWeight.SemiBold),
    Font(R.font.orb_ibm_plex_sans_bold, FontWeight.Bold),
)

val FolioMono = FontFamily(
    Font(R.font.orb_lilex_regular, FontWeight.Normal),
    Font(R.font.orb_lilex_medium, FontWeight.Medium),
    Font(R.font.orb_lilex_bold, FontWeight.Bold),
)

@Immutable
data class FolioColors(
    val isDark: Boolean,
    val canvas: Color,
    val surface: Color,
    val elevated: Color,
    val hairline: Color,
    val darkroom: Color,
    val ink: Color,
    val secondary: Color,
    val muted: Color,
    val green: Color,
    val blue: Color,
    val amber: Color,
    val danger: Color,
    val pillBackground: Color,
    val pillBorder: Color,
)

val ObsidianDarkColors = FolioColors(
    isDark = true,
    canvas = Color(0xFF141414),
    surface = Color(0xFF1A1918),
    elevated = Color(0xFF212121),
    hairline = Color(0xFF262626),
    darkroom = Color(0xFF0B0B0C),
    ink = Color(0xFFE6E6E5),
    secondary = Color(0xFFD2CBC0),
    muted = Color(0xFF8E8E93),
    green = Color(0xFF199E70),
    blue = Color(0xFF86AEE4),
    amber = Color(0xFFD9B23A),
    danger = Color(0xFFE05D5D),
    pillBackground = Color(0xEB1A1918),
    pillBorder = Color(0xFF2E2D2B),
)

val WarmPaperLightColors = FolioColors(
    isDark = false,
    canvas = Color(0xFFFBFAF6),
    surface = Color(0xFFF3F1EB),
    elevated = Color(0xFFE9E5DB),
    hairline = Color(0xFFE0DFD9),
    darkroom = Color(0xFF0B0B0C),
    ink = Color(0xFF171614),
    secondary = Color(0xFF3A352E),
    muted = Color(0xFF6E685D),
    green = Color(0xFF10855B),
    blue = Color(0xFF2D6FD1),
    amber = Color(0xFFC98500),
    danger = Color(0xFFC0283A),
    pillBackground = Color(0xF0F3F1EB),
    pillBorder = Color(0xFFD7D4CB),
)

val LocalFolioColors = compositionLocalOf { ObsidianDarkColors }

object FolioThemeTokens {
    val colors: FolioColors
        @Composable
        @ReadOnlyComposable
        get() = LocalFolioColors.current
}

fun folioMonoStyle(
    size: TextUnit = 11.sp,
    weight: FontWeight = FontWeight.Normal,
    color: Color = Color.Unspecified,
    letterSpacing: TextUnit = 0.sp,
): TextStyle = TextStyle(
    fontFamily = FolioMono,
    fontSize = size,
    fontWeight = weight,
    color = color,
    letterSpacing = letterSpacing,
    fontFeatureSettings = "tnum",
)

private val FolioTypography = Typography(
    displaySmall = TextStyle(
        fontFamily = FolioDisplaySerif,
        fontWeight = FontWeight.Normal,
        fontSize = 32.sp,
        lineHeight = 36.sp,
    ),
    headlineMedium = TextStyle(
        fontFamily = FolioDisplaySerif,
        fontWeight = FontWeight.Normal,
        fontSize = 24.sp,
        lineHeight = 28.sp,
    ),
    headlineSmall = TextStyle(
        fontFamily = FolioDisplaySerif,
        fontWeight = FontWeight.Normal,
        fontSize = 20.sp,
        lineHeight = 24.sp,
    ),
    titleMedium = TextStyle(
        fontFamily = FolioBodySans,
        fontWeight = FontWeight.Medium,
        fontSize = 15.sp,
        lineHeight = 20.sp,
    ),
    titleSmall = TextStyle(
        fontFamily = FolioBodySans,
        fontWeight = FontWeight.Medium,
        fontSize = 13.5.sp,
        lineHeight = 18.sp,
    ),
    bodyLarge = TextStyle(
        fontFamily = FolioBodySans,
        fontWeight = FontWeight.Normal,
        fontSize = 15.sp,
        lineHeight = 21.sp,
    ),
    bodyMedium = TextStyle(
        fontFamily = FolioBodySans,
        fontWeight = FontWeight.Normal,
        fontSize = 13.5.sp,
        lineHeight = 19.sp,
    ),
    bodySmall = TextStyle(
        fontFamily = FolioBodySans,
        fontWeight = FontWeight.Normal,
        fontSize = 12.sp,
        lineHeight = 16.sp,
    ),
    labelMedium = TextStyle(
        fontFamily = FolioMono,
        fontWeight = FontWeight.Medium,
        fontSize = 11.sp,
        letterSpacing = 0.6.sp,
        fontFeatureSettings = "tnum",
    ),
    labelSmall = TextStyle(
        fontFamily = FolioMono,
        fontWeight = FontWeight.Normal,
        fontSize = 10.sp,
        letterSpacing = 0.8.sp,
        fontFeatureSettings = "tnum",
    ),
)

@Composable
fun FolioTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    val palette = if (darkTheme) ObsidianDarkColors else WarmPaperLightColors
    val m3Scheme = if (darkTheme) {
        darkColorScheme(
            primary = palette.ink,
            onPrimary = palette.canvas,
            secondary = palette.blue,
            onSecondary = palette.canvas,
            tertiary = palette.amber,
            background = palette.canvas,
            onBackground = palette.ink,
            surface = palette.surface,
            onSurface = palette.ink,
            surfaceVariant = palette.elevated,
            onSurfaceVariant = palette.muted,
            outline = palette.hairline,
            error = palette.danger,
        )
    } else {
        lightColorScheme(
            primary = palette.ink,
            onPrimary = palette.canvas,
            secondary = palette.blue,
            onSecondary = palette.canvas,
            tertiary = palette.amber,
            background = palette.canvas,
            onBackground = palette.ink,
            surface = palette.surface,
            onSurface = palette.ink,
            surfaceVariant = palette.elevated,
            onSurfaceVariant = palette.muted,
            outline = palette.hairline,
            error = palette.danger,
        )
    }

    CompositionLocalProvider(LocalFolioColors provides palette) {
        MaterialTheme(
            colorScheme = m3Scheme,
            typography = FolioTypography,
            content = content,
        )
    }
}

/**
 * Tactile Orb spring press modifier: scale 0.985f (stiffness 900f, damping 0.82f) + alpha 0.88f over 90ms.
 */
fun Modifier.orbPressClickable(
    enabled: Boolean = true,
    onPressDown: (() -> Unit)? = null,
    onClick: () -> Unit,
): Modifier = composed {
    val interactionSource = remember { MutableInteractionSource() }
    val isPressed by interactionSource.collectIsPressedAsState()
    LaunchedEffect(isPressed, enabled) {
        if (isPressed && enabled) onPressDown?.invoke()
    }
    val scale by animateFloatAsState(
        targetValue = if (isPressed) 0.985f else 1f,
        animationSpec = spring(dampingRatio = 0.82f, stiffness = 900f),
        label = "orbPressScale",
    )
    val alpha by animateFloatAsState(
        targetValue = if (isPressed) 0.88f else 1f,
        animationSpec = tween(durationMillis = 90),
        label = "orbPressAlpha",
    )
    this
        .graphicsLayer {
            scaleX = scale
            scaleY = scale
            this.alpha = alpha
        }
        .clickable(
            interactionSource = interactionSource,
            indication = null,
            role = Role.Button,
            enabled = enabled,
            onClick = onClick,
        )
}
