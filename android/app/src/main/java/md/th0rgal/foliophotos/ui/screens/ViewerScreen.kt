package md.th0rgal.foliophotos.ui.screens

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Crop
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.LocationOn
import androidx.compose.material.icons.rounded.RestartAlt
import androidx.compose.material.icons.rounded.Rotate90DegreesCcw
import androidx.compose.material.icons.rounded.Rotate90DegreesCw
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.Coil
import coil.compose.AsyncImage
import coil.request.ImageRequest
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlinx.coroutines.launch
import md.th0rgal.foliophotos.data.CropRect
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.PhotoAsset
import md.th0rgal.foliophotos.ui.components.FrostedCircleButton
import md.th0rgal.foliophotos.ui.components.FrostedGlassPill
import md.th0rgal.foliophotos.ui.components.FolioVideoController
import md.th0rgal.foliophotos.ui.components.FolioVideoStage
import md.th0rgal.foliophotos.ui.components.FolioVideoTransportBar
import md.th0rgal.foliophotos.ui.components.MonolithFrostedHairline
import md.th0rgal.foliophotos.ui.components.MonolithHeartRose
import md.th0rgal.foliophotos.ui.components.rememberFolioVideoController
import md.th0rgal.foliophotos.ui.components.formatBytes
import md.th0rgal.foliophotos.ui.components.formatCaptureDate
import md.th0rgal.foliophotos.ui.components.formatExifLine
import md.th0rgal.foliophotos.ui.components.formatShortDate
import md.th0rgal.foliophotos.ui.theme.FolioBodySans
import md.th0rgal.foliophotos.ui.theme.ObsidianDarkColors
import md.th0rgal.foliophotos.ui.theme.folioMonoStyle
import md.th0rgal.foliophotos.ui.theme.orbPressClickable
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.tan

private enum class CropAspect(val label: String, val ratio: Float?) {
    FREE("Free", null),
    THREE_TWO("3:2", 1.5f),
    FOUR_FIVE("4:5", 0.8f),
    SQUARE("1:1", 1f),
}

private enum class DragHandle { NONE, TL, TR, BL, BR, MOVE }

/**
 * Full-bleed Monolith / Fuji Bridge frosted-glass swipeable photo viewer:
 * - Real-time Haze source layer with ambient blurred photo backdrop
 * - HorizontalPager across the active library with pinch-to-zoom & double-tap zoom
 * - Calm 4-control floating frosted dock: Heart · Recipe/Info Pill · Edit (Rotate/Crop) · Share
 * - Expandable frosted Recipe + EXIF + #Tags + B2 Provenance + Pin Original card
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ViewerScreen(
    repo: FolioRepository,
    assets: List<PhotoAsset>,
    initialIndex: Int,
    onDeleteAsset: (PhotoAsset) -> Unit = { repo.deleteAssets(listOf(it.sha256)) },
    onClose: () -> Unit,
) {
    if (assets.isEmpty()) return

    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val dark = ObsidianDarkColors

    val safeInitial = initialIndex.coerceIn(0, assets.lastIndex)
    val pagerState = rememberPagerState(initialPage = safeInitial, pageCount = { assets.size })
    val hazeState = remember { HazeState() }

    val currentPage = pagerState.currentPage.coerceIn(0, assets.lastIndex)
    val currentAsset = assets[currentPage]

    var chromeVisible by remember { mutableStateOf(true) }
    var isCurrentPageZoomed by remember { mutableStateOf(false) }
    val dismissOffsetY = remember { Animatable(0f) }
    var isDismissDragging by remember { mutableStateOf(false) }

    var toolsBarOpen by remember { mutableStateOf(false) }
    var cropMode by remember { mutableStateOf(false) }
    var draftRotate by remember(currentAsset.sha256) {
        mutableIntStateOf(currentAsset.rotateCw)
    }
    var draftCrop by remember(currentAsset.sha256, currentAsset.crop) {
        mutableStateOf(currentAsset.crop ?: CropRect(0.08f, 0.08f, 0.84f, 0.84f))
    }
    var cropTouched by remember(currentAsset.sha256, currentAsset.crop) {
        mutableStateOf(currentAsset.crop != null)
    }
    var selectedAspect by remember(currentAsset.sha256) { mutableStateOf(CropAspect.FREE) }

    var infoExpanded by remember { mutableStateOf(false) }
    var isSharing by remember { mutableStateOf(false) }
    var activeVideoController by remember { mutableStateOf<FolioVideoController?>(null) }

    LaunchedEffect(currentAsset.sha256) {
        isCurrentPageZoomed = false
        toolsBarOpen = false
        cropMode = false
        if (!currentAsset.isVideo) {
            activeVideoController = null
        }
    }

    // Prefetch adjacent full-res viewer images into Coil RAM + 512MiB disk cache,
    // and ensure liked/favorited photos are pinned locally offline.
    LaunchedEffect(currentPage, assets) {
        val loader = Coil.imageLoader(context)
        val start = (currentPage - 2).coerceAtLeast(0)
        val end = (currentPage + 3).coerceAtMost(assets.lastIndex)
        for (i in start..end) {
            val a = assets[i]
            if (a.favorite && !a.isPinnedOffline) {
                repo.ensureFavoriteCached(a.sha256)
            }
            if (i == currentPage) continue
            val m = repo.resolveViewerModel(a)
            val key = "v1_${a.sha256}_${a.editSignature}"
            loader.enqueue(
                ImageRequest.Builder(context)
                    .data(m)
                    .memoryCacheKey(key)
                    .diskCacheKey(key)
                    .build(),
            )
        }
    }

    LaunchedEffect(cropMode) {
        if (cropMode) {
            isCurrentPageZoomed = false
            infoExpanded = false
            chromeVisible = true
        }
    }

    BackHandler {
        when {
            cropMode -> cropMode = false
            toolsBarOpen -> toolsBarOpen = false
            infoExpanded -> infoExpanded = false
            else -> onClose()
        }
    }

    val ambientModel = remember(currentAsset.sha256, currentAsset.editSignature) {
        repo.resolveThumbnailModel(currentAsset)
    }

    val dismissProgress = (dismissOffsetY.value / 420f).coerceIn(0f, 1f)
    val backdropAlpha = (1f - dismissProgress * 0.85f).coerceIn(0.15f, 1f)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(dark.darkroom.copy(alpha = backdropAlpha)),
    ) {
        // Real-time Haze source layer blurred by all floating frosted-glass pills & buttons
        Box(
            modifier = Modifier
                .fillMaxSize()
                .hazeSource(state = hazeState),
        ) {
            // Monolith ambient blurred photo backdrop (transitions cleanly to neutral #0B0B0C in edit mode)
            AnimatedVisibility(
                visible = !cropMode,
                enter = fadeIn(tween(220)),
                exit = fadeOut(tween(180)),
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer { alpha = backdropAlpha },
            ) {
                Crossfade(
                    targetState = ambientModel,
                    animationSpec = tween(280),
                    label = "ambientBg",
                    modifier = Modifier.fillMaxSize(),
                ) { bgModel ->
                    Box(modifier = Modifier.fillMaxSize()) {
                        AsyncImage(
                            model = ImageRequest.Builder(context)
                                .data(bgModel)
                                .size(320)
                                .crossfade(false)
                                .build(),
                            contentDescription = null,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier
                                .fillMaxSize()
                                .blur(56.dp),
                        )
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .background(Color(0xFF09090B).copy(alpha = 0.56f)),
                        )
                    }
                }
            }

            HorizontalPager(
                state = pagerState,
                beyondViewportPageCount = 1,
                pageSpacing = 16.dp,
                userScrollEnabled = !cropMode && !isCurrentPageZoomed,
                key = { idx -> assets.getOrNull(idx)?.sha256 ?: idx },
                modifier = Modifier.fillMaxSize(),
            ) { page ->
                val pageAsset = assets.getOrNull(page) ?: return@HorizontalPager
                val isCurrent = page == currentPage
                val isSettledCurrent = isCurrent && pagerState.settledPage == page
                val pageCropMode = cropMode && isCurrent && !pageAsset.isVideo
                val pageVideoCtrl = if (pageAsset.isVideo) {
                    val playbackUri = remember(
                        pageAsset.sha256,
                        pageAsset.localPath,
                        pageAsset.pinnedLocalPath,
                    ) {
                        repo.resolveVideoPlaybackUri(pageAsset)
                    }
                    val ctrl = rememberFolioVideoController(
                        asset = pageAsset,
                        playbackUri = playbackUri,
                        isActivePage = isSettledCurrent,
                    )
                    LaunchedEffect(isCurrent, ctrl) {
                        if (isCurrent) {
                            activeVideoController = ctrl
                        }
                    }
                    ctrl
                } else {
                    null
                }

                val imageModel = remember(
                    pageAsset.sha256,
                    pageAsset.editSignature,
                    pageCropMode,
                ) {
                    if (pageCropMode) {
                        val t1 = repo.vaultManager.tier1File(pageAsset.sha256)
                        if (t1.exists() && t1.length() > 0L) t1 else repo.resolveViewerModel(pageAsset)
                    } else {
                        repo.resolveViewerModel(pageAsset)
                    }
                }
                val alreadyBaked = remember(pageAsset.sha256, imageModel) {
                    repo.isViewerModelAlreadyEdited(pageAsset, imageModel)
                }

                val scaleAnim = remember(pageAsset.sha256) { Animatable(1f) }
                var offset by remember(pageAsset.sha256) { mutableStateOf(Offset.Zero) }
                var containerSize by remember { mutableStateOf(IntSize.Zero) }

                LaunchedEffect(isCurrent, pageCropMode) {
                    if (!isCurrent || pageCropMode) {
                        scaleAnim.snapTo(1f)
                        offset = Offset.Zero
                        if (isCurrent) isCurrentPageZoomed = false
                    }
                }

                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .onSizeChanged { containerSize = it }
                        .pointerInput(pageAsset.sha256, pageCropMode, pageAsset.isVideo) {
                            if (pageCropMode) return@pointerInput
                            detectTapGestures(
                                onTap = {
                                    when {
                                        infoExpanded -> infoExpanded = false
                                        toolsBarOpen -> toolsBarOpen = false
                                        else -> chromeVisible = !chromeVisible
                                    }
                                },
                                onLongPress = {
                                    if (!pageAsset.isVideo && isCurrent && scaleAnim.value <= 1.05f && !isDismissDragging) {
                                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                        infoExpanded = false
                                        chromeVisible = true
                                        toolsBarOpen = !toolsBarOpen
                                    }
                                },
                                onDoubleTap = {
                                    if (pageVideoCtrl != null) {
                                        pageVideoCtrl.togglePlayPause()
                                    } else {
                                        scope.launch {
                                            if (scaleAnim.value > 1.05f) {
                                                offset = Offset.Zero
                                                isCurrentPageZoomed = false
                                                scaleAnim.animateTo(
                                                    targetValue = 1f,
                                                    animationSpec = spring(
                                                        dampingRatio = Spring.DampingRatioNoBouncy,
                                                        stiffness = Spring.StiffnessMediumLow,
                                                    ),
                                                )
                                            } else {
                                                isCurrentPageZoomed = true
                                                scaleAnim.animateTo(
                                                    targetValue = 2.4f,
                                                    animationSpec = spring(
                                                        dampingRatio = Spring.DampingRatioNoBouncy,
                                                        stiffness = Spring.StiffnessMediumLow,
                                                    ),
                                                )
                                            }
                                        }
                                    }
                                },
                            )
                        }
                        .pointerInput(pageAsset.sha256, pageCropMode, infoExpanded, pageAsset.isVideo) {
                            if (pageCropMode) return@pointerInput
                            awaitEachGesture {
                                awaitFirstDown(requireUnconsumed = false)
                                var verticalDismissLocked = false
                                var horizontalPagerLocked = false
                                var accumDx = 0f
                                var accumDy = 0f
                                var lastStepDy = 0f
                                do {
                                    val event = awaitPointerEvent()
                                    val pressedCount = event.changes.count { it.pressed }
                                    val zoomChange = event.calculateZoom()
                                    val panChange = event.calculatePan()
                                    val currentlyZoomed = !pageAsset.isVideo && scaleAnim.value > 1.05f

                                    if (!pageAsset.isVideo && (pressedCount >= 2 || currentlyZoomed)) {
                                        if (verticalDismissLocked) {
                                            verticalDismissLocked = false
                                            isDismissDragging = false
                                            scope.launch { dismissOffsetY.snapTo(0f) }
                                        }
                                        val nextScale = (scaleAnim.value * zoomChange).coerceIn(1f, 5f)
                                        scope.launch { scaleAnim.snapTo(nextScale) }
                                        if (nextScale <= 1.02f) {
                                            offset = Offset.Zero
                                            if (isCurrent) isCurrentPageZoomed = false
                                        } else {
                                            val maxX = (containerSize.width * (nextScale - 1f)) / 2f
                                            val maxY = (containerSize.height * (nextScale - 1f)) / 2f
                                            offset = Offset(
                                                x = (offset.x + panChange.x).coerceIn(-maxX, maxX),
                                                y = (offset.y + panChange.y).coerceIn(-maxY, maxY),
                                            )
                                            if (isCurrent) isCurrentPageZoomed = nextScale > 1.05f
                                        }
                                        if (pressedCount >= 2 || (currentlyZoomed && panChange != Offset.Zero)) {
                                            event.changes.forEach { it.consume() }
                                        }
                                    } else if (isCurrent && !infoExpanded && !horizontalPagerLocked) {
                                        accumDx += panChange.x
                                        accumDy += panChange.y
                                        if (!verticalDismissLocked) {
                                            val touchSlop = 18f
                                            if (accumDy > touchSlop && abs(accumDy) > abs(accumDx) * 1.25f) {
                                                verticalDismissLocked = true
                                                isDismissDragging = true
                                            } else if (abs(accumDx) > touchSlop && abs(accumDx) >= abs(accumDy)) {
                                                horizontalPagerLocked = true
                                            }
                                        }
                                        if (verticalDismissLocked) {
                                            lastStepDy = panChange.y
                                            val nextY = (dismissOffsetY.value + panChange.y).coerceAtLeast(0f)
                                            scope.launch { dismissOffsetY.snapTo(nextY) }
                                            event.changes.forEach { it.consume() }
                                        }
                                    }
                                } while (event.changes.any { it.pressed })

                                if (verticalDismissLocked) {
                                    val draggedY = dismissOffsetY.value
                                    val shouldClose = draggedY > 170f || (draggedY > 65f && lastStepDy > 24f)
                                    if (shouldClose) {
                                        scope.launch {
                                            val target = (containerSize.height * 0.6f).coerceAtLeast(480f)
                                            dismissOffsetY.animateTo(target, tween(130))
                                            isDismissDragging = false
                                            onClose()
                                        }
                                    } else {
                                        isDismissDragging = false
                                        scope.launch {
                                            dismissOffsetY.animateTo(
                                                0f,
                                                spring(
                                                    dampingRatio = Spring.DampingRatioNoBouncy,
                                                    stiffness = Spring.StiffnessMediumLow,
                                                ),
                                            )
                                        }
                                    }
                                }

                                if (scaleAnim.value <= 1.05f) {
                                    offset = Offset.Zero
                                    if (isCurrent) isCurrentPageZoomed = false
                                    scope.launch { scaleAnim.snapTo(1f) }
                                }
                            }
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    val targetRotation = when {
                        pageCropMode -> draftRotate.toFloat()
                        alreadyBaked && isCurrent -> (((draftRotate - pageAsset.rotateCw) % 360 + 360) % 360).toFloat()
                        alreadyBaked -> 0f
                        isCurrent -> draftRotate.toFloat()
                        else -> pageAsset.rotateCw.toFloat()
                    }
                    val visualRotation by animateFloatAsState(
                        targetValue = targetRotation,
                        animationSpec = tween(180),
                        label = "viewerRotation",
                    )
                    val viewerCacheKey = if (alreadyBaked) {
                        "v1_${pageAsset.sha256}_${pageAsset.editSignature}"
                    } else {
                        "v1_${pageAsset.sha256}"
                    }
                    val thumbPlaceholderKey = if (alreadyBaked) {
                        "t320_${pageAsset.sha256}_${pageAsset.editSignature}"
                    } else {
                        "t320_${pageAsset.sha256}"
                    }
                    var lastLoadedKey by remember(pageAsset.sha256) { mutableStateOf<String?>(null) }
                    val imageRequest = remember(imageModel, viewerCacheKey, thumbPlaceholderKey) {
                        ImageRequest.Builder(context)
                            .data(imageModel)
                            .memoryCacheKey(viewerCacheKey)
                            .diskCacheKey(viewerCacheKey)
                            .placeholderMemoryCacheKey(lastLoadedKey ?: thumbPlaceholderKey)
                            .crossfade(false)
                            .build()
                    }
                    val dragScale = if (isCurrent && !pageCropMode) (1f - dismissProgress * 0.16f) else 1f
                    val dragY = if (isCurrent && !pageCropMode) dismissOffsetY.value else 0f
                    if (pageVideoCtrl != null) {
                        FolioVideoStage(
                            asset = pageAsset,
                            posterRequest = imageRequest,
                            controller = pageVideoCtrl,
                            chromeVisible = chromeVisible && !isDismissDragging,
                            hazeState = hazeState,
                            modifier = Modifier
                                .fillMaxSize()
                                .graphicsLayer {
                                    scaleX = dragScale
                                    scaleY = dragScale
                                    translationY = dragY
                                },
                        )
                    } else {
                        AsyncImage(
                            model = imageRequest,
                            onSuccess = { lastLoadedKey = viewerCacheKey },
                            contentDescription = pageAsset.filename,
                            contentScale = ContentScale.Fit,
                            modifier = Modifier
                                .fillMaxSize()
                                .graphicsLayer {
                                    scaleX = scaleAnim.value * dragScale
                                    scaleY = scaleAnim.value * dragScale
                                    translationX = offset.x
                                    translationY = offset.y + dragY
                                    rotationZ = visualRotation
                                },
                        )
                    }
                }
            }
        }

        // Interactive Crop Overlay (rendered crisp above neutral #0B0B0C canvas)
        if (cropMode) {
            InteractiveCropOverlay(
                crop = draftCrop,
                aspectRatio = selectedAspect.ratio,
                onCropChange = {
                    draftCrop = it
                    cropTouched = true
                },
                modifier = Modifier
                    .fillMaxSize()
                    .padding(top = 88.dp, bottom = 204.dp, start = 20.dp, end = 20.dp),
            )
        }

        // Floating Top Frosted-Glass Pill Bar
        AnimatedVisibility(
            visible = (chromeVisible || cropMode) && !isDismissDragging,
            enter = fadeIn() + slideInVertically { -it / 2 },
            exit = fadeOut() + slideOutVertically { -it / 2 },
            modifier = Modifier
                .align(Alignment.TopCenter)
                .fillMaxWidth()
                .statusBarsPadding()
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                FrostedGlassPill(
                    hazeState = hazeState,
                    modifier = Modifier.weight(1f, fill = false),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 9.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = if (cropMode) "Edit Frame" else currentAsset.stem,
                            fontFamily = FolioBodySans,
                            color = Color(0xFFF4F4F5),
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (cropMode) {
                            Text(
                                text = "${draftRotate}°",
                                style = folioMonoStyle(size = 11.sp, weight = FontWeight.Medium, color = Color(0xFF86AEE4)),
                            )
                        } else {
                            val shortDate = remember(currentAsset.capturedAt) { formatShortDate(currentAsset.capturedAt) }
                            if (shortDate.isNotEmpty()) {
                                Text(
                                    text = shortDate,
                                    style = folioMonoStyle(size = 11.sp, color = Color(0xFFD2CBC0)),
                                    maxLines = 1,
                                )
                            }
                            Text(
                                text = if (currentAsset.isVideo) {
                                    "${currentAsset.source.label} · ${currentAsset.formattedDuration}"
                                } else {
                                    currentAsset.source.label
                                },
                                style = folioMonoStyle(
                                    size = 10.sp,
                                    weight = FontWeight.Medium,
                                    color = Color(0xFF86AEE4),
                                    letterSpacing = 0.6.sp,
                                ),
                            )
                        }
                    }
                }

                Spacer(modifier = Modifier.width(10.dp))

                FrostedCircleButton(
                    hazeState = hazeState,
                    icon = Icons.Rounded.Close,
                    contentDescription = if (cropMode) "Cancel edit" else "Close",
                    onClick = { if (cropMode) cropMode = false else onClose() },
                )
            }
        }

        // Subtle floating frosted ChevronLeft / ChevronRight buttons when multiple photos exist
        AnimatedVisibility(
            visible = chromeVisible && !cropMode && assets.size > 1,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.Center)
                .fillMaxWidth()
                .padding(horizontal = 12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (currentPage > 0) {
                    FrostedCircleButton(
                        hazeState = hazeState,
                        icon = Icons.Rounded.ChevronLeft,
                        contentDescription = "Previous photo",
                        size = 38.dp,
                        iconSize = 20.dp,
                        onClick = {
                            scope.launch {
                                pagerState.animateScrollToPage(currentPage - 1)
                            }
                        },
                    )
                } else {
                    Spacer(Modifier.size(38.dp))
                }

                if (currentPage < assets.lastIndex) {
                    FrostedCircleButton(
                        hazeState = hazeState,
                        icon = Icons.Rounded.ChevronRight,
                        contentDescription = "Next photo",
                        size = 38.dp,
                        iconSize = 20.dp,
                        onClick = {
                            scope.launch {
                                pagerState.animateScrollToPage(currentPage + 1)
                            }
                        },
                    )
                } else {
                    Spacer(Modifier.size(38.dp))
                }
            }
        }

        // Floating Bottom Frosted Card (Edit Bar or Recipe/EXIF/Tags Card) + 4-Control Monolith Dock
        AnimatedVisibility(
            visible = chromeVisible || cropMode,
            enter = fadeIn() + slideInVertically { it / 2 },
            exit = fadeOut() + slideOutVertically { it / 2 },
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 16.dp, vertical = 14.dp),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .animateContentSize(
                        animationSpec = spring(
                            dampingRatio = Spring.DampingRatioNoBouncy,
                            stiffness = Spring.StiffnessMediumLow,
                        ),
                    ),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // Inline Frosted Edit Bar: Rotate 90° · Aspect Presets (Free / 3:2 / 4:5 / 1:1) · Reset · Save
                if (cropMode) {
                    FrostedGlassPill(
                        hazeState = hazeState,
                        cornerRadius = 22.dp,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                // Rotate 90° pill inside the inline edit bar
                                Row(
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(Color(0xFFEAE5DC).copy(alpha = 0.14f))
                                        .border(0.75.dp, MonolithFrostedHairline, RoundedCornerShape(999.dp))
                                        .orbPressClickable { draftRotate = (draftRotate + 90) % 360 }
                                        .padding(horizontal = 11.dp, vertical = 6.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Rounded.Rotate90DegreesCw,
                                        contentDescription = "Rotate 90°",
                                        tint = Color(0xFFF4F4F5),
                                        modifier = Modifier.size(14.dp),
                                    )
                                    Text(
                                        text = "90°",
                                        style = folioMonoStyle(size = 11.sp, weight = FontWeight.Medium, color = Color(0xFFF4F4F5)),
                                    )
                                }

                                Box(
                                    modifier = Modifier
                                        .width(1.dp)
                                        .height(16.dp)
                                        .background(Color(0xFFEAE5DC).copy(alpha = 0.20f)),
                                )

                                CropAspect.entries.forEach { aspect ->
                                    val selected = selectedAspect == aspect
                                    Text(
                                        text = aspect.label,
                                        style = folioMonoStyle(
                                            size = 11.sp,
                                            weight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                            color = if (selected) Color(0xFF0B0B0C) else Color(0xFFF0ECE4),
                                        ),
                                        modifier = Modifier
                                            .clip(RoundedCornerShape(999.dp))
                                            .background(
                                                if (selected) Color(0xFFF4F4F5)
                                                else Color(0xFFEAE5DC).copy(alpha = 0.10f),
                                            )
                                            .border(
                                                0.75.dp,
                                                if (selected) Color(0xFFF4F4F5)
                                                else MonolithFrostedHairline,
                                                RoundedCornerShape(999.dp),
                                            )
                                            .orbPressClickable {
                                                selectedAspect = aspect
                                                cropTouched = true
                                                aspect.ratio?.let { r ->
                                                    val cx = draftCrop.x + draftCrop.w / 2f
                                                    val cy = draftCrop.y + draftCrop.h / 2f
                                                    var nw = draftCrop.w
                                                    var nh = nw / r
                                                    if (nh > 0.92f) {
                                                        nh = 0.92f
                                                        nw = (nh * r).coerceAtMost(0.92f)
                                                    }
                                                    val nx = (cx - nw / 2f).coerceIn(0f, 1f - nw)
                                                    val ny = (cy - nh / 2f).coerceIn(0f, 1f - nh)
                                                    draftCrop = CropRect(nx, ny, nw, nh)
                                                }
                                            }
                                            .padding(horizontal = 12.dp, vertical = 6.dp),
                                    )
                                }
                            }

                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = "Reset",
                                    fontFamily = FolioBodySans,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = dark.danger,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(Color(0xFFEAE5DC).copy(alpha = 0.08f))
                                        .border(0.75.dp, dark.danger.copy(alpha = 0.35f), RoundedCornerShape(999.dp))
                                        .orbPressClickable {
                                            draftRotate = 0
                                            draftCrop = CropRect(0f, 0f, 1f, 1f)
                                            cropTouched = false
                                            selectedAspect = CropAspect.FREE
                                            repo.setEdit(currentAsset.sha256, 0, null)
                                            cropMode = false
                                            toolsBarOpen = false
                                        }
                                        .padding(horizontal = 14.dp, vertical = 8.dp),
                                )

                                Text(
                                    text = "Save",
                                    fontFamily = FolioBodySans,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = Color(0xFF0B0B0C),
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(Color(0xFFF4F4F5))
                                        .orbPressClickable {
                                            val cropToSave = if (cropTouched) draftCrop.clamped() else null
                                            repo.setEdit(currentAsset.sha256, draftRotate, cropToSave)
                                            cropMode = false
                                            toolsBarOpen = false
                                        }
                                        .padding(horizontal = 18.dp, vertical = 8.dp),
                                )
                            }
                        }
                    }
                } else if (infoExpanded) {
                    // Expandable Frosted Recipe + EXIF + #Tags + B2 Provenance + Pin Original Card
                    FrostedInfoAndRecipeCard(
                        hazeState = hazeState,
                        asset = currentAsset,
                        onAddTag = { tag -> repo.addTag(currentAsset.sha256, tag) },
                        onRemoveTag = { tag -> repo.removeTag(currentAsset.sha256, tag) },
                        onTogglePinOriginal = { pin -> repo.setPinOriginal(currentAsset.sha256, pin) },
                    )
                }

                // Monolith Darkroom Video Transport Bar (Play/Pause · Scrub · Lilex tnum · Mute)
                val shownVideoCtrl = if (currentAsset.isVideo && !cropMode) activeVideoController else null
                if (shownVideoCtrl != null) {
                    FolioVideoTransportBar(
                        controller = shownVideoCtrl,
                        hazeState = hazeState,
                    )
                }

                // Bottom dock: swaps cleanly between the 5-icon base dock
                // (Heart · Edit/Settings · Info · Delete · Share) and the Edit Tools bar
                // (Rotate CCW · Rotate CW · Crop · Reset · Close). Hidden while interactive crop card is open.
                if (!cropMode) {
                    val hasEdit = currentAsset.crop != null || draftRotate != 0

                    AnimatedContent(
                        targetState = toolsBarOpen,
                        transitionSpec = {
                            fadeIn(tween(150)) togetherWith fadeOut(tween(110))
                        },
                        label = "viewerBottomDock",
                    ) { showTools ->
                        if (showTools) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally),
                            ) {
                                // Rotate 90° CCW (live + immediate save)
                                FrostedCircleButton(
                                    hazeState = hazeState,
                                    icon = Icons.Rounded.Rotate90DegreesCcw,
                                    contentDescription = "Rotate left 90°",
                                    size = 42.dp,
                                    iconSize = 20.dp,
                                    tint = Color(0xFFF4F4F5),
                                    onClick = {
                                        val nextRot = (draftRotate + 270) % 360
                                        draftRotate = nextRot
                                        repo.setEdit(currentAsset.sha256, nextRot, currentAsset.crop)
                                    },
                                )

                                // Rotate 90° CW (live + immediate save)
                                FrostedCircleButton(
                                    hazeState = hazeState,
                                    icon = Icons.Rounded.Rotate90DegreesCw,
                                    contentDescription = "Rotate right 90°",
                                    size = 42.dp,
                                    iconSize = 20.dp,
                                    tint = Color(0xFFF4F4F5),
                                    onClick = {
                                        val nextRot = (draftRotate + 90) % 360
                                        draftRotate = nextRot
                                        repo.setEdit(currentAsset.sha256, nextRot, currentAsset.crop)
                                    },
                                )

                                // Crop (opens interactive crop overlay & aspect presets)
                                FrostedGlassPill(
                                    hazeState = hazeState,
                                    borderColor = if (currentAsset.crop != null) {
                                        Color(0xFF86AEE4).copy(alpha = 0.55f)
                                    } else {
                                        MonolithFrostedHairline
                                    },
                                    modifier = Modifier.orbPressClickable {
                                        draftCrop = currentAsset.crop ?: CropRect(0.08f, 0.08f, 0.84f, 0.84f)
                                        cropTouched = currentAsset.crop != null
                                        selectedAspect = CropAspect.FREE
                                        cropMode = true
                                    },
                                ) {
                                    Row(
                                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(7.dp),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.Crop,
                                            contentDescription = "Crop photo",
                                            tint = if (currentAsset.crop != null) Color(0xFF86AEE4) else Color(0xFFF4F4F5),
                                            modifier = Modifier.size(18.dp),
                                        )
                                        Text(
                                            text = "Crop",
                                            fontFamily = FolioBodySans,
                                            color = Color(0xFFF4F4F5),
                                            fontSize = 13.sp,
                                            fontWeight = FontWeight.Medium,
                                        )
                                    }
                                }

                                // Reset edits (shown when rotated or cropped)
                                if (hasEdit) {
                                    FrostedCircleButton(
                                        hazeState = hazeState,
                                        icon = Icons.Rounded.RestartAlt,
                                        contentDescription = "Reset edits",
                                        size = 42.dp,
                                        iconSize = 20.dp,
                                        tint = dark.danger,
                                        borderColor = dark.danger.copy(alpha = 0.40f),
                                        onClick = {
                                            draftRotate = 0
                                            draftCrop = CropRect(0f, 0f, 1f, 1f)
                                            cropTouched = false
                                            selectedAspect = CropAspect.FREE
                                            repo.setEdit(currentAsset.sha256, 0, null)
                                        },
                                    )
                                }

                                // Close tools bar back to base dock
                                FrostedCircleButton(
                                    hazeState = hazeState,
                                    icon = Icons.Rounded.Close,
                                    contentDescription = "Close tools",
                                    size = 42.dp,
                                    iconSize = 20.dp,
                                    tint = Color(0xFFF4F4F5),
                                    onClick = { toolsBarOpen = false },
                                )
                            }
                        } else {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally),
                            ) {
                                // 1. Clean Minimalist Heart (warm coral-rose #EF7F8B when liked)
                                FrostedCircleButton(
                                    hazeState = hazeState,
                                    icon = if (currentAsset.favorite) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
                                    contentDescription = if (currentAsset.favorite) "Remove favorite" else "Favorite",
                                    size = 42.dp,
                                    iconSize = 20.dp,
                                    tint = if (currentAsset.favorite) MonolithHeartRose else Color(0xFFF4F4F5),
                                    borderColor = if (currentAsset.favorite) {
                                        MonolithHeartRose.copy(alpha = 0.45f)
                                    } else {
                                        MonolithFrostedHairline
                                    },
                                    onClick = { repo.toggleFavorite(currentAsset.sha256) },
                                )

                                // 2. Edit Tools icon (photo-only Rotate/Crop/Reset bar)
                                if (!currentAsset.isVideo) {
                                    FrostedCircleButton(
                                        hazeState = hazeState,
                                        icon = Icons.Rounded.Tune,
                                        contentDescription = "Edit tools",
                                        size = 42.dp,
                                        iconSize = 20.dp,
                                        tint = if (hasEdit) Color(0xFF86AEE4) else Color(0xFFF4F4F5),
                                        borderColor = if (hasEdit) {
                                            Color(0xFF86AEE4).copy(alpha = 0.45f)
                                        } else {
                                            MonolithFrostedHairline
                                        },
                                        onClick = {
                                            infoExpanded = false
                                            toolsBarOpen = true
                                        },
                                    )
                                }

                                // 3. Info icon (opens Recipe, Date, EXIF, Tags & Embedded Map)
                                FrostedCircleButton(
                                    hazeState = hazeState,
                                    icon = Icons.Rounded.Info,
                                    contentDescription = "Photo info",
                                    size = 42.dp,
                                    iconSize = 20.dp,
                                    tint = if (infoExpanded) Color(0xFF86AEE4) else Color(0xFFF4F4F5),
                                    borderColor = if (infoExpanded) {
                                        Color(0xFF86AEE4).copy(alpha = 0.55f)
                                    } else {
                                        MonolithFrostedHairline
                                    },
                                    onClick = {
                                        if (cropMode) cropMode = false
                                        infoExpanded = !infoExpanded
                                    },
                                )

                                // 3. Delete (replaces Crop in base bar; long-press photo for Edit tools)
                                FrostedCircleButton(
                                    hazeState = hazeState,
                                    icon = Icons.Rounded.DeleteOutline,
                                    contentDescription = if (currentAsset.hidden) "Delete forever" else "Move to Trash",
                                    size = 42.dp,
                                    iconSize = 20.dp,
                                    tint = dark.danger,
                                    borderColor = dark.danger.copy(alpha = 0.35f),
                                    onClick = {
                                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                        val target = currentAsset
                                        val isLast = assets.size <= 1
                                        infoExpanded = false
                                        toolsBarOpen = false
                                        cropMode = false
                                        onDeleteAsset(target)
                                        if (isLast) onClose()
                                    },
                                )

                                // 4. Share (FileProvider)
                                FrostedCircleButton(
                                    hazeState = hazeState,
                                    icon = Icons.Rounded.Share,
                                    contentDescription = "Share photo",
                                    size = 42.dp,
                                    iconSize = 20.dp,
                                    tint = if (isSharing) Color(0xFF86AEE4) else Color(0xFFF4F4F5),
                                    enabled = !isSharing,
                                    onClick = {
                                        if (!isSharing) {
                                            isSharing = true
                                            scope.launch {
                                                val uri = repo.prepareShareUri(currentAsset)
                                                isSharing = false
                                                if (uri != null) {
                                                    val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                                        type = currentAsset.mimeType
                                                        putExtra(Intent.EXTRA_STREAM, uri)
                                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                                    }
                                                    val title = if (currentAsset.isVideo) "Share video" else "Share photo"
                                                    context.startActivity(Intent.createChooser(sendIntent, title))
                                                }
                                            }
                                        }
                                    },
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FrostedInfoAndRecipeCard(
    hazeState: HazeState,
    asset: PhotoAsset,
    onAddTag: (String) -> Unit,
    onRemoveTag: (String) -> Unit,
    onTogglePinOriginal: (Boolean) -> Unit,
) {
    val hasRecipe = !asset.recipeFilm.isNullOrBlank() || asset.recipe != null
    val filmName = asset.recipe?.film?.takeIf { it.isNotBlank() } ?: asset.recipeFilm.orEmpty()
    val recipeTokens = remember(asset.recipe, asset.recipeFilm) {
        buildList {
            val r = asset.recipe
            if (r != null) {
                r.dynamicRange?.takeIf { it.isNotBlank() }?.let { add("DR $it") }
                if (r.highlightTone != null || r.shadowTone != null) {
                    val h = r.highlightTone?.let { if (it > 0) "+$it" else "$it" } ?: "0"
                    val s = r.shadowTone?.let { if (it > 0) "+$it" else "$it" } ?: "0"
                    add("H $h / S $s")
                }
                r.color?.let { add("Color ${if (it > 0) "+$it" else "$it"}") }
                r.sharpness?.let { add("Sharp ${if (it > 0) "+$it" else "$it"}") }
                r.grainEffect?.takeIf { it.isNotBlank() }?.let { add("Grain $it") }
            }
        }
    }

    var addingTag by remember(asset.sha256) { mutableStateOf(false) }
    var tagDraft by remember(asset.sha256) { mutableStateOf("") }
    val tagSuggestions = remember { listOf("travel", "street", "portrait", "fuji", "architecture", "print") }

    FrostedGlassPill(
        hazeState = hazeState,
        cornerRadius = 22.dp,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(max = 420.dp),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = if (filmName.isNotEmpty()) filmName else asset.filename,
                    fontFamily = FolioBodySans,
                    color = Color(0xFFF4F4F5),
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Spacer(modifier = Modifier.width(8.dp))
                Text(
                    text = when {
                        asset.isVideo -> "VIDEO · ${asset.ext.uppercase(Locale.US)} · ${asset.formattedDuration}"
                        hasRecipe -> "MAKERNOTE 0x927C"
                        else -> "EXIF · B2 VAULT"
                    },
                    style = folioMonoStyle(
                        size = 10.sp,
                        color = Color(0xFFD2CBC0),
                        letterSpacing = 0.6.sp,
                    ),
                )
            }

            // Fujifilm Recipe Tokens
            if (recipeTokens.isNotEmpty()) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    recipeTokens.forEach { token ->
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(Color(0xFFEAE5DC).copy(alpha = 0.12f))
                                .border(0.75.dp, MonolithFrostedHairline, RoundedCornerShape(999.dp))
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                        ) {
                            Text(
                                text = token,
                                fontFamily = FolioBodySans,
                                color = Color(0xFFF0ECE4),
                                fontSize = 11.5.sp,
                            )
                        }
                    }
                }
            }

            HorizontalDivider(color = Color(0xFFEAE5DC).copy(alpha = 0.14f), thickness = 0.75.dp)

            // Inline #Tags Chip Row + Clean "+ Tag" Adder
            Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                Text(
                    text = "TAGS",
                    style = folioMonoStyle(
                        size = 9.5.sp,
                        weight = FontWeight.Medium,
                        color = Color(0xFFD2CBC0),
                        letterSpacing = 1.sp,
                    ),
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    asset.tags.forEach { tag ->
                        Row(
                            modifier = Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(Color(0xFFEAE5DC).copy(alpha = 0.12f))
                                .border(0.75.dp, MonolithFrostedHairline, RoundedCornerShape(999.dp))
                                .orbPressClickable { onRemoveTag(tag) }
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            Text(
                                text = "#$tag",
                                style = folioMonoStyle(size = 11.sp, color = Color(0xFFF4F4F5)),
                            )
                            Icon(
                                imageVector = Icons.Rounded.Close,
                                contentDescription = "Remove $tag",
                                tint = Color(0xFFD2CBC0),
                                modifier = Modifier.size(12.dp),
                            )
                        }
                    }

                    // "+ Tag" chip
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(
                                if (addingTag) Color(0xFF86AEE4).copy(alpha = 0.20f)
                                else Color(0xFFEAE5DC).copy(alpha = 0.08f),
                            )
                            .border(
                                0.75.dp,
                                if (addingTag) Color(0xFF86AEE4).copy(alpha = 0.50f)
                                else MonolithFrostedHairline,
                                RoundedCornerShape(999.dp),
                            )
                            .orbPressClickable { addingTag = !addingTag }
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Icon(
                            imageVector = if (addingTag) Icons.Rounded.Close else Icons.Rounded.Add,
                            contentDescription = "Add tag",
                            tint = Color(0xFF86AEE4),
                            modifier = Modifier.size(13.dp),
                        )
                        Text(
                            text = if (addingTag) "Done" else "Tag",
                            fontFamily = FolioBodySans,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Medium,
                            color = Color(0xFFF0ECE4),
                        )
                    }
                }

                AnimatedVisibility(visible = addingTag) {
                    Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(Color(0xFF0E0D0C).copy(alpha = 0.55f))
                                .border(0.75.dp, MonolithFrostedHairline, RoundedCornerShape(12.dp))
                                .padding(horizontal = 11.dp, vertical = 7.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Box(modifier = Modifier.weight(1f)) {
                                if (tagDraft.isEmpty()) {
                                    Text(
                                        text = "New #tag…",
                                        fontFamily = FolioBodySans,
                                        fontSize = 12.5.sp,
                                        color = Color(0xFFD2CBC0).copy(alpha = 0.65f),
                                    )
                                }
                                BasicTextField(
                                    value = tagDraft,
                                    onValueChange = { tagDraft = it },
                                    singleLine = true,
                                    textStyle = TextStyle(
                                        fontFamily = FolioBodySans,
                                        fontSize = 13.sp,
                                        color = Color(0xFFF4F4F5),
                                    ),
                                    cursorBrush = SolidColor(Color(0xFFF4F4F5)),
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                            Text(
                                text = "Add",
                                fontFamily = FolioBodySans,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = Color(0xFF0B0B0C),
                                modifier = Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(Color(0xFFF4F4F5))
                                    .orbPressClickable {
                                        if (tagDraft.isNotBlank()) {
                                            onAddTag(tagDraft)
                                            tagDraft = ""
                                        }
                                    }
                                    .padding(horizontal = 10.dp, vertical = 4.dp),
                            )
                        }

                        val available = tagSuggestions.filter { it !in asset.tags }
                        if (available.isNotEmpty()) {
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                                verticalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                available.forEach { sug ->
                                    Text(
                                        text = "+ #$sug",
                                        style = folioMonoStyle(size = 10.sp, color = Color(0xFFD2CBC0)),
                                        modifier = Modifier
                                            .clip(RoundedCornerShape(999.dp))
                                            .background(Color(0xFFEAE5DC).copy(alpha = 0.08f))
                                            .border(0.75.dp, MonolithFrostedHairline, RoundedCornerShape(999.dp))
                                            .orbPressClickable { onAddTag(sug) }
                                            .padding(horizontal = 9.dp, vertical = 4.dp),
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // Embedded Location Map (when GPS coordinates are present)
            if (asset.gpsLat != null && asset.gpsLon != null) {
                EmbeddedLocationMapCard(
                    lat = asset.gpsLat,
                    lon = asset.gpsLon,
                    label = asset.stem,
                )
            }

            HorizontalDivider(color = Color(0xFFEAE5DC).copy(alpha = 0.14f), thickness = 0.75.dp)

            // Capture & EXIF Metadata (strictly separate from cloud storage)
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(
                    text = "CAPTURE & EXIF",
                    style = folioMonoStyle(
                        size = 9.5.sp,
                        weight = FontWeight.Medium,
                        color = Color(0xFFD2CBC0),
                        letterSpacing = 1.sp,
                    ),
                )
                FrostedMetadataRow("Source", asset.source.label)
                if (asset.isVideo) {
                    FrostedMetadataRow("Duration", "${asset.formattedDuration} (${asset.ext.uppercase(Locale.US)})")
                }
                FrostedMetadataRow("Captured", formatCaptureDate(asset.capturedAt))
                val cameraLabel = listOfNotNull(asset.cameraMake, asset.cameraModel).joinToString(" ").trim()
                if (cameraLabel.isNotBlank()) {
                    FrostedMetadataRow("Camera", cameraLabel)
                }
                val exifLine = formatExifLine(asset)
                if (exifLine.isNotBlank()) FrostedMetadataRow("Exposure", exifLine)
                if (asset.width > 0 && asset.height > 0) {
                    FrostedMetadataRow("Resolution", "${asset.width} × ${asset.height} px")
                }
                if (asset.sizeBytes > 0L) {
                    FrostedMetadataRow("File Size", formatBytes(asset.sizeBytes))
                }
                if (asset.rotateCw != 0 || asset.crop != null) {
                    FrostedMetadataRow(
                        "Edits",
                        "Rotate ${asset.rotateCw}° · Crop ${if (asset.crop != null) "Active" else "None"}",
                    )
                }
            }

            HorizontalDivider(color = Color(0xFFEAE5DC).copy(alpha = 0.14f), thickness = 0.75.dp)

            // Cloud Storage (Backblaze B2) & Offline Vault
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(
                    text = "CLOUD STORAGE (BACKBLAZE B2)",
                    style = folioMonoStyle(
                        size = 9.5.sp,
                        weight = FontWeight.Medium,
                        color = Color(0xFF199E70),
                        letterSpacing = 1.sp,
                    ),
                )
                FrostedMetadataRow("Cloud Backup", if (asset.archivedB2) "Stored in Backblaze B2" else "Queued for Backblaze B2")
                if (asset.b2OriginalKey.isNotBlank()) {
                    FrostedMetadataRow("B2 Key", asset.b2OriginalKey)
                }
                FrostedMetadataRow("SHA-256", asset.sha256.take(20) + "…")
                FrostedMetadataRow(
                    "Device Copy",
                    when {
                        asset.isPinnedOffline && asset.isVideo && asset.pinnedTier == "t2" -> "Pinned Video Offline"
                        asset.isPinnedOffline && asset.isVideo -> "Pinned Poster (2048px)"
                        asset.isPinnedOffline && asset.pinnedTier == "t2" -> "Pinned Original"
                        asset.isPinnedOffline -> "Pinned 2048px"
                        asset.localPath?.startsWith("content://") == true -> "On this phone"
                        asset.favorite -> "Queued for offline pin"
                        else -> "Cloud only"
                    },
                )
            }

            HorizontalDivider(color = Color(0xFFEAE5DC).copy(alpha = 0.14f), thickness = 0.75.dp)

            // Pin Original (Tier-2) Toggle
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Pin Original (Tier-2)",
                        fontFamily = FolioBodySans,
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color(0xFFF4F4F5),
                    )
                    Text(
                        text = "Keep full-resolution original file offline on this phone",
                        fontFamily = FolioBodySans,
                        fontSize = 11.5.sp,
                        color = Color(0xFFD2CBC0),
                    )
                }
                Spacer(modifier = Modifier.width(10.dp))
                Switch(
                    checked = asset.pinOriginal,
                    onCheckedChange = onTogglePinOriginal,
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = Color(0xFF0B0B0C),
                        checkedTrackColor = Color(0xFF199E70),
                        uncheckedThumbColor = Color(0xFFD2CBC0),
                        uncheckedTrackColor = Color(0xFF161413),
                        uncheckedBorderColor = Color(0xFFEAE5DC).copy(alpha = 0.25f),
                    ),
                )
            }
        }
    }
}

@Composable
private fun EmbeddedLocationMapCard(
    lat: Double,
    lon: Double,
    label: String,
) {
    val context = LocalContext.current
    val zoom = 14
    val n = (1 shl zoom).toDouble()
    val xTileExact = (lon + 180.0) / 360.0 * n
    val latRad = lat * PI / 180.0
    val yTileExact = (1.0 - ln(tan(latRad) + 1.0 / cos(latRad)) / PI) / 2.0 * n
    val centerX = floor(xTileExact).toInt()
    val centerY = floor(yTileExact).toInt()
    val maxTile = (1 shl zoom) - 1
    val safeY = centerY.coerceIn(0, maxTile)
    val leftX = (centerX - 1 + (1 shl zoom)) % (1 shl zoom)
    val midX = (centerX + (1 shl zoom)) % (1 shl zoom)
    val rightX = (centerX + 1 + (1 shl zoom)) % (1 shl zoom)

    val coordsText = remember(lat, lon) {
        String.format(Locale.US, "%.4f, %.4f", lat, lon)
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(136.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(Color(0xFF141517))
            .border(0.75.dp, MonolithFrostedHairline, RoundedCornerShape(14.dp))
            .orbPressClickable {
                val uri = Uri.parse(
                    String.format(
                        Locale.US,
                        "geo:%.6f,%.6f?q=%.6f,%.6f(%s)",
                        lat,
                        lon,
                        lat,
                        lon,
                        Uri.encode(label),
                    ),
                )
                runCatching {
                    context.startActivity(Intent(Intent.ACTION_VIEW, uri))
                }
            },
    ) {
        Row(modifier = Modifier.fillMaxSize()) {
            listOf(leftX, midX, rightX).forEach { tx ->
                val tileUrl = "https://basemaps.cartocdn.com/dark_all/$zoom/$tx/$safeY@2x.png"
                AsyncImage(
                    model = ImageRequest.Builder(context)
                        .data(tileUrl)
                        .memoryCacheKey("map_${zoom}_${tx}_$safeY")
                        .diskCacheKey("map_${zoom}_${tx}_$safeY")
                        .crossfade(true)
                        .build(),
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxSize(),
                )
            }
        }

        // Center pin marker
        Box(
            modifier = Modifier
                .align(Alignment.Center)
                .size(26.dp)
                .clip(CircleShape)
                .background(Color(0xFF86AEE4).copy(alpha = 0.28f)),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                modifier = Modifier
                    .size(11.dp)
                    .clip(CircleShape)
                    .background(Color(0xFF86AEE4))
                    .border(2.dp, Color.White, CircleShape),
            )
        }

        // Bottom-left coordinate badge
        Row(
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(8.dp)
                .clip(RoundedCornerShape(999.dp))
                .background(Color(0xFF0E0F11).copy(alpha = 0.78f))
                .border(0.5.dp, MonolithFrostedHairline, RoundedCornerShape(999.dp))
                .padding(horizontal = 9.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(
                imageVector = Icons.Rounded.LocationOn,
                contentDescription = null,
                tint = Color(0xFF86AEE4),
                modifier = Modifier.size(12.dp),
            )
            Text(
                text = coordsText,
                style = folioMonoStyle(size = 10.sp, color = Color(0xFFF0ECE4)),
            )
        }
    }
}

@Composable
private fun FrostedMetadataRow(label: String, value: String) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.Top,
    ) {
        Text(
            text = label,
            fontFamily = FolioBodySans,
            fontSize = 12.sp,
            color = Color(0xFFD2CBC0),
        )
        Spacer(modifier = Modifier.width(12.dp))
        Text(
            text = value,
            style = folioMonoStyle(size = 11.sp, color = Color(0xFFF4F4F5)),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

private fun formatInfoPillLabel(asset: PhotoAsset): String {
    val film = asset.recipeFilm?.takeIf { it.isNotBlank() }
        ?: asset.recipe?.film?.takeIf { it.isNotBlank() }
    val exif = formatCompactExifPill(asset)
    return when {
        film != null && exif != null -> "$film · $exif"
        film != null -> film
        exif != null -> exif
        else -> formatShortDate(asset.capturedAt).ifBlank { asset.stem }
    }
}

private fun formatCompactExifPill(asset: PhotoAsset): String? {
    val bits = mutableListOf<String>()
    asset.focalLengthMm?.let { fl ->
        bits.add(if (fl % 1f == 0f) "${fl.toInt()}mm" else String.format(Locale.US, "%.0fmm", fl))
    }
    asset.aperture?.let { ap ->
        bits.add(
            if (ap % 1f == 0f) "f/${ap.toInt()}" else String.format(Locale.US, "f/%.1f", ap),
        )
    }
    if (bits.isNotEmpty()) return bits.joinToString(" ")
    asset.iso?.let { return "ISO $it" }
    return null
}

@Composable
private fun InteractiveCropOverlay(
    crop: CropRect,
    aspectRatio: Float?,
    onCropChange: (CropRect) -> Unit,
    modifier: Modifier = Modifier,
) {
    var boxSize by remember { mutableStateOf(IntSize.Zero) }
    var activeHandle by remember { mutableStateOf(DragHandle.NONE) }
    var currentCrop by remember(crop) { mutableStateOf(crop) }

    Box(
        modifier = modifier
            .onSizeChanged { boxSize = it }
            .pointerInput(aspectRatio) {
                detectDragGestures(
                    onDragStart = { start ->
                        if (boxSize.width <= 0 || boxSize.height <= 0) return@detectDragGestures
                        val w = boxSize.width.toFloat()
                        val h = boxSize.height.toFloat()
                        val left = currentCrop.x * w
                        val top = currentCrop.y * h
                        val right = (currentCrop.x + currentCrop.w) * w
                        val bottom = (currentCrop.y + currentCrop.h) * h
                        val tol = 56f
                        activeHandle = when {
                            abs(start.x - left) < tol && abs(start.y - top) < tol -> DragHandle.TL
                            abs(start.x - right) < tol && abs(start.y - top) < tol -> DragHandle.TR
                            abs(start.x - left) < tol && abs(start.y - bottom) < tol -> DragHandle.BL
                            abs(start.x - right) < tol && abs(start.y - bottom) < tol -> DragHandle.BR
                            start.x in left..right && start.y in top..bottom -> DragHandle.MOVE
                            else -> DragHandle.NONE
                        }
                    },
                    onDragEnd = { activeHandle = DragHandle.NONE },
                    onDragCancel = { activeHandle = DragHandle.NONE },
                ) { change, drag ->
                    change.consume()
                    if (boxSize.width <= 0 || boxSize.height <= 0) return@detectDragGestures
                    val dx = drag.x / boxSize.width.toFloat()
                    val dy = drag.y / boxSize.height.toFloat()
                    val minSize = 0.14f

                    var l = currentCrop.x
                    var t = currentCrop.y
                    var r = currentCrop.x + currentCrop.w
                    var b = currentCrop.y + currentCrop.h

                    when (activeHandle) {
                        DragHandle.MOVE -> {
                            val nx = (l + dx).coerceIn(0f, 1f - currentCrop.w)
                            val ny = (t + dy).coerceIn(0f, 1f - currentCrop.h)
                            l = nx
                            t = ny
                            r = nx + currentCrop.w
                            b = ny + currentCrop.h
                        }
                        DragHandle.TL -> {
                            l = (l + dx).coerceIn(0f, r - minSize)
                            t = (t + dy).coerceIn(0f, b - minSize)
                            if (aspectRatio != null) {
                                val nh = ((r - l) / aspectRatio).coerceIn(minSize, b)
                                t = (b - nh).coerceAtLeast(0f)
                            }
                        }
                        DragHandle.TR -> {
                            r = (r + dx).coerceIn(l + minSize, 1f)
                            t = (t + dy).coerceIn(0f, b - minSize)
                            if (aspectRatio != null) {
                                val nh = ((r - l) / aspectRatio).coerceIn(minSize, b)
                                t = (b - nh).coerceAtLeast(0f)
                            }
                        }
                        DragHandle.BL -> {
                            l = (l + dx).coerceIn(0f, r - minSize)
                            b = (b + dy).coerceIn(t + minSize, 1f)
                            if (aspectRatio != null) {
                                val nh = ((r - l) / aspectRatio).coerceIn(minSize, 1f - t)
                                b = (t + nh).coerceAtMost(1f)
                            }
                        }
                        DragHandle.BR -> {
                            r = (r + dx).coerceIn(l + minSize, 1f)
                            b = (b + dy).coerceIn(t + minSize, 1f)
                            if (aspectRatio != null) {
                                val nh = ((r - l) / aspectRatio).coerceIn(minSize, 1f - t)
                                b = (t + nh).coerceAtMost(1f)
                            }
                        }
                        DragHandle.NONE -> return@detectDragGestures
                    }

                    val updated = CropRect(
                        x = l.coerceIn(0f, 1f - minSize),
                        y = t.coerceIn(0f, 1f - minSize),
                        w = (r - l).coerceIn(minSize, 1f - l),
                        h = (b - t).coerceIn(minSize, 1f - t),
                    )
                    currentCrop = updated
                    onCropChange(updated)
                }
            },
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            val l = currentCrop.x * size.width
            val t = currentCrop.y * size.height
            val w = currentCrop.w * size.width
            val h = currentCrop.h * size.height
            val mask = Color(0x9E0B0B0C)

            drawRect(mask, Offset(0f, 0f), Size(size.width, t))
            drawRect(mask, Offset(0f, t + h), Size(size.width, (size.height - t - h).coerceAtLeast(0f)))
            drawRect(mask, Offset(0f, t), Size(l, h))
            drawRect(mask, Offset(l + w, t), Size((size.width - l - w).coerceAtLeast(0f), h))

            drawRect(
                color = Color(0xFFE6E6E5),
                topLeft = Offset(l, t),
                size = Size(w, h),
                style = Stroke(width = 1.5.dp.toPx()),
            )

            val thirdColor = Color(0x55E6E6E5)
            val stroke1 = 0.75.dp.toPx()
            drawLine(thirdColor, Offset(l + w / 3f, t), Offset(l + w / 3f, t + h), stroke1)
            drawLine(thirdColor, Offset(l + 2f * w / 3f, t), Offset(l + 2f * w / 3f, t + h), stroke1)
            drawLine(thirdColor, Offset(l, t + h / 3f), Offset(l + w, t + h / 3f), stroke1)
            drawLine(thirdColor, Offset(l, t + 2f * h / 3f), Offset(l + w, t + 2f * h / 3f), stroke1)

            val handleR = 6.dp.toPx()
            val corners = listOf(
                Offset(l, t),
                Offset(l + w, t),
                Offset(l, t + h),
                Offset(l + w, t + h),
            )
            corners.forEach { pt ->
                drawCircle(color = Color(0xFFE6E6E5), radius = handleR, center = pt)
                drawCircle(color = Color(0xFF0B0B0C), radius = handleR * 0.45f, center = pt)
            }
        }
    }
}
