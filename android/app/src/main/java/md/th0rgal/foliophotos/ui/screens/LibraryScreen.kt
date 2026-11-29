package md.th0rgal.foliophotos.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material3.Icon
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
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.HubHealth
import md.th0rgal.foliophotos.data.LibraryFilter
import md.th0rgal.foliophotos.data.PhotoAsset
import md.th0rgal.foliophotos.data.PhotoSource
import md.th0rgal.foliophotos.data.VaultStats
import md.th0rgal.foliophotos.ui.components.PhotoGridTile
import md.th0rgal.foliophotos.ui.components.SourceFilterPill
import md.th0rgal.foliophotos.ui.components.formatBytes
import md.th0rgal.foliophotos.ui.components.formatMonthHeader
import md.th0rgal.foliophotos.ui.theme.FolioBodySans
import md.th0rgal.foliophotos.ui.theme.FolioDisplaySerif
import md.th0rgal.foliophotos.ui.theme.FolioThemeTokens
import md.th0rgal.foliophotos.ui.theme.folioMonoStyle
import md.th0rgal.foliophotos.ui.theme.orbPressClickable

@Composable
fun LibraryScreen(
    repo: FolioRepository,
    assets: List<PhotoAsset>,
    stats: VaultStats,
    hubHealth: HubHealth,
    isSyncing: Boolean,
    favoritesMode: Boolean,
    bottomPadding: Dp,
    onOpenPhoto: (List<PhotoAsset>, Int) -> Unit,
    onSyncNow: () -> Unit,
    onOpenVaultTab: () -> Unit,
) {
    val c = FolioThemeTokens.colors
    var activeFilter by remember(favoritesMode) {
        mutableStateOf(if (favoritesMode) LibraryFilter.FAVORITES else LibraryFilter.ALL)
    }
    var searchQuery by remember { mutableStateOf("") }

    val filtered = remember(assets, activeFilter, searchQuery, favoritesMode) {
        val q = searchQuery.trim().lowercase()
        assets.filter { a ->
            val favMatch = if (favoritesMode || activeFilter == LibraryFilter.FAVORITES) a.favorite else true
            val srcMatch = when (activeFilter) {
                LibraryFilter.ALL, LibraryFilter.FAVORITES -> true
                LibraryFilter.FUJI -> a.source == PhotoSource.FUJI
                LibraryFilter.PHONE -> a.source == PhotoSource.PHONE
                LibraryFilter.ICLOUD -> a.source == PhotoSource.ICLOUD
                LibraryFilter.GOOGLE -> a.source == PhotoSource.GOOGLE
            }
            val queryMatch = if (q.isEmpty()) true else {
                a.stem.lowercase().contains(q) ||
                    (a.cameraModel?.lowercase()?.contains(q) == true) ||
                    (a.recipeFilm?.lowercase()?.contains(q) == true) ||
                    a.monthKey.contains(q) ||
                    a.tags.any { it.lowercase().contains(q) } ||
                    (a.caption?.lowercase()?.contains(q) == true)
            }
            favMatch && srcMatch && queryMatch
        }
    }

    val groupedByMonth = remember(filtered) {
        filtered.groupBy { it.monthKey.ifBlank { "1970-01" } }
            .entries
            .sortedByDescending { it.key }
    }
    val orderedVisibleAssets = remember(groupedByMonth) {
        groupedByMonth.flatMap { it.value }
    }

    val counts = remember(assets) {
        mapOf(
            LibraryFilter.ALL to assets.size,
            LibraryFilter.FAVORITES to assets.count { it.favorite },
            LibraryFilter.FUJI to assets.count { it.source == PhotoSource.FUJI },
            LibraryFilter.PHONE to assets.count { it.source == PhotoSource.PHONE },
            LibraryFilter.ICLOUD to assets.count { it.source == PhotoSource.ICLOUD },
            LibraryFilter.GOOGLE to assets.count { it.source == PhotoSource.GOOGLE },
        )
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding(),
    ) {
        // Quiet Michelangelus header + live telemetry
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 18.dp, end = 18.dp, top = 12.dp, bottom = 10.dp),
        ) {
            Text(
                text = if (favoritesMode) "OFFLINE VAULT" else "FOLIO PHOTOS",
                style = folioMonoStyle(
                    size = 10.sp,
                    weight = FontWeight.Medium,
                    color = c.muted,
                    letterSpacing = 1.4.sp,
                ),
            )
            Spacer(modifier = Modifier.height(2.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Bottom,
            ) {
                Text(
                    text = if (favoritesMode) "Favorites" else "Library",
                    fontFamily = FolioDisplaySerif,
                    fontSize = 32.sp,
                    fontWeight = FontWeight.Normal,
                    color = c.ink,
                    modifier = Modifier.alignByBaseline(),
                )
                Spacer(modifier = Modifier.weight(1f))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(c.surface)
                            .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                            .orbPressClickable(onClick = onOpenVaultTab)
                            .padding(horizontal = 9.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(6.dp)
                                .clip(CircleShape)
                                .background(if (hubHealth.ok) c.green else c.amber),
                        )
                        Text(
                            text = if (favoritesMode) {
                                "${stats.pinnedFavorites} PINNED · ${formatBytes(stats.pinnedBytes)}"
                            } else {
                                "${filtered.size} PHOTOS"
                            },
                            style = folioMonoStyle(size = 9.5.sp, color = c.secondary),
                        )
                    }

                    Box(
                        modifier = Modifier
                            .size(30.dp)
                            .clip(CircleShape)
                            .background(c.surface)
                            .border(1.dp, c.hairline, CircleShape)
                            .orbPressClickable(enabled = !isSyncing, onClick = onSyncNow),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Refresh,
                            contentDescription = "Sync now",
                            tint = if (isSyncing) c.blue else c.muted,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            }
        }

        // Instant Search Bar (1dp hairline card)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(c.surface)
                .border(1.dp, c.hairline, RoundedCornerShape(12.dp))
                .padding(horizontal = 12.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Rounded.Search,
                contentDescription = null,
                tint = c.muted,
                modifier = Modifier.size(16.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Box(modifier = Modifier.weight(1f)) {
                if (searchQuery.isEmpty()) {
                    Text(
                        text = "Search camera, Classic Neg., #tags, month…",
                        fontFamily = FolioBodySans,
                        fontSize = 13.5.sp,
                        color = c.muted,
                    )
                }
                BasicTextField(
                    value = searchQuery,
                    onValueChange = { searchQuery = it },
                    singleLine = true,
                    textStyle = TextStyle(
                        fontFamily = FolioBodySans,
                        fontSize = 13.5.sp,
                        color = c.ink,
                    ),
                    cursorBrush = SolidColor(c.ink),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (searchQuery.isNotEmpty()) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = "Clear",
                    tint = c.muted,
                    modifier = Modifier
                        .size(18.dp)
                        .orbPressClickable { searchQuery = "" },
                )
            }
        }

        Spacer(modifier = Modifier.height(10.dp))

        // Relay-style single-row hairline source pills
        if (!favoritesMode) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 18.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                LibraryFilter.entries.forEach { filter ->
                    SourceFilterPill(
                        label = filter.label,
                        selected = activeFilter == filter,
                        count = counts[filter],
                        onClick = { activeFilter = filter },
                    )
                }
            }
            Spacer(modifier = Modifier.height(10.dp))
        }

        // Photo grid or quiet offline empty state
        if (filtered.isEmpty()) {
            EmptyLibraryState(
                favoritesMode = favoritesMode,
                hasAnyAssets = assets.isNotEmpty(),
                hubConnected = hubHealth.ok,
                hubUrl = repo.settings.value.hubUrl,
                onSyncNow = onSyncNow,
                onOpenVaultTab = onOpenVaultTab,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(bottom = bottomPadding),
            )
        } else {
            LazyVerticalGrid(
                columns = GridCells.Fixed(3),
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(
                    start = 12.dp,
                    end = 12.dp,
                    top = 4.dp,
                    bottom = bottomPadding,
                ),
                horizontalArrangement = Arrangement.spacedBy(3.dp),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                groupedByMonth.forEach { (monthKey, monthAssets) ->
                    item(
                        key = "header_$monthKey",
                        span = { GridItemSpan(3) },
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 6.dp, end = 6.dp, top = 14.dp, bottom = 7.dp),
                            verticalAlignment = Alignment.Bottom,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(
                                text = formatMonthHeader(monthKey),
                                fontFamily = FolioDisplaySerif,
                                fontSize = 19.sp,
                                color = c.ink,
                            )
                            Text(
                                text = "${monthAssets.size}",
                                style = folioMonoStyle(size = 10.5.sp, color = c.muted),
                            )
                        }
                    }

                    items(
                        items = monthAssets,
                        key = { it.sha256 },
                    ) { asset ->
                        val model = remember(asset.sha256, asset.pinnedLocalPath) {
                            repo.resolveThumbnailModel(asset)
                        }
                        val alreadyBaked = remember(asset.sha256, model) {
                            repo.isViewerModelAlreadyEdited(asset, model)
                        }
                        PhotoGridTile(
                            asset = asset,
                            imageModel = model,
                            alreadyMaterialized = alreadyBaked,
                            onClick = {
                                val idx = orderedVisibleAssets.indexOfFirst { it.sha256 == asset.sha256 }.coerceAtLeast(0)
                                onOpenPhoto(orderedVisibleAssets, idx)
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun EmptyLibraryState(
    favoritesMode: Boolean,
    hasAnyAssets: Boolean,
    hubConnected: Boolean,
    hubUrl: String,
    onSyncNow: () -> Unit,
    onOpenVaultTab: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = FolioThemeTokens.colors
    Box(
        modifier = modifier.padding(horizontal = 28.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(16.dp))
                .background(c.surface)
                .border(1.dp, c.hairline, RoundedCornerShape(16.dp))
                .padding(horizontal = 22.dp, vertical = 26.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = when {
                    favoritesMode -> Icons.Rounded.Star
                    !hubConnected && !hasAnyAssets -> Icons.Rounded.CloudOff
                    else -> Icons.Rounded.PhotoLibrary
                },
                contentDescription = null,
                tint = if (favoritesMode) c.amber else c.muted,
                modifier = Modifier.size(28.dp),
            )
            Text(
                text = when {
                    favoritesMode -> "No favorites pinned yet"
                    hasAnyAssets -> "No matching photos"
                    else -> "Ready for dgx-spark"
                },
                fontFamily = FolioDisplaySerif,
                fontSize = 22.sp,
                color = c.ink,
                textAlign = TextAlign.Center,
            )
            Text(
                text = when {
                    favoritesMode -> "Star any photo to pin its 2048px Tier-1 copy offline in your Favorites Vault and Razr cover screen."
                    hasAnyAssets -> "Try clearing your search or switching source filters."
                    else -> "Connect over lean-mesh to $hubUrl or scan Razr DCIM/Camera photos from the Vault tab."
                },
                fontFamily = FolioBodySans,
                fontSize = 13.5.sp,
                lineHeight = 19.sp,
                color = c.muted,
                textAlign = TextAlign.Center,
            )
            Spacer(modifier = Modifier.height(4.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    text = "Sync Now",
                    fontFamily = FolioBodySans,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = c.canvas,
                    modifier = Modifier
                        .clip(RoundedCornerShape(10.dp))
                        .background(c.ink)
                        .orbPressClickable(onClick = onSyncNow)
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                )
                Text(
                    text = "Vault & Hub",
                    fontFamily = FolioBodySans,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium,
                    color = c.ink,
                    modifier = Modifier
                        .clip(RoundedCornerShape(10.dp))
                        .background(c.elevated)
                        .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                        .orbPressClickable(onClick = onOpenVaultTab)
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                )
            }
        }
    }
}
