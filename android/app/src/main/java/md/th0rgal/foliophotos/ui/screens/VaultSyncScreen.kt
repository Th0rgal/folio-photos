package md.th0rgal.foliophotos.ui.screens

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.material.icons.rounded.Backup
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.CloudSync
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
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
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import md.th0rgal.foliophotos.CoverFavoritesActivity
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.HubHealth
import md.th0rgal.foliophotos.data.SyncSettings
import md.th0rgal.foliophotos.data.VaultStats
import md.th0rgal.foliophotos.ui.components.MonolithHeartRose
import md.th0rgal.foliophotos.ui.components.formatBytes
import md.th0rgal.foliophotos.ui.components.formatLastSync
import md.th0rgal.foliophotos.ui.theme.FolioBodySans
import md.th0rgal.foliophotos.ui.theme.FolioDisplaySerif
import md.th0rgal.foliophotos.ui.theme.FolioMono
import md.th0rgal.foliophotos.ui.theme.FolioThemeTokens
import md.th0rgal.foliophotos.ui.theme.folioMonoStyle
import md.th0rgal.foliophotos.ui.theme.orbPressClickable

@Composable
fun VaultSyncScreen(
    repo: FolioRepository,
    settings: SyncSettings,
    stats: VaultStats,
    hubHealth: HubHealth,
    isSyncing: Boolean,
    syncMessage: String,
    bottomPadding: Dp,
) {
    val c = FolioThemeTokens.colors
    val context = LocalContext.current

    var hubUrlDraft by remember(settings.hubUrl) { mutableStateOf(settings.hubUrl) }
    var deviceIdDraft by remember(settings.deviceId) { mutableStateOf(settings.deviceId) }

    val mediaPermission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        Manifest.permission.READ_MEDIA_IMAGES
    } else {
        Manifest.permission.READ_EXTERNAL_STORAGE
    }

    var hasMediaPerm by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, mediaPermission) == PackageManager.PERMISSION_GRANTED,
        )
    }

    val permLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        hasMediaPerm = granted
        if (granted) repo.triggerDcimBackupNow()
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding(),
        contentPadding = PaddingValues(
            start = 18.dp,
            end = 18.dp,
            top = 12.dp,
            bottom = bottomPadding,
        ),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        item {
            Column {
                Text(
                    text = "DGX-SPARK · BACKBLAZE B2",
                    style = folioMonoStyle(
                        size = 10.sp,
                        weight = FontWeight.Medium,
                        color = c.muted,
                        letterSpacing = 1.4.sp,
                    ),
                )
                Spacer(modifier = Modifier.height(2.dp))
                Text(
                    text = "Vault & Sync",
                    fontFamily = FolioDisplaySerif,
                    fontSize = 32.sp,
                    color = c.ink,
                )
                Spacer(modifier = Modifier.height(4.dp))
                Text(
                    text = syncMessage,
                    style = folioMonoStyle(size = 11.sp, color = c.muted),
                )
            }
        }

        // Hub Connection Card
        item {
            VaultCard(title = "DGX-SPARK HUB (LEAN-MESH)") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(7.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(8.dp)
                                .clip(CircleShape)
                                .background(if (hubHealth.ok) c.green else c.amber),
                        )
                        Text(
                            text = if (hubHealth.ok) {
                                "${hubHealth.deviceId.ifBlank { "dgx-spark" }} · ${hubHealth.latencyMs}ms"
                            } else {
                                "Offline · Airplane Mode safe"
                            },
                            style = folioMonoStyle(
                                size = 11.sp,
                                weight = FontWeight.Medium,
                                color = if (hubHealth.ok) c.green else c.secondary,
                            ),
                        )
                    }
                    Text(
                        text = formatLastSync(stats.lastSyncAt),
                        style = folioMonoStyle(size = 10.sp, color = c.muted),
                    )
                }

                Spacer(modifier = Modifier.height(10.dp))

                Text(
                    text = "Hub URL",
                    style = folioMonoStyle(size = 10.sp, color = c.muted),
                )
                Spacer(modifier = Modifier.height(4.dp))
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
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
                            fontSize = 13.sp,
                            color = c.ink,
                        ),
                        cursorBrush = SolidColor(c.ink),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }

                Spacer(modifier = Modifier.height(8.dp))

                Text(
                    text = "Device CRDT ID",
                    style = folioMonoStyle(size = 10.sp, color = c.muted),
                )
                Spacer(modifier = Modifier.height(4.dp))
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
                            fontSize = 13.sp,
                            color = c.ink,
                        ),
                        cursorBrush = SolidColor(c.ink),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }

                Spacer(modifier = Modifier.height(12.dp))

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(10.dp))
                            .background(c.ink)
                            .orbPressClickable(enabled = !isSyncing) {
                                repo.updateSettings {
                                    it.copy(
                                        hubUrl = hubUrlDraft.trim().trimEnd('/'),
                                        deviceId = deviceIdDraft.trim().ifBlank { "razr-60-ultra" },
                                    )
                                }
                                repo.syncNow()
                            }
                            .padding(vertical = 11.dp),
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.CloudSync,
                            contentDescription = null,
                            tint = c.canvas,
                            modifier = Modifier.size(16.dp),
                        )
                        Spacer(modifier = Modifier.width(6.dp))
                        Text(
                            text = if (isSyncing) "Syncing…" else "Sync Now",
                            fontFamily = FolioBodySans,
                            fontSize = 13.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = c.canvas,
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
                            .padding(horizontal = 16.dp, vertical = 11.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = "Test",
                            fontFamily = FolioBodySans,
                            fontSize = 13.5.sp,
                            fontWeight = FontWeight.Medium,
                            color = c.ink,
                        )
                    }
                }
            }
        }

        // Offline Favorites Vault Telemetry Card
        item {
            VaultCard(title = "OFFLINE FAVORITES VAULT") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    TelemetryStat(
                        label = "PINNED",
                        value = "${stats.pinnedFavorites}/${stats.favorites}",
                        accent = c.amber,
                    )
                    TelemetryStat(
                        label = "VAULT SIZE",
                        value = formatBytes(stats.pinnedBytes),
                        accent = c.ink,
                    )
                    TelemetryStat(
                        label = "B2 ARCHIVE",
                        value = "${stats.archivedB2}/${stats.totalAssets}",
                        accent = c.green,
                    )
                }

                Spacer(modifier = Modifier.height(10.dp))

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "Pending CRDT ops: ${stats.pendingOps}",
                        style = folioMonoStyle(size = 11.sp, color = c.muted),
                    )
                    Text(
                        text = "Reconcile Vault",
                        style = folioMonoStyle(size = 10.5.sp, weight = FontWeight.Medium, color = c.blue),
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .background(c.elevated)
                            .border(1.dp, c.hairline, RoundedCornerShape(8.dp))
                            .orbPressClickable(enabled = !isSyncing) { repo.reconcileVaultNow() }
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                    )
                }
            }
        }

        // Vault & Mirror Toggles Card
        item {
            VaultCard(title = "STORAGE & GALLERY MIRROR") {
                VaultToggleRow(
                    title = "Pin Tier-2 Originals on Wi-Fi",
                    subtitle = "Default pins crisp 2048px Tier-1 JPEGs. Enable to pin full originals on Wi-Fi.",
                    checked = settings.pinOriginalsOnWifi,
                    onCheckedChange = { checked ->
                        repo.updateSettings { it.copy(pinOriginalsOnWifi = checked) }
                    },
                )
                HorizontalDivider(color = c.hairline, thickness = 1.dp, modifier = Modifier.padding(vertical = 10.dp))
                VaultToggleRow(
                    title = "Mirror Favorites to Pictures/Folio Favorites",
                    subtitle = "Exposes edited favorited JPEGs to Signal, WhatsApp, Relay, and system pickers.",
                    checked = settings.mirrorFavoritesToGallery,
                    onCheckedChange = { checked ->
                        repo.updateSettings { it.copy(mirrorFavoritesToGallery = checked) }
                    },
                )
                HorizontalDivider(color = c.hairline, thickness = 1.dp, modifier = Modifier.padding(vertical = 10.dp))
                VaultToggleRow(
                    title = "Auto-Backup Razr DCIM/Camera",
                    subtitle = "Deduplicates by SHA-256 and uploads new camera shots to dgx-spark → Backblaze B2.",
                    checked = settings.autoBackupDcim,
                    onCheckedChange = { checked ->
                        repo.updateSettings { it.copy(autoBackupDcim = checked) }
                    },
                )
            }
        }

        // DCIM Backup Actions Card
        item {
            VaultCard(title = "DCIM CAMERA BACKUP") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = if (hasMediaPerm) Icons.Rounded.CheckCircle else Icons.Rounded.Backup,
                            contentDescription = null,
                            tint = if (hasMediaPerm) c.green else c.amber,
                            modifier = Modifier.size(16.dp),
                        )
                        Column {
                            Text(
                                text = if (hasMediaPerm) "DCIM/Camera access granted" else "Media permission needed",
                                fontFamily = FolioBodySans,
                                fontSize = 13.5.sp,
                                fontWeight = FontWeight.Medium,
                                color = c.ink,
                            )
                            Text(
                                text = "${stats.dcimUploadedCount} shots backed up to dgx-spark",
                                style = folioMonoStyle(size = 10.5.sp, color = c.muted),
                            )
                        }
                    }

                    Text(
                        text = if (hasMediaPerm) "Scan DCIM Now" else "Grant Access",
                        fontFamily = FolioBodySans,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = c.canvas,
                        modifier = Modifier
                            .clip(RoundedCornerShape(10.dp))
                            .background(c.ink)
                            .orbPressClickable {
                                if (hasMediaPerm) {
                                    repo.triggerDcimBackupNow()
                                } else {
                                    permLauncher.launch(mediaPermission)
                                }
                            }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                }
            }
        }

        // Razr 60 Ultra Cover Screen Quick Launch
        item {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(14.dp))
                    .orbPressClickable {
                        context.startActivity(Intent(context, CoverFavoritesActivity::class.java))
                    }
                    .padding(horizontal = 16.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.PhoneAndroid,
                        contentDescription = null,
                        tint = c.secondary,
                        modifier = Modifier.size(18.dp),
                    )
                    Column {
                        Text(
                            text = "Razr 60 Ultra Cover Favorites",
                            fontFamily = FolioBodySans,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Medium,
                            color = c.ink,
                        )
                        Text(
                            text = "Camera-safe offline Favorites viewer for external display",
                            fontFamily = FolioBodySans,
                            fontSize = 12.sp,
                            color = c.muted,
                        )
                    }
                }
                Icon(
                    imageVector = Icons.Rounded.Favorite,
                    contentDescription = null,
                    tint = MonolithHeartRose,
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
}

@Composable
private fun VaultCard(
    title: String,
    content: @Composable () -> Unit,
) {
    val c = FolioThemeTokens.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(c.surface)
            .border(1.dp, c.hairline, RoundedCornerShape(14.dp))
            .padding(16.dp),
    ) {
        Text(
            text = title,
            style = folioMonoStyle(
                size = 10.sp,
                weight = FontWeight.Medium,
                color = c.muted,
                letterSpacing = 1.sp,
            ),
        )
        Spacer(modifier = Modifier.height(10.dp))
        content()
    }
}

@Composable
private fun TelemetryStat(
    label: String,
    value: String,
    accent: androidx.compose.ui.graphics.Color,
) {
    val c = FolioThemeTokens.colors
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            text = label,
            style = folioMonoStyle(size = 9.5.sp, color = c.muted, letterSpacing = 0.8.sp),
        )
        Text(
            text = value,
            style = folioMonoStyle(size = 15.sp, weight = FontWeight.SemiBold, color = accent),
        )
    }
}

@Composable
private fun VaultToggleRow(
    title: String,
    subtitle: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    val c = FolioThemeTokens.colors
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                fontFamily = FolioBodySans,
                fontSize = 14.sp,
                fontWeight = FontWeight.Medium,
                color = c.ink,
            )
            Spacer(modifier = Modifier.height(2.dp))
            Text(
                text = subtitle,
                fontFamily = FolioBodySans,
                fontSize = 12.sp,
                lineHeight = 16.sp,
                color = c.muted,
            )
        }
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
