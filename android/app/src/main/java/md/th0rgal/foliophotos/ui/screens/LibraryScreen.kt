package md.th0rgal.foliophotos.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Collections
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.Screenshot
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Smartphone
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.Videocam
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.Coil
import coil.request.ImageRequest
import coil.size.Precision
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.HubHealth
import md.th0rgal.foliophotos.data.LibraryFilter
import md.th0rgal.foliophotos.data.PhotoAsset
import md.th0rgal.foliophotos.data.PhotoSource
import md.th0rgal.foliophotos.data.VaultStats
import md.th0rgal.foliophotos.ui.components.FrostedCircleButton
import md.th0rgal.foliophotos.ui.components.FrostedGlassPill
import md.th0rgal.foliophotos.ui.components.MonolithHeartRose
import md.th0rgal.foliophotos.ui.components.PhotoGridTile
import md.th0rgal.foliophotos.ui.components.SourceFilterPill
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
    trashedAssets: List<PhotoAsset>,
    stats: VaultStats,
    hubHealth: HubHealth,
    isSyncing: Boolean,
    hasMediaPerm: Boolean,
    favoritesMode: Boolean,
    bottomPadding: Dp,
    selectedShas: Set<String>,
    onToggleSelect: (String) -> Unit,
    onSelectAll: (Set<String>) -> Unit,
    onClearSelection: () -> Unit,
    onTrashFilterChanged: (Boolean) -> Unit,
    onOpenPhoto: (List<PhotoAsset>, Int) -> Unit,
    onSyncNow: () -> Unit,
    onRequestMediaPermission: () -> Unit,
    onOpenVaultTab: () -> Unit,
) {
    val c = FolioThemeTokens.colors
    val haptics = LocalHapticFeedback.current
    var activeFilter by remember(favoritesMode) { mutableStateOf(LibraryFilter.ALL) }
    var activeRecipe by remember(favoritesMode) { mutableStateOf<String?>(null) }
    var searchExpanded by remember(favoritesMode) { mutableStateOf(false) }
    var searchQuery by remember { mutableStateOf("") }
    var gridColumns by remember {
        mutableIntStateOf(
            (repo.db.getSyncValue("ui.grid_columns")?.toIntOrNull() ?: 3).coerceIn(2, 5),
        )
    }
    val selectionMode = selectedShas.isNotEmpty()
    val isTrashMode = !favoritesMode && activeFilter == LibraryFilter.TRASH

    LaunchedEffect(isTrashMode) {
        onTrashFilterChanged(isTrashMode)
    }

    // Automatically ensure liked/favorited photos are downloaded and pinned locally offline
    LaunchedEffect(assets) {
        for (a in assets) {
            if (a.favorite && !a.isPinnedOffline) {
                repo.ensureFavoriteCached(a.sha256)
            }
        }
    }

    val fujiRecipes = remember(assets) {
        assets.asSequence()
            .filter { it.source == PhotoSource.FUJI && !it.recipeFilm.isNullOrBlank() }
            .groupingBy { it.recipeFilm!!.trim() }
            .eachCount()
            .entries
            .sortedByDescending { it.value }
            .map { it.key to it.value }
    }

    val filtered = remember(assets, trashedAssets, activeFilter, activeRecipe, searchQuery, favoritesMode) {
        val q = searchQuery.trim().lowercase()
        val sourceList = if (!favoritesMode && activeFilter == LibraryFilter.TRASH) trashedAssets else assets
        sourceList.filter { a ->
            val favMatch = if (favoritesMode) a.favorite else true
            val srcMatch = if (favoritesMode) {
                true
            } else {
                when (activeFilter) {
                    LibraryFilter.ALL -> true
                    LibraryFilter.VIDEOS -> a.isVideo
                    LibraryFilter.PHONE -> a.source == PhotoSource.PHONE
                    LibraryFilter.SCREENSHOT -> a.source == PhotoSource.SCREENSHOT
                    LibraryFilter.CAMERA -> a.source == PhotoSource.FUJI || a.source == PhotoSource.CANON
                    LibraryFilter.OTHER -> a.source == PhotoSource.OTHER
                    LibraryFilter.TRASH -> true
                }
            }
            val recMatch = if (activeFilter == LibraryFilter.CAMERA && activeRecipe != null) {
                a.recipeFilm?.trim().equals(activeRecipe, ignoreCase = true)
            } else {
                true
            }
            val queryMatch = if (q.isEmpty()) true else {
                a.stem.lowercase().contains(q) ||
                    a.ext.lowercase().contains(q) ||
                    a.mediaKind.lowercase().contains(q) ||
                    (a.cameraModel?.lowercase()?.contains(q) == true) ||
                    (a.recipeFilm?.lowercase()?.contains(q) == true) ||
                    a.monthKey.contains(q) ||
                    a.tags.any { it.lowercase().contains(q) } ||
                    (a.caption?.lowercase()?.contains(q) == true)
            }
            favMatch && srcMatch && recMatch && queryMatch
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
    // Flat index -> monthKey lookup matching LazyVerticalGrid item indices (1 header + N photos per group)
    val gridItemMonthKeys = remember(groupedByMonth) {
        ArrayList<String>(orderedVisibleAssets.size + groupedByMonth.size).apply {
            for ((monthKey, monthAssets) in groupedByMonth) {
                add(monthKey)
                repeat(monthAssets.size) { add(monthKey) }
            }
        }
    }
    val indexBySha = remember(orderedVisibleAssets) {
        HashMap<String, Int>(orderedVisibleAssets.size * 2).apply {
            orderedVisibleAssets.forEachIndexed { idx, asset -> put(asset.sha256, idx) }
        }
    }

    // Resolve thumbnail file/URL paths off the main scroll thread once when asset list changes
    var thumbModels by remember { mutableStateOf<Map<String, Pair<Any, Boolean>>>(emptyMap()) }
    LaunchedEffect(orderedVisibleAssets) {
        thumbModels = withContext(Dispatchers.IO) {
            HashMap<String, Pair<Any, Boolean>>(orderedVisibleAssets.size * 2).apply {
                for (a in orderedVisibleAssets) {
                    val m = repo.resolveThumbnailModel(a)
                    val baked = repo.isViewerModelAlreadyEdited(a, m)
                    put(a.sha256, m to baked)
                }
            }
        }
    }

    val gridState = rememberLazyGridState()
    val context = LocalContext.current

    // Directional prefetcher: enqueue 18 upcoming 320px thumbnails into Coil RAM cache ahead of scroll
    LaunchedEffect(gridState, orderedVisibleAssets, thumbModels) {
        if (orderedVisibleAssets.isEmpty() || thumbModels.isEmpty()) return@LaunchedEffect
        val imageLoader = Coil.imageLoader(context)
        snapshotFlow {
            gridState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
        }
            .distinctUntilChanged()
            .collect { lastVisibleItemIndex ->
                val approxAssetIdx = lastVisibleItemIndex.coerceIn(0, orderedVisibleAssets.lastIndex)
                val endIdx = (approxAssetIdx + 18).coerceAtMost(orderedVisibleAssets.lastIndex)
                for (i in approxAssetIdx..endIdx) {
                    val a = orderedVisibleAssets[i]
                    val model = thumbModels[a.sha256]?.first ?: continue
                    val cacheKey = "t320_${a.sha256}_${a.editSignature}"
                    imageLoader.enqueue(
                        ImageRequest.Builder(context)
                            .data(model)
                            .size(320, 320)
                            .precision(Precision.INEXACT)
                            .allowHardware(true)
                            .allowRgb565(true)
                            .memoryCacheKey(cacheKey)
                            .diskCacheKey(cacheKey)
                            .build(),
                    )
                }
            }
    }

    val counts = remember(assets, trashedAssets) {
        mapOf(
            LibraryFilter.ALL to assets.size,
            LibraryFilter.VIDEOS to assets.count { it.isVideo },
            LibraryFilter.PHONE to assets.count { it.source == PhotoSource.PHONE },
            LibraryFilter.SCREENSHOT to assets.count { it.source == PhotoSource.SCREENSHOT },
            LibraryFilter.CAMERA to assets.count { it.source == PhotoSource.FUJI || it.source == PhotoSource.CANON },
            LibraryFilter.OTHER to assets.count { it.source == PhotoSource.OTHER },
            LibraryFilter.TRASH to trashedAssets.size,
        )
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding(),
    ) {
        Column(
            modifier = Modifier.fillMaxSize(),
        ) {
        // Calm top header (fixed height so entering/exiting selection mode never shifts the grid)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 18.dp, end = 18.dp, top = 14.dp, bottom = 10.dp)
                .height(42.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (selectionMode) {
                Text(
                    text = "${selectedShas.size} selected",
                    fontFamily = FolioDisplaySerif,
                    fontSize = 30.sp,
                    fontWeight = FontWeight.Normal,
                    color = c.ink,
                )
                Spacer(modifier = Modifier.weight(1f))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val allSelected = orderedVisibleAssets.isNotEmpty() && selectedShas.size == orderedVisibleAssets.size
                    FrostedGlassPill(
                        hazeState = null,
                        cornerRadius = 999.dp,
                        darkGlass = c.isDark,
                        modifier = Modifier.orbPressClickable {
                            if (allSelected) {
                                onClearSelection()
                            } else {
                                onSelectAll(orderedVisibleAssets.mapTo(LinkedHashSet()) { it.sha256 })
                            }
                        },
                    ) {
                        Text(
                            text = if (allSelected) "None" else "All",
                            style = folioMonoStyle(size = 11.sp, weight = FontWeight.Medium, color = c.ink),
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp),
                        )
                    }
                    FrostedGlassPill(
                        hazeState = null,
                        cornerRadius = 999.dp,
                        darkGlass = c.isDark,
                        modifier = Modifier.orbPressClickable(onClick = onClearSelection),
                    ) {
                        Text(
                            text = "Cancel",
                            style = folioMonoStyle(size = 11.sp, weight = FontWeight.Medium, color = c.secondary),
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp),
                        )
                    }
                }
            } else {
                Text(
                    text = if (favoritesMode) "Favorites" else "Library",
                    fontFamily = FolioDisplaySerif,
                    fontSize = 30.sp,
                    fontWeight = FontWeight.Normal,
                    color = c.ink,
                )
                Spacer(modifier = Modifier.weight(1f))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    FrostedCircleButton(
                        hazeState = null,
                        icon = if (searchExpanded) Icons.Rounded.Close else Icons.Rounded.Search,
                        contentDescription = if (searchExpanded) "Close search" else "Search",
                        size = 34.dp,
                        iconSize = 17.dp,
                        darkGlass = c.isDark,
                        tint = if (searchExpanded || searchQuery.isNotEmpty()) c.ink else c.muted,
                        onClick = {
                            if (searchExpanded) {
                                searchExpanded = false
                                searchQuery = ""
                            } else {
                                searchExpanded = true
                            }
                        },
                    )

                    FrostedGlassPill(
                        hazeState = null,
                        cornerRadius = 999.dp,
                        darkGlass = c.isDark,
                        modifier = Modifier.orbPressClickable(onClick = onOpenVaultTab),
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
                                text = if (isSyncing) "Syncing" else "${filtered.size}",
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
        }

        // Collapsible subtle frosted search bar (hidden by default so photos breathe)
        AnimatedVisibility(
            visible = searchExpanded,
            enter = expandVertically(tween(180)) + fadeIn(tween(160)),
            exit = shrinkVertically(tween(150)) + fadeOut(tween(120)),
        ) {
            FrostedGlassPill(
                hazeState = null,
                cornerRadius = 14.dp,
                darkGlass = c.isDark,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 18.dp, end = 18.dp, bottom = 10.dp),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 13.dp, vertical = 10.dp),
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
                                text = "Search recipe, camera, #tag…",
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
                                .size(17.dp)
                                .orbPressClickable { searchQuery = "" },
                        )
                    }
                }
            }
        }

        // Calm capture-source filter pills: All · Phone · Screenshots · Camera · Other · Trash
        if (!favoritesMode) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 18.dp),
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                LibraryFilter.entries.forEach { filter ->
                    val filterIcon = when (filter) {
                        LibraryFilter.ALL -> Icons.Rounded.PhotoLibrary
                        LibraryFilter.VIDEOS -> Icons.Rounded.Videocam
                        LibraryFilter.PHONE -> Icons.Rounded.Smartphone
                        LibraryFilter.SCREENSHOT -> Icons.Rounded.Screenshot
                        LibraryFilter.CAMERA -> Icons.Rounded.PhotoCamera
                        LibraryFilter.OTHER -> Icons.Rounded.Collections
                        LibraryFilter.TRASH -> Icons.Rounded.DeleteOutline
                    }
                    SourceFilterPill(
                        label = filter.label,
                        selected = activeFilter == filter,
                        count = counts[filter],
                        icon = filterIcon,
                        onClick = {
                            if ((filter == LibraryFilter.TRASH) != (activeFilter == LibraryFilter.TRASH)) {
                                onClearSelection()
                            }
                            activeFilter = filter
                            if (filter != LibraryFilter.CAMERA) activeRecipe = null
                        },
                    )
                }
            }
            AnimatedVisibility(
                visible = isTrashMode,
                enter = expandVertically(tween(160)) + fadeIn(tween(140)),
                exit = shrinkVertically(tween(140)) + fadeOut(tween(110)),
            ) {
                Text(
                    text = "Auto-deleted after 30 days · synced across devices · long-press to restore",
                    style = folioMonoStyle(size = 10.sp, color = c.muted),
                    modifier = Modifier.padding(start = 20.dp, end = 20.dp, top = 8.dp),
                )
            }
            AnimatedVisibility(
                visible = activeFilter == LibraryFilter.CAMERA && fujiRecipes.isNotEmpty(),
                enter = expandVertically(tween(180)) + fadeIn(tween(150)),
                exit = shrinkVertically(tween(150)) + fadeOut(tween(120)),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(start = 18.dp, end = 18.dp, top = 7.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    fujiRecipes.forEach { (film, count) ->
                        val sel = activeRecipe == film
                        SourceFilterPill(
                            label = film,
                            selected = sel,
                            count = count,
                            icon = Icons.Rounded.Tune,
                            onClick = { activeRecipe = if (sel) null else film },
                        )
                    }
                }
            }
            Spacer(modifier = Modifier.height(8.dp))
        }

        val latestSelectionMode by rememberUpdatedState(selectionMode)
        val latestOnToggleSelect by rememberUpdatedState(onToggleSelect)
        val latestOnOpenPhoto by rememberUpdatedState(onOpenPhoto)
        val latestOrderedAssets by rememberUpdatedState(orderedVisibleAssets)
        val latestIndexBySha by rememberUpdatedState(indexBySha)

        // Photo grid when non-empty (with 2-finger pinch-to-zoom tile density + iOS-style fast scrollbar)
        if (filtered.isNotEmpty()) {
            val tileSpacing = if (gridColumns >= 4) 2.5.dp else 4.dp
            val edgePadding = if (gridColumns >= 4) 8.dp else 12.dp
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .pointerInput(Unit) {
                        awaitEachGesture {
                            awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                            var accumZoom = 1f
                            var pinching = false
                            do {
                                val event = awaitPointerEvent(PointerEventPass.Initial)
                                val pressedCount = event.changes.count { it.pressed }
                                if (pressedCount >= 2) {
                                    pinching = true
                                    val z = event.calculateZoom()
                                    if (z.isFinite() && z > 0f) {
                                        accumZoom *= z
                                        if (accumZoom >= 1.24f) {
                                            val next = (gridColumns - 1).coerceAtLeast(2)
                                            if (next != gridColumns) {
                                                gridColumns = next
                                                repo.db.setSyncValue("ui.grid_columns", next.toString())
                                                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                            }
                                            accumZoom = 1f
                                        } else if (accumZoom <= 0.80f) {
                                            val next = (gridColumns + 1).coerceAtMost(5)
                                            if (next != gridColumns) {
                                                gridColumns = next
                                                repo.db.setSyncValue("ui.grid_columns", next.toString())
                                                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                            }
                                            accumZoom = 1f
                                        }
                                    }
                                    event.changes.forEach { it.consume() }
                                } else if (pinching) {
                                    // Finish pinching cleanly without triggering accidental tap
                                    event.changes.forEach { it.consume() }
                                }
                            } while (event.changes.any { it.pressed })
                        }
                    },
            ) {
                LazyVerticalGrid(
                    columns = GridCells.Fixed(gridColumns),
                    state = gridState,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(
                        start = edgePadding,
                        end = edgePadding,
                        top = 4.dp,
                        bottom = bottomPadding,
                    ),
                    horizontalArrangement = Arrangement.spacedBy(tileSpacing),
                    verticalArrangement = Arrangement.spacedBy(tileSpacing),
                ) {
                    groupedByMonth.forEach { (monthKey, monthAssets) ->
                        item(
                            key = "header_$monthKey",
                            contentType = "header",
                            span = { GridItemSpan(gridColumns) },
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
                            contentType = { "photo" },
                        ) { asset ->
                            val resolved = thumbModels[asset.sha256]
                            val model = resolved?.first ?: remember(asset.sha256, asset.pinnedLocalPath) {
                                repo.resolveThumbnailModel(asset)
                            }
                            val alreadyBaked = resolved?.second ?: false
                            val isSelected = asset.sha256 in selectedShas
                            val handleClick = remember(asset.sha256) {
                                {
                                    if (latestSelectionMode) {
                                        latestOnToggleSelect(asset.sha256)
                                    } else {
                                        val idx = latestIndexBySha[asset.sha256] ?: 0
                                        latestOnOpenPhoto(latestOrderedAssets, idx)
                                    }
                                }
                            }
                            val handleLongClick = remember(asset.sha256) {
                                {
                                    latestOnToggleSelect(asset.sha256)
                                }
                            }
                            PhotoGridTile(
                                asset = asset,
                                imageModel = model,
                                alreadyMaterialized = alreadyBaked,
                                onClick = handleClick,
                                selected = isSelected,
                                onLongClick = handleLongClick,
                            )
                        }
                    }
                }

                // iOS Photos-style right-edge fast scrollbar (touch/long-press & drag to scrub rapidly)
                if (gridItemMonthKeys.size > 18) {
                    IosFastScrollbar(
                        gridState = gridState,
                        itemMonthKeys = gridItemMonthKeys,
                        bottomPadding = bottomPadding,
                        modifier = Modifier.align(Alignment.CenterEnd),
                    )
                }
            }
        }
        }

        if (filtered.isEmpty()) {
            EmptyLibraryState(
                favoritesMode = favoritesMode,
                trashMode = isTrashMode,
                hasAnyAssets = assets.isNotEmpty(),
                hubConnected = hubHealth.ok,
                isSyncing = isSyncing,
                hasMediaPerm = hasMediaPerm,
                onSyncNow = onSyncNow,
                onRequestMediaPermission = onRequestMediaPermission,
                onOpenVaultTab = onOpenVaultTab,
                modifier = Modifier
                    .fillMaxSize()
                    .padding(top = 112.dp, bottom = bottomPadding),
            )
        }
    }
}

@Composable
private fun EmptyLibraryState(
    favoritesMode: Boolean,
    trashMode: Boolean,
    hasAnyAssets: Boolean,
    hubConnected: Boolean,
    isSyncing: Boolean,
    hasMediaPerm: Boolean,
    onSyncNow: () -> Unit,
    onRequestMediaPermission: () -> Unit,
    onOpenVaultTab: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = FolioThemeTokens.colors
    val offerMediaGrant = !favoritesMode && !hasAnyAssets && !hasMediaPerm

    Box(
        modifier = modifier.padding(horizontal = 28.dp),
        contentAlignment = Alignment.Center,
    ) {
        FrostedGlassPill(
            hazeState = null,
            cornerRadius = 22.dp,
            darkGlass = c.isDark,
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .widthIn(max = 312.dp)
                .fillMaxWidth()
                .heightIn(min = 256.dp),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 24.dp, vertical = 28.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically),
            ) {
                Icon(
                    imageVector = when {
                        trashMode -> Icons.Rounded.DeleteOutline
                        favoritesMode -> Icons.Rounded.FavoriteBorder
                        !hubConnected && !hasAnyAssets -> Icons.Rounded.CloudOff
                        else -> Icons.Rounded.PhotoLibrary
                    },
                    contentDescription = null,
                    tint = if (favoritesMode) MonolithHeartRose else c.muted,
                    modifier = Modifier.size(28.dp),
                )
                Text(
                    text = when {
                        trashMode -> "Trash is empty"
                        favoritesMode -> "No favorites yet"
                        hasAnyAssets -> "No matching photos"
                        else -> "Library is empty"
                    },
                    fontFamily = FolioDisplaySerif,
                    fontSize = 22.sp,
                    color = c.ink,
                    textAlign = TextAlign.Center,
                    maxLines = 1,
                    modifier = Modifier.fillMaxWidth(),
                )
                Text(
                    text = when {
                        trashMode -> "Deleted photos stay here for 30 days before being removed permanently."
                        favoritesMode -> "Heart any photo to keep an offline copy here and on your cover screen."
                        hasAnyAssets -> "Try clearing your search or switching source filters."
                        offerMediaGrant -> "Allow camera roll access or sync with dgx-spark to load your library."
                        else -> "Sync with dgx-spark to load your Fujifilm, Canon, and phone archive."
                    },
                    fontFamily = FolioBodySans,
                    fontSize = 13.5.sp,
                    lineHeight = 19.sp,
                    color = c.muted,
                    textAlign = TextAlign.Center,
                    minLines = 2,
                    maxLines = 2,
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(modifier = Modifier.height(6.dp))
                Box(
                    modifier = Modifier
                        .widthIn(min = 156.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(c.ink)
                        .orbPressClickable(enabled = !isSyncing) {
                            if (offerMediaGrant) onRequestMediaPermission() else onSyncNow()
                        }
                        .padding(horizontal = 24.dp, vertical = 10.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = when {
                            isSyncing -> "Syncing…"
                            offerMediaGrant -> "Show Phone Photos"
                            else -> "Sync"
                        },
                        fontFamily = FolioBodySans,
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = c.canvas,
                        textAlign = TextAlign.Center,
                        maxLines = 1,
                    )
                }
                Text(
                    text = if (offerMediaGrant) "Sync with Hub" else "Sync Settings",
                    fontFamily = FolioBodySans,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = c.muted,
                    textAlign = TextAlign.Center,
                    modifier = Modifier
                        .orbPressClickable {
                            if (offerMediaGrant) onSyncNow() else onOpenVaultTab()
                        }
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                )
            }
        }
    }
}

/**
 * iOS Photos-style right-edge fast scrollbar:
 * - Tracks current scroll position with a calm frosted pill thumb.
 * - Touching / long-pressing and dragging along the right edge grabs the handle with haptic
 *   feedback, expands the pill, shows a floating month label, and scrubs at 120 Hz.
 */
@Composable
private fun IosFastScrollbar(
    gridState: LazyGridState,
    itemMonthKeys: List<String>,
    bottomPadding: Dp,
    modifier: Modifier = Modifier,
) {
    val c = FolioThemeTokens.colors
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val density = LocalDensity.current

    var isDragging by remember { mutableStateOf(false) }
    var dragFraction by remember { mutableFloatStateOf(0f) }
    var trackHeightPx by remember { mutableIntStateOf(1) }
    var recentlyScrolled by remember { mutableStateOf(false) }

    val totalItems = itemMonthKeys.size.coerceAtLeast(1)
    val thumbHeightDp = 46.dp
    val thumbHeightPx = with(density) { thumbHeightDp.toPx() }

    LaunchedEffect(gridState.isScrollInProgress, isDragging) {
        if (gridState.isScrollInProgress || isDragging) {
            recentlyScrolled = true
        } else {
            delay(1400L)
            recentlyScrolled = false
        }
    }

    val scrollFraction by remember(totalItems) {
        derivedStateOf {
            val layout = gridState.layoutInfo
            val visibleCount = layout.visibleItemsInfo.size.coerceAtLeast(1)
            val maxFirst = (totalItems - visibleCount).coerceAtLeast(1)
            (gridState.firstVisibleItemIndex.toFloat() / maxFirst.toFloat()).coerceIn(0f, 1f)
        }
    }

    val activeFraction = if (isDragging) dragFraction else scrollFraction
    val activeItemIdx = (activeFraction * (totalItems - 1)).roundToInt().coerceIn(0, totalItems - 1)
    val activeMonthLabel = remember(activeItemIdx, itemMonthKeys) {
        formatMonthHeader(itemMonthKeys.getOrElse(activeItemIdx) { "1970-01" })
    }

    val thumbAlpha by animateFloatAsState(
        targetValue = when {
            isDragging -> 1f
            recentlyScrolled -> 0.85f
            else -> 0.28f
        },
        animationSpec = tween(220),
        label = "scrollbarAlpha",
    )
    val thumbWidth by animateDpAsState(
        targetValue = if (isDragging) 6.dp else 3.5.dp,
        animationSpec = tween(140),
        label = "scrollbarWidth",
    )

    val usableTrackPx = (trackHeightPx - thumbHeightPx).coerceAtLeast(1f)
    val thumbOffsetY = (activeFraction * usableTrackPx).roundToInt()

    Box(
        modifier = modifier
            .fillMaxHeight()
            .padding(top = 8.dp, bottom = bottomPadding + 8.dp),
        contentAlignment = Alignment.TopEnd,
    ) {
        // Floating iOS-style month pill beside the thumb while scrubbing
        AnimatedVisibility(
            visible = isDragging,
            enter = fadeIn(tween(110)),
            exit = fadeOut(tween(150)),
            modifier = Modifier
                .align(Alignment.TopEnd)
                .padding(end = 26.dp)
                .offset { IntOffset(0, (thumbOffsetY - 4).coerceAtLeast(0)) },
        ) {
            FrostedGlassPill(
                hazeState = null,
                cornerRadius = 999.dp,
                darkGlass = c.isDark,
            ) {
                Text(
                    text = activeMonthLabel,
                    fontFamily = FolioBodySans,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = c.ink,
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                )
            }
        }

        // Right-edge interactive scrub track
        Box(
            modifier = Modifier
                .fillMaxHeight()
                .width(28.dp)
                .onSizeChanged { trackHeightPx = it.height.coerceAtLeast(1) }
                .pointerInput(totalItems) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        isDragging = true
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)

                        fun scrubTo(yPx: Float) {
                            val usable = (trackHeightPx - thumbHeightPx).coerceAtLeast(1f)
                            val frac = ((yPx - thumbHeightPx / 2f) / usable).coerceIn(0f, 1f)
                            dragFraction = frac
                            val target = (frac * (totalItems - 1)).roundToInt().coerceIn(0, totalItems - 1)
                            scope.launch { gridState.scrollToItem(target) }
                        }

                        scrubTo(down.position.y)
                        down.consume()

                        do {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.pressed } ?: break
                            scrubTo(change.position.y)
                            change.consume()
                        } while (event.changes.any { it.pressed })

                        isDragging = false
                    }
                },
            contentAlignment = Alignment.TopEnd,
        ) {
            Box(
                modifier = Modifier
                    .padding(end = 3.dp)
                    .offset { IntOffset(0, thumbOffsetY) }
                    .width(thumbWidth)
                    .height(thumbHeightDp)
                    .alpha(thumbAlpha)
                    .clip(RoundedCornerShape(999.dp))
                    .background(if (isDragging) c.ink else c.secondary),
            )
        }
    }
}
