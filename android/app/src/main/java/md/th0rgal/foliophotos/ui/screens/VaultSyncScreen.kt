package md.th0rgal.foliophotos.ui.screens

import android.content.Intent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CloudSync
import androidx.compose.material.icons.rounded.DeleteSweep
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.HighQuality
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import md.th0rgal.foliophotos.CoverFavoritesActivity
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.HubHealth
import md.th0rgal.foliophotos.data.SyncSettings
import md.th0rgal.foliophotos.data.ThumbCompression
import md.th0rgal.foliophotos.data.VaultStats
import md.th0rgal.foliophotos.data.ViewerQuality
import md.th0rgal.foliophotos.ui.components.FrostedGlassPill
import md.th0rgal.foliophotos.ui.components.formatBytes
import md.th0rgal.foliophotos.ui.components.formatLastSync
import md.th0rgal.foliophotos.ui.theme.FolioBodySans
import md.th0rgal.foliophotos.ui.theme.FolioDisplaySerif
import md.th0rgal.foliophotos.ui.theme.FolioMono
import md.th0rgal.foliophotos.ui.theme.FolioThemeTokens
import md.th0rgal.foliophotos.ui.theme.folioMonoStyle
import md.th0rgal.foliophotos.ui.theme.orbPressClickable

/**
 * Calm, minimal Sync screen following the Orb monochrome aesthetic:
 * - Quiet header + live hub status pill
 * - Single primary Sync card (3 compact counts + status + full-width Sync Now CTA)
 * - Compact Camera Roll & Auto-backup card
 * - Collapsible "Advanced" section (Hub URL, Device ID, Wi-Fi originals, Gallery mirror, Cover display)
 */
@Composable
fun VaultSyncScreen(
    repo: FolioRepository,
    settings: SyncSettings,
    stats: VaultStats,
    hubHealth: HubHealth,
    isSyncing: Boolean,
    syncMessage: String,
    hasMediaPerm: Boolean,
    onRequestMediaPermission: () -> Unit,
    bottomPadding: Dp,
) {
    val c = FolioThemeTokens.colors
    val context = LocalContext.current

    var advancedExpanded by remember { mutableStateOf(false) }
    var hubUrlDraft by remember(settings.hubUrl) { mutableStateOf(settings.hubUrl) }
    var deviceIdDraft by remember(settings.deviceId) { mutableStateOf(settings.deviceId) }
    var cacheBytes by remember { mutableLongStateOf(0L) }
    var clearingCache by remember { mutableStateOf(false) }

    LaunchedEffect(stats.totalAssets, stats.pinnedBytes) {
        cacheBytes = withContext(Dispatchers.IO) { repo.computeCacheUsageBytes() }
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding(),
        contentPadding = PaddingValues(
            start = 18.dp,
            end = 18.dp,
            top = 14.dp,
            bottom = bottomPadding,
        ),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Calm header matching Library & Favorites
        item {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 4.dp)
                    .height(42.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Settings",
                    fontFamily = FolioDisplaySerif,
                    fontSize = 30.sp,
                    fontWeight = FontWeight.Normal,
                    color = c.ink,
                )
                Spacer(modifier = Modifier.weight(1f))
                FrostedGlassPill(
                    hazeState = null,
                    cornerRadius = 999.dp,
                    darkGlass = c.isDark,
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 11.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(6.dp)
                                .clip(CircleShape)
                                .background(
                                    when {
                                        isSyncing -> c.blue
                                        hubHealth.ok -> c.green
                                        else -> c.amber
                                    },
                                ),
                        )
                        Text(
                            text = when {
                                isSyncing -> "Syncing"
                                hubHealth.ok -> "${hubHealth.deviceId.ifBlank { "Hub" }} · ${hubHealth.latencyMs}ms"
                                else -> "Offline"
                            },
                            style = folioMonoStyle(
                                size = 10.5.sp,
                                weight = FontWeight.Medium,
                                color = c.secondary,
                            ),
                        )
                    }
                }
            }
        }

        // Section: Sync
        item {
            SettingsSectionLabel(title = "SYNC")
        }

        // Primary Sync Card
        item {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(16.dp))
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    CompactMetric(
                        label = if (stats.videos > 0) "Media (${stats.videos} vid)" else "Media",
                        value = "${stats.totalAssets}",
                    )
                    CompactMetric(
                        label = "Favorites",
                        value = "${stats.pinnedFavorites}/${stats.favorites}",
                    )
                    CompactMetric(label = "Archive", value = "${stats.archivedB2}")
                }

                HorizontalDivider(color = c.hairline, thickness = 1.dp)

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = syncMessage,
                        fontFamily = FolioBodySans,
                        fontSize = 12.5.sp,
                        color = c.secondary,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = formatLastSync(stats.lastSyncAt),
                        style = folioMonoStyle(size = 10.sp, color = c.muted),
                        maxLines = 1,
                    )
                }

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(46.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(if (isSyncing) c.ink.copy(alpha = 0.72f) else c.ink)
                        .orbPressClickable(enabled = !isSyncing) {
                            val cleanHub = hubUrlDraft.trim().trimEnd('/')
                            val cleanDev = deviceIdDraft.trim().ifBlank { "razr-60-ultra" }
                            if (cleanHub.isNotBlank() && (cleanHub != settings.hubUrl || cleanDev != settings.deviceId)) {
                                repo.updateSettings {
                                    it.copy(hubUrl = cleanHub, deviceId = cleanDev)
                                }
                            }
                            repo.syncNow()
                        },
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (isSyncing) {
                        CircularProgressIndicator(
                            color = c.canvas,
                            strokeWidth = 2.dp,
                            modifier = Modifier.size(16.dp),
                        )
                    } else {
                        Icon(
                            imageVector = Icons.Rounded.CloudSync,
                            contentDescription = null,
                            tint = c.canvas,
                            modifier = Modifier.size(17.dp),
                        )
                    }
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = if (isSyncing) "Syncing…" else "Sync Now",
                        fontFamily = FolioBodySans,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = c.canvas,
                    )
                }
            }
        }

        // Section: Storage & Cache
        item {
            SettingsSectionLabel(title = "STORAGE & CACHE")
        }

        item {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(16.dp))
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Storage,
                            contentDescription = null,
                            tint = c.secondary,
                            modifier = Modifier.size(18.dp),
                        )
                        Column {
                            Text(
                                text = "Local Image Cache",
                                fontFamily = FolioBodySans,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Medium,
                                color = c.ink,
                            )
                            Text(
                                text = "${formatBytes(cacheBytes)} cached · ${formatBytes(stats.pinnedBytes)} favorites",
                                fontFamily = FolioBodySans,
                                fontSize = 12.sp,
                                color = c.muted,
                            )
                        }
                    }

                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(c.elevated)
                            .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                            .orbPressClickable(enabled = !clearingCache && cacheBytes > 0L) {
                                clearingCache = true
                                repo.clearImageCache { remaining ->
                                    cacheBytes = remaining
                                    clearingCache = false
                                }
                            }
                            .padding(horizontal = 12.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.DeleteSweep,
                            contentDescription = null,
                            tint = c.secondary,
                            modifier = Modifier.size(14.dp),
                        )
                        Text(
                            text = if (clearingCache) "Clearing…" else "Clear",
                            fontFamily = FolioBodySans,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = c.ink,
                        )
                    }
                }

                HorizontalDivider(color = c.hairline, thickness = 1.dp)

                // Cache storage limit selector
                Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    Text(
                        text = "Cache storage limit",
                        fontFamily = FolioBodySans,
                        fontSize = 13.sp,
                        color = c.ink,
                    )
                    SegmentedOptionRow(
                        options = listOf(256 to "256 MB", 512 to "512 MB", 1024 to "1 GB", 2048 to "2 GB"),
                        selectedValue = settings.cacheMaxMb,
                        onSelect = { mb -> repo.updateSettings { it.copy(cacheMaxMb = mb) } },
                    )
                }

                // Max cached photos selector
                Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    Text(
                        text = "Photos to keep cached",
                        fontFamily = FolioBodySans,
                        fontSize = 13.sp,
                        color = c.ink,
                    )
                    SegmentedOptionRow(
                        options = listOf(250 to "250", 500 to "500", 1000 to "1000", 0 to "All"),
                        selectedValue = settings.maxCachedPhotos,
                        onSelect = { count -> repo.updateSettings { it.copy(maxCachedPhotos = count) } },
                    )
                }

                HorizontalDivider(color = c.hairline, thickness = 1.dp)

                CompactToggleRow(
                    title = "Always keep favorites offline",
                    checked = settings.autoCacheFavorites,
                    onCheckedChange = { checked ->
                        repo.updateSettings { it.copy(autoCacheFavorites = checked) }
                    },
                )

                HorizontalDivider(color = c.hairline, thickness = 1.dp)

                CompactToggleRow(
                    title = "Keep compressed thumbnails locally",
                    checked = settings.keepLocalThumbnails,
                    onCheckedChange = { checked ->
                        repo.updateSettings { it.copy(keepLocalThumbnails = checked) }
                    },
                )

                if (settings.keepLocalThumbnails) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = settings.thumbCompression.summary,
                            fontFamily = FolioBodySans,
                            fontSize = 12.sp,
                            color = c.muted,
                        )
                        SegmentedOptionRow(
                            options = ThumbCompression.entries.map { it to it.label },
                            selectedValue = settings.thumbCompression,
                            onSelect = { preset ->
                                repo.updateSettings { it.copy(thumbCompression = preset) }
                            },
                        )
                    }
                }
            }
        }

        // Section: Image Quality
        item {
            SettingsSectionLabel(title = "IMAGE QUALITY")
        }

        item {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(16.dp))
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.HighQuality,
                        contentDescription = null,
                        tint = c.secondary,
                        modifier = Modifier.size(18.dp),
                    )
                    Column {
                        Text(
                            text = "Viewer Quality",
                            fontFamily = FolioBodySans,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Medium,
                            color = c.ink,
                        )
                        Text(
                            text = settings.viewerQuality.summary,
                            fontFamily = FolioBodySans,
                            fontSize = 12.sp,
                            color = c.muted,
                        )
                    }
                }
                SegmentedOptionRow(
                    options = ViewerQuality.entries.map { it to it.label },
                    selectedValue = settings.viewerQuality,
                    onSelect = { q -> repo.updateSettings { it.copy(viewerQuality = q) } },
                )
            }
        }

        // Section: Camera Roll
        item {
            SettingsSectionLabel(title = "CAMERA ROLL")
        }

        // Camera Roll Card
        item {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(16.dp))
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.PhotoCamera,
                            contentDescription = null,
                            tint = if (hasMediaPerm) c.secondary else c.amber,
                            modifier = Modifier.size(18.dp),
                        )
                        Column {
                            Text(
                                text = "Camera Roll",
                                fontFamily = FolioBodySans,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Medium,
                                color = c.ink,
                            )
                            Text(
                                text = if (hasMediaPerm) {
                                    "${stats.localPhoneCount} on phone · ${stats.dcimUploadedCount} backed up"
                                } else {
                                    "Allow access to browse phone photos"
                                },
                                fontFamily = FolioBodySans,
                                fontSize = 12.sp,
                                color = c.muted,
                            )
                        }
                    }

                    Text(
                        text = if (hasMediaPerm) "Scan" else "Allow",
                        fontFamily = FolioBodySans,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = if (hasMediaPerm) c.ink else c.canvas,
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(if (hasMediaPerm) c.elevated else c.ink)
                            .then(
                                if (hasMediaPerm) Modifier.border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                                else Modifier,
                            )
                            .orbPressClickable {
                                if (hasMediaPerm) {
                                    repo.scanDeviceCameraRollAsync()
                                    if (settings.autoBackupDcim) repo.triggerDcimBackupNow()
                                } else {
                                    onRequestMediaPermission()
                                }
                            }
                            .padding(horizontal = 14.dp, vertical = 7.dp),
                    )
                }

                if (hasMediaPerm) {
                    HorizontalDivider(color = c.hairline, thickness = 1.dp)
                    CompactToggleRow(
                        title = "Auto-backup to archive",
                        checked = settings.autoBackupDcim,
                        onCheckedChange = { checked ->
                            repo.updateSettings { it.copy(autoBackupDcim = checked) }
                        },
                    )
                }
            }
        }

        // Collapsible Advanced Settings (Progressive Disclosure)
        item {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(16.dp)),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .orbPressClickable { advancedExpanded = !advancedExpanded }
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Column {
                        Text(
                            text = "Advanced",
                            fontFamily = FolioBodySans,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Medium,
                            color = c.ink,
                        )
                        Text(
                            text = "Hub URL, offline vault (${formatBytes(stats.pinnedBytes)}), cover display",
                            fontFamily = FolioBodySans,
                            fontSize = 12.sp,
                            color = c.muted,
                        )
                    }
                    Icon(
                        imageVector = if (advancedExpanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                        contentDescription = if (advancedExpanded) "Collapse" else "Expand",
                        tint = c.muted,
                        modifier = Modifier.size(20.dp),
                    )
                }

                AnimatedVisibility(
                    visible = advancedExpanded,
                    enter = expandVertically(tween(180)) + fadeIn(tween(150)),
                    exit = shrinkVertically(tween(150)) + fadeOut(tween(120)),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(start = 16.dp, end = 16.dp, bottom = 16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        HorizontalDivider(color = c.hairline, thickness = 1.dp)

                        // Hub URL + Save/Test
                        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                            Text(
                                text = "Hub URL",
                                style = folioMonoStyle(size = 10.sp, color = c.muted),
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(c.elevated)
                                        .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                                        .padding(horizontal = 12.dp, vertical = 10.dp),
                                ) {
                                    BasicTextField(
                                        value = hubUrlDraft,
                                        onValueChange = { hubUrlDraft = it },
                                        singleLine = true,
                                        textStyle = TextStyle(
                                            fontFamily = FolioMono,
                                            fontSize = 12.5.sp,
                                            color = c.ink,
                                        ),
                                        cursorBrush = SolidColor(c.ink),
                                        modifier = Modifier.fillMaxWidth(),
                                    )
                                }
                                Box(
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(c.elevated)
                                        .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                                        .orbPressClickable {
                                            repo.updateSettings {
                                                it.copy(
                                                    hubUrl = hubUrlDraft.trim().trimEnd('/'),
                                                    deviceId = deviceIdDraft.trim().ifBlank { "razr-60-ultra" },
                                                )
                                            }
                                            repo.testHubConnection()
                                        }
                                        .padding(horizontal = 13.dp, vertical = 10.dp),
                                ) {
                                    Text(
                                        text = "Test",
                                        fontFamily = FolioBodySans,
                                        fontSize = 12.5.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = c.ink,
                                    )
                                }
                            }
                        }

                        // Device ID
                        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                            Text(
                                text = "Device ID",
                                style = folioMonoStyle(size = 10.sp, color = c.muted),
                            )
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(c.elevated)
                                    .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                            ) {
                                BasicTextField(
                                    value = deviceIdDraft,
                                    onValueChange = { deviceIdDraft = it },
                                    singleLine = true,
                                    textStyle = TextStyle(
                                        fontFamily = FolioMono,
                                        fontSize = 12.5.sp,
                                        color = c.ink,
                                    ),
                                    cursorBrush = SolidColor(c.ink),
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                        }

                        HorizontalDivider(color = c.hairline, thickness = 1.dp)

                        CompactToggleRow(
                            title = "Pin full originals on Wi-Fi",
                            checked = settings.pinOriginalsOnWifi,
                            onCheckedChange = { checked ->
                                repo.updateSettings { it.copy(pinOriginalsOnWifi = checked) }
                            },
                        )

                        CompactToggleRow(
                            title = "Mirror favorites to gallery",
                            checked = settings.mirrorFavoritesToGallery,
                            onCheckedChange = { checked ->
                                repo.updateSettings { it.copy(mirrorFavoritesToGallery = checked) }
                            },
                        )

                        HorizontalDivider(color = c.hairline, thickness = 1.dp)

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(c.elevated)
                                    .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                                    .orbPressClickable(enabled = !isSyncing) { repo.reconcileVaultNow() }
                                    .padding(vertical = 10.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    text = "Reconcile Vault",
                                    fontFamily = FolioBodySans,
                                    fontSize = 12.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = c.ink,
                                )
                            }

                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(c.elevated)
                                    .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                                    .orbPressClickable {
                                        context.startActivity(Intent(context, CoverFavoritesActivity::class.java))
                                    }
                                    .padding(vertical = 10.dp),
                                horizontalArrangement = Arrangement.Center,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.PhoneAndroid,
                                    contentDescription = null,
                                    tint = c.secondary,
                                    modifier = Modifier.size(14.dp),
                                )
                                Spacer(modifier = Modifier.width(6.dp))
                                Text(
                                    text = "Cover Screen",
                                    fontFamily = FolioBodySans,
                                    fontSize = 12.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = c.ink,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingsSectionLabel(title: String) {
    val c = FolioThemeTokens.colors
    Text(
        text = title,
        style = folioMonoStyle(
            size = 10.sp,
            weight = FontWeight.Medium,
            color = c.muted,
        ),
        modifier = Modifier.padding(start = 4.dp, top = 4.dp),
    )
}

@Composable
private fun <T> SegmentedOptionRow(
    options: List<Pair<T, String>>,
    selectedValue: T,
    onSelect: (T) -> Unit,
) {
    val c = FolioThemeTokens.colors
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        options.forEach { (value, label) ->
            val selected = value == selectedValue
            val shape = RoundedCornerShape(10.dp)
            Box(
                modifier = Modifier
                    .weight(1f)
                    .clip(shape)
                    .background(if (selected) c.ink else c.elevated)
                    .border(
                        width = if (selected) 0.dp else 1.dp,
                        color = if (selected) c.ink else c.hairline,
                        shape = shape,
                    )
                    .orbPressClickable { onSelect(value) }
                    .padding(vertical = 8.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = label,
                    fontFamily = FolioBodySans,
                    fontSize = 12.sp,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                    color = if (selected) c.canvas else c.secondary,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun CompactMetric(
    label: String,
    value: String,
) {
    val c = FolioThemeTokens.colors
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            text = value,
            style = folioMonoStyle(size = 18.sp, weight = FontWeight.SemiBold, color = c.ink),
        )
        Text(
            text = label,
            fontFamily = FolioBodySans,
            fontSize = 11.5.sp,
            color = c.muted,
        )
    }
}

@Composable
private fun CompactToggleRow(
    title: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    val c = FolioThemeTokens.colors
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            text = title,
            fontFamily = FolioBodySans,
            fontSize = 13.5.sp,
            fontWeight = FontWeight.Normal,
            color = c.ink,
            modifier = Modifier.weight(1f),
        )
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(
                checkedThumbColor = c.canvas,
                checkedTrackColor = c.green,
                uncheckedThumbColor = c.muted,
                uncheckedTrackColor = c.elevated,
                uncheckedBorderColor = c.hairline,
            ),
        )
    }
}
