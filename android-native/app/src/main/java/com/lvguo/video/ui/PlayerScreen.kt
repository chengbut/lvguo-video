package com.lvguo.video.ui

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.media.AudioManager
import android.media.audiofx.Equalizer
import android.net.TrafficStats
import android.os.Build
import android.util.Rational
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import com.lvguo.video.module.DanmakuItem
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private fun Context.findActivity(): Activity? {
    var c: Context? = this
    while (c is ContextWrapper) { if (c is Activity) return c; c = c.baseContext }
    return null
}

fun formatTime(ms: Long): String {
    if (ms <= 0) return "00:00"
    val s = ms / 1000
    return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s % 3600 / 60, s % 60)
    else "%02d:%02d".format(s / 60, s % 60)
}

/** 退后台进小窗的桥：MainActivity.onUserLeaveHint 调用播放页登记的动作。 */
object PipController {
    @Volatile var enterPip: (() -> Boolean)? = null
}

/** 8 档画面比例：前 5 档为 PlayerView resizeMode，后 3 档固定容器比例。 */
private data class AspectOption(
    val label: String,
    val resizeMode: Int,
    val ratio: Float = 16f / 9f,
)

@OptIn(UnstableApi::class)
private val ASPECT_OPTIONS = listOf(
    AspectOption("适应", AspectRatioFrameLayout.RESIZE_MODE_FIT),
    AspectOption("填充", AspectRatioFrameLayout.RESIZE_MODE_FILL),
    AspectOption("拉伸宽", AspectRatioFrameLayout.RESIZE_MODE_FIXED_WIDTH),
    AspectOption("拉伸高", AspectRatioFrameLayout.RESIZE_MODE_FIXED_HEIGHT),
    AspectOption("放大", AspectRatioFrameLayout.RESIZE_MODE_ZOOM),
    AspectOption("16:9", AspectRatioFrameLayout.RESIZE_MODE_FIT, 16f / 9f),
    AspectOption("4:3", AspectRatioFrameLayout.RESIZE_MODE_FIT, 4f / 3f),
    AspectOption("21:9", AspectRatioFrameLayout.RESIZE_MODE_FIT, 21f / 9f),
)

/**
 * 播放页（Media3 ExoPlayer）：播放/暂停、进度、±10秒、倍速、画质常显与切换、
 * 选集、8 档画面比例、字幕/音轨切换、EQ、定时停止、锁定、手势
 * （双击快进退/长按倍速）、时钟/网速叠加、跳片头片尾、横屏、小窗、
 * 后台播放（退后台进 PiP 或继续出声）。控件玻璃化。
 * variants 为空/不属于当前集时回调 onNeedVariants 让数据层 resolveMedia；
 * chapterVariants 非空（本地/文件源）时切集直达不走模块。
 */
@OptIn(ExperimentalLayoutApi::class, UnstableApi::class)
@Composable
fun PlayerScreen(
    request: PlayRequest,
    defaultSpeed: Float = 1f,
    longPressSpeed: Float = 2f,
    skipIntroSec: Int = 0,
    skipOutroSec: Int = 0,
    backgroundPlay: Boolean = true,
    autoPip: Boolean = true,
    showClock: Boolean = false,
    showSpeedMeter: Boolean = false,
    swipeLevels: Boolean = true,
    danmakuEnabled: Boolean = true,
    danmakuPrefs: DanmakuPrefs = DanmakuPrefs(),
    onLoadDanmaku: (chapterIndex: Int, (List<DanmakuItem>) -> Unit) -> Unit =
        { _, callback -> callback(emptyList()) },
    onBack: () -> Unit = {},
    onChapterChange: (Int) -> Unit = {},
    onNeedVariants: (chapterIndex: Int) -> Unit = {},
    onProgress: (chapterIndex: Int, positionMs: Long, durationMs: Long) -> Unit = { _, _, _ -> },
    onToggleFavorite: () -> Unit = {},
    isFavorite: Boolean = false,
    onDownloadChapter: (Int) -> Unit = {},
    onError: (String) -> Unit = {},
) {
    val context = LocalContext.current
    var chapterIndex by remember(request.drama.id) { mutableIntStateOf(request.chapterIndex) }
    var variantIndex by remember(request.variants) {
        mutableIntStateOf(request.variants.indexOfFirst { it.isDefault }.coerceAtLeast(0))
    }
    var playing by remember { mutableStateOf(false) }
    var buffering by remember { mutableStateOf(true) }
    var positionMs by remember { mutableLongStateOf(request.startPositionMs) }
    var durationMs by remember { mutableLongStateOf(0L) }
    var speed by remember { mutableFloatStateOf(defaultSpeed) }
    var scrubbing by remember { mutableStateOf(false) }
    var scrubValue by remember { mutableFloatStateOf(0f) }
    var errorText by remember { mutableStateOf("") }
    var aspectIndex by remember { mutableIntStateOf(0) }
    var retryTick by remember { mutableIntStateOf(0) }
    var locked by remember { mutableStateOf(false) }
    var sleepMinutes by remember { mutableIntStateOf(0) }
    var trackTick by remember { mutableIntStateOf(0) }
    var showTracks by remember { mutableStateOf(false) }
    var showEq by remember { mutableStateOf(false) }
    var gestureText by remember { mutableStateOf("") }
    var clockText by remember { mutableStateOf("") }
    var netSpeedText by remember { mutableStateOf("") }
    var outroSkippedChapter by remember { mutableIntStateOf(-1) }
    var danmakuItems by remember { mutableStateOf<List<DanmakuItem>>(emptyList()) }

    // 切集/开关变化时加载本集弹幕（模块无弹幕能力时回调空表）
    LaunchedEffect(chapterIndex, danmakuEnabled, danmakuPrefs.words, danmakuPrefs.merge) {
        danmakuItems = emptyList()
        if (danmakuEnabled && request.chapterVariants.isEmpty()) {
            val loadChapter = chapterIndex
            onLoadDanmaku(loadChapter) { items ->
                // 切集后旧一集的弹幕回调不许串到新集
                if (chapterIndex == loadChapter) danmakuItems = items
            }
        }
    }

    // 亮度手势只改本窗口亮度，退出播放页恢复系统亮度
    DisposableEffect(Unit) {
        val activity = context.findActivity()
        val original = activity?.window?.attributes?.screenBrightness ?: -1f
        onDispose {
            activity?.window?.let { window ->
                val attrs = window.attributes
                attrs.screenBrightness = original
                window.attributes = attrs
            }
        }
    }

    val player = remember {
        ExoPlayer.Builder(context).build().apply {
            playWhenReady = true
            setPlaybackParameters(PlaybackParameters(defaultSpeed))
        }
    }

    // EQ：绑 ExoPlayer 的 audioSession（设备不支持时静默无 EQ）
    val equalizer = remember(player) {
        runCatching {
            Equalizer(0, player.audioSessionId).apply { enabled = true }
        }.getOrNull()
    }
    var eqEnabled by remember { mutableStateOf(true) }
    var eqLevels by remember(equalizer) {
        mutableStateOf<List<Int>>(
            if (equalizer == null) {
                emptyList<Int>()
            } else {
                (0 until equalizer.numberOfBands.toInt()).map { band ->
                    equalizer.getBandLevel(band.toShort()).toInt()
                }
            }
        )
    }

    DisposableEffect(player) {
        val listener = object : Player.Listener {
            override fun onIsPlayingChanged(isPlaying: Boolean) { playing = isPlaying }
            override fun onPlaybackStateChanged(state: Int) {
                buffering = state == Player.STATE_BUFFERING
                if (state == Player.STATE_ENDED &&
                    chapterIndex < request.chapters.lastIndex) {
                    chapterIndex += 1; onChapterChange(chapterIndex)
                }
            }
            override fun onTracksChanged(
                tracks: androidx.media3.common.Tracks,
            ) {
                trackTick++
            }
            override fun onPlayerError(error: PlaybackException) {
                buffering = false
                errorText = error.message ?: "播放失败"
                onError(errorText)
            }
        }
        player.addListener(listener)
        onDispose {
            onProgress(chapterIndex, player.currentPosition, player.duration.coerceAtLeast(0))
            player.removeListener(listener)
            runCatching { equalizer?.release() }
            player.release()
        }
    }

    // 后台播放 + 自动小窗：登记 PiP 动作，退后台时 MainActivity 调用
    DisposableEffect(player, backgroundPlay, autoPip) {
        val action: () -> Boolean = {
            val activity = context.findActivity()
            if (backgroundPlay && autoPip && player.isPlaying &&
                activity != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !activity.isInPictureInPictureMode
            ) {
                runCatching {
                    activity.enterPictureInPictureMode(
                        PictureInPictureParams.Builder()
                            .setAspectRatio(Rational(16, 9)).build()
                    )
                }.getOrDefault(false)
            } else {
                false
            }
        }
        PipController.enterPip = action
        onDispose {
            if (PipController.enterPip === action) PipController.enterPip = null
        }
    }
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, player, backgroundPlay, autoPip) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> {
                    val inPip = context.findActivity()
                        ?.isInPictureInPictureMode == true
                    when {
                        inPip -> Unit // 小窗中继续播
                        !backgroundPlay -> player.pause()
                        autoPip -> PipController.enterPip?.invoke()
                        else -> Unit // 后台继续出声
                    }
                }
                Lifecycle.Event.ON_STOP -> {
                    val inPip = context.findActivity()
                        ?.isInPictureInPictureMode == true
                    if (!backgroundPlay && !inPip) player.pause()
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // 变体必须属于当前集：切集后新变体未到之前不许拿上一集的地址串播
    val variant = when {
        request.chapterVariants.isNotEmpty() ->
            request.chapterVariants.getOrNull(chapterIndex)
        request.variantsChapterIndex == chapterIndex ->
            request.variants.getOrNull(variantIndex)
        else -> null
    }
    LaunchedEffect(chapterIndex, variant?.url, retryTick) {
        errorText = ""
        if (variant == null || variant.url.isBlank()) {
            if (request.chapterVariants.isEmpty()) onNeedVariants(chapterIndex)
            return@LaunchedEffect
        }
        val keepPos = if (retryTick > 0 || variantIndex >= 0) positionMs else 0L
        player.setMediaSource(mediaSourceFor(context, variant))
        player.prepare()
        val start = when {
            keepPos > 0 -> keepPos
            chapterIndex == request.chapterIndex && request.startPositionMs > 0 ->
                request.startPositionMs
            skipIntroSec > 0 -> skipIntroSec * 1000L
            else -> 0L
        }
        if (start > 0) player.seekTo(start)
        player.playWhenReady = true
    }
    LaunchedEffect(player) {
        var ticks = 0
        while (true) {
            if (!scrubbing) {
                positionMs = player.currentPosition.coerceAtLeast(0)
                durationMs = player.duration.takeIf { it != C.TIME_UNSET }
                    ?.coerceAtLeast(0) ?: 0L
            }
            if (++ticks % 20 == 0 && positionMs > 0) {
                onProgress(chapterIndex, positionMs, durationMs)
            }
            // 跳片尾：临近结尾自动下一集（每集只跳一次）
            if (skipOutroSec > 0 && durationMs > skipOutroSec * 1000L &&
                positionMs >= durationMs - skipOutroSec * 1000L &&
                chapterIndex < request.chapters.lastIndex &&
                outroSkippedChapter != chapterIndex
            ) {
                outroSkippedChapter = chapterIndex
                chapterIndex += 1
                positionMs = 0
                onChapterChange(chapterIndex)
            }
            delay(500)
        }
    }
    LaunchedEffect(speed) { player.setPlaybackParameters(PlaybackParameters(speed)) }

    // 定时停止
    LaunchedEffect(sleepMinutes) {
        if (sleepMinutes > 0) {
            delay(sleepMinutes * 60_000L)
            player.pause()
            sleepMinutes = 0
        }
    }
    // 时钟 / 网速叠加
    LaunchedEffect(showClock, showSpeedMeter) {
        var lastBytes = TrafficStats.getTotalRxBytes()
        var lastTime = System.currentTimeMillis()
        while (showClock || showSpeedMeter) {
            if (showClock) {
                clockText = SimpleDateFormat("HH:mm", Locale.getDefault())
                    .format(Date())
            }
            if (showSpeedMeter) {
                val now = System.currentTimeMillis()
                val bytes = TrafficStats.getTotalRxBytes()
                if (bytes < 0 || lastBytes < 0) {
                    netSpeedText = ""
                    lastBytes = bytes
                    lastTime = now
                    delay(1000)
                    continue
                }
                val elapsed = (now - lastTime).coerceAtLeast(1)
                val perSec = (bytes - lastBytes) * 1000 / elapsed
                netSpeedText = when {
                    perSec >= 1L shl 20 -> "%.1f MB/s".format(perSec / 1048576.0)
                    perSec >= 1L shl 10 -> "%.0f KB/s".format(perSec / 1024.0)
                    else -> "$perSec B/s"
                }
                lastBytes = bytes
                lastTime = now
            }
            delay(1000)
        }
    }
    LaunchedEffect(gestureText) {
        if (gestureText.isNotEmpty()) {
            delay(900)
            gestureText = ""
        }
    }

    val chapter = request.chapters.getOrNull(chapterIndex)
    val aspect = ASPECT_OPTIONS[aspectIndex]
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        if (!locked) {
            Row(
                Modifier.fillMaxWidth().padding(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.size(36.dp).glassSurface(RoundedCornerShape(50), elevation = 2.dp).clickable { onBack() }, contentAlignment = Alignment.Center) { LvIconView(LvIcon.CHEVRON_LEFT, size = 18.dp, tint = MaterialTheme.colorScheme.onSurface) }
                Spacer(Modifier.size(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        request.drama.title, fontWeight = FontWeight.Bold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    if (chapter != null) Text(
                        chapter.title, fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                    )
                }
                Box(Modifier.size(36.dp).clickable { onToggleFavorite() }, contentAlignment = Alignment.Center) {
                    LvIconView(if (isFavorite) LvIcon.STAR_FILL else LvIcon.STAR, size = 20.dp,
                        tint = if (isFavorite) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Box(Modifier.size(36.dp).clickable { onDownloadChapter(chapterIndex) }, contentAlignment = Alignment.Center) {
                    LvIconView(LvIcon.DOWNLOAD, size = 20.dp, tint = MaterialTheme.colorScheme.onSurface)
                }
            }
        }
        Box(
            Modifier.fillMaxWidth().aspectRatio(aspect.ratio)
                .background(Color.Black),
            Alignment.Center,
        ) {
            AndroidView(
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        this.player = player; useController = false
                        setResizeMode(aspect.resizeMode)
                    }
                },
                update = { it.setResizeMode(aspect.resizeMode) },
                modifier = Modifier.fillMaxSize(),
            )
            // 弹幕层（不拦截触摸，位于手势层之下）
            if (danmakuEnabled && danmakuItems.isNotEmpty()) {
                DanmakuOverlay(
                    items = danmakuItems,
                    prefs = danmakuPrefs,
                    positionMsProvider = { player.currentPosition },
                )
            }
            // 手势层：双击左右快退/快进，长按倍速（松手恢复），
            // 竖滑左半屏亮度/右半屏音量（对齐 iOS swipeLevels），锁定后禁用
            if (!locked) {
                Box(
                    Modifier.fillMaxSize()
                        .pointerInput(longPressSpeed, speed, swipeLevels) {
                            coroutineScope {
                                launch {
                                    var longPressed = false
                                    detectTapGestures(
                                        onDoubleTap = { offset ->
                                            if (offset.x < size.width / 2) {
                                                player.seekTo(
                                                    (player.currentPosition - 10_000)
                                                        .coerceAtLeast(0)
                                                )
                                                gestureText = "« 10秒"
                                            } else {
                                                player.seekTo(
                                                    player.currentPosition + 10_000,
                                                )
                                                gestureText = "10秒 »"
                                            }
                                        },
                                        onLongPress = {
                                            longPressed = true
                                            player.setPlaybackParameters(
                                                PlaybackParameters(longPressSpeed),
                                            )
                                            gestureText = "${longPressSpeed}x 倍速中"
                                        },
                                        onPress = {
                                            tryAwaitRelease()
                                            if (longPressed) {
                                                longPressed = false
                                                player.setPlaybackParameters(
                                                    PlaybackParameters(speed),
                                                )
                                                gestureText = ""
                                            }
                                        },
                                    )
                                }
                                if (swipeLevels) {
                                    launch {
                                        val audioManager = context.getSystemService(
                                            Context.AUDIO_SERVICE,
                                        ) as? AudioManager
                                        var brightnessSide = true
                                        var startFraction = 0f
                                        var totalDrag = 0f
                                        detectVerticalDragGestures(
                                            onDragStart = { offset ->
                                                brightnessSide =
                                                    offset.x < size.width / 2
                                                totalDrag = 0f
                                                startFraction = if (brightnessSide) {
                                                    val current = context
                                                        .findActivity()?.window
                                                        ?.attributes
                                                        ?.screenBrightness ?: -1f
                                                    if (current >= 0f) {
                                                        current
                                                    } else {
                                                        runCatching {
                                                            android.provider.Settings
                                                                .System.getInt(
                                                                    context
                                                                        .contentResolver,
                                                                    android.provider
                                                                        .Settings.System
                                                                        .SCREEN_BRIGHTNESS,
                                                                ) / 255f
                                                        }.getOrDefault(0.5f)
                                                    }
                                                } else {
                                                    val max = audioManager
                                                        ?.getStreamMaxVolume(
                                                            AudioManager.STREAM_MUSIC,
                                                        ) ?: 1
                                                    val current = audioManager
                                                        ?.getStreamVolume(
                                                            AudioManager.STREAM_MUSIC,
                                                        ) ?: 0
                                                    if (max > 0) {
                                                        current.toFloat() / max
                                                    } else {
                                                        0f
                                                    }
                                                }
                                            },
                                            onVerticalDrag = { change, dragAmount ->
                                                change.consume()
                                                totalDrag += dragAmount
                                                val fraction = (startFraction -
                                                    totalDrag / size.height)
                                                    .coerceIn(0f, 1f)
                                                if (brightnessSide) {
                                                    context.findActivity()
                                                        ?.window?.let { window ->
                                                            val attrs =
                                                                window.attributes
                                                            attrs.screenBrightness =
                                                                fraction
                                                                    .coerceIn(
                                                                        0.01f, 1f,
                                                                    )
                                                            window.attributes =
                                                                attrs
                                                        }
                                                    gestureText = "亮度 " +
                                                        "${(fraction * 100).toInt()}%"
                                                } else {
                                                    val max = audioManager
                                                        ?.getStreamMaxVolume(
                                                            AudioManager.STREAM_MUSIC,
                                                        ) ?: 0
                                                    if (max > 0) {
                                                        audioManager
                                                            ?.setStreamVolume(
                                                                AudioManager
                                                                    .STREAM_MUSIC,
                                                                (fraction * max)
                                                                    .toInt()
                                                                    .coerceIn(0, max),
                                                                0,
                                                            )
                                                    }
                                                    gestureText = "音量 " +
                                                        "${(fraction * 100).toInt()}%"
                                                }
                                            },
                                        )
                                    }
                                }
                            }
                        }
                )
            }
            if (buffering && errorText.isBlank()) {
                CircularProgressIndicator(color = Color.White)
            }
            if (gestureText.isNotEmpty()) {
                Text(
                    gestureText, color = Color.White, fontSize = 15.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.align(Alignment.Center)
                        .background(
                            Color.Black.copy(alpha = 0.5f),
                            RoundedCornerShape(50),
                        )
                        .padding(horizontal = 18.dp, vertical = 9.dp),
                )
            }
            // 清晰度常显（单档也显示）
            if (variant != null && variant.label.isNotBlank()) {
                Text(
                    variant.label, color = Color.White, fontSize = 11.sp,
                    modifier = Modifier.align(Alignment.TopStart)
                        .padding(10.dp)
                        .background(
                            Color.Black.copy(alpha = 0.5f),
                            RoundedCornerShape(50),
                        )
                        .padding(horizontal = 9.dp, vertical = 3.dp),
                )
            }
            // 时钟 / 网速叠加
            val overlay = listOf(
                if (showClock) clockText else "",
                if (showSpeedMeter) netSpeedText else "",
            ).filter { it.isNotEmpty() }.joinToString(" · ")
            if (overlay.isNotEmpty()) {
                Text(
                    overlay, color = Color.White, fontSize = 11.sp,
                    modifier = Modifier.align(Alignment.TopEnd)
                        .padding(10.dp)
                        .background(
                            Color.Black.copy(alpha = 0.5f),
                            RoundedCornerShape(50),
                        )
                        .padding(horizontal = 9.dp, vertical = 3.dp),
                )
            }
            if (locked) {
                Box(
                    Modifier.align(Alignment.BottomEnd).padding(12.dp)
                        .background(
                            Color.Black.copy(alpha = 0.55f),
                            RoundedCornerShape(50),
                        )
                        .clickable { locked = false }
                        .padding(horizontal = 16.dp, vertical = 9.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) { LvIconView(LvIcon.LOCK, size = 15.dp, tint = Color.White); Spacer(Modifier.size(6.dp)); Text("解锁", color = Color.White, fontSize = 13.sp) }
                }
            }
            if (errorText.isNotBlank()) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier.padding(20.dp),
                ) {
                    Text(
                        "播放失败：$errorText" +
                            if (variant?.decryptionKeyHex?.isNotEmpty() == true) {
                                "（该集为 CENC 加密流，系统 ClearKey 未能解密）"
                            } else {
                                ""
                            },
                        color = Color.White, fontSize = 13.sp,
                    )
                    Spacer(Modifier.height(10.dp))
                    Button(onClick = {
                        retryTick++
                        if (request.chapterVariants.isEmpty()) {
                            onNeedVariants(chapterIndex)
                        }
                    }) { Text("重试") }
                }
            } else if (variant == null) {
                Text("正在取播放地址…", color = Color.White, fontSize = 13.sp)
            }
        }
        if (locked) {
            Spacer(Modifier.height(24.dp))
            return@Column
        }
        // 进度
        Column(Modifier.padding(horizontal = 16.dp)) {
            Slider(
                value = if (scrubbing) {
                    scrubValue
                } else if (durationMs > 0) {
                    positionMs.toFloat() / durationMs
                } else {
                    0f
                },
                onValueChange = { scrubbing = true; scrubValue = it },
                onValueChangeFinished = {
                    if (durationMs > 0) {
                        player.seekTo((scrubValue * durationMs).toLong())
                    }
                    scrubbing = false
                },
            )
            Row(Modifier.fillMaxWidth()) {
                Text(
                    formatTime(
                        if (scrubbing) {
                            (scrubValue * durationMs).toLong()
                        } else {
                            positionMs
                        }
                    ),
                    fontSize = 12.sp,
                )
                Spacer(Modifier.weight(1f))
                Text(formatTime(durationMs), fontSize = 12.sp)
            }
        }
        // 主控件（玻璃条）
        GlassBox(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp),
            shape = RoundedCornerShape(50),
        ) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(
                    onClick = {
                        if (chapterIndex > 0) {
                            chapterIndex--; positionMs = 0
                            onChapterChange(chapterIndex)
                        }
                    },
                    enabled = chapterIndex > 0,
                ) { Text("上一集") }
                TextButton(onClick = {
                    player.seekTo((player.currentPosition - 10_000).coerceAtLeast(0))
                }) { Text("-10秒") }
                Button(onClick = { if (playing) player.pause() else player.play() }) {
                    LvIconView(if (playing) LvIcon.PAUSE else LvIcon.PLAY, size = 15.dp, tint = Color.White)
                    Spacer(Modifier.size(6.dp))
                    Text(if (playing) "暂停" else "播放", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                }
                TextButton(onClick = {
                    player.seekTo(player.currentPosition + 10_000)
                }) { Text("+10秒") }
                TextButton(
                    onClick = {
                        if (chapterIndex < request.chapters.lastIndex) {
                            chapterIndex++; positionMs = 0
                            onChapterChange(chapterIndex)
                        }
                    },
                    enabled = chapterIndex < request.chapters.lastIndex,
                ) { Text("下一集") }
            }
        }
        // 倍速
        Text(
            "倍速", fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(start = 16.dp, top = 12.dp),
        )
        FlowRow(
            Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 2f, 3f).forEach { s ->
                GlassChip("${s}x", selected = speed == s) { speed = s }
            }
        }
        // 画质（常显；多档可切）
        if (variant != null) {
            Text(
                "画质", fontWeight = FontWeight.Bold,
                modifier = Modifier.padding(start = 16.dp, top = 8.dp),
            )
            FlowRow(
                Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (request.chapterVariants.isEmpty() &&
                    request.variants.size > 1
                ) {
                    request.variants.forEachIndexed { i, v ->
                        GlassChip(
                            v.label.ifBlank { "线路${i + 1}" },
                            selected = i == variantIndex,
                        ) {
                            positionMs = player.currentPosition
                            variantIndex = i
                        }
                    }
                } else {
                    GlassChip(variant.label.ifBlank { "默认" }, selected = true) {}
                }
            }
        }
        // 画面比例 8 档
        Text(
            "画面比例", fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(start = 16.dp, top = 8.dp),
        )
        FlowRow(
            Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            ASPECT_OPTIONS.forEachIndexed { i, option ->
                GlassChip(option.label, selected = i == aspectIndex) {
                    aspectIndex = i
                }
            }
        }
        // 更多：横屏/小窗/锁定/定时/字幕音轨/EQ
        FlowRow(
            Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedButton(onClick = {
                context.findActivity()?.requestedOrientation =
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            }) { Text("横屏") }
            OutlinedButton(onClick = {
                context.findActivity()?.requestedOrientation =
                    ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            }) { Text("竖屏") }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                OutlinedButton(onClick = {
                    context.findActivity()?.enterPictureInPictureMode(
                        PictureInPictureParams.Builder()
                            .setAspectRatio(Rational(16, 9)).build()
                    )
                }) { Text("小窗") }
            }
            OutlinedButton(onClick = { locked = true }) { Text("锁定") }
            OutlinedButton(onClick = { showTracks = !showTracks }) {
                Text("字幕/音轨")
            }
            OutlinedButton(onClick = { showEq = !showEq }) { Text("EQ") }
        }
        Text(
            "定时停止", fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(start = 16.dp, top = 4.dp),
        )
        FlowRow(
            Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            listOf(0, 15, 30, 60, 90).forEach { minutes ->
                GlassChip(
                    if (minutes == 0) "关闭" else "$minutes 分钟",
                    selected = sleepMinutes == minutes,
                ) { sleepMinutes = minutes }
            }
        }
        // 字幕 / 音轨切换（ExoPlayer track selector）
        if (showTracks) {
            GlassCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                Column(Modifier.padding(14.dp)) {
                    Text("音轨", fontWeight = FontWeight.Bold)
                    val audioGroups = player.currentTracks.groups
                        .filter { it.type == C.TRACK_TYPE_AUDIO }
                    if (audioGroups.isEmpty()) {
                        Text(
                            "无可选音轨", fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    audioGroups.forEach { group ->
                        for (i in 0 until group.length) {
                            val format = group.getTrackFormat(i)
                            val label = listOf(
                                format.label ?: "",
                                format.language ?: "",
                                if (format.channelCount > 0) {
                                    "${format.channelCount} 声道"
                                } else {
                                    ""
                                },
                            ).filter { it.isNotBlank() }.joinToString(" · ")
                                .ifBlank { "音轨 ${i + 1}" }
                            Row(
                                Modifier.fillMaxWidth().clickable {
                                    player.trackSelectionParameters =
                                        player.trackSelectionParameters
                                            .buildUpon()
                                            .setOverrideForType(
                                                TrackSelectionOverride(
                                                    group.mediaTrackGroup, i,
                                                )
                                            )
                                            .build()
                                    trackTick++
                                }.padding(vertical = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    if (group.isTrackSelected(i)) "● " else "○ ",
                                    color = MaterialTheme.colorScheme.primary,
                                )
                                Text(label, fontSize = 13.sp)
                            }
                        }
                    }
                    Spacer(Modifier.height(10.dp))
                    Text("字幕", fontWeight = FontWeight.Bold)
                    val textGroups = player.currentTracks.groups
                        .filter { it.type == C.TRACK_TYPE_TEXT }
                    Row(
                        Modifier.fillMaxWidth().clickable {
                            player.trackSelectionParameters =
                                player.trackSelectionParameters.buildUpon()
                                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
                                    .build()
                            trackTick++
                        }.padding(vertical = 6.dp),
                    ) {
                        Text("○ ", color = MaterialTheme.colorScheme.primary)
                        Text("关闭字幕", fontSize = 13.sp)
                    }
                    if (textGroups.isEmpty()) {
                        Text(
                            "该流无内嵌字幕轨", fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    textGroups.forEach { group ->
                        for (i in 0 until group.length) {
                            val format = group.getTrackFormat(i)
                            val label = listOf(
                                format.label ?: "", format.language ?: "",
                            ).filter { it.isNotBlank() }.joinToString(" · ")
                                .ifBlank { "字幕 ${i + 1}" }
                            Row(
                                Modifier.fillMaxWidth().clickable {
                                    player.trackSelectionParameters =
                                        player.trackSelectionParameters
                                            .buildUpon()
                                            .setTrackTypeDisabled(
                                                C.TRACK_TYPE_TEXT, false,
                                            )
                                            .setOverrideForType(
                                                TrackSelectionOverride(
                                                    group.mediaTrackGroup, i,
                                                )
                                            )
                                            .build()
                                    trackTick++
                                }.padding(vertical = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    if (group.isTrackSelected(i)) "● " else "○ ",
                                    color = MaterialTheme.colorScheme.primary,
                                )
                                Text(label, fontSize = 13.sp)
                            }
                        }
                    }
                    // trackTick 参与重组，轨道变化后刷新选中态
                    if (trackTick < 0) Text("")
                }
            }
            Spacer(Modifier.height(8.dp))
        }
        // EQ（android.media.audiofx.Equalizer 绑 audioSession）
        if (showEq) {
            GlassCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                Column(Modifier.padding(14.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            "均衡器", fontWeight = FontWeight.Bold,
                            modifier = Modifier.weight(1f),
                        )
                        Switch(eqEnabled, { enabled ->
                            eqEnabled = enabled
                            runCatching { equalizer?.enabled = enabled }
                        })
                    }
                    if (equalizer == null) {
                        Text(
                            "该设备不支持均衡器", fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        val range = equalizer.bandLevelRange
                        val minLevel = range[0].toInt()
                        val maxLevel = range[1].toInt()
                        eqLevels.forEachIndexed { band, level ->
                            val freqHz = equalizer.getCenterFreq(band.toShort()) / 1000
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    if (freqHz >= 1000) {
                                        "${freqHz / 1000}kHz"
                                    } else {
                                        "${freqHz}Hz"
                                    },
                                    fontSize = 12.sp,
                                    modifier = Modifier.padding(end = 8.dp),
                                )
                                Slider(
                                    value = level.toFloat(),
                                    onValueChange = { value ->
                                        val next = eqLevels.toMutableList()
                                        next[band] = value.toInt()
                                        eqLevels = next
                                        runCatching {
                                            equalizer.setBandLevel(
                                                band.toShort(),
                                                value.toInt().toShort(),
                                            )
                                        }
                                    },
                                    valueRange = minLevel.toFloat()..maxLevel.toFloat(),
                                    modifier = Modifier.weight(1f),
                                )
                                Text(
                                    "%.1f dB".format(level / 100.0),
                                    fontSize = 12.sp,
                                )
                            }
                        }
                        TextButton(onClick = {
                            eqLevels = eqLevels.map { 0 }
                            eqLevels.indices.forEach { band ->
                                runCatching {
                                    equalizer.setBandLevel(band.toShort(), 0)
                                }
                            }
                        }) { Text("重置") }
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
        }
        // 选集
        if (request.chapters.isNotEmpty()) {
            Text(
                "选集（${request.chapters.size}集）",
                fontWeight = FontWeight.Bold,
                modifier = Modifier.padding(start = 16.dp, top = 8.dp),
            )
            FlowRow(
                Modifier.padding(16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                request.chapters.forEachIndexed { i, ch ->
                    Box(
                        Modifier.tvFocusHighlight(RoundedCornerShape(8.dp))
                            .clip(RoundedCornerShape(8.dp))
                            .background(
                                if (i == chapterIndex) {
                                    MaterialTheme.colorScheme.primary
                                } else {
                                    MaterialTheme.colorScheme.surfaceVariant
                                }
                            )
                            .clickable {
                                if (i != chapterIndex) {
                                    chapterIndex = i; positionMs = 0
                                    onChapterChange(i)
                                }
                            }
                            .padding(horizontal = 12.dp, vertical = 9.dp)
                    ) {
                        Text(
                            ch.episodeLabel.ifBlank { "${i + 1}" },
                            fontSize = 13.sp,
                            color = if (i == chapterIndex) {
                                MaterialTheme.colorScheme.onPrimary
                            } else {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            },
                        )
                    }
                }
            }
        }
        if (request.drama.desc.isNotBlank()) {
            Text(
                request.drama.desc, fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp),
            )
        }
        Spacer(Modifier.height(96.dp))
    }
}
