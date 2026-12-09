package com.lvguo.video.ui

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.os.Build
import android.util.Rational
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.delay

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

/**
 * 播放页（Media3 ExoPlayer）：播放/暂停、进度拖动、±10秒、倍速、画质 variants
 * 切换（保留进度）、选集/上一集/下一集、画面比例、横屏、小窗(PiP)、后台播放回调。
 * 对齐 iOS 播放器控件面；variants 为空/不属于当前集时回调 onNeedVariants
 * 让数据层 resolveMedia。variant.headers 经 mediaSourceFor 注入
 * DefaultHttpDataSourceFactory.setDefaultRequestProperties。
 */
@OptIn(ExperimentalLayoutApi::class, UnstableApi::class)
@Composable
fun PlayerScreen(
    request: PlayRequest,
    defaultSpeed: Float = 1f,
    skipIntroSec: Int = 0,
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
    var resizeMode by remember { mutableIntStateOf(AspectRatioFrameLayout.RESIZE_MODE_FIT) }
    var retryTick by remember { mutableIntStateOf(0) }

    val player = remember {
        ExoPlayer.Builder(context).build().apply {
            playWhenReady = true
            setPlaybackParameters(PlaybackParameters(defaultSpeed))
        }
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
            override fun onPlayerError(error: PlaybackException) {
                buffering = false
                errorText = error.message ?: "播放失败"
                onError(errorText)
            }
        }
        player.addListener(listener)
        onDispose {
            onProgress(chapterIndex, player.currentPosition, player.duration.coerceAtLeast(0))
            player.removeListener(listener); player.release()
        }
    }

    // 变体必须属于当前集：切集后新变体未到之前不许拿上一集的地址串播
    val variant = if (request.variantsChapterIndex == chapterIndex) {
        request.variants.getOrNull(variantIndex)
    } else {
        null
    }
    LaunchedEffect(chapterIndex, variant?.url, retryTick) {
        errorText = ""
        if (variant == null || variant.url.isBlank()) { onNeedVariants(chapterIndex); return@LaunchedEffect }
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
                durationMs = player.duration.takeIf { it != C.TIME_UNSET }?.coerceAtLeast(0) ?: 0L
            }
            // 每 10 秒回写一次进度（退出时 DisposableEffect 还会再记一次）
            if (++ticks % 20 == 0 && positionMs > 0) {
                onProgress(chapterIndex, positionMs, durationMs)
            }
            delay(500)
        }
    }
    LaunchedEffect(speed) { player.setPlaybackParameters(PlaybackParameters(speed)) }

    val chapter = request.chapters.getOrNull(chapterIndex)
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = onBack) { Text("‹ 返回") }
            Column(Modifier.weight(1f)) {
                Text(request.drama.title, fontWeight = FontWeight.Bold, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                if (chapter != null) Text(chapter.title, fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
            }
            TextButton(onClick = onToggleFavorite) { Text(if (isFavorite) "★" else "☆") }
            TextButton(onClick = { onDownloadChapter(chapterIndex) }) { Text("下载") }
        }
        Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Color.Black),
            Alignment.Center) {
            AndroidView(factory = { ctx ->
                PlayerView(ctx).apply {
                    this.player = player; useController = false
                    setResizeMode(resizeMode)
                }
            }, update = { it.setResizeMode(resizeMode) }, modifier = Modifier.fillMaxSize())
            if (buffering && errorText.isBlank()) CircularProgressIndicator(color = Color.White)
            if (errorText.isNotBlank()) {
                Column(horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier.padding(20.dp)) {
                    Text("播放失败：$errorText", color = Color.White, fontSize = 13.sp)
                    Spacer(Modifier.height(10.dp))
                    // 重试先让数据层重取地址（旧地址可能已过期），同时本地重开
                    Button(onClick = { retryTick++; onNeedVariants(chapterIndex) }) {
                        Text("重试")
                    }
                }
            } else if (variant == null) {
                Text("正在取播放地址…", color = Color.White, fontSize = 13.sp)
            }
        }
        // 进度
        Column(Modifier.padding(horizontal = 16.dp)) {
            Slider(
                value = if (scrubbing) scrubValue
                    else if (durationMs > 0) positionMs.toFloat() / durationMs else 0f,
                onValueChange = { scrubbing = true; scrubValue = it },
                onValueChangeFinished = {
                    if (durationMs > 0) player.seekTo((scrubValue * durationMs).toLong())
                    scrubbing = false
                })
            Row(Modifier.fillMaxWidth()) {
                Text(formatTime(if (scrubbing) (scrubValue * durationMs).toLong() else positionMs),
                    fontSize = 12.sp)
                Spacer(Modifier.weight(1f))
                Text(formatTime(durationMs), fontSize = 12.sp)
            }
        }
        // 主控件
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp),
            horizontalArrangement = Arrangement.SpaceEvenly,
            verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = {
                if (chapterIndex > 0) { chapterIndex--; positionMs = 0; onChapterChange(chapterIndex) }
            }, enabled = chapterIndex > 0) { Text("上一集") }
            TextButton(onClick = { player.seekTo((player.currentPosition - 10_000).coerceAtLeast(0)) }) {
                Text("-10秒")
            }
            Button(onClick = { if (playing) player.pause() else player.play() }) {
                Text(if (playing) "❚❚ 暂停" else "▶ 播放")
            }
            TextButton(onClick = { player.seekTo(player.currentPosition + 10_000) }) { Text("+10秒") }
            TextButton(onClick = {
                if (chapterIndex < request.chapters.lastIndex) {
                    chapterIndex++; positionMs = 0; onChapterChange(chapterIndex)
                }
            }, enabled = chapterIndex < request.chapters.lastIndex) { Text("下一集") }
        }
        // 倍速
        Text("倍速", fontWeight = FontWeight.Bold, modifier = Modifier.padding(start = 16.dp, top = 8.dp))
        FlowRow(Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 2f, 3f).forEach { s ->
                FilterChip(selected = speed == s, onClick = { speed = s },
                    label = { Text("${s}x") })
            }
        }
        // 画质 variants
        if (variant != null && request.variants.size > 1) {
            Text("画质", fontWeight = FontWeight.Bold,
                modifier = Modifier.padding(start = 16.dp, top = 8.dp))
            FlowRow(Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                request.variants.forEachIndexed { i, v ->
                    FilterChip(selected = i == variantIndex,
                        onClick = { positionMs = player.currentPosition; variantIndex = i },
                        label = { Text(v.label.ifBlank { "线路${i + 1}" }) })
                }
            }
        } else if (variant != null && variant.label.isNotBlank()) {
            Text("画质 ${variant.label}", fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 16.dp, top = 8.dp))
        }
        // 画面比例 / 横屏 / 小窗
        FlowRow(Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("适应" to AspectRatioFrameLayout.RESIZE_MODE_FIT,
                "填充" to AspectRatioFrameLayout.RESIZE_MODE_FILL,
                "拉伸" to AspectRatioFrameLayout.RESIZE_MODE_FIXED_WIDTH).forEach { (label, mode) ->
                FilterChip(selected = resizeMode == mode, onClick = { resizeMode = mode },
                    label = { Text(label) })
            }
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
                        PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9)).build())
                }) { Text("小窗") }
            }
        }
        // 选集
        if (request.chapters.isNotEmpty()) {
            Text("选集（${request.chapters.size}集）", fontWeight = FontWeight.Bold,
                modifier = Modifier.padding(start = 16.dp, top = 8.dp))
            FlowRow(Modifier.padding(16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                request.chapters.forEachIndexed { i, ch ->
                    Box(Modifier.tvFocusHighlight(RoundedCornerShape(8.dp)).clip(RoundedCornerShape(8.dp))
                        .background(if (i == chapterIndex) MaterialTheme.colorScheme.primary
                            else MaterialTheme.colorScheme.surfaceVariant)
                        .clickable {
                            if (i != chapterIndex) {
                                chapterIndex = i; positionMs = 0; onChapterChange(i)
                            }
                        }
                        .padding(horizontal = 12.dp, vertical = 9.dp)) {
                        Text(ch.episodeLabel.ifBlank { "${i + 1}" }, fontSize = 13.sp,
                            color = if (i == chapterIndex) MaterialTheme.colorScheme.onPrimary
                                else MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
        if (request.drama.desc.isNotBlank()) {
            Text(request.drama.desc, fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp))
        }
        Spacer(Modifier.height(32.dp))
    }
}
