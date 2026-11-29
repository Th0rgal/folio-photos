package md.th0rgal.foliophotos.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.max
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.FolioTab
import md.th0rgal.foliophotos.ui.components.FolioBottomPillBar
import md.th0rgal.foliophotos.ui.screens.LibraryScreen
import md.th0rgal.foliophotos.ui.screens.VaultSyncScreen
import md.th0rgal.foliophotos.ui.screens.ViewerScreen
import md.th0rgal.foliophotos.ui.theme.FolioThemeTokens

@Composable
fun FolioApp(repo: FolioRepository) {
    val c = FolioThemeTokens.colors
    val assets by repo.assets.collectAsState()
    val stats by repo.stats.collectAsState()
    val settings by repo.settings.collectAsState()
    val hubHealth by repo.hubHealth.collectAsState()
    val isSyncing by repo.isSyncing.collectAsState()
    val syncMessage by repo.syncMessage.collectAsState()

    var activeTab by remember { mutableStateOf(FolioTab.LIBRARY) }
    var selectedSha by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) {
        repo.syncNow()
    }

    val selectedAsset = remember(selectedSha, assets) {
        selectedSha?.let { sha -> assets.firstOrNull { it.sha256 == sha } }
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

        when (activeTab) {
            FolioTab.LIBRARY -> LibraryScreen(
                repo = repo,
                assets = assets,
                stats = stats,
                hubHealth = hubHealth,
                isSyncing = isSyncing,
                favoritesMode = false,
                bottomPadding = contentBottomPadding,
                onOpenPhoto = { selectedSha = it.sha256 },
                onSyncNow = { repo.syncNow() },
                onOpenVaultTab = { activeTab = FolioTab.VAULT },
            )

            FolioTab.FAVORITES -> LibraryScreen(
                repo = repo,
                assets = assets,
                stats = stats,
                hubHealth = hubHealth,
                isSyncing = isSyncing,
                favoritesMode = true,
                bottomPadding = contentBottomPadding,
                onOpenPhoto = { selectedSha = it.sha256 },
                onSyncNow = { repo.syncNow() },
                onOpenVaultTab = { activeTab = FolioTab.VAULT },
            )

            FolioTab.VAULT -> VaultSyncScreen(
                repo = repo,
                settings = settings,
                stats = stats,
                hubHealth = hubHealth,
                isSyncing = isSyncing,
                syncMessage = syncMessage,
                bottomPadding = contentBottomPadding,
            )
        }

        // Floating Monolith bottom pill bar (adapts cleanly left of twin cameras on Razr cover display)
        if (selectedAsset == null) {
            FolioBottomPillBar(
                activeTab = activeTab,
                favoritesCount = stats.favorites,
                onSelect = { activeTab = it },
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
            )
        }

        // Fullscreen Pure #0B0B0C Darkroom Lightbox Overlay
        if (selectedAsset != null) {
            ViewerScreen(
                repo = repo,
                asset = selectedAsset,
                onClose = { selectedSha = null },
            )
        }
    }
}
