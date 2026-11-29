package md.th0rgal.foliophotos.ui.screens

import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.Label
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Crop
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Rotate90DegreesCw
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.StarOutline
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import kotlinx.coroutines.launch
import md.th0rgal.foliophotos.data.CropRect
import md.th0rgal.foliophotos.data.FolioRepository
import md.th0rgal.foliophotos.data.PhotoAsset
import md.th0rgal.foliophotos.ui.components.formatBytes
import md.th0rgal.foliophotos.ui.components.formatCaptureDate
import md.th0rgal.foliophotos.ui.components.formatExifLine
import md.th0rgal.foliophotos.ui.theme.FolioBodySans
import md.th0rgal.foliophotos.ui.theme.FolioDisplaySerif
import md.th0rgal.foliophotos.ui.theme.FolioThemeTokens
import md.th0rgal.foliophotos.ui.theme.ObsidianDarkColors
import md.th0rgal.foliophotos.ui.theme.folioMonoStyle
import md.th0rgal.foliophotos.ui.theme.orbPressClickable
import kotlin.math.abs

private enum class CropAspect(val label: String, val ratio: Float?) {
    FREE("Free", null),
    THREE_TWO("3:2", 1.5f),
    FOUR_FIVE("4:5", 0.8f),
    SQUARE("1:1", 1f),
}

private enum class DragHandle { NONE, TL, TR, BL, BR, MOVE }

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun ViewerScreen(
    repo: FolioRepository,
    asset: PhotoAsset,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val dark = ObsidianDarkColors
    val themeColors = FolioThemeTokens.colors

    var chromeVisible by remember { mutableStateOf(true) }
    var scale by remember(asset.sha256) { mutableFloatStateOf(1f) }
    var offset by remember(asset.sha256) { mutableStateOf(Offset.Zero) }
    var containerSize by remember { mutableStateOf(IntSize.Zero) }

    var cropMode by remember(asset.sha256) { mutableStateOf(false) }
    var draftRotate by remember(asset.sha256, asset.rotateCw) { mutableIntStateOf(asset.rotateCw) }
    var draftCrop by remember(asset.sha256, asset.crop) {
        mutableStateOf(asset.crop ?: CropRect(0.08f, 0.08f, 0.84f, 0.84f))
    }
    var selectedAspect by remember { mutableStateOf(CropAspect.FREE) }

    var showTagsSheet by remember { mutableStateOf(false) }
    var showInfoSheet by remember { mutableStateOf(false) }
    var isSharing by remember { mutableStateOf(false) }

    val imageModel = remember(asset.sha256, asset.pinnedLocalPath, asset.editSignature, cropMode) {
        if (cropMode) {
            // In crop mode prefer uncropped Tier-1 or original if cached so full frame is visible
            val t1 = repo.vaultManager.tier1File(asset.sha256)
            if (t1.exists()) t1 else repo.resolveViewerModel(asset)
        } else {
            repo.resolveViewerModel(asset)
        }
    }
    val alreadyBaked = remember(asset.sha256, imageModel) {
        repo.isViewerModelAlreadyEdited(asset, imageModel)
    }

    LaunchedEffect(cropMode) {
        if (cropMode) {
            scale = 1f
            offset = Offset.Zero
            chromeVisible = true
        }
    }

    BackHandler {
        when {
            cropMode -> cropMode = false
            showTagsSheet -> showTagsSheet = false
            showInfoSheet -> showInfoSheet = false
            else -> onClose()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(dark.darkroom)
            .onSizeChanged { containerSize = it },
    ) {
        // Darkroom Photo Canvas
        Box(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(asset.sha256, cropMode) {
                    if (cropMode) return@pointerInput
                    detectTapGestures(
                        onTap = { chromeVisible = !chromeVisible },
                        onDoubleTap = {
                            if (scale > 1.05f) {
                                scale = 1f
                                offset = Offset.Zero
                            } else {
                                scale = 2.5f
                            }
                        },
                    )
                }
                .pointerInput(asset.sha256, cropMode) {
                    if (cropMode) return@pointerInput
                    detectTransformGestures { _, pan, zoom, _ ->
                        val nextScale = (scale * zoom).coerceIn(1f, 5f)
                        scale = nextScale
                        if (nextScale <= 1.01f) {
                            offset = Offset.Zero
                        } else {
                            val maxX = (containerSize.width * (nextScale - 1f)) / 2f
                            val maxY = (containerSize.height * (nextScale - 1f)) / 2f
                            offset = Offset(
                                x = (offset.x + pan.x).coerceIn(-maxX, maxX),
                                y = (offset.y + pan.y).coerceIn(-maxY, maxY),
                            )
                        }
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            val visualRotation = if (alreadyBaked && !cropMode) 0f else draftRotate.toFloat()
            AsyncImage(
                model = ImageRequest.Builder(context)
                    .data(imageModel)
                    .crossfade(160)
                    .build(),
                contentDescription = asset.filename,
                contentScale = ContentScale.Fit,
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        scaleX = scale
                        scaleY = scale
                        translationX = offset.x
                        translationY = offset.y
                        rotationZ = visualRotation
                    },
            )
        }

        // Interactive Crop Overlay
        if (cropMode) {
            InteractiveCropOverlay(
                crop = draftCrop,
                aspectRatio = selectedAspect.ratio,
                onCropChange = { draftCrop = it },
                modifier = Modifier
                    .fillMaxSize()
                    .padding(top = 88.dp, bottom = 148.dp, start = 20.dp, end = 20.dp),
            )
        }

        // Top Bar (Back, filename/date, Star, Share)
        AnimatedVisibility(
            visible = chromeVisible || cropMode,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.TopCenter),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(dark.darkroom.copy(alpha = 0.78f))
                    .statusBarsPadding()
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.weight(1f),
                ) {
                    DarkroomIconButton(
                        icon = if (cropMode) Icons.Rounded.Close else Icons.AutoMirrored.Rounded.ArrowBack,
                        contentDescription = "Back",
                        tint = dark.ink,
                        onClick = { if (cropMode) cropMode = false else onClose() },
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = if (cropMode) "Crop & Frame" else asset.filename,
                            fontFamily = FolioBodySans,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Medium,
                            color = dark.ink,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = if (cropMode) {
                                "Non-destructive CRDT edit · ${draftRotate}°"
                            } else {
                                formatCaptureDate(asset.capturedAt)
                            },
                            style = folioMonoStyle(size = 10.sp, color = dark.muted),
                            maxLines = 1,
                        )
                    }
                }

                if (!cropMode) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        DarkroomIconButton(
                            icon = if (asset.favorite) Icons.Rounded.Star else Icons.Rounded.StarOutline,
                            contentDescription = "Favorite",
                            tint = if (asset.favorite) dark.amber else dark.ink,
                            onClick = { repo.toggleFavorite(asset.sha256) },
                        )
                        DarkroomIconButton(
                            icon = Icons.Rounded.Share,
                            contentDescription = "Share",
                            tint = if (isSharing) dark.blue else dark.ink,
                            onClick = {
                                if (!isSharing) {
                                    isSharing = true
                                    scope.launch {
                                        val uri = repo.prepareShareUri(asset)
                                        isSharing = false
                                        if (uri != null) {
                                            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                                type = "image/jpeg"
                                                putExtra(Intent.EXTRA_STREAM, uri)
                                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                            }
                                            context.startActivity(Intent.createChooser(sendIntent, "Share photo"))
                                        }
                                    }
                                }
                            },
                        )
                    }
                }
            }
        }

        // Bottom Controls: Crop bar OR Darkroom action bar
        AnimatedVisibility(
            visible = chromeVisible || cropMode,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.BottomCenter),
        ) {
            if (cropMode) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(dark.darkroom.copy(alpha = 0.88f))
                        .navigationBarsPadding()
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        CropAspect.entries.forEach { aspect ->
                            val selected = selectedAspect == aspect
                            Text(
                                text = aspect.label,
                                style = folioMonoStyle(
                                    size = 11.sp,
                                    weight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                    color = if (selected) dark.darkroom else dark.ink,
                                ),
                                modifier = Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(if (selected) dark.ink else dark.surface)
                                    .border(1.dp, if (selected) dark.ink else dark.hairline, RoundedCornerShape(999.dp))
                                    .orbPressClickable {
                                        selectedAspect = aspect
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
                                    .padding(horizontal = 14.dp, vertical = 6.dp),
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
                            fontSize = 13.5.sp,
                            color = dark.danger,
                            modifier = Modifier
                                .clip(RoundedCornerShape(10.dp))
                                .background(dark.surface)
                                .border(1.dp, dark.hairline, RoundedCornerShape(10.dp))
                                .orbPressClickable {
                                    draftRotate = 0
                                    draftCrop = CropRect(0f, 0f, 1f, 1f)
                                    selectedAspect = CropAspect.FREE
                                    repo.setEdit(asset.sha256, 0, null)
                                    cropMode = false
                                }
                                .padding(horizontal = 14.dp, vertical = 9.dp),
                        )

                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(
                                text = "Rotate 90°",
                                fontFamily = FolioBodySans,
                                fontSize = 13.5.sp,
                                color = dark.ink,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(dark.surface)
                                    .border(1.dp, dark.hairline, RoundedCornerShape(10.dp))
                                    .orbPressClickable {
                                        draftRotate = (draftRotate + 90) % 360
                                    }
                                    .padding(horizontal = 14.dp, vertical = 9.dp),
                            )

                            Text(
                                text = "Save",
                                fontFamily = FolioBodySans,
                                fontSize = 13.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = dark.darkroom,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(dark.ink)
                                    .orbPressClickable {
                                        repo.setEdit(asset.sha256, draftRotate, draftCrop.clamped())
                                        cropMode = false
                                    }
                                    .padding(horizontal = 18.dp, vertical = 9.dp),
                            )
                        }
                    }
                }
            } else {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(dark.darkroom.copy(alpha = 0.80f))
                        .navigationBarsPadding()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val exifSummary = remember(asset) { formatExifLine(asset) }
                    if (exifSummary.isNotBlank() || !asset.recipeFilm.isNullOrBlank()) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = exifSummary.ifBlank { asset.cameraModel.orEmpty() },
                                style = folioMonoStyle(size = 10.5.sp, color = dark.secondary),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            asset.recipeFilm?.let { film ->
                                Spacer(modifier = Modifier.width(8.dp))
                                Text(
                                    text = film,
                                    style = folioMonoStyle(size = 10.sp, weight = FontWeight.Medium, color = dark.amber),
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(6.dp))
                                        .background(dark.surface)
                                        .border(1.dp, dark.hairline, RoundedCornerShape(6.dp))
                                        .padding(horizontal = 7.dp, vertical = 2.dp),
                                )
                            }
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceEvenly,
                    ) {
                        DarkroomActionItem(
                            icon = if (asset.favorite) Icons.Rounded.Star else Icons.Rounded.StarOutline,
                            label = if (asset.favorite) "Starred" else "Favorite",
                            tint = if (asset.favorite) dark.amber else dark.ink,
                            onClick = { repo.toggleFavorite(asset.sha256) },
                        )
                        DarkroomActionItem(
                            icon = Icons.AutoMirrored.Rounded.Label,
                            label = if (asset.tags.isEmpty()) "Tags" else "Tags (${asset.tags.size})",
                            tint = if (asset.tags.isNotEmpty()) dark.blue else dark.ink,
                            onClick = { showTagsSheet = true },
                        )
                        DarkroomActionItem(
                            icon = Icons.Rounded.Rotate90DegreesCw,
                            label = "Rotate 90°",
                            tint = dark.ink,
                            onClick = {
                                val nextRot = (asset.rotateCw + 90) % 360
                                draftRotate = nextRot
                                repo.setEdit(asset.sha256, nextRot, asset.crop)
                            },
                        )
                        DarkroomActionItem(
                            icon = Icons.Rounded.Crop,
                            label = "Crop",
                            tint = if (asset.crop != null) dark.blue else dark.ink,
                            onClick = {
                                draftRotate = asset.rotateCw
                                draftCrop = asset.crop ?: CropRect(0.08f, 0.08f, 0.84f, 0.84f)
                                cropMode = true
                            },
                        )
                        DarkroomActionItem(
                            icon = Icons.Rounded.Info,
                            label = "EXIF & B2",
                            tint = dark.ink,
                            onClick = { showInfoSheet = true },
                        )
                    }
                }
            }
        }
    }

    // Tags Chip Editor Sheet
    if (showTagsSheet) {
        ModalBottomSheet(
            onDismissRequest = { showTagsSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = themeColors.surface,
            contentColor = themeColors.ink,
        ) {
            TagsEditorSheetContent(
                asset = asset,
                onAddTag = { tag -> repo.addTag(asset.sha256, tag) },
                onRemoveTag = { tag -> repo.removeTag(asset.sha256, tag) },
            )
        }
    }

    // EXIF + Fujifilm Recipe + B2 Provenance Sheet
    if (showInfoSheet) {
        ModalBottomSheet(
            onDismissRequest = { showInfoSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = themeColors.surface,
            contentColor = themeColors.ink,
        ) {
            ExifAndProvenanceSheetContent(
                asset = asset,
                onTogglePinOriginal = { pin -> repo.setPinOriginal(asset.sha256, pin) },
            )
        }
    }
}

@Composable
private fun DarkroomIconButton(
    icon: ImageVector,
    contentDescription: String,
    tint: Color,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .size(36.dp)
            .clip(CircleShape)
            .background(Color(0xB81A1918))
            .border(1.dp, Color(0xFF2E2D2B), CircleShape)
            .orbPressClickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = tint,
            modifier = Modifier.size(18.dp),
        )
    }
}

@Composable
private fun DarkroomActionItem(
    icon: ImageVector,
    label: String,
    tint: Color,
    onClick: () -> Unit,
) {
    Column(
        modifier = Modifier
            .clip(RoundedCornerShape(10.dp))
            .orbPressClickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = tint,
            modifier = Modifier.size(20.dp),
        )
        Text(
            text = label,
            fontFamily = FolioBodySans,
            fontSize = 11.sp,
            color = tint,
        )
    }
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

            // Outer darkened mask
            drawRect(mask, Offset(0f, 0f), Size(size.width, t))
            drawRect(mask, Offset(0f, t + h), Size(size.width, (size.height - t - h).coerceAtLeast(0f)))
            drawRect(mask, Offset(0f, t), Size(l, h))
            drawRect(mask, Offset(l + w, t), Size((size.width - l - w).coerceAtLeast(0f), h))

            // Crop frame hairline
            drawRect(
                color = Color(0xFFE6E6E5),
                topLeft = Offset(l, t),
                size = Size(w, h),
                style = Stroke(width = 1.5.dp.toPx()),
            )

            // Rule of thirds lines
            val thirdColor = Color(0x55E6E6E5)
            val stroke1 = 0.75.dp.toPx()
            drawLine(thirdColor, Offset(l + w / 3f, t), Offset(l + w / 3f, t + h), stroke1)
            drawLine(thirdColor, Offset(l + 2f * w / 3f, t), Offset(l + 2f * w / 3f, t + h), stroke1)
            drawLine(thirdColor, Offset(l, t + h / 3f), Offset(l + w, t + h / 3f), stroke1)
            drawLine(thirdColor, Offset(l, t + 2f * h / 3f), Offset(l + w, t + 2f * h / 3f), stroke1)

            // Corner handles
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

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TagsEditorSheetContent(
    asset: PhotoAsset,
    onAddTag: (String) -> Unit,
    onRemoveTag: (String) -> Unit,
) {
    val c = FolioThemeTokens.colors
    var draft by remember { mutableStateOf("") }
    val suggestions = remember { listOf("travel", "street", "portrait", "fuji", "architecture", "family", "print") }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 20.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = "Tags",
            fontFamily = FolioDisplaySerif,
            fontSize = 24.sp,
            color = c.ink,
        )

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(c.elevated)
                .border(1.dp, c.hairline, RoundedCornerShape(12.dp))
                .padding(horizontal = 12.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(modifier = Modifier.weight(1f)) {
                if (draft.isEmpty()) {
                    Text(
                        text = "Add #tag (CRDT synced)…",
                        fontFamily = FolioBodySans,
                        fontSize = 13.5.sp,
                        color = c.muted,
                    )
                }
                BasicTextField(
                    value = draft,
                    onValueChange = { draft = it },
                    singleLine = true,
                    textStyle = TextStyle(
                        fontFamily = FolioBodySans,
                        fontSize = 14.sp,
                        color = c.ink,
                    ),
                    cursorBrush = SolidColor(c.ink),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .background(c.ink)
                    .orbPressClickable {
                        if (draft.isNotBlank()) {
                            onAddTag(draft)
                            draft = ""
                        }
                    }
                    .padding(horizontal = 10.dp, vertical = 6.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.Add,
                    contentDescription = "Add tag",
                    tint = c.canvas,
                    modifier = Modifier.size(16.dp),
                )
            }
        }

        if (asset.tags.isEmpty()) {
            Text(
                text = "No tags yet on ${asset.filename}",
                fontFamily = FolioBodySans,
                fontSize = 13.sp,
                color = c.muted,
            )
        } else {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                asset.tags.forEach { tag ->
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(c.elevated)
                            .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                            .orbPressClickable { onRemoveTag(tag) }
                            .padding(horizontal = 11.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = "#$tag",
                            style = folioMonoStyle(size = 11.sp, color = c.ink),
                        )
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "Remove $tag",
                            tint = c.muted,
                            modifier = Modifier.size(13.dp),
                        )
                    }
                }
            }
        }

        Text(
            text = "QUICK ADD",
            style = folioMonoStyle(size = 10.sp, color = c.muted, letterSpacing = 1.sp),
        )
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            suggestions.filter { it !in asset.tags }.forEach { sug ->
                Text(
                    text = "+ #$sug",
                    style = folioMonoStyle(size = 10.5.sp, color = c.secondary),
                    modifier = Modifier
                        .clip(RoundedCornerShape(999.dp))
                        .background(c.canvas)
                        .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                        .orbPressClickable { onAddTag(sug) }
                        .padding(horizontal = 10.dp, vertical = 5.dp),
                )
            }
        }
        Spacer(modifier = Modifier.height(10.dp))
    }
}

@Composable
private fun ExifAndProvenanceSheetContent(
    asset: PhotoAsset,
    onTogglePinOriginal: (Boolean) -> Unit,
) {
    val c = FolioThemeTokens.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(horizontal = 20.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = asset.filename,
            fontFamily = FolioDisplaySerif,
            fontSize = 24.sp,
            color = c.ink,
        )

        // Camera & EXIF section
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(c.elevated)
                .border(1.dp, c.hairline, RoundedCornerShape(12.dp))
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = "EXIF METADATA",
                style = folioMonoStyle(size = 10.sp, weight = FontWeight.Medium, color = c.muted, letterSpacing = 1.sp),
            )
            MetadataRow("Captured", formatCaptureDate(asset.capturedAt))
            MetadataRow("Camera", listOfNotNull(asset.cameraMake, asset.cameraModel).joinToString(" ").ifBlank { asset.source.label })
            val exifLine = formatExifLine(asset)
            if (exifLine.isNotBlank()) MetadataRow("Exposure", exifLine)
            if (asset.width > 0 && asset.height > 0) {
                MetadataRow("Resolution", "${asset.width} × ${asset.height} px")
            }
            MetadataRow("File Size", formatBytes(asset.sizeBytes))
            if (asset.rotateCw != 0 || asset.crop != null) {
                MetadataRow("CRDT Edits", "Rotate ${asset.rotateCw}° · Crop ${if (asset.crop != null) "Active" else "None"}")
            }
        }

        // Fujifilm Recipe card if present
        if (!asset.recipeFilm.isNullOrBlank() || asset.recipe != null) {
            val r = asset.recipe
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(c.elevated)
                    .border(1.dp, c.hairline, RoundedCornerShape(12.dp))
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = "FUJIFILM RECIPE",
                    style = folioMonoStyle(size = 10.sp, weight = FontWeight.Medium, color = c.amber, letterSpacing = 1.sp),
                )
                MetadataRow("Film Simulation", r?.film ?: asset.recipeFilm.orEmpty())
                r?.dynamicRange?.let { MetadataRow("Dynamic Range", it) }
                if (r?.highlightTone != null || r?.shadowTone != null) {
                    MetadataRow("Tone Curve", "H ${r.highlightTone ?: 0}  /  S ${r.shadowTone ?: 0}")
                }
                r?.color?.let { MetadataRow("Color", it.toString()) }
                r?.sharpness?.let { MetadataRow("Sharpness", it.toString()) }
                r?.grainEffect?.let { MetadataRow("Grain Effect", it) }
            }
        }

        // Backblaze B2 Provenance & Offline Pinning
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(c.elevated)
                .border(1.dp, c.hairline, RoundedCornerShape(12.dp))
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = "BACKBLAZE B2 PROVENANCE & VAULT",
                style = folioMonoStyle(size = 10.sp, weight = FontWeight.Medium, color = c.green, letterSpacing = 1.sp),
            )
            MetadataRow("Source", asset.source.label)
            MetadataRow("B2 Archive", if (asset.archivedB2) "Verified in B2" else "Pending upload")
            if (asset.b2OriginalKey.isNotBlank()) {
                MetadataRow("B2 Key", asset.b2OriginalKey)
            }
            MetadataRow("SHA-256", asset.sha256.take(20) + "…")
            MetadataRow(
                "Offline Vault",
                when {
                    asset.isPinnedOffline && asset.pinnedTier == "t2" -> "Pinned Tier-2 Original"
                    asset.isPinnedOffline -> "Pinned Tier-1 (2048px)"
                    asset.favorite -> "Queued for offline pin"
                    else -> "Not pinned"
                },
            )

            HorizontalDivider(color = c.hairline, thickness = 1.dp, modifier = Modifier.padding(vertical = 4.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Pin Original (Tier-2)",
                        fontFamily = FolioBodySans,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Medium,
                        color = c.ink,
                    )
                    Text(
                        text = "Keep full-resolution original file offline on this phone",
                        fontFamily = FolioBodySans,
                        fontSize = 12.sp,
                        color = c.muted,
                    )
                }
                Switch(
                    checked = asset.pinOriginal,
                    onCheckedChange = onTogglePinOriginal,
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = c.canvas,
                        checkedTrackColor = c.green,
                        uncheckedThumbColor = c.muted,
                        uncheckedTrackColor = c.surface,
                        uncheckedBorderColor = c.hairline,
                    ),
                )
            }
        }
        Spacer(modifier = Modifier.height(10.dp))
    }
}

@Composable
private fun MetadataRow(label: String, value: String) {
    val c = FolioThemeTokens.colors
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.Top,
    ) {
        Text(
            text = label,
            fontFamily = FolioBodySans,
            fontSize = 12.sp,
            color = c.muted,
        )
        Spacer(modifier = Modifier.width(12.dp))
        Text(
            text = value,
            style = folioMonoStyle(size = 11.5.sp, color = c.ink),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
