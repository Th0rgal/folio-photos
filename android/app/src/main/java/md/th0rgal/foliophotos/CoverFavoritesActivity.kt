package md.th0rgal.foliophotos

import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color as AndroidColor
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.OpenInFull
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.max
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlinx.coroutines.launch
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.PhotoAsset
import md.th0rgal.foliophotos.ui.components.FrostedCircleButton
import md.th0rgal.foliophotos.ui.components.FrostedGlassPill
import md.th0rgal.foliophotos.ui.components.FolioVideoController
import md.th0rgal.foliophotos.ui.components.FolioVideoStage
import md.th0rgal.foliophotos.ui.components.FolioVideoTransportBar
import md.th0rgal.foliophotos.ui.components.MonolithFrostedHairline
import md.th0rgal.foliophotos.ui.components.MonolithHeartRose
import md.th0rgal.foliophotos.ui.components.PhotoGridTile
import md.th0rgal.foliophotos.ui.components.formatShortDate
import md.th0rgal.foliophotos.ui.components.rememberFolioVideoController
import md.th0rgal.foliophotos.ui.theme.FolioBodySans
import md.th0rgal.foliophotos.ui.theme.FolioDisplaySerif
import md.th0rgal.foliophotos.ui.theme.FolioTheme
import md.th0rgal.foliophotos.ui.theme.FolioThemeTokens
import md.th0rgal.foliophotos.ui.theme.folioMonoStyle
import md.th0rgal.foliophotos.ui.theme.orbPressClickable

/**
 * Dedicated Motorola Razr 60 Ultra external cover-screen Favorites browser.
 *
 * Hardware geometry: 480dp x 565dp cover display with twin camera rings occupying the
 * bottom-right 220dp x 155dp corner. Every interactive pill, caption, star button, share
 * button, and scrollable content end stays strictly outside that exclusion zone.
 */
class CoverFavoritesActivity : ComponentActivity() {

    private lateinit var repo: FolioRepository
    private var isDarkMode by mutableStateOf(true)

    private fun refreshDarkMode() {
        // Motorola forces uiMode=night on Display #1; read applicationContext's real theme.
        isDarkMode = (applicationContext.resources.configuration.uiMode and
            Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            }
        }

        repo = FolioRepository.getInstance(this)
        refreshDarkMode()

        setContent {
            val useDark = isDarkMode
            SideEffect {
                enableEdgeToEdge(
                    statusBarStyle = if (useDark) {
                        SystemBarStyle.dark(AndroidColor.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(AndroidColor.TRANSPARENT, AndroidColor.TRANSPARENT)
                    },
                    navigationBarStyle = if (useDark) {
                        SystemBarStyle.dark(AndroidColor.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(AndroidColor.TRANSPARENT, AndroidColor.TRANSPARENT)
                    },
                )
            }

            FolioTheme(darkTheme = useDark) {
                CoverFavoritesContent(
                    repo = repo,
                    onOpenFullApp = {
                        startActivity(
                            Intent(this@CoverFavoritesActivity, MainActivity::class.java).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            },
                        )
                    },
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        refreshDarkMode()
        repo.reloadLocalState()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        refreshDarkMode()
    }
}

@Composable
private fun CoverFavoritesContent(
    repo: FolioRepository,
    onOpenFullApp: () -> Unit,
) {
    val c = FolioThemeTokens.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val allAssets by repo.assets.collectAsState()
    val favorites = remember(allAssets) { allAssets.filter { it.favorite } }

    // Razr 60 Ultra twin-camera exclusion zone: bottom-right 220dp x 155dp -> pad >= 230dp end, >= 165dp bottom
    val cutoutPad = WindowInsets.displayCutout.asPaddingValues()
    val cutoutEnd = cutoutPad.calculateEndPadding(LocalLayoutDirection.current)
    val cameraSafeEndPadding: Dp = max(230.dp, cutoutEnd + 14.dp)
    val cameraSafeBottomClearance: Dp = 165.dp

    var showGrid by remember { mutableStateOf(false) }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(if (favorites.isNotEmpty() && !showGrid) c.darkroom else c.canvas),
    ) {
        if (favorites.isEmpty()) {
            // Quiet offline empty state kept completely clear of bottom-right twin cameras
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .statusBarsPadding()
                    .padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = cameraSafeBottomClearance),
                verticalArrangement = Arrangement.SpaceBetween,
            ) {
                Column {
                    Text(
                        text = "FOLIO COVER VAULT",
                        style = folioMonoStyle(size = 9.5.sp, color = c.muted, letterSpacing = 1.2.sp),
                    )
                    Text(
                        text = "Favorites",
                        fontFamily = FolioDisplaySerif,
                        fontSize = 26.sp,
                        color = c.ink,
                    )
                }

                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .background(c.surface)
                        .border(1.dp, c.hairline, RoundedCornerShape(14.dp))
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = "No offline favorites pinned yet.",
                        fontFamily = FolioBodySans,
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = c.ink,
                    )
                    Text(
                        text = "Heart any photo in Folio Photos to view it here offline in Airplane Mode.",
                        fontFamily = FolioBodySans,
                        fontSize = 12.sp,
                        color = c.muted,
                    )
                }
            }

            // Left-aligned floating CTA tucked cleanly left of the twin camera rings
            Row(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(start = 12.dp, end = cameraSafeEndPadding, bottom = 12.dp)
                    .clip(RoundedCornerShape(999.dp))
                    .background(c.ink)
                    .orbPressClickable(onClick = onOpenFullApp)
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.OpenInFull,
                    contentDescription = "Open Folio",
                    tint = c.canvas,
                    modifier = Modifier.size(14.dp),
                )
                Text(
                    text = "Open Folio",
                    fontFamily = FolioBodySans,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = c.canvas,
                )
            }
        } else {
            val pagerState = rememberPagerState(initialPage = 0, pageCount = { favorites.size })
            val currentAsset = favorites[pagerState.currentPage.coerceIn(0, favorites.lastIndex)]
            val coverHazeState = remember { HazeState() }
            var activeCoverVideoCtrl by remember { mutableStateOf<FolioVideoController?>(null) }

            LaunchedEffect(currentAsset.sha256, showGrid) {
                if (!currentAsset.isVideo || showGrid) {
                    activeCoverVideoCtrl = null
                }
            }

            if (showGrid) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .hazeSource(state = coverHazeState)
                        .statusBarsPadding()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 4.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.Bottom,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = "Favorites",
                            fontFamily = FolioDisplaySerif,
                            fontSize = 24.sp,
                            color = c.ink,
                        )
                        Text(
                            text = "${favorites.size} OFFLINE",
                            style = folioMonoStyle(size = 10.sp, color = c.green),
                        )
                    }
                    Spacer(modifier = Modifier.height(6.dp))
                    LazyVerticalGrid(
                        columns = GridCells.Fixed(3),
                        modifier = Modifier.fillMaxSize(),
                        // Bottom padding >= 165dp ensures last row scrolls completely clear of twin camera rings
                        contentPadding = PaddingValues(bottom = cameraSafeBottomClearance),
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        itemsIndexed(favorites, key = { _, it -> it.sha256 }) { idx, asset ->
                            val model = remember(asset.sha256, asset.pinnedLocalPath) {
                                repo.resolveThumbnailModel(asset)
                            }
                            val baked = remember(asset.sha256, model) {
                                repo.isViewerModelAlreadyEdited(asset, model)
                            }
                            PhotoGridTile(
                                asset = asset,
                                imageModel = model,
                                alreadyMaterialized = baked,
                                onClick = {
                                    showGrid = false
                                    scope.launch { pagerState.scrollToPage(idx) }
                                },
                            )
                        }
                    }
                }
            } else {
                // Swipeable full-bleed darkroom pager over offline Favorites
                HorizontalPager(
                    state = pagerState,
                    modifier = Modifier
                        .fillMaxSize()
                        .hazeSource(state = coverHazeState),
                ) { page ->
                    val item = favorites[page]
                    val model = remember(item.sha256, item.pinnedLocalPath, item.editSignature) {
                        repo.resolveViewerModel(item)
                    }
                    val baked = remember(item.sha256, model) {
                        repo.isViewerModelAlreadyEdited(item, model)
                    }
                    val posterReq = remember(model) {
                        ImageRequest.Builder(context)
                            .data(model)
                            .crossfade(120)
                            .build()
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(c.darkroom),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (item.isVideo) {
                            val playbackUri = remember(item.sha256, item.localPath, item.pinnedLocalPath) {
                                repo.resolveVideoPlaybackUri(item)
                            }
                            val ctrl = rememberFolioVideoController(
                                asset = item,
                                playbackUri = playbackUri,
                                isActivePage = !showGrid && page == pagerState.settledPage,
                            )
                            LaunchedEffect(page == pagerState.currentPage, ctrl) {
                                if (page == pagerState.currentPage) {
                                    activeCoverVideoCtrl = ctrl
                                }
                            }
                            FolioVideoStage(
                                asset = item,
                                posterRequest = posterReq,
                                controller = ctrl,
                                chromeVisible = true,
                                hazeState = coverHazeState,
                            )
                        } else {
                            AsyncImage(
                                model = posterReq,
                                contentDescription = item.filename,
                                contentScale = ContentScale.Fit,
                                modifier = Modifier
                                    .fillMaxSize()
                                    .graphicsLayer {
                                        rotationZ = if (baked) 0f else item.rotateCw.toFloat()
                                    },
                            )
                        }
                    }
                }

                // Top header (top-left, completely outside bottom-right camera zone)
                Row(
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .fillMaxWidth()
                        .statusBarsPadding()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    FrostedGlassPill(hazeState = coverHazeState) {
                        Row(
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(6.dp)
                                    .clip(CircleShape)
                                    .background(if (currentAsset.isPinnedOffline) Color(0xFF199E70) else Color(0xFFD9B23A)),
                            )
                            Text(
                                text = "${pagerState.currentPage + 1}/${favorites.size}",
                                style = folioMonoStyle(size = 10.5.sp, weight = FontWeight.Medium, color = Color(0xFFF4F4F5)),
                            )
                            currentAsset.recipeFilm?.let { film ->
                                Text(
                                    text = "· $film",
                                    style = folioMonoStyle(size = 9.5.sp, color = Color(0xFFD2CBC0)),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }

                    FrostedCircleButton(
                        hazeState = coverHazeState,
                        icon = Icons.Rounded.OpenInFull,
                        contentDescription = "Open full app",
                        size = 34.dp,
                        iconSize = 15.dp,
                        onClick = onOpenFullApp,
                    )
                }
            }

            // Bottom-left camera-safe dock strictly outside the bottom-right 220dp x 155dp twin-camera zone
            CoverBottomSafeDock(
                hazeState = coverHazeState,
                asset = currentAsset,
                videoController = if (currentAsset.isVideo && !showGrid) activeCoverVideoCtrl else null,
                showGrid = showGrid,
                darkGlass = !showGrid || c.isDark,
                cameraSafeEndPadding = cameraSafeEndPadding,
                onToggleGrid = { showGrid = !showGrid },
                onToggleFavorite = { repo.toggleFavorite(currentAsset.sha256) },
                onShare = {
                    scope.launch {
                        val uri = repo.prepareShareUri(currentAsset) ?: return@launch
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            type = currentAsset.mimeType
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        context.startActivity(Intent.createChooser(intent, "Share favorite"))
                    }
                },
                modifier = Modifier.align(Alignment.BottomStart),
            )
        }
    }
}

@Composable
private fun CoverBottomSafeDock(
    hazeState: HazeState,
    asset: PhotoAsset,
    videoController: FolioVideoController?,
    showGrid: Boolean,
    darkGlass: Boolean,
    cameraSafeEndPadding: Dp,
    onToggleGrid: () -> Unit,
    onToggleFavorite: () -> Unit,
    onShare: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val defaultIconTint = if (darkGlass) Color(0xFFF4F4F5) else Color(0xFF171614)
    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(start = 12.dp, end = cameraSafeEndPadding, bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (!showGrid && videoController != null) {
            FolioVideoTransportBar(
                controller = videoController,
                hazeState = hazeState,
                compact = true,
            )
        }

        if (!showGrid) {
            FrostedGlassPill(
                hazeState = hazeState,
                cornerRadius = 14.dp,
                darkGlass = true,
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 11.dp, vertical = 6.dp),
                ) {
                    Text(
                        text = asset.caption ?: asset.stem,
                        fontFamily = FolioBodySans,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color(0xFFF4F4F5),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    val dateText = formatShortDate(asset.capturedAt)
                    if (dateText.isNotBlank()) {
                        Text(
                            text = dateText,
                            style = folioMonoStyle(size = 9.5.sp, color = Color(0xFFD2CBC0)),
                            maxLines = 1,
                        )
                    }
                }
            }
        }

        // Compact single-row frosted pill controls left of twin cameras
        Row(
            horizontalArrangement = Arrangement.spacedBy(7.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            FrostedCircleButton(
                hazeState = hazeState,
                icon = Icons.Rounded.GridView,
                contentDescription = "Grid",
                size = 38.dp,
                iconSize = 17.dp,
                darkGlass = darkGlass,
                tint = if (showGrid) Color(0xFF86AEE4) else defaultIconTint,
                onClick = onToggleGrid,
            )
            FrostedCircleButton(
                hazeState = hazeState,
                icon = if (asset.favorite) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
                contentDescription = if (asset.favorite) "Remove favorite" else "Favorite",
                size = 38.dp,
                iconSize = 17.dp,
                darkGlass = darkGlass,
                tint = if (asset.favorite) MonolithHeartRose else defaultIconTint,
                borderColor = if (asset.favorite) MonolithHeartRose.copy(alpha = 0.45f) else if (darkGlass) MonolithFrostedHairline else null,
                onClick = onToggleFavorite,
            )
            FrostedCircleButton(
                hazeState = hazeState,
                icon = Icons.Rounded.Share,
                contentDescription = "Share",
                size = 38.dp,
                iconSize = 17.dp,
                darkGlass = darkGlass,
                tint = defaultIconTint,
                onClick = onShare,
            )
        }
    }
}
