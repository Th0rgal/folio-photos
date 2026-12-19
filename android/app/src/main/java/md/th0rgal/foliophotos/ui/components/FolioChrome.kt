package md.th0rgal.foliophotos.ui.components

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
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
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.RestoreFromTrash
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.CircularProgressIndicator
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
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import coil.size.Precision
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

val MonolithHeartRose = Color(0xFFEF7F8B)
val MonolithFrostedHairline = Color(0xFFEAE5DC).copy(alpha = 0.20f)
val MonolithFrostedHairlineLight = Color(0xFF171614).copy(alpha = 0.12f)

/**
 * Light, subtle Monolith-native real-time Haze frosted-glass pill:
 * - Dark glass: `#161413` @ 48% tint + 22dp haze blur + 0.75dp warm stone hairline (`0xFFEAE5DC` @ 20%)
 * - Light glass: `#FBFAF6` @ 64% tint + 22dp haze blur + 0.75dp ink hairline (`0xFF171614` @ 12%)
 */
@Composable
fun FrostedGlassPill(
    hazeState: HazeState? = null,
    modifier: Modifier = Modifier,
    cornerRadius: Dp = 999.dp,
    darkGlass: Boolean = true,
    borderColor: Color? = null,
    contentAlignment: Alignment = Alignment.TopStart,
    content: @Composable () -> Unit,
) {
    val shape = RoundedCornerShape(cornerRadius)
    val darkStyle = remember {
        HazeStyle(
            backgroundColor = Color(0xFF161413),
            tint = HazeTint(Color(0xFF161413).copy(alpha = 0.48f)),
            blurRadius = 22.dp,
            noiseFactor = 0.03f,
        )
    }
    val lightStyle = remember {
        HazeStyle(
            backgroundColor = Color(0xFFFBFAF6),
            tint = HazeTint(Color(0xFFFBFAF6).copy(alpha = 0.64f)),
            blurRadius = 22.dp,
            noiseFactor = 0.02f,
        )
    }
    val resolvedBorder = borderColor ?: if (darkGlass) MonolithFrostedHairline else MonolithFrostedHairlineLight
    val surfaceModifier = if (hazeState != null) {
        Modifier
            .clip(shape)
            .hazeEffect(state = hazeState, style = if (darkGlass) darkStyle else lightStyle)
            .border(0.75.dp, resolvedBorder, shape)
    } else {
        Modifier
            .clip(shape)
            .background(
                if (darkGlass) Color(0xFF161413).copy(alpha = 0.52f)
                else Color(0xFFFBFAF6).copy(alpha = 0.68f),
            )
            .border(0.75.dp, resolvedBorder, shape)
    }
    Box(
        modifier = modifier.then(surfaceModifier),
        contentAlignment = contentAlignment,
    ) {
        content()
    }
}

@Composable
fun FrostedCircleButton(
    hazeState: HazeState? = null,
    icon: ImageVector,
    contentDescription: String,
    modifier: Modifier = Modifier,
    size: Dp = 42.dp,
    iconSize: Dp = 20.dp,
    darkGlass: Boolean = true,
    tint: Color = if (darkGlass) Color(0xFFF4F4F5) else Color(0xFF171614),
    borderColor: Color? = null,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    FrostedGlassPill(
        hazeState = hazeState,
        cornerRadius = 999.dp,
        darkGlass = darkGlass,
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
    FrostedGlassPill(
        hazeState = hazeState,
        cornerRadius = 999.dp,
        darkGlass = c.isDark,
        modifier = modifier,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 5.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PillTabItem(
                label = FolioTab.LIBRARY.label,
                icon = Icons.Rounded.PhotoLibrary,
                selected = activeTab == FolioTab.LIBRARY,
                badge = null,
                accentTint = null,
                colors = c,
                onClick = { onSelect(FolioTab.LIBRARY) },
            )
            PillTabItem(
                label = FolioTab.FAVORITES.label,
                icon = if (activeTab == FolioTab.FAVORITES || favoritesCount > 0) {
                    Icons.Rounded.Favorite
                } else {
                    Icons.Rounded.FavoriteBorder
                },
                selected = activeTab == FolioTab.FAVORITES,
                badge = favoritesCount.takeIf { it > 0 }?.toString(),
                accentTint = if (activeTab == FolioTab.FAVORITES || favoritesCount > 0) MonolithHeartRose else null,
                colors = c,
                onClick = { onSelect(FolioTab.FAVORITES) },
            )
            PillTabItem(
                label = FolioTab.VAULT.label,
                icon = Icons.Rounded.Settings,
                selected = activeTab == FolioTab.VAULT,
                badge = null,
                accentTint = null,
                colors = c,
                onClick = { onSelect(FolioTab.VAULT) },
            )
        }
    }
}

/**
 * Clean frosted bottom action pills shown in Select Mode (Share + Delete) with no double border.
 */
@Composable
fun SelectionActionsPill(
    selectedCount: Int,
    isSharing: Boolean,
    onShare: () -> Unit,
    onDelete: () -> Unit,
    modifier: Modifier = Modifier,
    hazeState: HazeState? = null,
) {
    val c = FolioThemeTokens.colors
    val shape = RoundedCornerShape(999.dp)
    val accentRed = Color(0xFFE55B5B)
    val borderRed = accentRed.copy(alpha = if (c.isDark) 0.42f else 0.35f)
    val darkStyle = remember {
        HazeStyle(
            backgroundColor = Color(0xFF281212),
            tint = HazeTint(Color(0xFF3A1515).copy(alpha = 0.72f)),
            blurRadius = 22.dp,
            noiseFactor = 0.02f,
        )
    }
    val lightStyle = remember {
        HazeStyle(
            backgroundColor = Color(0xFFFDF0F0),
            tint = HazeTint(Color(0xFFFDE8E8).copy(alpha = 0.82f)),
            blurRadius = 22.dp,
            noiseFactor = 0.02f,
        )
    }
    val redSurfaceModifier = if (hazeState != null) {
        Modifier
            .clip(shape)
            .hazeEffect(state = hazeState, style = if (c.isDark) darkStyle else lightStyle)
            .border(0.75.dp, borderRed, shape)
    } else {
        Modifier
            .clip(shape)
            .background(
                if (c.isDark) Color(0xFF3A1515).copy(alpha = 0.88f)
                else Color(0xFFFDE8E8).copy(alpha = 0.94f),
            )
            .border(0.75.dp, borderRed, shape)
    }

    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        FrostedGlassPill(
            hazeState = hazeState,
            cornerRadius = 999.dp,
            darkGlass = c.isDark,
            modifier = Modifier.orbPressClickable(onClick = { if (!isSharing) onShare() }),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 18.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                if (isSharing) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(15.dp),
                        strokeWidth = 2.dp,
                        color = c.blue,
                    )
                } else {
                    Icon(
                        imageVector = Icons.Rounded.Share,
                        contentDescription = "Share selected",
                        tint = c.blue,
                        modifier = Modifier.size(18.dp),
                    )
                }
                Text(
                    text = if (isSharing) "Sharing…" else "Share ($selectedCount)",
                    fontFamily = FolioBodySans,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = c.ink,
                    maxLines = 1,
                )
            }
        }

        Row(
            modifier = Modifier
                .then(redSurfaceModifier)
                .orbPressClickable(onClick = { if (!isSharing) onDelete() })
                .padding(horizontal = 18.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Icon(
                imageVector = Icons.Rounded.DeleteOutline,
                contentDescription = "Delete selected",
                tint = accentRed,
                modifier = Modifier.size(18.dp),
            )
            Text(
                text = "Delete ($selectedCount)",
                fontFamily = FolioBodySans,
                fontSize = 13.5.sp,
                fontWeight = FontWeight.SemiBold,
                color = accentRed,
                maxLines = 1,
            )
        }
    }
}

/**
 * Single clean red frosted pill that replaces the bottom navigation bar in Select Mode
 * (no outer container / no double border).
 */
@Composable
fun SelectionDeletePill(
    selectedCount: Int,
    onDelete: () -> Unit,
    modifier: Modifier = Modifier,
    hazeState: HazeState? = null,
) {
    val c = FolioThemeTokens.colors
    val shape = RoundedCornerShape(999.dp)
    val accentRed = Color(0xFFE55B5B)
    val borderRed = accentRed.copy(alpha = if (c.isDark) 0.42f else 0.35f)
    val darkStyle = remember {
        HazeStyle(
            backgroundColor = Color(0xFF281212),
            tint = HazeTint(Color(0xFF3A1515).copy(alpha = 0.72f)),
            blurRadius = 22.dp,
            noiseFactor = 0.02f,
        )
    }
    val lightStyle = remember {
        HazeStyle(
            backgroundColor = Color(0xFFFDF0F0),
            tint = HazeTint(Color(0xFFFDE8E8).copy(alpha = 0.82f)),
            blurRadius = 22.dp,
            noiseFactor = 0.02f,
        )
    }
    val surfaceModifier = if (hazeState != null) {
        Modifier
            .clip(shape)
            .hazeEffect(state = hazeState, style = if (c.isDark) darkStyle else lightStyle)
            .border(0.75.dp, borderRed, shape)
    } else {
        Modifier
            .clip(shape)
            .background(
                if (c.isDark) Color(0xFF3A1515).copy(alpha = 0.88f)
                else Color(0xFFFDE8E8).copy(alpha = 0.94f),
            )
            .border(0.75.dp, borderRed, shape)
    }
    Row(
        modifier = modifier
            .then(surfaceModifier)
            .orbPressClickable(onClick = onDelete)
            .padding(horizontal = 20.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Icon(
            imageVector = Icons.Rounded.DeleteOutline,
            contentDescription = "Delete selected",
            tint = accentRed,
            modifier = Modifier.size(18.dp),
        )
        Text(
            text = "Delete ($selectedCount)",
            fontFamily = FolioBodySans,
            fontSize = 13.5.sp,
            fontWeight = FontWeight.SemiBold,
            color = accentRed,
            maxLines = 1,
        )
    }
}

/**
 * Clean single-border action pills shown in the bottom dock when selecting photos inside Trash:
 * Restore (reverts CRDT `SetHidden(false)`) and Delete Forever.
 */
@Composable
fun SelectionTrashActionsPill(
    selectedCount: Int,
    onRestore: () -> Unit,
    onDeleteForever: () -> Unit,
    modifier: Modifier = Modifier,
    hazeState: HazeState? = null,
) {
    val c = FolioThemeTokens.colors
    val accentRed = Color(0xFFE55B5B)
    val redShape = RoundedCornerShape(999.dp)
    val redBorder = accentRed.copy(alpha = if (c.isDark) 0.42f else 0.35f)

    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        FrostedGlassPill(
            hazeState = hazeState,
            cornerRadius = 999.dp,
            darkGlass = c.isDark,
            modifier = Modifier.orbPressClickable(onClick = onRestore),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 18.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.RestoreFromTrash,
                    contentDescription = "Restore selected",
                    tint = c.green,
                    modifier = Modifier.size(18.dp),
                )
                Text(
                    text = "Restore ($selectedCount)",
                    fontFamily = FolioBodySans,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = c.ink,
                    maxLines = 1,
                )
            }
        }

        Row(
            modifier = Modifier
                .clip(redShape)
                .background(
                    if (c.isDark) Color(0xFF3A1515).copy(alpha = 0.88f)
                    else Color(0xFFFDE8E8).copy(alpha = 0.94f),
                )
                .border(0.75.dp, redBorder, redShape)
                .orbPressClickable(onClick = onDeleteForever)
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(
                imageVector = Icons.Rounded.DeleteOutline,
                contentDescription = "Delete forever",
                tint = accentRed,
                modifier = Modifier.size(18.dp),
            )
            Text(
                text = "Delete",
                fontFamily = FolioBodySans,
                fontSize = 13.5.sp,
                fontWeight = FontWeight.SemiBold,
                color = accentRed,
                maxLines = 1,
            )
        }
    }
}

/**
 * Transient frosted-glass Undo/Cancel toast shown for a few seconds after moving photos to Trash.
 */
@Composable
fun UndoTrashToastPill(
    count: Int,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier,
    hazeState: HazeState? = null,
) {
    val c = FolioThemeTokens.colors
    val label = if (count == 1) "Moved 1 item to Trash" else "Moved $count items to Trash"
    FrostedGlassPill(
        hazeState = hazeState,
        cornerRadius = 999.dp,
        darkGlass = c.isDark,
        modifier = modifier,
    ) {
        Row(
            modifier = Modifier.padding(start = 16.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = label,
                fontFamily = FolioBodySans,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Medium,
                color = c.ink,
                maxLines = 1,
            )
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(999.dp))
                    .background(c.ink)
                    .orbPressClickable(onClick = onCancel)
                    .padding(horizontal = 14.dp, vertical = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = "Cancel",
                    fontFamily = FolioBodySans,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = c.canvas,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun PillTabItem(
    label: String,
    icon: ImageVector,
    selected: Boolean,
    badge: String?,
    accentTint: Color?,
    colors: FolioColors,
    onClick: () -> Unit,
) {
    val selectedBg = if (colors.isDark) {
        Color(0xFFEAE5DC).copy(alpha = 0.14f)
    } else {
        Color(0xFF171614).copy(alpha = 0.08f)
    }
    val selectedBorder = if (colors.isDark) {
        Color(0xFFEAE5DC).copy(alpha = 0.18f)
    } else {
        Color(0xFF171614).copy(alpha = 0.10f)
    }
    val fg = if (selected) {
        colors.ink
    } else if (colors.isDark) {
        Color(0xFFD2CBC0).copy(alpha = 0.72f)
    } else {
        colors.muted
    }
    val iconTint = when {
        accentTint != null && selected -> accentTint
        accentTint != null -> accentTint.copy(alpha = 0.85f)
        else -> fg
    }
    val shape = RoundedCornerShape(999.dp)
    Row(
        modifier = Modifier
            .clip(shape)
            .then(
                if (selected) {
                    Modifier
                        .background(selectedBg)
                        .border(0.5.dp, selectedBorder, shape)
                } else {
                    Modifier
                },
            )
            .orbPressClickable(onClick = onClick)
            .padding(horizontal = 13.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = iconTint,
            modifier = Modifier.size(16.dp),
        )
        Text(
            text = label,
            fontFamily = FolioBodySans,
            fontSize = 12.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
            color = fg,
            maxLines = 1,
        )
        if (!badge.isNullOrBlank()) {
            Text(
                text = badge,
                style = folioMonoStyle(
                    size = 9.5.sp,
                    weight = FontWeight.Medium,
                    color = fg.copy(alpha = 0.72f),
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
    icon: ImageVector? = null,
    onClick: () -> Unit,
) {
    val c = FolioThemeTokens.colors
    val shape = RoundedCornerShape(999.dp)
    val bg = when {
        selected && c.isDark -> Color(0xFFEAE5DC).copy(alpha = 0.15f)
        selected && !c.isDark -> Color(0xFF171614).copy(alpha = 0.09f)
        c.isDark -> Color(0xFF161413).copy(alpha = 0.42f)
        else -> Color(0xFFFBFAF6).copy(alpha = 0.60f)
    }
    val border = when {
        selected && c.isDark -> Color(0xFFEAE5DC).copy(alpha = 0.30f)
        selected && !c.isDark -> Color(0xFF171614).copy(alpha = 0.22f)
        c.isDark -> MonolithFrostedHairline
        else -> MonolithFrostedHairlineLight
    }
    Row(
        modifier = Modifier
            .clip(shape)
            .background(bg)
            .border(0.75.dp, border, shape)
            .orbPressClickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (icon != null) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = if (selected) c.blue else c.muted,
                modifier = Modifier.size(14.dp),
            )
        }
        Text(
            text = label,
            fontFamily = FolioBodySans,
            fontSize = 12.5.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = if (selected) c.ink else c.muted,
        )
        if (count != null && count > 0) {
            Text(
                text = count.toString(),
                style = folioMonoStyle(
                    size = 10.sp,
                    color = if (selected) c.ink.copy(alpha = 0.70f) else c.muted.copy(alpha = 0.72f),
                ),
            )
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun PhotoGridTile(
    asset: PhotoAsset,
    imageModel: Any,
    alreadyMaterialized: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    selected: Boolean = false,
    onLongClick: (() -> Unit)? = null,
) {
    val c = FolioThemeTokens.colors
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val rot = if (alreadyMaterialized) 0f else asset.rotateCw.toFloat()
    val cacheKey = if (alreadyMaterialized) {
        "t320_${asset.sha256}_${asset.editSignature}"
    } else {
        "t320_${asset.sha256}"
    }
    val request = remember(cacheKey, imageModel) {
        ImageRequest.Builder(context)
            .data(imageModel)
            .size(320, 320)
            .precision(Precision.INEXACT)
            .allowHardware(true)
            .allowRgb565(true)
            .memoryCacheKey(cacheKey)
            .diskCacheKey(cacheKey)
            .crossfade(false)
            .build()
    }

    Box(
        modifier = modifier
            .aspectRatio(1f)
            .clip(RoundedCornerShape(6.dp))
            .background(c.elevated)
            .border(
                width = if (selected) 2.dp else 0.5.dp,
                color = if (selected) c.blue else c.hairline,
                shape = RoundedCornerShape(6.dp),
            )
            .combinedClickable(
                onClick = onClick,
                onLongClick = if (onLongClick != null) {
                    {
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        onLongClick()
                    }
                } else null,
            ),
    ) {
        AsyncImage(
            model = request,
            contentDescription = asset.filename,
            contentScale = ContentScale.Crop,
            modifier = if (rot == 0f && !selected) {
                Modifier.fillMaxSize()
            } else {
                Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        rotationZ = rot
                        if (selected) {
                            scaleX = 0.92f
                            scaleY = 0.92f
                        }
                    }
            },
        )

        if (selected) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(c.blue.copy(alpha = 0.14f)),
            )
        }

        // Subtle frosted top-left heart badge when liked
        if (asset.favorite) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(6.dp)
                    .size(20.dp)
                    .clip(CircleShape)
                    .background(Color(0xFF141414).copy(alpha = 0.52f))
                    .border(0.5.dp, Color(0xFFEAE5DC).copy(alpha = 0.24f), CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Rounded.Favorite,
                    contentDescription = "Favorite",
                    tint = MonolithHeartRose,
                    modifier = Modifier.size(11.dp),
                )
            }
        }

        // Minimal selection checkmark badge on selected tiles only (zero redraw on unselected tiles)
        if (selected) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(6.dp)
                    .size(22.dp)
                    .clip(CircleShape)
                    .background(c.blue)
                    .border(
                        width = 1.5.dp,
                        color = Color.White,
                        shape = CircleShape,
                    ),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Rounded.Check,
                    contentDescription = "Selected",
                    tint = Color.White,
                    modifier = Modifier.size(14.dp),
                )
            }
        }

        // Tiny quiet green dot when synced / pinned offline
        if (asset.isPinnedOffline || asset.archivedB2) {
            Box(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(6.dp)
                    .size(5.dp)
                    .clip(CircleShape)
                    .background(if (asset.isPinnedOffline) c.green else c.green.copy(alpha = 0.75f)),
            )
        }

        // Frosted Darkroom video duration badge (bottom-right, Lilex tabular figures)
        if (asset.isVideo) {
            Row(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(5.dp)
                    .clip(RoundedCornerShape(5.dp))
                    .background(Color(0xFF141414).copy(alpha = 0.74f))
                    .border(0.5.dp, Color(0xFFEAE5DC).copy(alpha = 0.22f), RoundedCornerShape(5.dp))
                    .padding(horizontal = 5.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.PlayArrow,
                    contentDescription = "Video",
                    tint = Color(0xFFF4F4F5),
                    modifier = Modifier.size(11.dp),
                )
                Text(
                    text = asset.formattedDuration,
                    style = folioMonoStyle(
                        size = 9.5.sp,
                        weight = FontWeight.Medium,
                        color = Color(0xFFF4F4F5),
                    ),
                    maxLines = 1,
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
