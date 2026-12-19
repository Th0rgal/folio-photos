package md.th0rgal.foliophotos.ui

import android.Manifest
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.max
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import md.th0rgal.foliophotos.data.FolioDatabase
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.FolioTab
import md.th0rgal.foliophotos.data.PhotoAsset
import md.th0rgal.foliophotos.ui.components.FolioBottomPillBar
import md.th0rgal.foliophotos.ui.components.SelectionActionsPill
import md.th0rgal.foliophotos.ui.components.SelectionTrashActionsPill
import md.th0rgal.foliophotos.ui.components.UndoTrashToastPill
import md.th0rgal.foliophotos.ui.screens.LibraryScreen
import md.th0rgal.foliophotos.ui.screens.VaultSyncScreen
import md.th0rgal.foliophotos.ui.screens.ViewerScreen
import md.th0rgal.foliophotos.ui.theme.FolioThemeTokens

@Composable
fun FolioApp(repo: FolioRepository) {
    val c = FolioThemeTokens.colors
    val assets by repo.assets.collectAsState()
    val trashedAssets by repo.trashedAssets.collectAsState()
    val stats by repo.stats.collectAsState()
    val settings by repo.settings.collectAsState()
    val hubHealth by repo.hubHealth.collectAsState()
    val isSyncing by repo.isSyncing.collectAsState()
    val syncMessage by repo.syncMessage.collectAsState()

    var activeTab by remember { mutableStateOf(FolioTab.FAVORITES) }
    var selectedShas by remember { mutableStateOf<Set<String>>(emptySet()) }
    var isSharingSelected by remember { mutableStateOf(false) }
    var inTrashFilter by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var undoTrashShas by remember { mutableStateOf<List<String>>(emptyList()) }
    var viewerOpen by remember { mutableStateOf(false) }
    var viewerShas by remember { mutableStateOf<List<String>>(emptyList()) }
    var viewerInitialIndex by remember { mutableIntStateOf(0) }
    var hasMediaPerm by remember { mutableStateOf(repo.hasMediaPermission()) }

    val selectionMode = selectedShas.isNotEmpty() && activeTab != FolioTab.VAULT
    BackHandler(enabled = selectionMode && !viewerOpen) {
        selectedShas = emptySet()
    }

    LaunchedEffect(undoTrashShas) {
        if (undoTrashShas.isNotEmpty()) {
            delay(6000L)
            undoTrashShas = emptyList()
        }
    }

    val mediaPermissions = remember {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
            )
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    val mediaPermLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestMultiplePermissions(),
    ) { result ->
        hasMediaPerm = result.values.any { it } || repo.hasMediaPermission()
        if (hasMediaPerm) {
            repo.scanDeviceCameraRollAsync()
            if (settings.autoBackupDcim) {
                repo.triggerDcimBackupNow(quiet = true)
            }
        }
    }

    val appHazeState = remember { HazeState() }

    LaunchedEffect(Unit) {
        hasMediaPerm = repo.hasMediaPermission()
        val needsVideoUpgrade = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !repo.hasVideoMediaPermission() &&
            repo.db.getSyncValue("ui.video_perm_asked") != "1"
        if (hasMediaPerm && !needsVideoUpgrade) {
            repo.scanDeviceCameraRollAsync()
        } else if (needsVideoUpgrade || repo.db.getSyncValue(FolioDatabase.KEY_MEDIA_PERM_ASKED) != "1") {
            repo.db.setSyncValue(FolioDatabase.KEY_MEDIA_PERM_ASKED, "1")
            repo.db.setSyncValue("ui.video_perm_asked", "1")
            mediaPermLauncher.launch(mediaPermissions)
            if (hasMediaPerm) {
                repo.scanDeviceCameraRollAsync()
            }
        }
        repo.syncNow()
    }

    val openViewer: (List<PhotoAsset>, Int) -> Unit = { orderedList, index ->
        if (orderedList.isNotEmpty()) {
            viewerShas = orderedList.map { it.sha256 }
            viewerInitialIndex = index.coerceIn(0, orderedList.lastIndex)
            viewerOpen = true
        }
    }

    // Resolve live PhotoAssets against current repo StateFlows (including Trash) so stars,
    // rotations, crops, and tags update immediately while swiping inside the viewer.
    val viewerAssets = remember(viewerShas, assets, trashedAssets) {
        if (viewerShas.isEmpty()) {
            emptyList()
        } else {
            val bySha = HashMap<String, PhotoAsset>(assets.size + trashedAssets.size)
            assets.forEach { bySha[it.sha256] = it }
            trashedAssets.forEach { bySha[it.sha256] = it }
            viewerShas.mapNotNull { bySha[it] }
        }
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas),
    ) {
        val cutoutPadding = WindowInsets.displayCutout.asPaddingValues()
        val cutoutBottom = cutoutPadding.calculateBottomPadding()
        val cutoutEnd = cutoutPadding.calculateEndPadding(LocalLayoutDirection.current)
        val isWideScreen = maxWidth >= 640.dp
        val isCoverScreen = !isWideScreen &&
            (maxHeight < 620.dp || maxWidth < 380.dp || cutoutBottom > 0.dp)
        val cameraSafeEndPadding = max(230.dp, cutoutEnd + 14.dp)

        val contentBottomPadding = if (isCoverScreen) 168.dp else 104.dp

        Box(
            modifier = Modifier
                .fillMaxSize()
                .hazeSource(state = appHazeState),
        ) {
            when (activeTab) {
                FolioTab.LIBRARY -> LibraryScreen(
                    repo = repo,
                    assets = assets,
                    trashedAssets = trashedAssets,
                    stats = stats,
                    hubHealth = hubHealth,
                    isSyncing = isSyncing,
                    hasMediaPerm = hasMediaPerm,
                    favoritesMode = false,
                    bottomPadding = contentBottomPadding,
                    selectedShas = selectedShas,
                    onToggleSelect = { sha ->
                        selectedShas = if (sha in selectedShas) selectedShas - sha else selectedShas + sha
                    },
                    onSelectAll = { all -> selectedShas = all },
                    onClearSelection = { selectedShas = emptySet() },
                    onTrashFilterChanged = { inTrashFilter = it },
                    onOpenPhoto = openViewer,
                    onSyncNow = { repo.syncNow() },
                    onRequestMediaPermission = { mediaPermLauncher.launch(mediaPermissions) },
                    onOpenVaultTab = {
                        selectedShas = emptySet()
                        inTrashFilter = false
                        activeTab = FolioTab.VAULT
                    },
                )

                FolioTab.FAVORITES -> LibraryScreen(
                    repo = repo,
                    assets = assets,
                    trashedAssets = trashedAssets,
                    stats = stats,
                    hubHealth = hubHealth,
                    isSyncing = isSyncing,
                    hasMediaPerm = hasMediaPerm,
                    favoritesMode = true,
                    bottomPadding = contentBottomPadding,
                    selectedShas = selectedShas,
                    onToggleSelect = { sha ->
                        selectedShas = if (sha in selectedShas) selectedShas - sha else selectedShas + sha
                    },
                    onSelectAll = { all -> selectedShas = all },
                    onClearSelection = { selectedShas = emptySet() },
                    onTrashFilterChanged = { inTrashFilter = false },
                    onOpenPhoto = openViewer,
                    onSyncNow = { repo.syncNow() },
                    onRequestMediaPermission = { mediaPermLauncher.launch(mediaPermissions) },
                    onOpenVaultTab = {
                        selectedShas = emptySet()
                        inTrashFilter = false
                        activeTab = FolioTab.VAULT
                    },
                )

                FolioTab.VAULT -> VaultSyncScreen(
                    repo = repo,
                    settings = settings,
                    stats = stats,
                    hubHealth = hubHealth,
                    isSyncing = isSyncing,
                    syncMessage = syncMessage,
                    hasMediaPerm = hasMediaPerm,
                    onRequestMediaPermission = { mediaPermLauncher.launch(mediaPermissions) },
                    bottomPadding = contentBottomPadding,
                )
            }
        }

        // Floating bottom dock + transient Undo/Cancel toast when moving photos to Trash
        AnimatedVisibility(
            visible = !viewerOpen,
            enter = fadeIn(tween(160)),
            exit = fadeOut(tween(120)),
            modifier = if (isCoverScreen) {
                Modifier
                    .align(Alignment.BottomStart)
                    .padding(start = 12.dp, end = cameraSafeEndPadding, bottom = 10.dp)
            } else {
                Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(bottom = 14.dp)
            },
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                AnimatedVisibility(
                    visible = undoTrashShas.isNotEmpty() && !selectionMode,
                    enter = fadeIn(tween(140)),
                    exit = fadeOut(tween(140)),
                ) {
                    UndoTrashToastPill(
                        count = undoTrashShas.size,
                        onCancel = {
                            val toRestore = undoTrashShas
                            undoTrashShas = emptyList()
                            repo.restoreAssets(toRestore)
                        },
                        hazeState = appHazeState,
                    )
                }

                AnimatedContent(
                    targetState = Pair(selectionMode, inTrashFilter),
                    transitionSpec = {
                        fadeIn(tween(140)) togetherWith fadeOut(tween(110))
                    },
                    label = "bottomDockMode",
                ) { (inSelection, isTrash) ->
                    when {
                        inSelection && isTrash -> SelectionTrashActionsPill(
                            selectedCount = selectedShas.size,
                            onRestore = {
                                val toRestore = selectedShas.toList()
                                selectedShas = emptySet()
                                repo.restoreAssets(toRestore)
                            },
                            onDeleteForever = {
                                val toPurge = selectedShas.toList()
                                selectedShas = emptySet()
                                repo.permanentlyDeleteAssets(toPurge)
                            },
                            hazeState = appHazeState,
                        )

                        inSelection -> SelectionActionsPill(
                            selectedCount = selectedShas.size,
                            isSharing = isSharingSelected,
                            onShare = {
                                if (!isSharingSelected && selectedShas.isNotEmpty()) {
                                    val chosenAssets = assets.filter { it.sha256 in selectedShas }
                                    if (chosenAssets.isNotEmpty()) {
                                        isSharingSelected = true
                                        scope.launch {
                                            val prepared = repo.prepareShareUris(chosenAssets)
                                            isSharingSelected = false
                                            if (prepared.isEmpty()) {
                                                Toast.makeText(
                                                    context,
                                                    "Could not prepare selected media for sharing",
                                                    Toast.LENGTH_SHORT,
                                                ).show()
                                            } else {
                                                val readyAssets = prepared.map { it.first }
                                                val readyUris = ArrayList<Uri>(prepared.map { it.second })
                                                val mime = FolioRepository.resolveBatchShareMimeType(readyAssets)
                                                val sendIntent = if (readyUris.size == 1) {
                                                    val uri = readyUris.first()
                                                    Intent(Intent.ACTION_SEND).apply {
                                                        type = mime
                                                        putExtra(Intent.EXTRA_STREAM, uri)
                                                        clipData = ClipData.newRawUri("Folio media", uri)
                                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                                    }
                                                } else {
                                                    Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                                                        type = mime
                                                        putParcelableArrayListExtra(Intent.EXTRA_STREAM, readyUris)
                                                        clipData = ClipData.newRawUri("Folio media", readyUris.first()).apply {
                                                            for (i in 1 until readyUris.size) {
                                                                addItem(ClipData.Item(readyUris[i]))
                                                            }
                                                        }
                                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                                    }
                                                }
                                                val title = when {
                                                    readyAssets.size == 1 -> if (readyAssets.first().isVideo) "Share video" else "Share photo"
                                                    readyAssets.all { it.isVideo } -> "Share ${readyAssets.size} videos"
                                                    readyAssets.all { !it.isVideo } -> "Share ${readyAssets.size} photos"
                                                    else -> "Share ${readyAssets.size} items"
                                                }
                                                selectedShas = emptySet()
                                                context.startActivity(Intent.createChooser(sendIntent, title))
                                            }
                                        }
                                    }
                                }
                            },
                            onDelete = {
                                val toDelete = selectedShas.toList()
                                selectedShas = emptySet()
                                repo.deleteAssets(toDelete)
                                undoTrashShas = toDelete
                            },
                            hazeState = appHazeState,
                        )

                        else -> FolioBottomPillBar(
                            activeTab = activeTab,
                            favoritesCount = stats.favorites,
                            onSelect = { tab ->
                                selectedShas = emptySet()
                                if (tab != FolioTab.LIBRARY) inTrashFilter = false
                                activeTab = tab
                            },
                            hazeState = appHazeState,
                        )
                    }
                }
            }
        }

        // Fullscreen Monolith Frosted-Glass Swipeable Photo Viewer Overlay (matching Fuji Bridge)
        AnimatedVisibility(
            visible = viewerOpen && viewerAssets.isNotEmpty(),
            enter = fadeIn(tween(180)) + scaleIn(initialScale = 0.96f, animationSpec = tween(220)),
            exit = fadeOut(tween(160)) + scaleOut(targetScale = 0.96f, animationSpec = tween(180)),
            modifier = Modifier.fillMaxSize(),
        ) {
            if (viewerAssets.isNotEmpty()) {
                ViewerScreen(
                    repo = repo,
                    assets = viewerAssets,
                    initialIndex = viewerInitialIndex.coerceIn(0, viewerAssets.lastIndex),
                    onDeleteAsset = { asset ->
                        val sha = asset.sha256
                        val remaining = viewerShas.filterNot { it == sha }
                        viewerShas = remaining
                        if (remaining.isEmpty()) {
                            viewerOpen = false
                        }
                        if (asset.hidden) {
                            repo.permanentlyDeleteAssets(listOf(sha))
                        } else {
                            repo.deleteAssets(listOf(sha))
                            undoTrashShas = listOf(sha)
                        }
                    },
                    onClose = { viewerOpen = false },
                )
            }
        }
    }
}
