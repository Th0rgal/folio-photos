package md.th0rgal.foliophotos.ui.components

import android.content.Context
import android.content.ContextWrapper
import android.graphics.SurfaceTexture
import android.net.Uri
import android.view.Surface
import android.view.TextureView
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.ExoPlayer
import coil.compose.AsyncImage
import coil.request.ImageRequest
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.delay
import md.th0rgal.foliophotos.data.PhotoAsset
import md.th0rgal.foliophotos.ui.theme.folioMonoStyle
import md.th0rgal.foliophotos.ui.theme.orbPressClickable
import kotlin.math.roundToInt

private tailrec fun Context.findLifecycleOwner(): LifecycleOwner? = when (this) {
    is LifecycleOwner -> this
    is ContextWrapper -> baseContext.findLifecycleOwner()
    else -> null
}

@Stable
class FolioVideoController internal constructor(
    internal val player: ExoPlayer,
    fallbackDurationMs: Long,
    initialWidth: Int,
    initialHeight: Int,
) {
    var isPlaying by mutableStateOf(false)
        internal set
    var isBuffering by mutableStateOf(false)
        internal set
    var hasRenderedFirstFrame by mutableStateOf(false)
        internal set
    var isMuted by mutableStateOf(false)
        internal set
    var positionMs by mutableLongStateOf(0L)
        internal set
    var durationMs by mutableLongStateOf(fallbackDurationMs.coerceAtLeast(0L))
        internal set
    var videoWidth by mutableIntStateOf(initialWidth.coerceAtLeast(0))
        internal set
    var videoHeight by mutableIntStateOf(initialHeight.coerceAtLeast(0))
        internal set

    fun togglePlayPause() {
        if (player.isPlaying) {
            player.pause()
        } else {
            if (player.playbackState == Player.STATE_IDLE) {
                player.prepare()
            }
            if (player.playbackState == Player.STATE_ENDED ||
                (durationMs > 0L && player.currentPosition >= durationMs - 150L)
            ) {
                player.seekTo(0L)
            }
            player.play()
        }
    }

    fun pause() {
        if (player.isPlaying) {
            player.pause()
        }
    }

    fun toggleMute() {
        val next = !isMuted
        isMuted = next
        player.volume = if (next) 0f else 1f
    }

    fun seekToFraction(fraction: Float) {
        val dur = durationMs.takeIf { it > 0L } ?: player.duration.takeIf { it > 0L } ?: return
        val target = (dur.toDouble() * fraction.coerceIn(0f, 1f).toDouble()).toLong().coerceIn(0L, dur)
        positionMs = target
        if (player.playbackState == Player.STATE_IDLE) {
            player.prepare()
        }
        player.seekTo(target)
    }
}

@Composable
fun rememberFolioVideoController(
    asset: PhotoAsset,
    playbackUri: Uri,
    isActivePage: Boolean,
): FolioVideoController {
    val context = LocalContext.current
    val controller = remember(asset.sha256, playbackUri) {
        val exo = ExoPlayer.Builder(context.applicationContext).build().apply {
            repeatMode = Player.REPEAT_MODE_OFF
            videoScalingMode = C.VIDEO_SCALING_MODE_SCALE_TO_FIT
            setMediaItem(MediaItem.fromUri(playbackUri))
            playWhenReady = false
        }
        FolioVideoController(
            player = exo,
            fallbackDurationMs = asset.durationMs,
            initialWidth = asset.width,
            initialHeight = asset.height,
        )
    }

    DisposableEffect(controller) {
        val player = controller.player
        val listener = object : Player.Listener {
            override fun onIsPlayingChanged(playing: Boolean) {
                controller.isPlaying = playing
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                controller.isBuffering = playbackState == Player.STATE_BUFFERING
                val d = player.duration
                if (d > 0L && d != C.TIME_UNSET) {
                    controller.durationMs = d
                }
                if (playbackState == Player.STATE_ENDED) {
                    controller.isPlaying = false
                    controller.positionMs = controller.durationMs
                }
            }

            override fun onRenderedFirstFrame() {
                controller.hasRenderedFirstFrame = true
            }

            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width > 0 && videoSize.height > 0) {
                    controller.videoWidth = videoSize.width
                    controller.videoHeight = videoSize.height
                }
            }
        }
        player.addListener(listener)

        val lifecycle = context.findLifecycleOwner()?.lifecycle
        val lifecycleObserver = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE || event == Lifecycle.Event.ON_STOP) {
                player.pause()
            }
        }
        lifecycle?.addObserver(lifecycleObserver)

        onDispose {
            lifecycle?.removeObserver(lifecycleObserver)
            player.removeListener(listener)
            player.release()
        }
    }

    // Pause immediately when user swipes to another page in HorizontalPager
    LaunchedEffect(controller, isActivePage) {
        if (!isActivePage) {
            controller.pause()
        } else if (controller.player.playbackState == Player.STATE_IDLE) {
            controller.player.prepare()
        }
    }

    // Smooth 20 Hz transport clock polling only while active & playing
    LaunchedEffect(controller, controller.isPlaying, isActivePage) {
        while (isActivePage && controller.isPlaying) {
            val pos = controller.player.currentPosition.coerceAtLeast(0L)
            controller.positionMs = pos
            val dur = controller.player.duration
            if (dur > 0L && dur != C.TIME_UNSET) {
                controller.durationMs = dur
            }
            delay(50L)
        }
    }

    return controller
}

/**
 * Full-bleed Darkroom video stage using `TextureView` so video frames participate seamlessly
 * in `HorizontalPager` swipe clipping, vertical drag-to-dismiss transforms, and `Haze` blur,
 * backed by a zero-flash poster `AsyncImage` until the first hardware frame renders.
 */
@Composable
fun FolioVideoStage(
    asset: PhotoAsset,
    posterRequest: ImageRequest,
    controller: FolioVideoController,
    chromeVisible: Boolean,
    hazeState: HazeState?,
    modifier: Modifier = Modifier,
) {
    BoxWithConstraints(
        modifier = modifier.fillMaxSize(),
        contentAlignment = Alignment.Center,
    ) {
        val vw = controller.videoWidth.takeIf { it > 0 } ?: asset.width.takeIf { it > 0 } ?: 16
        val vh = controller.videoHeight.takeIf { it > 0 } ?: asset.height.takeIf { it > 0 } ?: 9
        val videoAspect = vw.toFloat() / vh.toFloat().coerceAtLeast(1f)
        val boxW = maxWidth
        val boxH = maxHeight
        val boxAspect = if (boxH.value > 0f) boxW.value / boxH.value else videoAspect

        val (fitW, fitH) = if (videoAspect >= boxAspect) {
            boxW to (boxW / videoAspect)
        } else {
            (boxH * videoAspect) to boxH
        }

        // Crisp cached poster frame underneath (stays visible until first video frame renders)
        AsyncImage(
            model = posterRequest,
            contentDescription = asset.filename,
            contentScale = ContentScale.Fit,
            modifier = Modifier
                .fillMaxSize()
                .alpha(if (controller.hasRenderedFirstFrame) 0f else 1f),
        )

        // Aspect-fitted TextureView bound cleanly to ExoPlayer Surface
        AndroidView(
            factory = { ctx ->
                TextureView(ctx).apply {
                    isOpaque = false
                    surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                        private var boundSurface: Surface? = null

                        override fun onSurfaceTextureAvailable(st: SurfaceTexture, width: Int, height: Int) {
                            boundSurface?.release()
                            val surface = Surface(st)
                            boundSurface = surface
                            controller.player.setVideoSurface(surface)
                        }

                        override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, width: Int, height: Int) = Unit

                        override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
                            controller.player.clearVideoSurface(boundSurface)
                            boundSurface?.release()
                            boundSurface = null
                            return true
                        }

                        override fun onSurfaceTextureUpdated(st: SurfaceTexture) = Unit
                    }
                }
            },
            update = { view ->
                val st = view.surfaceTexture
                if (st != null && !controller.hasRenderedFirstFrame) {
                    // Ensure surface stays attached after recomposition
                    view.alpha = if (controller.hasRenderedFirstFrame || controller.isPlaying) 1f else 0.01f
                } else {
                    view.alpha = 1f
                }
            },
            onRelease = {
                controller.player.clearVideoSurface()
            },
            modifier = Modifier
                .width(fitW)
                .height(fitH),
        )

        // Center frosted Play / Buffering indicator when paused or buffering
        AnimatedVisibility(
            visible = (!controller.isPlaying && chromeVisible) || (controller.isBuffering && controller.isPlaying),
            enter = fadeIn(tween(150)),
            exit = fadeOut(tween(130)),
        ) {
            if (controller.isBuffering && controller.isPlaying) {
                FrostedGlassPill(
                    hazeState = hazeState,
                    cornerRadius = 999.dp,
                    modifier = Modifier.size(56.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator(
                        color = Color(0xFFF4F4F5),
                        strokeWidth = 2.dp,
                        modifier = Modifier.size(22.dp),
                    )
                }
            } else {
                FrostedCircleButton(
                    hazeState = hazeState,
                    icon = Icons.Rounded.PlayArrow,
                    contentDescription = "Play video",
                    size = 58.dp,
                    iconSize = 30.dp,
                    tint = Color(0xFFF4F4F5),
                    onClick = { controller.togglePlayPause() },
                )
            }
        }
    }
}

/**
 * Monolith Darkroom frosted-glass video transport bar:
 * Play/Pause · Interactive scrub track · Lilex `tnum` `pos / duration` · Mute/Unmute.
 */
@Composable
fun FolioVideoTransportBar(
    controller: FolioVideoController,
    hazeState: HazeState?,
    modifier: Modifier = Modifier,
    compact: Boolean = false,
) {
    val density = LocalDensity.current
    var trackWidthPx by remember { mutableFloatStateOf(1f) }
    var isScrubbing by remember { mutableStateOf(false) }
    var scrubFraction by remember { mutableFloatStateOf(0f) }

    val duration = controller.durationMs.coerceAtLeast(1L)
    val liveFraction = (controller.positionMs.toFloat() / duration.toFloat()).coerceIn(0f, 1f)
    val shownFraction = if (isScrubbing) scrubFraction else liveFraction
    val shownPosMs = if (isScrubbing) (duration.toFloat() * scrubFraction).toLong() else controller.positionMs

    FrostedGlassPill(
        hazeState = hazeState,
        cornerRadius = 999.dp,
        darkGlass = true,
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(
                    horizontal = if (compact) 10.dp else 13.dp,
                    vertical = if (compact) 7.dp else 9.dp,
                ),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 10.dp),
        ) {
            Icon(
                imageVector = if (controller.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                contentDescription = if (controller.isPlaying) "Pause" else "Play",
                tint = Color(0xFFF4F4F5),
                modifier = Modifier
                    .size(if (compact) 18.dp else 20.dp)
                    .orbPressClickable { controller.togglePlayPause() },
            )

            // Sleek Darkroom scrub bar with tap + drag seeking
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(22.dp)
                    .onSizeChanged { trackWidthPx = it.width.toFloat().coerceAtLeast(1f) }
                    .pointerInput(controller) {
                        detectTapGestures { offset ->
                            val frac = (offset.x / trackWidthPx).coerceIn(0f, 1f)
                            controller.seekToFraction(frac)
                        }
                    }
                    .pointerInput(controller) {
                        detectHorizontalDragGestures(
                            onDragStart = { start ->
                                isScrubbing = true
                                scrubFraction = (start.x / trackWidthPx).coerceIn(0f, 1f)
                            },
                            onHorizontalDrag = { change, _ ->
                                change.consume()
                                scrubFraction = (change.position.x / trackWidthPx).coerceIn(0f, 1f)
                            },
                            onDragEnd = {
                                controller.seekToFraction(scrubFraction)
                                isScrubbing = false
                            },
                            onDragCancel = {
                                isScrubbing = false
                            },
                        )
                    },
                contentAlignment = Alignment.CenterStart,
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(3.5.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(Color(0xFFEAE5DC).copy(alpha = 0.22f)),
                )
                Box(
                    modifier = Modifier
                        .fillMaxWidth(shownFraction.coerceIn(0.001f, 1f))
                        .height(3.5.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(Color(0xFF86AEE4)),
                )
                val knobSize = if (isScrubbing) 12.dp else 10.dp
                val knobPx = with(density) { knobSize.toPx() }
                val knobOffsetX = ((trackWidthPx - knobPx).coerceAtLeast(0f) * shownFraction).roundToInt()
                Box(
                    modifier = Modifier
                        .offset { IntOffset(knobOffsetX, 0) }
                        .size(knobSize)
                        .clip(CircleShape)
                        .background(Color(0xFFF4F4F5)),
                )
            }

            Text(
                text = if (compact) {
                    PhotoAsset.formatDurationClock(shownPosMs)
                } else {
                    "${PhotoAsset.formatDurationClock(shownPosMs)} / ${PhotoAsset.formatDurationClock(controller.durationMs)}"
                },
                style = folioMonoStyle(
                    size = if (compact) 9.5.sp else 10.5.sp,
                    weight = FontWeight.Medium,
                    color = Color(0xFFD2CBC0),
                ),
                maxLines = 1,
            )

            Icon(
                imageVector = if (controller.isMuted) Icons.AutoMirrored.Rounded.VolumeOff else Icons.AutoMirrored.Rounded.VolumeUp,
                contentDescription = if (controller.isMuted) "Unmute" else "Mute",
                tint = if (controller.isMuted) Color(0xFFD2CBC0).copy(alpha = 0.70f) else Color(0xFFF4F4F5),
                modifier = Modifier
                    .size(if (compact) 16.dp else 18.dp)
                    .orbPressClickable { controller.toggleMute() },
            )
        }
    }
}
