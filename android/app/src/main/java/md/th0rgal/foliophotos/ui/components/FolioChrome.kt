package md.th0rgal.foliophotos.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoAwesomeMosaic
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect
import md.th0rgal.foliophotos.data.FolioTab
import md.th0rgal.foliophotos.data.PhotoAsset
import md.th0rgal.foliophotos.ui.theme.FolioBodySans
import md.th0rgal.foliophotos.ui.theme.FolioColors
import md.th0rgal.foliophotos.ui.theme.FolioThemeTokens
import md.th0rgal.foliophotos.ui.theme.folioMonoStyle
import md.th0rgal.foliophotos.ui.theme.orbPressClickable
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

val MonolithFrostedHairline = Color(0xFFEAE5DC).copy(alpha = 0.22f)

/**
 * Real-time Haze frosted-glass pill matching Fuji Bridge's Monolith chrome:
 * `#131110` translucent glass (56% tint, 24dp blur, 0.04 noise) + 1dp warm stone `0xFFEAE5DC` (22%) hairline.
 */
@Composable
fun FrostedGlassPill(
    hazeState: HazeState,
    modifier: Modifier = Modifier,
    cornerRadius: Dp = 999.dp,
    borderColor: Color = MonolithFrostedHairline,
    content: @Composable () -> Unit,
) {
    val shape = RoundedCornerShape(cornerRadius)
    val style = remember {
        HazeStyle(
            backgroundColor = Color(0xFF131110),
            tint = HazeTint(Color(0xFF131110).copy(alpha = 0.56f)),
            blurRadius = 24.dp,
            noiseFactor = 0.04f,
        )
    }
    Box(
        modifier = modifier
            .clip(shape)
            .hazeEffect(state = hazeState, style = style)
            .border(1.dp, borderColor, shape),
    ) {
        content()
    }
}

@Composable
fun FrostedCircleButton(
    hazeState: HazeState,
    icon: ImageVector,
    contentDescription: String,
    modifier: Modifier = Modifier,
    size: Dp = 42.dp,
    iconSize: Dp = 20.dp,
    tint: Color = Color(0xFFF4F4F5),
    borderColor: Color = MonolithFrostedHairline,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    FrostedGlassPill(
        hazeState = hazeState,
        cornerRadius = 999.dp,
        borderColor = borderColor,
        modifier = modifier
            .size(size)
            .orbPressClickable(enabled = enabled, onClick = onClick),
    ) {
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Icon(
                imageVector = icon,
                contentDescription = contentDescription,
                tint = tint,
                modifier = Modifier.size(iconSize),
            )
        }
    }
}

@Composable
fun FolioBottomPillBar(
    activeTab: FolioTab,
    favoritesCount: Int,
    onSelect: (FolioTab) -> Unit,
    modifier: Modifier = Modifier,
    hazeState: HazeState? = null,
) {
    val c = FolioThemeTokens.colors
    val pillShape = RoundedCornerShape(999.dp)
    val darkHazeStyle = remember {
        HazeStyle(
            backgroundColor = Color(0xFF131110),
            tint = HazeTint(Color(0xFF131110).copy(alpha = 0.58f)),
            blurRadius = 24.dp,
            noiseFactor = 0.04f,
        )
    }
    val lightHazeStyle = remember {
        HazeStyle(
            backgroundColor = Color(0xFFF3F1EB),
            tint = HazeTint(Color(0xFFF3F1EB).copy(alpha = 0.72f)),
            blurRadius = 24.dp,
            noiseFactor = 0.03f,
        )
    }
    val borderColor = if (c.isDark) MonolithFrostedHairline else c.pillBorder
    val pillSurfaceModifier = if (hazeState != null) {
        Modifier
            .clip(pillShape)
            .hazeEffect(state = hazeState, style = if (c.isDark) darkHazeStyle else lightHazeStyle)
            .border(1.dp, borderColor, pillShape)
    } else {
        Modifier
            .clip(pillShape)
            .background(if (c.isDark) Color(0xD6131110) else c.pillBackground)
            .border(1.dp, borderColor, pillShape)
    }

    Row(
        modifier = modifier
            .then(pillSurfaceModifier)
            .padding(horizontal = 6.dp, vertical = 5.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PillTabItem(
            label = FolioTab.LIBRARY.label,
            icon = Icons.Rounded.PhotoLibrary,
            selected = activeTab == FolioTab.LIBRARY,
            badge = null,
            colors = c,
            onClick = { onSelect(FolioTab.LIBRARY) },
        )
        PillTabItem(
            label = FolioTab.FAVORITES.label,
            icon = Icons.Rounded.Star,
            selected = activeTab == FolioTab.FAVORITES,
            badge = favoritesCount.takeIf { it > 0 }?.toString(),
            colors = c,
            onClick = { onSelect(FolioTab.FAVORITES) },
        )
        PillTabItem(
            label = FolioTab.VAULT.label,
            icon = Icons.Rounded.CloudDone,
            selected = activeTab == FolioTab.VAULT,
            badge = null,
            colors = c,
            onClick = { onSelect(FolioTab.VAULT) },
        )
    }
}

@Composable
private fun PillTabItem(
    label: String,
    icon: ImageVector,
    selected: Boolean,
    badge: String?,
    colors: FolioColors,
    onClick: () -> Unit,
) {
    val bg = if (selected) colors.ink else Color.Transparent
    val fg = if (selected) colors.canvas else colors.muted
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .background(bg)
            .orbPressClickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = if (selected) fg else if (label == "Favorites" && badge != null) colors.amber else fg,
            modifier = Modifier.size(16.dp),
        )
        Text(
            text = label,
            fontFamily = FolioBodySans,
            fontSize = 13.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
            color = fg,
            maxLines = 1,
        )
        if (!badge.isNullOrBlank()) {
            Text(
                text = badge,
                style = folioMonoStyle(
                    size = 10.sp,
                    weight = FontWeight.Medium,
                    color = if (selected) colors.canvas.copy(alpha = 0.78f) else colors.muted,
                ),
            )
        }
    }
}

@Composable
fun SourceFilterPill(
    label: String,
    selected: Boolean,
    count: Int? = null,
    onClick: () -> Unit,
) {
    val c = FolioThemeTokens.colors
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .background(if (selected) c.ink else c.surface)
            .border(1.dp, if (selected) c.ink else c.hairline, RoundedCornerShape(999.dp))
            .orbPressClickable(onClick = onClick)
            .padding(horizontal = 11.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Text(
            text = label,
            style = folioMonoStyle(
                size = 10.sp,
                weight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                color = if (selected) c.canvas else c.muted,
                letterSpacing = 0.8.sp,
            ),
        )
        if (count != null && count > 0) {
            Text(
                text = count.toString(),
                style = folioMonoStyle(
                    size = 9.5.sp,
                    color = if (selected) c.canvas.copy(alpha = 0.72f) else c.muted.copy(alpha = 0.78f),
                ),
            )
        }
    }
}

@Composable
fun PhotoGridTile(
    asset: PhotoAsset,
    imageModel: Any,
    alreadyMaterialized: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = FolioThemeTokens.colors
    val context = LocalContext.current
    val rot = if (alreadyMaterialized) 0f else asset.rotateCw.toFloat()

    Box(
        modifier = modifier
            .aspectRatio(1f)
            .clip(RoundedCornerShape(4.dp))
            .background(c.elevated)
            .border(0.5.dp, c.hairline, RoundedCornerShape(4.dp))
            .orbPressClickable(onClick = onClick),
    ) {
        AsyncImage(
            model = ImageRequest.Builder(context)
                .data(imageModel)
                .crossfade(140)
                .build(),
            contentDescription = asset.filename,
            contentScale = ContentScale.Crop,
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer { rotationZ = rot },
        )

        // Subtle status dots in bottom corners (quiet Monolith language)
        if (asset.favorite) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(5.dp)
                    .size(16.dp)
                    .clip(CircleShape)
                    .background(Color(0xAA0B0B0C)),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Rounded.Star,
                    contentDescription = "Favorite",
                    tint = c.amber,
                    modifier = Modifier.size(10.dp),
                )
            }
        }

        Row(
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(5.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (asset.isPinnedOffline || asset.archivedB2) {
                Box(
                    modifier = Modifier
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(if (asset.isPinnedOffline) c.green else c.green.copy(alpha = 0.75f))
                        .border(0.75.dp, Color(0x990B0B0C), CircleShape),
                )
            }
            if (asset.hasRawPair) {
                Text(
                    text = "RAW",
                    style = folioMonoStyle(size = 8.sp, weight = FontWeight.Medium, color = Color(0xFFE6E6E5)),
                    modifier = Modifier
                        .clip(RoundedCornerShape(3.dp))
                        .background(Color(0xA60B0B0C))
                        .padding(horizontal = 3.5.dp, vertical = 1.dp),
                )
            }
        }
    }
}

fun formatBytes(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    val kb = 1024.0
    val mb = kb * 1024.0
    val gb = mb * 1024.0
    return when {
        bytes >= gb -> String.format(Locale.US, "%.2f GB", bytes / gb)
        bytes >= mb -> String.format(Locale.US, "%.1f MB", bytes / mb)
        bytes >= kb -> String.format(Locale.US, "%.0f KB", bytes / kb)
        else -> "$bytes B"
    }
}

fun formatMonthHeader(monthKey: String): String {
    val parts = monthKey.split("-")
    if (parts.size != 2) return monthKey
    val year = parts[0]
    val month = parts[1].toIntOrNull() ?: return monthKey
    val monthName = when (month) {
        1 -> "January"
        2 -> "February"
        3 -> "March"
        4 -> "April"
        5 -> "May"
        6 -> "June"
        7 -> "July"
        8 -> "August"
        9 -> "September"
        10 -> "October"
        11 -> "November"
        12 -> "December"
        else -> return monthKey
    }
    return "$monthName $year"
}

fun formatCaptureDate(epochSeconds: Long): String {
    if (epochSeconds <= 0L) return "Unknown date"
    val fmt = SimpleDateFormat("MMM d, yyyy · HH:mm", Locale.US)
    return fmt.format(Date(epochSeconds * 1000L))
}

fun formatShortDate(epochSeconds: Long): String {
    if (epochSeconds <= 0L) return ""
    val fmt = SimpleDateFormat("MMM d, yyyy", Locale.US)
    return fmt.format(Date(epochSeconds * 1000L))
}

fun formatExifLine(asset: PhotoAsset): String {
    val bits = mutableListOf<String>()
    asset.focalLengthMm?.let { fl ->
        val txt = if (fl % 1f == 0f) "${fl.toInt()}mm" else String.format(Locale.US, "%.1fmm", fl)
        bits.add(txt)
    }
    asset.aperture?.let { ap ->
        bits.add(String.format(Locale.US, "f/%.1f", ap))
    }
    asset.shutter?.takeIf { it.isNotBlank() }?.let { bits.add(it) }
    asset.iso?.let { bits.add("ISO $it") }
    return bits.joinToString("  ·  ")
}

fun formatLastSync(epochMs: Long): String {
    if (epochMs <= 0L) return "Never synced"
    val fmt = SimpleDateFormat("MMM d · HH:mm", Locale.US)
    return fmt.format(Date(epochMs))
}
