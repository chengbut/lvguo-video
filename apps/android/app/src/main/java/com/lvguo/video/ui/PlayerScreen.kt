package com.lvguo.video.ui

import android.app.Activity
import android.app.PendingIntent
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.ComponentCallbacks2
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.drawable.Icon
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import android.view.PixelCopy
import android.view.View
import android.view.WindowManager
import android.widget.Toast
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.offset
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.core.content.ContextCompat
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.lvguo.video.BuildConfig
import com.lvguo.video.R
import com.lvguo.video.data.MiniPlayerState
import com.lvguo.video.data.CapturedNativeOutcome
import com.lvguo.video.data.DiaryStore
import com.lvguo.video.data.SettingsStore
import com.lvguo.video.data.SharedQualityGroup
import com.lvguo.video.playback.KernelPlayerFactory
import com.lvguo.video.playback.MpvEngine
import com.lvguo.video.playback.PictureEqEffect
import com.lvguo.video.playback.PlaybackHolder
import com.lvguo.video.playback.PlaybackService
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.io.FileOutputStream
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin
import android.app.PictureInPictureParams
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.media.AudioManager
import android.net.TrafficStats
import android.os.Build
import android.util.Rational
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.lifecycle.compose.LocalLifecycleOwner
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
    // 296 只有播放界面在场才允许自动小窗：离页清标记+关
    // autoEnter 参数（旧版参数残留在Activity，首页退出也进小窗）
    @Volatile var playerActive: Boolean = false
    val isInPip = androidx.compose.runtime.mutableStateOf(false)
    const val ACTION_PIP_CONTROL = "com.lvguo.video.PIP_CONTROL"
    const val EXTRA_PIP_ACTION = "pip_action"
}

/** 8 档画面比例：前 5 档为 PlayerView resizeMode，后 3 档固定容器比例。 */
private data class AspectOption(
    val label: String,
    val resizeMode: Int,
    val ratio: Float = 16f / 9f,
)

@OptIn(UnstableApi::class)
private val ASPECT_OPTIONS = listOf(
    AspectOption("自动", AspectRatioFrameLayout.RESIZE_MODE_FIT),
    AspectOption("拉伸", AspectRatioFrameLayout.RESIZE_MODE_FILL),
    AspectOption("裁切", AspectRatioFrameLayout.RESIZE_MODE_ZOOM),
    AspectOption("等宽", AspectRatioFrameLayout.RESIZE_MODE_FIXED_WIDTH),
    AspectOption("等高", AspectRatioFrameLayout.RESIZE_MODE_FIXED_HEIGHT),
    AspectOption("原始", AspectRatioFrameLayout.RESIZE_MODE_FIT),
    AspectOption("4:3", AspectRatioFrameLayout.RESIZE_MODE_FIT, 4f / 3f),
    AspectOption("16:9", AspectRatioFrameLayout.RESIZE_MODE_FIT, 16f / 9f),
)
private val VIDEO_FIT_KEYS = listOf(
    "auto", "stretch", "crop", "fitWidth", "fitHeight", "original", "4:3", "16:9",
)

/** 525 画质档归一：quality-v 编码（1079 等线路
 *  优先级）归标准档，同档多线才可比稳定性。 */
private fun qualityTierOf(quality: Int): Int =
    listOf(360, 480, 540, 720, 1080, 1440, 2160)
        .firstOrNull { abs(it - quality) <= 10 } ?: quality

/**
 * 525 选项只显画质（老板定）：1080P 式标签，
 * 不带线路名（超清2/极速蓝光等只留内部 lineName
 * 作坏线记账，不进选项）。未知档显「自动」，
 * 网页/外部官方播放入口保留其原标签（非线路名）。
 */
private fun qualityOnlyLabelOf(v: UiVariant): String {
    val tier = qualityTierOf(v.quality)
    if (tier > 0) return tier.toString() + "P"
    val raw = (v.label + " " + v.lineName).trim()
    val lower = raw.lowercase()
    val mapped = when {
        "原盘" in raw || "remux" in lower ||
            "uhd" in lower -> "2160P"
        "蓝光" in raw || "bluray" in lower ||
            "全高清" in raw || "fhd" in lower -> "1080P"
        "超清" in raw || "高清" in raw -> "720P"
        "标清" in raw -> "480P"
        "流畅" in raw -> "360P"
        else -> ""
    }
    if (mapped.isNotEmpty()) return mapped
    Regex("(?i)(\\d{3,4})\\s*P").find(raw)?.let {
        return qualityTierOf(
            it.groupValues[1].toInt(),
        ).toString() + "P"
    }
    Regex("(?i)\\b(8K|4K|2K)\\b").find(raw)?.let {
        return it.groupValues[1].uppercase()
    }
    return if (v.isExternalOrWeb) {
        raw.ifEmpty { "自动" }
    } else {
        "自动"
    }
}

private fun hostOfUrl(url: String): String =
    runCatching { java.net.URI(url).host ?: "" }
        .getOrDefault("")

private fun siteKeyOfVariant(v: UiVariant): String =
    v.siteId.trim().ifEmpty { v.lineName.trim() }

/**
 * 525 同档稳定性排序（速度/稳定性优先）：探针可达
 * > 非本会话坏线 > 非死主机 > 源默认线（模块线路
 * 优先级）> 明文（系统核直播）> 容器已知；同分
 * 保持源给顺序（sortedWith 稳定排序）。
 */
private fun smoothSortedVariants(
    variants: List<UiVariant>,
    excludedUrls: Set<String> = emptySet(),
    deadHosts: Set<String> = emptySet(),
    failedSiteKeys: Set<String> = emptySet(),
): List<UiVariant> = variants.sortedWith(
    compareBy<UiVariant>(
        { if (it.probeReachable == true) 0 else 1 },
        {
            val key = siteKeyOfVariant(it)
            if (key.isEmpty() || key !in failedSiteKeys) {
                0
            } else {
                1
            }
        },
        { if (hostOfUrl(it.url) in deadHosts) 1 else 0 },
        { if (it.isDefault) 0 else 1 },
        { if (it.decryptionKeyHex.isBlank()) 0 else 1 },
        { if (it.probeContainer.isNotBlank()) 0 else 1 },
    ),
).filter { it.url !in excludedUrls }

/**
 * 525 默认最优且流畅优先：已知画质最高档（capTier
 * 为卡顿降档后的会话上限，>0 时不超它；全表高于
 * 上限时取最低档），同档按稳定性排序取首。探针
 * 已判不可达的线有替代时不选。未知画质全表保持
 * 源默认（不假造档位），网页/外部认源默认。
 */
private fun optimalVariant(
    variants: List<UiVariant>,
    capTier: Int = 0,
    excludedUrls: Set<String> = emptySet(),
    deadHosts: Set<String> = emptySet(),
    failedSiteKeys: Set<String> = emptySet(),
): UiVariant? {
    val playable = variants.filter {
        it.isPlayable && it.url.isNotBlank() &&
            it.url !in excludedUrls
    }
    if (playable.isEmpty()) return null
    if (playable.any { it.isExternalOrWeb }) {
        return playable.firstOrNull { it.isDefault }
            ?: playable.first()
    }
    val known = playable.filter {
        qualityTierOf(it.quality) > 0
    }
    if (known.isEmpty()) {
        return playable.firstOrNull { it.isDefault }
            ?: playable.first()
    }
    val pool = known.filter {
        it.probeReachable != false
    }.ifEmpty { known }
    val tiers = pool.map { qualityTierOf(it.quality) }
        .distinct().sorted()
    val targetTier = if (capTier > 0) {
        tiers.lastOrNull { it <= capTier } ?: tiers.first()
    } else {
        tiers.last()
    }
    return smoothSortedVariants(
        pool.filter {
            qualityTierOf(it.quality) == targetTier
        },
        excludedUrls, deadHosts, failedSiteKeys,
    ).firstOrNull()
}

/** 525 卡顿降一档：当前档下一档里最稳的线，无下档回空。 */
private fun downgradeVariant(
    variants: List<UiVariant>,
    currentTier: Int,
    excludedUrls: Set<String> = emptySet(),
    deadHosts: Set<String> = emptySet(),
    failedSiteKeys: Set<String> = emptySet(),
): UiVariant? {
    val lower = variants.filter {
        it.isPlayable && it.url.isNotBlank() &&
            it.url !in excludedUrls &&
            it.probeReachable != false &&
            qualityTierOf(it.quality) in 1 until currentTier
    }
    if (lower.isEmpty()) return null
    val targetTier = lower.maxOf {
        qualityTierOf(it.quality)
    }
    return smoothSortedVariants(
        lower.filter {
            qualityTierOf(it.quality) == targetTier
        },
        excludedUrls, deadHosts, failedSiteKeys,
    ).firstOrNull()
}

/**
 * 525 面板同画质多线折叠成一颗（选项只显画质，
 * 同档多颗同名芯片无意义）：每档留最稳代表线，
 * 当前播线在该档时留当前线保选中态；按档位
 * 从高到低排，未知「自动」垫底。
 */
private fun collapseQualityVariants(
    variants: List<UiVariant>,
    currentUrl: String?,
): List<UiVariant> =
    variants.filter { it.isPlayable }
        .groupBy { qualityOnlyLabelOf(it) }
        .values.map { items ->
            items.firstOrNull { it.url == currentUrl }
                ?: smoothSortedVariants(items).first()
        }
        .sortedByDescending { qualityTierOf(it.quality) }

/**
 * 播放页（Media3 ExoPlayer）：播放/暂停、进度、±10秒、倍速、画质常显与切换、
 * 选集、8 档画面比例、定时停止、锁定、手势
 * （双击快进退/长按倍速）、时钟叠加（286 右上不显网速）、跳片头片尾、横屏、小窗、
 * 后台播放（退后台进 PiP 或继续出声）。控件玻璃化。
 * variants 为空/不属于当前集时回调 onNeedVariants 让数据层 resolveMedia；
 * chapterVariants 非空（本地下载）时切集直达不走模块。
 */
@OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class, UnstableApi::class)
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
    startMuted: Boolean = false,
    keepScreenAwake: Boolean = true,
    recordHistory: Boolean = true,
    doubleTapSeek: Boolean = true,
    swipeEpisodes: Boolean = false,
    longPressBoostEnabled: Boolean = true,
    boostZone: String = "center",
    boostZoneWidth: Float = 0.34f,
    videoFit: String = "auto",
    autoAdvance: Boolean = true,
    danmakuEnabled: Boolean = true,
    danmakuPrefs: DanmakuPrefs = DanmakuPrefs(),
    onLoadDanmaku: (chapterIndex: Int, (List<DanmakuItem>) -> Unit) -> Unit =
        { _, callback -> callback(emptyList()) },
    onBack: () -> Unit = {},
    onChapterChange: (Int) -> Unit = {},
    onNeedVariants: (chapterIndex: Int) -> Unit = {},
    // 504 恢复重取址带失败变体 siteId/纯线路名回传模块
    // 记线路健康账降权；首播/无失败变体时传空串。
    onRecoverResolve: suspend (
        chapterIndex: Int, failedSiteId: String,
        failedLineName: String,
    ) -> List<UiVariant> = { _, _, _ -> emptyList() },
    onPrefetchNeighbors: (chapterIndex: Int) -> Unit = {},
    onSpeedChange: (Float) -> Unit = {},
    onProgress: (chapterIndex: Int, positionMs: Long, durationMs: Long) -> Unit = { _, _, _ -> },
    onToggleFavorite: () -> Unit = {},
    isFavorite: Boolean = false,
    onDownloadChapter: (Int) -> Unit = {},
    onError: (String) -> Unit = {},
    // 下一集变体窥探（影子预开用；只取址不切集，父级保证无副作用）。
    // 内核按流自动分工：带密钥 MP4 走 libmpv，其余系统内核，无偏好项
    onPeekVariants: suspend (chapterIndex: Int) -> List<UiVariant> = { emptyList() },
    /**
     * 521 共用画质加载（手机开画质面板才调，TV 不调）：
     * 入参集下标+集号标签，回按源分组变体（包装类型
     * 带源标识，UiVariant 无来源字段不改 HomeScreen）。
     */
    onLoadSharedQuality: suspend (
        chapterIndex: Int, episodeLabel: String,
    ) -> List<SharedQualityGroup> = { _, _ -> emptyList() },
    /** 521 当前源显示名（手机画质分组源名行兜底）。 */
    sourceName: String = "",
    // Batch 8：应用内迷你播放器登记（4.29；MainActivity 渲染小窗）
    onMiniPlayer: (MiniPlayerState) -> Unit = {},
) {
    val context = LocalContext.current
    var chapterIndex by remember(request.drama.id) { mutableIntStateOf(request.chapterIndex) }
    // 525 手动选档标记 + 卡顿降档会话上限：手动选过
    // 的档切集延续且不被自动降档改；未手动时默认
    // 最优流畅（optimalVariant），卡顿降一档后上限
    // 记到本剧会话，后续集不再从过高档起播反复卡
    var userPickedQuality by remember(request.drama.id) {
        mutableStateOf(false)
    }
    var autoQualityCap by remember(request.drama.id) {
        mutableIntStateOf(0)
    }
    var variantIndex by remember(request.variants) {
        // 525 打开默认最优画质流畅线（不管哪个源），
        // 不再只认源默认线（源默认常是低档/慢线）
        mutableIntStateOf(
            optimalVariant(request.variants, autoQualityCap)
                ?.let { request.variants.indexOf(it) }
                ?.takeIf { it >= 0 }
                ?: request.variants.indexOfFirst {
                    it.isPlayable
                }.coerceAtLeast(0),
        )
    }
    var playing by remember { mutableStateOf(false) }
    // 播放意图（用户/自动播放要播）：缓冲中 playing=false
    // 但意图仍是播，暂停键/切换语义认意图不认 playing，
    // 否则缓冲时键面变「播放」、按下去还是播放，暂停不
    // 了；mpv playing 是 pause 属性反义、缓冲中仍 true，
    // 双核不一致也由此统一
    var intentPlaying by remember(request.drama.id) {
        mutableStateOf(true)
    }
    // 切集延续画质：记住当前/用户选的画质档，新集变体
    // 到达后挑同档（无同档取不高于它的最高档），不因
    // variantIndex 归零降到默认低档
    var preferredQuality by remember(request.drama.id) {
        mutableIntStateOf(0)
    }
    var pendingQualityRestore by remember(request.drama.id) {
        mutableStateOf(false)
    }
    var buffering by remember { mutableStateOf(true) }
    // 266 转圈持续门槛：buffering 持续 800ms 才显示，
    // 低速（10KB/s 级）cache-pause 反复进出不闪圈
    var bufferingShown by remember { mutableStateOf(false) }
    LaunchedEffect(buffering) {
        if (buffering) {
            delay(800L)
            bufferingShown = true
        } else {
            bufferingShown = false
        }
    }
    var positionMs by remember { mutableLongStateOf(request.startPositionMs) }
    var durationMs by remember { mutableLongStateOf(0L) }
    var speed by remember { mutableFloatStateOf(defaultSpeed) }
    var scrubbing by remember { mutableStateOf(false) }
    var scrubValue by remember { mutableFloatStateOf(0f) }
    var aspectIndex by remember(videoFit) { mutableIntStateOf(VIDEO_FIT_KEYS.indexOf(videoFit).coerceAtLeast(0)) }
    var locked by remember { mutableStateOf(false) }
    var sleepMinutes by remember { mutableIntStateOf(0) }
    // 305 字幕/音轨功能与显示已删
    // 305 均衡器功能与显示已删
    // Batch 8：投屏面板 / 音频模式 / TV 数字键选集
    var showCast by remember { mutableStateOf(false) }
    var audioModeOverride by remember(request.drama.id) {
        mutableStateOf<Boolean?>(null)
    }
    // TV 弹幕本地覆盖（仿 audioModeOverride）：播放页内可关，
    // 不改全局设置存储；null = 跟随入参 danmakuEnabled
    var danmakuOverride by remember(request.drama.id) {
        mutableStateOf<Boolean?>(null)
    }
    // TV 控件焦点态：上下键调出 chrome 后方向键归控件焦点，
    // 返回键退回播放态；面板态优先级更高（见根层键处理）
    var tvControlsFocus by remember { mutableStateOf(false) }
    // TV 长按方向键 scrub 目标（松手一次提交绝对 seek）
    var tvKeyScrubTargetMs by remember { mutableStateOf<Long?>(null) }
    // 正在长按的键码/起始/上次步进时刻：防左右双键互扰、
    // repeat 事件过密步长失控、KeyUp 丢失后状态卡死
    var tvKeyScrubCode by remember { mutableStateOf<Int?>(null) }
    var tvKeyScrubStartedAt by remember { mutableLongStateOf(0L) }
    var tvKeyScrubLastStepAt by remember { mutableLongStateOf(0L) }
    // TV 进度条焦点 scrub 进行中（返回键先取消 scrub 再退控件态）
    var tvSliderScrubbing by remember { mutableStateOf(false) }
    var hasVideoTrack by remember { mutableStateOf(true) }
    var tvNumberBuffer by remember { mutableStateOf("") }
    // iOS 对齐：overlay chrome 显隐 + 二级面板（齿轮设置 / 选集）
    var chromeVisible by remember { mutableStateOf(true) }
    var showSettings by remember { mutableStateOf(false) }
    // 305 点画质只弹画质、点倍速只弹倍速（不再开整设置面板/轮换）
    var showQualityPanel by remember { mutableStateOf(false) }
    // 525 共用画质分组（手机专用）：当前源秒显、
    // 共用源后台异步补（首帧后预取+开面板触发），
    // 按集缓存整表（切集回来秒显不重查），TV 永不
    // 加载、面板保持原折叠逻辑
    var sharedQualityGroups by remember {
        mutableStateOf<List<SharedQualityGroup>>(emptyList())
    }
    var sharedQualityChapter by remember {
        mutableIntStateOf(-1)
    }
    var sharedQualityLoading by remember {
        mutableStateOf(false)
    }
    var sharedQualityCache by remember(request.drama.id) {
        mutableStateOf<Map<Int, List<SharedQualityGroup>>>(
            emptyMap(),
        )
    }
    val sharedQualityInFlight = remember(request.drama.id) {
        mutableSetOf<Int>()
    }
    var showSpeedPanel by remember { mutableStateOf(false) }
    // 461 定时顶栏直达面板（对齐 iOS 顶栏定时胶囊）
    var showSleepPanel by remember { mutableStateOf(false) }
    // 305 音频模式状态引用（生命周期回调在 audioOnly 定义前注册）
    val audioOnlyRef = remember { object { var v = false } }
    var showEpisodes by remember { mutableStateOf(false) }
    var interactionTick by remember { mutableIntStateOf(0) }
    fun pokeChrome() { chromeVisible = true; interactionTick++ }
    val isTv = LocalIsTv.current
    // TV 左上角画质角标开关（settings 键 tvShowQualityBadge，
    // 默认关=不显，473 撤角标口径不变；设置里打开才显）。
    // 直读 settings 不走入参；showSettings 翻转时重读，
    // 播放页内改完设置关面板即生效
    val tvShowQualityBadge = remember(showSettings) {
        runCatching {
            SettingsStore(context)
                .getBoolean("tvShowQualityBadge", false)
        }.getOrDefault(false)
    }
    val tvFocusRequester = remember { FocusRequester() }
    val tvControlFocusRequester = remember { FocusRequester() }
    // TV 面板触发钮焦点归还：各触发钮一个 requester
    // （顶栏设置与底栏设置同时组合，
    // 必须分开；选集/倍速横竖屏互斥共用一个）。
    // 打开面板时记 target，关闭时仲裁 effect 归还该钮。
    val tvEpisodesFocusRequester = remember { FocusRequester() }
    val tvQualityFocusRequester = remember { FocusRequester() }
    val tvSpeedFocusRequester = remember { FocusRequester() }
    val tvSettingsFocusRequester = remember { FocusRequester() }
    val tvSettingsTopFocusRequester = remember { FocusRequester() }
    val tvCastFocusRequester = remember { FocusRequester() }
    var tvPanelReturnTarget by remember {
        mutableStateOf<String?>(null)
    }
    // TV 有效值门控：不自动 PiP / 不后台播放（盒子按 Home
    // 应暂停释放解码器），不改用户设置存储，手机口径不变
    val effectiveBackgroundPlay = backgroundPlay && !isTv
    val effectiveAutoPip = autoPip && !isTv
    val effectiveDanmaku = danmakuOverride ?: danmakuEnabled
    var gestureText by remember { mutableStateOf("") }
    // 初值即当前时刻，顶栏首帧就有时钟不跳宽（关时钟为空）
    var clockText by remember(showClock) {
        mutableStateOf(
            if (showClock) {
                SimpleDateFormat("HH:mm", Locale.getDefault())
                    .format(Date())
            } else {
                ""
            }
        )
    }
    // 467 顶栏右胶囊网速（对齐 iOS/参考图）：开关开才轮询
    var netSpeedText by remember(showSpeedMeter) { mutableStateOf("") }
    var outroSkippedChapter by remember { mutableIntStateOf(-1) }
    var danmakuItems by remember { mutableStateOf<List<DanmakuItem>>(emptyList()) }
    // Batch 2：播放设置 / A-B / 画面 EQ / 恢复链状态
    val scope = rememberCoroutineScope()
    val isInPip by PipController.isInPip
    var muted by remember(request.drama.id) { mutableStateOf(startMuted) }
    var sleepEndEpisode by remember { mutableStateOf(false) }
    var abAMs by remember(request.drama.id) { mutableStateOf<Long?>(null) }
    var abBMs by remember(request.drama.id) { mutableStateOf<Long?>(null) }
    var eqBrightness by remember { mutableIntStateOf(0) }
    var eqContrast by remember { mutableIntStateOf(0) }
    var eqSaturation by remember { mutableIntStateOf(0) }
    var videoAspect by remember { mutableFloatStateOf(0f) }
    // 439 实际视频高：未知画质标签回填真实高度
    var videoHeightPx by remember { mutableIntStateOf(0) }
    // 521 实际视频宽：与高一起算实际档纠正当前标签
    var videoWidthPx by remember { mutableIntStateOf(0) }
    // 471 播放方向：短剧默认竖屏（点开不自动横屏，
    // 手动全屏仍可横）；普通横版剧保持 439 口径自动
    // 横屏，竖版默认竖屏，未知先竖屏等尺寸。475 全修：
    // 手动切过方向后跨集保留（上下滑/自动切集都不回弹，
    // 换剧或退播放页才重置）；短剧时长判定闩锁，切集
    // durationMs 清零不翻假；尺寸比例稳定 400ms 才作
    // 自动方向依据，防瞬时误报把横版判竖版；误判时
    // 全屏钮恒可手动覆盖。TV 恒横屏不参与。
    // 短剧判定：源标记 contentType=drama / 已知短剧源 /
    // 多集(>=30)且单集<=12分钟，三者任一（普通剧单集
    // 40分钟上下不会误判）
    var manualOrientation by remember(request.drama.id) {
        mutableStateOf(false)
    }
    var shortDramaLatched by remember(request.drama.id) {
        mutableStateOf(false)
    }
    val isShortDrama = request.drama.contentType == "drama" ||
        request.drama.source in setOf(
            "lvguo", "hgai", "ai2048", "douyin", "xifan",
        ) || shortDramaLatched ||
        (request.chapters.size >= 30 &&
            durationMs in 1..(12 * 60 * 1000L))
    LaunchedEffect(request.drama.id, durationMs) {
        if (request.chapters.size >= 30 &&
            durationMs in 1..(12 * 60 * 1000L)
        ) {
            shortDramaLatched = true
        }
    }
    val isLandscapeVideo = videoAspect > 1f
    var stableVideoAspect by remember(request.drama.id) {
        mutableFloatStateOf(0f)
    }
    LaunchedEffect(videoAspect) {
        if (videoAspect > 0f) {
            delay(400L)
            stableVideoAspect = videoAspect
        }
    }
    LaunchedEffect(request.drama.id, isTv) {
        if (!isTv) {
            manualOrientation = false
            context.findActivity()?.requestedOrientation =
                ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
        }
    }
    LaunchedEffect(stableVideoAspect, isTv, manualOrientation, isShortDrama) {
        if (isTv || stableVideoAspect <= 0f || manualOrientation) {
            return@LaunchedEffect
        }
        if (stableVideoAspect <= 1f || isShortDrama) {
            // 471 短剧/竖版默认竖屏，不自动横屏
            context.findActivity()?.requestedOrientation =
                ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
        } else {
            // 439 普通横版自动横屏（手动切竖后不回弹）
            context.findActivity()?.requestedOrientation =
                ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        }
    }
    // 525 当前播变体实际画质只显画质：轨道宽高算
    // 实际档（名义 720 实际 1080 显 1080P），拿不
    // 到实际档显名义档，未知回填真实高（439 口径）。
    // 只许用于当前播变体（底栏钮/面板选中/TV 角
    // 标），非当前线用 nominalQualityLabelOf。
    fun qualityLabelOf(v: UiVariant): String {
        val tier = actualQualityTier(
            videoWidthPx, videoHeightPx,
        )
        if (tier > 0) return tier.toString() + "P"
        if (qualityTierOf(v.quality) <= 0 &&
            videoHeightPx > 0 && !v.isExternalOrWeb
        ) {
            return qualityTierOf(videoHeightPx)
                .toString() + "P"
        }
        return qualityOnlyLabelOf(v)
    }

    /** 525 非当前线名义画质：只显画质不显线路名。 */
    fun nominalQualityLabelOf(v: UiVariant): String =
        qualityOnlyLabelOf(v)
    var overrideVariant by remember { mutableStateOf<UiVariant?>(null) }
    var overrideChapter by remember { mutableIntStateOf(-1) }
    var loadTick by remember { mutableIntStateOf(0) }
    var pendingStartMs by remember(request.drama.id) {
        mutableLongStateOf(request.startPositionMs)
    }
    var loadStartedAt by remember { mutableLongStateOf(0L) }
    var loadStartPosMs by remember { mutableLongStateOf(0L) }
    var firstFrameSeen by remember { mutableStateOf(false) }
    var recovering by remember { mutableStateOf(false) }
    // 恢复链是否正有一轮在跑（退避/重取址中）。reloadWith 派发后
    // recovering 保持 true（UI 转圈+看门狗抑制），但 inFlight 必须
    // 复位——否则重装源再报错会被 startRecovery 入口吞掉，恢复链
    // 死锁、永远黑屏转圈（日记 09:35 换到 403 变体后无下文即此）
    var recoveryInFlight by remember { mutableStateOf(false) }
    // 恢复链代际：切集/重置/新一轮恢复都递增。旧恢复协程
    // 在退避/重取址 await 后必须核对代际，否则切集后它
    // 拿着旧集变体 reloadWith，把新集串播成旧集内容
    var recoveryGeneration by remember { mutableIntStateOf(0) }
    var recoveryText by remember { mutableStateOf("") }
    var failureText by remember { mutableStateOf("") }
    var attempts by remember { mutableIntStateOf(0) }
    var refreshes by remember { mutableIntStateOf(0) }
    var chainStartedAt by remember { mutableLongStateOf(0L) }
    var successCleared by remember { mutableStateOf(false) }
    var formatConfirmUsed by remember { mutableStateOf(false) }
    var reresolveUsed by remember { mutableIntStateOf(0) }
    var excludedUrls by remember { mutableStateOf<Set<String>>(emptySet()) }
    var deadHosts by remember { mutableStateOf<Set<String>>(emptySet()) }
    // 504 本会话坏线集（siteId 优先、纯线路名兜底）：
    // excludedUrls 只认 URL，重取址换新签名 URL 的同线
    // 会被当新线再选；坏线记入后选线只作降权偏好（有
    // 异线可选才避开，全同线时照旧可选，不把唯一线
    // 判死）。切集/手动重试随 resetRecoveryBudget 清。
    var failedSiteKeys by remember {
        mutableStateOf<Set<String>>(emptySet())
    }
    var hostFailCounts by remember { mutableStateOf<Map<String, Int>>(emptyMap()) }
    // 375 首帧后停滞按主机记账（日记#358 同主机同位置
    // 五代重演）：二次停滞判死主机换线，不被首帧清零
    var stallHostCounts by remember {
        mutableStateOf<Map<String, Int>>(emptyMap())
    }
    var highWaterPosMs by remember { mutableLongStateOf(0L) }
    var lastReason by remember { mutableStateOf("") }
    // 301 日记#247后台切集:后台不跑首帧看门狗/恢复链,
    // 回前台attach载入后再计预算;PiP可见仍算前台
    var appForeground by remember { mutableStateOf(true) }
    var prefetchedChapter by remember { mutableIntStateOf(-1) }
    // libmpv 内核（带密钥 MP4）：非空即当前流在 mpv 上播，
    // 系统内核 ExoPlayer 停住让位；控件经下方 do* 助手分发，
    // 状态（playing/buffering/首帧/进度）由引擎回调+轮询同步
    var mpvEngine by remember { mutableStateOf<MpvEngine?>(null) }
    // 播放器优先级（用户定，手机/TV 同口径）：优先系统内核 Exo、其次
    // 内置 libmpv，谁好播用谁。系统核失败/起播超时/停滞
    // 时同址自动切内置核试播（记入此集防来回横跳）；
    // 内置核也失败则走恢复链换线，新线仍系统核优先。
    // 带密钥 MP4 系统核解不了、恒走内置核，不在此列。
    var mpvFallbackUrls by remember {
        mutableStateOf<Set<String>>(emptySet())
    }
    var mpvSurfaceView by remember {
        mutableStateOf<android.view.SurfaceView?>(null)
    }
    var noticeText by remember { mutableStateOf("") }
    // mpv 事件桥：引擎监听长驻、闭包会冻住旧章节状态，
    // 经 trigger 每帧刷新到最新一版（同 recoveryTrigger 口径）
    val mpvEventTrigger = remember {
        object {
            var onFirstFrame: (() -> Unit)? = null
            var onEnded: (() -> Unit)? = null
            var onError: ((String) -> Unit)? = null
        }
    }
    // 275 抖音式整块切集：dragY 用 Animatable 驱动 graphicsLayer
    // translationY（绘制期读值，拖动不重组整页）；视频+弹幕+
    // chrome 内层块与目标封面卡同速跟手，松手过 1/4 屏或甩速
    // 达标 animateTo 全屏后切集归零，否则 spring 回弹。
    // settling 期间锁手势+chrome，防动画中途二次拖拽串集。
    val episodeDragY = remember { Animatable(0f) }
    var episodeDragTarget by remember { mutableIntStateOf(-1) }
    var episodeDragging by remember { mutableStateOf(false) }
    var episodeSettling by remember { mutableStateOf(false) }
    var playerViewRef by remember { mutableStateOf<PlayerView?>(null) }
    // 恢复链入口（variant 定义后赋值，listener 经此转发，避免前向引用）
    val recoveryTrigger = remember {
        object {
            var fn: ((String, String, PlaybackException?) -> Unit)? = null
        }
    }
    val endedTrigger = remember { object { var fn: (() -> Unit)? = null } }
    // 285 播完门闩：同一集同一次装载（loadStartedAt 为装载标记）
    // 只处理一次 ended。切集时预置为（目标集，旧装载标记），
    // 新集变体未到、旧流仍在播期间迟到的 STATE_ENDED/END_FILE
    // 据此吞掉，不许拿新集号再跳一集；新集真正装载后标记变化
    // 自动重新武装。重复 ended 同理吞掉（否则「播完本集」定时
    // 首触发已消费、次触发会落进自动下一集）。
    val endedGate = remember {
        object {
            var chapter: Int = -1
            var loadMark: Long = 0L
            // true=本装载的 ended 已消费；false=切集预置的
            // 迟到吞噬。用户 seek 回去重看时只清已消费的，
            // 预置的不能清（清了旧流迟到 ended 会串集）
            var consumed: Boolean = false
        }
    }

    // Batch 7 影子预开（4.23，对齐 iOS PlaybackEngine.prepareNextEpisodeShadow）：
    // 当前集首帧后把下一集在静音暂停的影子播放器里预开到 STATE_READY，
    // 切集时整机接管秒切。影子无画面（ExoPlayer 无 surface 不出首帧），
    // 就绪门槛只能用 STATE_READY，这点与 iOS 首帧就绪不同，如实标注。
    // 状态不进 Compose（UI 不读），只放 holder；generation 防并发预开串扰。
    val shadow = remember {
        object {
            var player: ExoPlayer? = null
            var chapter: Int = -1
            var url: String = ""
            var ready: Boolean = false
            var generation: Int = 0
            var listener: Player.Listener? = null
            // 接管登记：load effect 据此跳过重装源；variant 未到不许消费
            var adoptedChapter: Int = -1
            var adoptedUrl: String = ""
            var quality: Int = 0
        }
    }
    fun releaseShadow() {
        shadow.generation++
        shadow.player?.let { sp ->
            shadow.listener?.let { runCatching { sp.removeListener(it) } }
            runCatching { sp.release() }
        }
        shadow.player = null; shadow.chapter = -1
        shadow.url = ""; shadow.ready = false; shadow.listener = null
        shadow.quality = 0
    }
    fun prepareShadowFor(chapter: Int) {
        // 只给站源预开：本地下载切集直达不需要影子（iOS 同口径）
        if (request.chapterVariants.isNotEmpty()) return
        // 275 双向影子：首帧后预开下一集；用户下拉拖向上一集
        // 时按意图预开上一集（单影子槽，方向以最近意图为准）
        if (chapter !in request.chapters.indices ||
            chapter == chapterIndex
        ) return
        val gen = ++shadow.generation
        scope.launch {
            // 首帧刚出时当前集还在攒初始缓冲，影子取流+
            // 拉分片立刻并行会与当前集抢带宽/实例池；
            // 延后 1.5s 再预开（快切浏览时影子本就用不
            // 上，延后期间切走 generation 作废不白跑）
            delay(1_500)
            // 375 影子让行：当前集缓冲领先 <10s 时等它攒够
            // （至多再等 15s），不与当前集抢同一 CDN 带宽
            var waited = 0L
            while (waited < 15_000L) {
                val buffered = mpvEngine?.bufferedMs()
                    ?: PlaybackHolder.peek()?.bufferedPosition ?: 0L
                if (buffered - positionMs >= 10_000L) break
                delay(1_000)
                waited += 1_000L
                if (gen != shadow.generation) return@launch
            }
            if (gen != shadow.generation) return@launch
            // 等满 15s 领先仍 <5s 说明当前集带宽吃紧
            // （高码率垫子攒不到 10s），跳过影子不抢
            // 带宽，当前集不卡优先于下一集秒切
            val leadMs = (mpvEngine?.bufferedMs()
                ?: PlaybackHolder.peek()?.bufferedPosition ?: 0L) -
                positionMs
            if (waited >= 15_000L && leadMs < 5_000L) {
                DiaryStore.add(
                    "影子预开跳过：当前集缓冲领先 ${leadMs}ms 带宽吃紧",
                )
                return@launch
            }
            val variants = runCatching { onPeekVariants(chapter) }
                .getOrDefault(emptyList())
            // 窥探期间已切集/已释放/已有更新的预开：本轮作废
            if (gen != shadow.generation) return@launch
            // 525 影子挑档与正播同口径：手动档延续
            // （同档最稳线、无同档取不高于它的最高
            // 档），未手动默认最优流畅（受卡顿降档
            // 上限约束），免接管后画质不符重装
            val playable = variants.filter {
                it.url.isNotBlank() && it.isPlayable
            }
            val v = if (userPickedQuality &&
                preferredQuality > 0
            ) {
                optimalVariant(
                    playable,
                    capTier = qualityTierOf(preferredQuality),
                )
            } else {
                optimalVariant(playable, autoQualityCap)
            } ?: return@launch
            if (shadow.player != null && shadow.chapter == chapter &&
                shadow.url == v.url
            ) {
                return@launch // 同集同址已预开，不重复建
            }
            // 带密钥 MP4 走 libmpv、无影子接管：不预开，
            // 切集时 load effect 正常装载 mpv
            if (usesMpvKernel(v)) {
                DiaryStore.add("影子预开跳过：第${chapter + 1}集为加密MP4（libmpv）")
                return@launch
            }
            releaseShadow()
            val sp = KernelPlayerFactory.buildShadow(context)
            shadow.player = sp; shadow.chapter = chapter; shadow.url = v.url
            shadow.quality = v.quality
            shadow.ready = false
            val shadowListener = object : Player.Listener {
                override fun onPlaybackStateChanged(state: Int) {
                    if (shadow.player === sp && state == Player.STATE_READY) {
                        shadow.ready = true
                    }
                }
                override fun onPlayerError(error: PlaybackException) {
                    // 已被接管/替换的旧影子报错不许误杀现任
                    if (shadow.player !== sp) return
                    DiaryStore.add(
                        "影子预开失败，已释放：第${chapter + 1}集 " +
                            error.errorCodeName
                    )
                    releaseShadow()
                }
            }
            shadow.listener = shadowListener
            sp.addListener(shadowListener)
            runCatching {
                sp.setMediaSource(
                    mediaSourceFor(
                        context, v,
                        title = request.drama.title,
                        episodeLabel = request.chapters.getOrNull(chapter)
                            ?.let { it.episodeLabel.ifBlank { it.title } } ?: "",
                        coverUrl = request.drama.coverUrl,
                        sourceId = request.drama.source.ifEmpty { null },
                    )
                )
                sp.prepare()
            }.onFailure {
                DiaryStore.add(
                    "影子预开失败，已释放：第${chapter + 1}集 ${it.message ?: ""}"
                )
                if (shadow.player === sp) releaseShadow()
            }
        }
    }
    // listener 长驻捕获的 prepareShadowFor 会冻住旧 request/回调，
    // 经 trigger 每帧刷新到最新一版（同 recoveryTrigger 口径）
    val shadowTrigger = remember { object { var fn: ((Int) -> Unit)? = null } }
    shadowTrigger.fn = { prepareShadowFor(it) }
    // 退页/内存吃紧释放影子：影子是纯投机占用，系统喊紧先还它
    DisposableEffect(Unit) {
        val callbacks = object : ComponentCallbacks2 {
            override fun onTrimMemory(level: Int) {
                if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
                    releaseShadow()
                }
            }
            override fun onConfigurationChanged(
                newConfig: android.content.res.Configuration,
            ) = Unit
            override fun onLowMemory() = releaseShadow()
        }
        val appContext = context.applicationContext
        appContext.registerComponentCallbacks(callbacks)
        onDispose {
            appContext.unregisterComponentCallbacks(callbacks)
            releaseShadow()
        }
    }

    // 切集/开关变化时加载本集弹幕（模块无弹幕能力时回调空表）
    LaunchedEffect(chapterIndex, effectiveDanmaku, danmakuPrefs.words, danmakuPrefs.merge) {
        danmakuItems = emptyList()
        if (effectiveDanmaku && request.chapterVariants.isEmpty()) {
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

    // 内核切换/影子接管会整机换播放器，player 必须是状态；
    // 首次 acquire 的音量/倍速/播放意图只在 remember 初始化时套一次，
    // 重组不重置（换机时各路径手动重套）
    var player by remember {
        mutableStateOf(
            PlaybackHolder.acquire(context).apply {
                playWhenReady = true
                volume = if (startMuted) 0f else 1f
                setPlaybackParameters(PlaybackParameters(defaultSpeed))
            }
        )
    }
    // 双核控件分发：mpvEngine 非空时一切播控走 mpv，
    // 否则系统内核。UI/手势/恢复链只认这组助手，不直摸 player
    fun curPosMs(): Long =
        mpvEngine?.positionMs() ?: player.currentPosition.coerceAtLeast(0)
    fun curBufferedMs(): Long =
        mpvEngine?.bufferedMs() ?: player.bufferedPosition
    fun doPlay() {
        intentPlaying = true
        val engine = mpvEngine
        if (engine != null) engine.play() else player.play()
    }
    fun doPause() {
        // 423 暂停即记进度并排同步，不等 10 秒 tick
        if (recordHistory && intentPlaying) {
            onProgress(chapterIndex, curPosMs(), durationMs)
        }
        intentPlaying = false
        // 暂停即停转圈：缓冲中暂停后引擎不再推进，
        // buffering 残留会盖着暂停画面一直转
        buffering = false
        val engine = mpvEngine
        if (engine != null) engine.pause() else player.pause()
    }
    fun doToggle() {
        // 认意图不认 playing：缓冲中 playing=false 但
        // 意图是播，按键应暂停（双核同口径）
        if (intentPlaying) doPause() else doPlay()
    }
    fun doSeek(ms: Long) {
        // 285 播完后 seek 回去重看：重新武装播完门闩，
        // 否则第二次播到片尾被门闩吞掉、不自动下一集。
        // 只清已消费的，切集预置的迟到吞噬不清
        if (endedGate.consumed) {
            endedGate.chapter = -1
            endedGate.consumed = false
        }
        // 同步轮询位置：恢复链 keepPos 取 maxOf(curPos,
        // positionMs)，seek 后不更新会拿 seek 前旧位置续播
        positionMs = ms.coerceAtLeast(0L)
        // seek 乐观置缓冲：不等引擎回调+800ms 门槛，
        // TV 拖完立刻有转圈反馈；缓存内 seek 引擎
        // READY/restart 回调与轮询会清掉。暂停态 seek
        // 不置缓冲：mpv 暂停 seek 不发缓冲结束回调、
        // 轮询 settle 又要求在播，旧版永久转圈
        buffering = intentPlaying
        val engine = mpvEngine
        if (engine != null) {
            engine.seekTo(ms)
        } else {
            player.seekTo(ms.coerceAtLeast(0))
        }
    }
    fun doSeekBy(deltaMs: Long) {
        buffering = intentPlaying
        val engine = mpvEngine
        if (engine != null) {
            engine.seekBy(deltaMs)
        } else {
            player.seekTo((player.currentPosition + deltaMs).coerceAtLeast(0))
        }
    }
    // TV scrub 松手提交：目标钳在片尾前 2s（seek 到 duration
    // 会触发播完/自动下一集），提交前先清 scrub 态防轮询
    // 拿旧位置覆盖预览，播放中 seek 后确保恢复播放
    fun tvCommitSeek(targetMs: Long) {
        val clamped = if (durationMs > 4_000L) {
            targetMs.coerceIn(0L, durationMs - 2_000L)
        } else {
            targetMs.coerceAtLeast(0L)
        }
        val wasPlaying = intentPlaying
        tvKeyScrubTargetMs = null
        tvKeyScrubCode = null
        tvSliderScrubbing = false
        scrubbing = false
        doSeek(clamped)
        if (wasPlaying) doPlay()
        gestureText = formatTime(clamped)
        pokeChrome()
    }
    fun tvClearScrub() {
        tvKeyScrubTargetMs = null
        tvKeyScrubCode = null
        tvSliderScrubbing = false
        scrubbing = false
    }
    fun applyMuted(value: Boolean) {
        mpvEngine?.setMuted(value)
        player.volume = if (value) 0f else 1f
    }
    fun applySpeed(value: Float) {
        mpvEngine?.setSpeed(value)
        player.setPlaybackParameters(PlaybackParameters(value))
    }
    fun releaseMpv() {
        mpvEngine?.release()
        mpvEngine = null
    }
    // 退页释放 mpv（不进 holder/迷你窗：引擎随页生随页死；
    // 系统内核的后台/小窗续播不受影响）
    DisposableEffect(Unit) {
        onDispose { releaseMpv() }
    }
    // 后台播放：绑定 MediaSession 服务（媒体通知/锁屏播控）；关后台播放不绑
    DisposableEffect(effectiveBackgroundPlay) {
        var future: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null
        if (effectiveBackgroundPlay) {
            if (Build.VERSION.SDK_INT >= 33) {
                runCatching {
                    val activity = context.findActivity()
                    if (activity != null &&
                        ContextCompat.checkSelfPermission(
                            context, android.Manifest.permission.POST_NOTIFICATIONS,
                        ) != android.content.pm.PackageManager.PERMISSION_GRANTED
                    ) {
                        activity.requestPermissions(
                            arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7,
                        )
                    }
                }
            }
            future = MediaController.Builder(
                context,
                SessionToken(
                    context,
                    android.content.ComponentName(context, PlaybackService::class.java),
                ),
            ).buildAsync()
        }
        onDispose { future?.let { MediaController.releaseFuture(it) } }
    }
    // 保持屏幕常亮：267 修竞态——旧版 playing 每次翻转
    // DisposableEffect 先 clear 再 add，且退页/feed 清理
    // 互相踩。改为状态驱动 add/clear，退页才清。
    // 正在播放恒不息屏（设置关也一样），暂停按设置
    LaunchedEffect(keepScreenAwake, playing, isTv) {
        val window = context.findActivity()?.window
        // TV 暂停清常亮（不挡屏保/防烧屏），播放中恒常亮；
        // 手机口径不变（暂停按 keepScreenAwake 设置）
        if (playing || (keepScreenAwake && !isTv)) {
            window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }
    DisposableEffect(Unit) {
        onDispose {
            context.findActivity()?.window?.clearFlags(
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
            )
        }
    }

    DisposableEffect(player) {
        val listener = object : Player.Listener {
            // mpv 播时系统内核已停住让位，其回调一律不许
            // 覆盖 mpv 同步过来的状态
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (mpvEngine == null) playing = isPlaying
            }
            override fun onPlaybackStateChanged(state: Int) {
                if (mpvEngine != null) return
                buffering = state == Player.STATE_BUFFERING
                if (state == Player.STATE_ENDED) endedTrigger.fn?.invoke()
            }
            override fun onRenderedFirstFrame() {
                if (mpvEngine != null) return
                // 275 分段日记：装载起点到首帧（与冷启动分段
                // 对照，区分取流慢还是缓冲慢）
                if (!firstFrameSeen && loadStartedAt > 0) {
                    DiaryStore.add(
                        "播放分段：第${chapterIndex + 1}集 " +
                            "装载到首帧" +
                            "${System.currentTimeMillis() - loadStartedAt}ms",
                    )
                }
                firstFrameSeen = true
                buffering = false
                // 301 首帧即作废旧恢复链,防迟到恢复切回上一集(#248)
                recoveryGeneration++
                recovering = false; recoveryInFlight = false
                // 379 首帧不清恢复预算：attempts/refreshes
                // 只在 375 成功门槛（推进30s/缓冲领先10s，
                // 轮询处）清零。旧版首帧即清，停滞-恢复-
                // 首帧-再停滞无限循环永不触 6 次/75s 上限。
                // 链时钟重基准到首帧时刻，免成功播放/暂停
                // 时长算进下一链 75s 预算误判终局
                if (chainStartedAt != 0L) {
                    chainStartedAt = System.currentTimeMillis()
                }
                recoveryText = "" // 374 首帧无条件清恢复文字，防残留盖画面双圈
                if (prefetchedChapter != chapterIndex &&
                    request.chapterVariants.isEmpty()
                ) {
                    prefetchedChapter = chapterIndex
                    onPrefetchNeighbors(chapterIndex)
                    // 首帧后预开下一集影子（4.23）；最后一集 prepare 内自拦
                    shadowTrigger.fn?.invoke(chapterIndex + 1)
                }
            }
            override fun onVideoSizeChanged(
                videoSize: androidx.media3.common.VideoSize,
            ) {
                if (videoSize.height > 0 && videoSize.width > 0) {
                    videoHeightPx = if (
                        videoSize.unappliedRotationDegrees % 180 == 90
                    ) videoSize.width else videoSize.height
                    videoWidthPx = if (
                        videoSize.unappliedRotationDegrees % 180 == 90
                    ) videoSize.height else videoSize.width
                    // 300 旋转元数据:90/270度显示比例取倒数
                    val raw = videoSize.width *
                        videoSize.pixelWidthHeightRatio / videoSize.height
                    videoAspect = if (
                        videoSize.unappliedRotationDegrees % 180 == 90
                    ) 1f / raw else raw
                }
            }
            override fun onTracksChanged(
                tracks: androidx.media3.common.Tracks,
            ) {
                // 音频模式判定（4.28）：有音轨无视频轨 = 纯音频源
                hasVideoTrack = tracks.groups.any {
                    it.type == C.TRACK_TYPE_VIDEO && it.length > 0
                }
            }
            override fun onPlayerError(error: PlaybackException) {
                if (mpvEngine != null) return
                buffering = false
                recoveryTrigger.fn?.invoke(
                    "open_exception", error.message ?: "播放器报错", error,
                )
            }
        }
        player.addListener(listener)
        // 298 影子接管换 player 时尺寸回调不重放，从现值播种，
        // 免横竖判定卡在未知、横屏按钮一直禁用
        if (mpvEngine == null && player.videoSize.height > 0 &&
            player.videoSize.width > 0
        ) {
            val raw = player.videoSize.width *
                player.videoSize.pixelWidthHeightRatio /
                player.videoSize.height
            videoAspect = if (
                player.videoSize.unappliedRotationDegrees % 180 == 90
            ) 1f / raw else raw
            videoHeightPx = if (
                player.videoSize.unappliedRotationDegrees % 180 == 90
            ) player.videoSize.width else player.videoSize.height
            videoWidthPx = if (
                player.videoSize.unappliedRotationDegrees % 180 == 90
            ) player.videoSize.height else player.videoSize.width
        }
        onDispose {
            if (recordHistory) {
                onProgress(chapterIndex, curPosMs(), durationMs)
            }
            player.removeListener(listener)
            // player 归 PlaybackHolder 所有，退页不释放（后台/小窗续播）；
            // 显式返回/PiP 关闭由 onBack 路径 release
        }
    }

    // 后台播放 + 自动小窗：登记 PiP 动作，退后台时 MainActivity 调用
    DisposableEffect(player, effectiveBackgroundPlay, effectiveAutoPip, videoAspect, playing) {
        val action: () -> Boolean = {
            val activity = context.findActivity()
            if (effectiveBackgroundPlay && effectiveAutoPip && playing &&
                activity != null && !activity.isInPictureInPictureMode
            ) {
                runCatching {
                    activity.enterPictureInPictureMode(
                        PictureInPictureParams.Builder()
                            .setAspectRatio(
                                // 263 竖屏视频小窗适配：用真实
                                // 比例（9:16 等），不再写死 16:9
                                Rational(
                                    ((if (videoAspect > 0f) {
                                        videoAspect
                                    } else {
                                        16f / 9f
                                    }).coerceIn(1f / 2.39f, 2.39f) * 1000)
                                        .toInt(), 1000,
                                ),
                            ).build()
                    )
                }.getOrDefault(false)
            } else {
                false
            }
        }
        PipController.enterPip = action
        PipController.playerActive = true
        onDispose {
            if (PipController.enterPip === action) {
                PipController.enterPip = null
                PipController.playerActive = false
                // 关残留 autoEnter：离播放页后退后台不再自动小窗
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    runCatching {
                        context.findActivity()?.setPictureInPictureParams(
                            PictureInPictureParams.Builder()
                                .setAutoEnterEnabled(false).build(),
                        )
                    }
                }
            }
        }
    }
    // PiP 参数持续同步：真实视频比例（钳制 1/2.39..2.39）+ 三动作播控
    fun buildPipParams(): PictureInPictureParams {
        val ratio = (if (videoAspect > 0f) videoAspect else 16f / 9f)
            .coerceIn(1f / 2.39f, 2.39f)
        fun action(code: Int, icon: Int, title: String, act: String, enabled: Boolean): RemoteAction {
            val intent = Intent(PipController.ACTION_PIP_CONTROL)
                .setPackage(context.packageName)
                .putExtra(PipController.EXTRA_PIP_ACTION, act)
            val pending = PendingIntent.getBroadcast(
                context, code, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            return RemoteAction(Icon.createWithResource(context, icon), title, title, pending)
                .apply { isEnabled = enabled }
        }
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational((ratio * 1000).toInt(), 1000))
            .setActions(
                listOf(
                    action(1, R.drawable.ic_pip_previous, "上一集", "prev", chapterIndex > 0),
                    action(
                        2,
                        if (intentPlaying) R.drawable.ic_pip_pause else R.drawable.ic_pip_play,
                        if (intentPlaying) "暂停" else "播放",
                        "toggle", true,
                    ),
                    action(
                        3, R.drawable.ic_pip_next, "下一集", "next",
                        chapterIndex < request.chapters.lastIndex,
                    ),
                )
            )
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setAutoEnterEnabled(effectiveBackgroundPlay && effectiveAutoPip && playing)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }
    LaunchedEffect(playing, chapterIndex, videoAspect, effectiveBackgroundPlay, effectiveAutoPip) {
        runCatching {
            context.findActivity()
                ?.setPictureInPictureParams(buildPipParams())
        }
    }
    // PiP 动作接收 + 通知自定义命令 handler（共用上下集入口，switchChapter 后赋值）
    val pipActionTrigger = remember { object { var fn: ((String) -> Unit)? = null } }
    DisposableEffect(Unit) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, intent: Intent?) {
                intent?.getStringExtra(PipController.EXTRA_PIP_ACTION)
                    ?.let { pipActionTrigger.fn?.invoke(it) }
            }
        }
        ContextCompat.registerReceiver(
            context, receiver,
            IntentFilter(PipController.ACTION_PIP_CONTROL),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        onDispose { runCatching { context.unregisterReceiver(receiver) } }
    }
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, player, effectiveBackgroundPlay, effectiveAutoPip) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> {
                    val inPip = context.findActivity()
                        ?.isInPictureInPictureMode == true
                    when {
                        inPip -> Unit // 小窗中继续播
                        // 305 音频模式不进小窗，后台直接续播
                        audioOnlyRef.v -> Unit
                        // 271 ON_PAUSE 不暂停（弹窗/多窗误判），
                        // 只尝试进小窗；真后台 ON_STOP 才暂停
                        effectiveAutoPip -> PipController.enterPip?.invoke()
                        else -> Unit
                    }
                }
                Lifecycle.Event.ON_RESUME -> {
                    appForeground = true
                    mpvEngine?.appForeground = true
                    // 回前台首帧预算重计,不拿后台等待扣预算
                    if (!firstFrameSeen && loadStartedAt > 0) {
                        loadStartedAt = System.currentTimeMillis()
                    }
                }
                Lifecycle.Event.ON_STOP -> {
                    val inPip = context.findActivity()
                        ?.isInPictureInPictureMode == true
                    appForeground = inPip
                    mpvEngine?.appForeground = inPip
                    if (!effectiveBackgroundPlay && !inPip && !audioOnlyRef.v) doPause() // 305 音频模式后台续播
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // 变体必须属于当前集：切集后新变体未到之前不许拿上一集的地址串播；
    // 恢复链选中的变体经 overrideVariant 直达，不受列表重置冲掉
    val variant = when {
        // 本地下载直达变体优先；空 url 落到 variants /
        // onNeedVariants 通道现取
        request.chapterVariants.getOrNull(chapterIndex)
            ?.takeIf { it.url.isNotBlank() } != null ->
            request.chapterVariants[chapterIndex]
        overrideVariant != null && overrideChapter == chapterIndex -> overrideVariant
        request.variantsChapterIndex == chapterIndex ->
            request.variants.getOrNull(variantIndex)
        else -> null
    }
    // 379 轮询协程（LaunchedEffect(player)）捕获的普通
    // val variant 是启动时快照，切集后日记主机记上一集；
    // 经 rememberUpdatedState 读当前变体
    val variantState = rememberUpdatedState(variant)
    // 521 换线/切集清旧实际宽高：新线尺寸未到前
    // 标签回名义，不拿旧线实际档假造新线
    LaunchedEffect(variant?.url, chapterIndex) {
        videoWidthPx = 0
        videoHeightPx = 0
        // 原盘大缓存口径随当前变体
        com.lvguo.video.playback.PlaybackTuning.remuxMode =
            variant?.let {
                it.quality >= 1440 ||
                    com.lvguo.video.playback.PlaybackTuning
                        .isRemuxLabel(it.label + " " + it.lineName)
            } ?: false
    }
    // 525 切集画质恢复：手动档延续（同档最稳线、
    // 无同档取不高于它的最高档），未手动每集默认
    // 最优流畅（受卡顿降档上限约束）。只在切集待
    // 恢复时执行一次，不干扰同集手动选档/恢复链；
    // 影子已接管本集时影子即同口径挑的线，不再改
    LaunchedEffect(
        request.variants, request.variantsChapterIndex,
        chapterIndex, pendingQualityRestore,
    ) {
        if (!pendingQualityRestore ||
            request.variantsChapterIndex != chapterIndex ||
            request.variants.isEmpty() ||
            overrideVariant != null
        ) {
            return@LaunchedEffect
        }
        if (shadow.adoptedChapter == chapterIndex) {
            pendingQualityRestore = false
            return@LaunchedEffect
        }
        val cap = if (userPickedQuality &&
            preferredQuality > 0
        ) {
            qualityTierOf(preferredQuality)
        } else {
            autoQualityCap
        }
        val chosen = optimalVariant(request.variants, cap)
        pendingQualityRestore = false
        if (chosen != null) {
            val index = request.variants.indexOf(chosen)
            if (index >= 0 && index != variantIndex) {
                variantIndex = index
            }
        }
    }
    // 截流变体真出首帧登记成功：防横跳不锁成功重进
    LaunchedEffect(firstFrameSeen, variant?.url) {
        val v = variant
        if (firstFrameSeen && v != null &&
            v.id.startsWith("captured-")
        ) {
            CapturedNativeOutcome.report(v.url, true)
        }
    }
    // 本地下载直达（chapterVariants 非空）：无重取址可用
    val isLocalSource = request.chapterVariants.isNotEmpty()

    fun hostOf(url: String): String =
        runCatching { java.net.URI(url).host ?: "" }.getOrDefault("")

    fun sanitizeRaw(raw: String): String =
        raw.replace(Regex("https?://\\S+"), "<地址>")
            .replace(Regex("(?i)(cookie|token|key)=[^&\\s]+"), "$1=<已隐藏>")
            .take(300)

    fun resetRecoveryBudget() {
        recoveryGeneration++
        attempts = 0; refreshes = 0; chainStartedAt = 0L
        successCleared = false; formatConfirmUsed = false; reresolveUsed = 0
        stallHostCounts = emptyMap(); highWaterPosMs = 0L
        shadow.adoptedChapter = -1; shadow.adoptedUrl = ""
        excludedUrls = emptySet(); deadHosts = emptySet(); hostFailCounts = emptyMap()
        failedSiteKeys = emptySet()
        mpvFallbackUrls = emptySet()
        recovering = false; recoveryText = ""; recoveryInFlight = false
    }

    fun switchChapter(target: Int, startMs: Long = 0L) {
        if (target !in request.chapters.indices || target == chapterIndex) return
        // 切集延续当前画质档（影子接管认影子档），新集
        // 变体到达后恢复，不归零降档；暂停态切集保持
        // 暂停（不自己出声），播完自动下一集时意图为播照常播
        val wasIntentPlaying = intentPlaying
        val curQuality = if (shadow.player != null &&
            shadow.chapter == target
        ) {
            shadow.quality
        } else {
            variant?.quality ?: 0
        }
        // 525 手动档才延续（不被恢复/降档后的当前
        // 档覆盖）；未手动不把自动档钉成延续档，新
        // 集照默认最优流畅挑（卡顿上限仍约束）
        if (userPickedQuality &&
            preferredQuality <= 0 && curQuality > 0
        ) {
            preferredQuality = curQuality
        }
        pendingQualityRestore = true
        intentPlaying = wasIntentPlaying
        // 切集作废未提交 scrub，防旧集目标落到新集/预览卡死
        tvClearScrub()
        if (recordHistory) {
            onProgress(chapterIndex, curPosMs(), durationMs)
        }
        // 影子接管判定先于 reset；
        // 非接管目标的影子直接释放，不留投机占用
        val shadowPlayer = shadow.player
        val canAdopt = shadowPlayer != null && shadow.chapter == target &&
            shadow.ready
        if (!canAdopt) {
            releaseShadow()
            // 301 切集先暂停上集,下集装载完自动播
            doPause()
            // 切集即重置首帧/缓冲/装载时钟：旧版残留
            // firstFrameSeen=true，取址期无圈、TV 30s
            // 准备看门狗不生效，旧集冻帧像卡死
            firstFrameSeen = false
            buffering = wasIntentPlaying
            loadStartedAt = System.currentTimeMillis()
            loadStartPosMs = startMs
        }
        resetRecoveryBudget()
        failureText = ""
        overrideVariant = null; overrideChapter = -1
        variantIndex = 0
        pendingStartMs = startMs
        positionMs = startMs
        // 285 新集时长未知先清零：不清则旧集时长残留，跳片尾/
        // 提前结束判定会拿旧时长算新集（进度 UI 均有 >0 守卫）
        durationMs = 0L
        // 300 切集不清 videoAspect:同尺寸新集尺寸回调可能
        // 不重放,清了横屏按钮永久禁用;同剧比例通常一致,
        // 新集竖版尺寸到达即锁回竖屏
        // 285 播完门闩预置（须在影子接管改 loadStartedAt 之前，
        // 记的是旧装载标记）：旧流迟到 ended 吞掉，见 endedGate
        endedGate.chapter = target
        endedGate.loadMark = loadStartedAt
        endedGate.consumed = false
        if (canAdopt && shadowPlayer != null) {
            // 接管系统内核影子前先放掉 mpv，免双声道
            releaseMpv()
            shadow.adoptedChapter = target
            shadow.adoptedUrl = shadow.url
            // 先摘登记再 adopt：影子从此是主播放器，
            // trim/退页的 releaseShadow 不许误放它
            shadow.player = null; shadow.chapter = -1
            shadow.url = ""; shadow.ready = false; shadow.quality = 0
            shadow.listener?.let {
                runCatching { shadowPlayer.removeListener(it) }
            }
            shadow.listener = null
            player = PlaybackHolder.adopt(shadowPlayer)
            // 影子 STATE_READY 不是首帧：surface 未绑时
            // 接管可能黑屏，旧版假认首帧+停转圈，黑屏无
            // 圈、看门狗也不生效。不假认：真首帧回调或
            // 轮询（在播+尺寸+位置推进）确认才撤圈，
            // 黑屏有转圈且首帧看门狗照常进恢复链
            firstFrameSeen = false
            loadStartedAt = System.currentTimeMillis()
            loadStartPosMs = startMs
            buffering = wasIntentPlaying
            player.volume = if (muted) 0f else 1f
            player.setPlaybackParameters(PlaybackParameters(speed))
            if (startMs > 0) player.seekTo(startMs)
            player.playWhenReady = wasIntentPlaying
            DiaryStore.add("切集影子接管：第${target + 1}集已预开，就绪秒切")
        }
        // 非接管分支内部 doPause 会翻意图，意图在此
        // 恢复为切集前（暂停切集保持暂停）
        intentPlaying = wasIntentPlaying
        chapterIndex = target
        // 切集即记新集：旧版只在切集前记旧集，新集
        // 要等 10 秒周期落盘，短看/播完连跳/切完
        // 立刻退出时历史停在旧集（看到第18集历史
        // 不更新）。起始位照记，位置随后周期补
        if (recordHistory) {
            onProgress(target, startMs, durationMs)
        }
        onChapterChange(target)
        if (canAdopt) {
            // 接管后 onRenderedFirstFrame 未必再触发，手动续上
            // 预取 + 下一集影子链；prefetchedChapter 置 -1 让
            // 首帧若真触发也能再走一遍（影子同集同址自跳过）
            prefetchedChapter = -1
            onPrefetchNeighbors(target)
            prepareShadowFor(target + 1)
        }
    }

    // 首帧即记当前集：播放页首集进入（收藏/历史点
    // 继续播放）旧版不即时落盘，只靠 10 秒周期/
    // 退出回报，短看、切后台被杀、直接回收藏页时
    // updatedAt 不刷新，条目停在「更早」不进「今天」，
    // 集数也停旧集。切集已有即记，首帧补齐首集；
    // 同集 0 位守卫在 recordProgress 内，不清零
    LaunchedEffect(firstFrameSeen, chapterIndex) {
        if (firstFrameSeen && recordHistory) {
            onProgress(chapterIndex, curPosMs(), durationMs)
        }
    }

    fun terminalFailure(reason: String, raw: String, is403: Boolean = false) {
        // 截流变体终局失败登记，防横跳锁只锁这类失败
        variant?.takeIf { it.id.startsWith("captured-") }
            ?.let { CapturedNativeOutcome.report(it.url, false) }
        recovering = false; recoveryText = ""; recoveryInFlight = false
        buffering = false // 终局失败停转圈，只留失败提示+重试/返回
        releaseShadow() // 终局失败不再投机预开下一集
        val symptom = when (reason) {
            "position_stalled_20s" -> "画面长时间没有进度"
            "early_completion" -> "视频提前结束"
            "open_exception" -> "视频打开失败"
            "swap_no_start" -> "切集后没有开始播放"
            else -> "播放器报错"
        }
        failureText = when {
            is403 -> "视频打开失败：播放节点拒绝访问（403），" +
                "已等待节点恢复并多次重试仍未成功。" +
                "可稍后重试、换一集或选择其他清晰度。"
            isLocalSource ->
                "$symptom，本地视频没能播放。可重试或重新下载，也可以改为在线播放。"
            else ->
                "$symptom，自动恢复未成功。可重试、换一集或选择其他清晰度。"
        } + "\n原始错误：${sanitizeRaw(raw)}"
        doPause()
        // 终局行是日记上报触发键（MainActivity 写「播放失败：」前缀）
        onError(failureText)
    }

    fun reloadWith(chosen: UiVariant, keepPosMs: Long) {
        if (!chosen.isPlayable) return
        // 本轮恢复已派发重装：放行下一次报错再进恢复链
        recoveryInFlight = false
        overrideVariant = chosen; overrideChapter = chapterIndex
        // 379 每代重装重新武装成功门槛：旧版 successCleared
        // 一集只清一次，后续恢复预算再无清零通路
        successCleared = false
        pendingStartMs = keepPosMs
        // 285 位置状态同步到续播点：不清则提前结束判定
        // maxOf(curPos, positionMs) 会拿重装前的旧位置误判
        positionMs = keepPosMs
        firstFrameSeen = false
        loadTick++
    }

    // 525 共用画质后台补齐：开面板/首帧后预取都走
    // 这里。缓存命中直接回填秒显；未命中后台查
    // （AppState 内各源并行+缓存+去重），面板不
    // 等它——当前源组先秒显，共用组到了再合并补
    // 上。切集后旧集结果只进缓存不串显新集。
    suspend fun loadSharedQuality(chapter: Int) {
        if (request.chapterVariants.isNotEmpty()) {
            return
        }
        sharedQualityCache[chapter]?.let { cached ->
            if (chapter == chapterIndex) {
                sharedQualityGroups = cached
                sharedQualityChapter = chapter
                sharedQualityLoading = false
            }
            return
        }
        if (!sharedQualityInFlight.add(chapter)) return
        if (chapter == chapterIndex) {
            sharedQualityLoading = true
        }
        try {
            val label = request.chapters
                .getOrNull(chapter)?.episodeLabel ?: ""
            val groups = onLoadSharedQuality(chapter, label)
            // 空结果不进 UI 缓存：开面板可重试（AppState
            // 60 秒负缓存防打源），不把失败钉死整集
            if (groups.isNotEmpty()) {
                sharedQualityCache =
                    sharedQualityCache + (chapter to groups)
            }
            if (chapter == chapterIndex) {
                sharedQualityGroups = groups
                sharedQualityChapter = chapter
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            // 共用查失败静默：面板只显当前源组，不缓存
            // 失败（AppState 侧有 60 秒负缓存防打源）
            if (chapter == chapterIndex) {
                sharedQualityGroups = emptyList()
                sharedQualityChapter = chapter
            }
        } finally {
            sharedQualityInFlight.remove(chapter)
            if (chapter == chapterIndex) {
                sharedQualityLoading = false
            }
        }
    }
    // 开面板触发补齐（缓存命中即秒齐，未命中后台补）
    LaunchedEffect(
        showQualityPanel, showSettings, chapterIndex, isTv,
    ) {
        if (isTv) return@LaunchedEffect
        if (!showQualityPanel && !showSettings) {
            return@LaunchedEffect
        }
        loadSharedQuality(chapterIndex)
    }
    // 525 首帧后后台预取共用画质：延后 2.5 秒不抢
    // 起播带宽/实例池，用户开面板时多半已补齐；
    // 切集/重装取消本轮（AppState 后台请求不中断，
    // 结果进其缓存），同集只查一轮靠缓存+在途集
    LaunchedEffect(chapterIndex, firstFrameSeen, isTv) {
        if (!firstFrameSeen) return@LaunchedEffect
        if (request.chapterVariants.isNotEmpty()) {
            return@LaunchedEffect
        }
        if (sharedQualityCache.containsKey(chapterIndex)) {
            return@LaunchedEffect
        }
        delay(2_500L)
        loadSharedQuality(chapterIndex)
    }

    /**
     * 525 手机画质分组（快捷弹窗+设置面板共用）：
     * 当前源组恒第一组秒显（不等待共用源），共用
     * 源组后台补齐后合并追加、不整表替换跳位；
     * 每组同画质多线折叠成一颗最稳代表线，选项
     * 只显画质（1080P）不显线路名，档位高到低排。
     * 选中按源+URL 判，当前播线标签用实际档。
     * 点选记手动档（切集延续、不被自动降档改），
     * 走 overrideVariant+reloadWith 保留进度与
     * 暂停意图（不强制播放）。
     */
    @Composable
    fun SharedQualityGroups(closeAfterPick: Boolean) {
        val current = variant
        // 当前源变体：本集 variants 全表优先，表未到
        // 至少当前播线一颗，面板打开即有可点选项
        val ownVariants = when {
            request.chapterVariants.isEmpty() &&
                request.variantsChapterIndex ==
                chapterIndex ->
                request.variants.filter { it.isPlayable }
            current != null && current.isPlayable ->
                listOf(current)
            else -> emptyList()
        }
        val ownGroup = if (ownVariants.isEmpty()) {
            null
        } else {
            SharedQualityGroup(
                sourceId = request.drama.source,
                sourceName = sourceName.ifBlank {
                    request.drama.source.ifBlank { "当前源" }
                },
                variants = ownVariants,
            )
        }
        // 共用组：缓存优先（切回已查集秒显），其次
        // 本集已补齐结果；旧集结果不串显
        val sharedGroups = sharedQualityCache[chapterIndex]
            ?: if (sharedQualityChapter == chapterIndex) {
                sharedQualityGroups
            } else {
                emptyList()
            }
        val sharedOwn = sharedGroups.firstOrNull {
            it.sourceId == request.drama.source
        }
        // 本源全表在手时共用表里的本源组不重复显
        // （合并追加不替换）；本源只有当前线一颗而
        // 共用表有本源全表时用共用表补全
        val groups = when {
            ownGroup != null &&
                (sharedOwn == null ||
                    ownVariants.size > 1) ->
                listOf(ownGroup) + sharedGroups.filter {
                    it.sourceId != request.drama.source
                }
            sharedGroups.isNotEmpty() -> sharedGroups
            ownGroup != null -> listOf(ownGroup)
            else -> emptyList()
        }
        // 当前播变体属哪源：异源变体 id 带
        // "shared:<sourceId>:" 前缀（AppState 赋值），
        // 无前缀认本源（恢复链换回本源线自动归位）
        val playingSourceId = current?.id
            ?.takeIf { it.startsWith("shared:") }
            ?.removePrefix("shared:")
            ?.substringBefore(':')
            ?.takeIf { it.isNotBlank() }
            ?: request.drama.source
        Column(Modifier.fillMaxWidth()) {
            groups.forEachIndexed { groupIndex, group ->
                if (groupIndex > 0) {
                    Spacer(Modifier.height(12.dp))
                }
                Text(
                    if (groupIndex == 0) sourceName.ifBlank { "自动线路" } else "备用线路",
                    fontSize = 16.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.White,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(6.dp))
                val collapsed = collapseQualityVariants(
                    group.variants,
                    if (group.sourceId == playingSourceId) {
                        current?.url
                    } else {
                        null
                    },
                )
                collapsed.chunked(3)
                    .forEachIndexed { rowIndex, row ->
                        if (rowIndex > 0) {
                            Spacer(Modifier.height(6.dp))
                        }
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement =
                                Arrangement.spacedBy(6.dp),
                        ) {
                            row.forEach { item ->
                                val selected = current != null &&
                                    group.sourceId ==
                                    playingSourceId &&
                                    item.url == current.url
                                PlayerSettingsChip(
                                    if (selected) {
                                        qualityLabelOf(item)
                                    } else {
                                        nominalQualityLabelOf(item)
                                    },
                                    selected = selected,
                                    ellipsis = true,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    if (!selected) {
                                        // 手动选档：切集
                                        // 延续、不自动降
                                        userPickedQuality = true
                                        autoQualityCap = 0
                                        if (item.quality > 0) {
                                            preferredQuality =
                                                item.quality
                                        }
                                        // 保留进度+暂停：
                                        // 不翻 intentPlaying
                                        reloadWith(
                                            item, curPosMs(),
                                        )
                                    }
                                    if (closeAfterPick) {
                                        showQualityPanel = false
                                    }
                                }
                            }
                            repeat(3 - row.size) {
                                Spacer(Modifier.weight(1f))
                            }
                        }
                    }
            }
            // 共用源还在后台补：只在底部小字提示，
            // 当前源选项已可点，不阻塞不遮挡
            if (sharedQualityLoading &&
                sharedGroups.isEmpty() &&
                request.chapterVariants.isEmpty()
            ) {
                Spacer(Modifier.height(10.dp))
                Text(
                    "共用源画质加载中…",
                    fontSize = 12.sp,
                    color = Color.White.copy(alpha = 0.65f),
                )
            }
        }
    }

    // 504 线路标识键：siteId 优先，源未给时用纯线路名；
    // 都没有返回空（不参与坏线降权，照旧按 URL/主机判）。
    fun siteKeyOf(v: UiVariant): String =
        v.siteId.trim().ifEmpty { v.lineName.trim() }

    fun chooseVariant(
        candidates: List<UiVariant>, currentUrl: String,
    ): UiVariant? {
        val currentHost = hostOf(currentUrl)
        // candidates 已是 VariantGate 探测排序（可达/明文优先）；
        // 旧实现按 quality 重排、把门控结论全丢了，实测把播放切到
        // 探针已判 403 的变体（日记 09:35）。这里尊重入列顺序，
        // 且探针明确不可达（probeReachable=false）的绝不选。
        // 504 坏线降权只作同序偏好：异主机+非坏线 > 异主机
        // （同线备用 CDN 仍优先于同主机异线）> 非坏线 > 首条；
        // 每档内保持入列顺序，全同线时不判死唯一线。
        val usable = candidates.filter {
            it.url.isNotBlank() && it.url !in excludedUrls &&
                hostOf(it.url) !in deadHosts &&
                it.probeReachable != false
        }
        if (usable.isEmpty()) return null
        fun freshLine(v: UiVariant): Boolean =
            siteKeyOf(v).let { it.isEmpty() || it !in failedSiteKeys }
        return usable.firstOrNull {
            hostOf(it.url) != currentHost && freshLine(it)
        } ?: usable.firstOrNull { hostOf(it.url) != currentHost }
            ?: usable.firstOrNull { freshLine(it) }
            ?: usable.firstOrNull()
    }

    // 525 卡顿自动降一档（流畅优先）：首帧后持续
    // 缓冲 5 秒仍不恢复、且非手动选档时，降到下
    // 一档最稳线保流畅，不等 10 秒停滞看门狗进
    // 恢复链换同档线。降档上限记本剧会话，后续
    // 集默认最优不超上限；再卡再降，直到最低档
    // 无下档则交回原恢复链。手动选档不自动改，
    // 本地/网页外部/音频模式不降，恢复链进行中
    // 不叠加。seek 后缓冲同理（网络跟不上当前档）
    LaunchedEffect(buffering, variant?.url, chapterIndex) {
        if (!buffering) return@LaunchedEffect
        delay(5_000L)
        val cur = variantState.value
            ?: return@LaunchedEffect
        if (!buffering || !intentPlaying ||
            !firstFrameSeen || recovering ||
            recoveryInFlight || scrubbing ||
            failureText.isNotBlank() ||
            userPickedQuality || isLocalSource ||
            audioOnlyRef.v || cur.isExternalOrWeb
        ) {
            return@LaunchedEffect
        }
        val curTier = qualityTierOf(cur.quality)
        if (curTier <= 0) return@LaunchedEffect
        // 降档池认当前播线所属源：共用源线在共用
        // 组里找下档，本源线在本集 variants 里找，
        // 不跨源乱跳
        val pool = if (cur.id.startsWith("shared:")) {
            val sid = cur.id.removePrefix("shared:")
                .substringBefore(':')
            (sharedQualityCache[chapterIndex]
                ?: if (sharedQualityChapter ==
                    chapterIndex
                ) {
                    sharedQualityGroups
                } else {
                    emptyList()
                })
                .firstOrNull { it.sourceId == sid }
                ?.variants ?: emptyList()
        } else if (
            request.variantsChapterIndex == chapterIndex
        ) {
            request.variants
        } else {
            emptyList()
        }
        val lower = downgradeVariant(
            pool, curTier,
            excludedUrls = excludedUrls + cur.url,
            deadHosts = deadHosts,
            failedSiteKeys = failedSiteKeys,
        ) ?: return@LaunchedEffect
        autoQualityCap = qualityTierOf(lower.quality)
        DiaryStore.add(
            "卡顿自动降一档：" + curTier + "P -> " +
                autoQualityCap + "P（持续缓冲5秒，流畅优先）",
        )
        noticeText =
            "已自动切换到 " + autoQualityCap + "P 流畅播放"
        reloadWith(
            lower,
            maxOf(curPosMs(), positionMs),
        )
    }

    fun startRecovery(reason: String, raw: String, error: PlaybackException?) {
        // 只拦「正有一轮在跑」的重复触发；上一轮已派发重装源后
        // 再报错必须能重新进链（旧口径 recovering 一直 true，
        // 第二次报错被吞、黑屏死锁）
        if (recoveryInFlight || failureText.isNotBlank()) return
        // 301 后台不进恢复链:无surface失败是假失败,回前台
        // attach载入+看门狗重计后再判真失败(日记#247)
        if (!appForeground) {
            DiaryStore.add("后台播放异常暂缓恢复：回前台再判（$reason）")
            return
        }
        // 已派发同址切内置核、mpv 尚未建起时系统核的迟到
        // 重复报错是旧代残留，吞掉免误进恢复链换线；
        // mpv 创建失败本身（raw 含内核创建失败）放行
        if (mpvEngine == null &&
            variant?.let { it.url in mpvFallbackUrls } == true &&
            "内核创建失败" !in raw
        ) {
            return
        }
        if (error != null) {
            // errorCode + cause 链（类名+消息，脱敏截断）：
            // 只记 errorCodeName 分不清是网络/解密/解码哪一层挂的
            val causes = generateSequence(error.cause) { it.cause }
                .take(4)
                .joinToString(" <- ") {
                    "${it.javaClass.simpleName}: ${it.message ?: ""}"
                }
            DiaryStore.add(
                "播放错误（进恢复链）：${error.errorCodeName}(${error.errorCode}) 主机 " +
                    hostOf(variant?.url ?: "") +
                    (variant?.decryptionScheme?.takeIf { it.isNotBlank() }
                        ?.let { " scheme=$it" } ?: "") +
                    (if (variant?.decryptionKeyHex?.isNotBlank() == true) {
                        " 带密钥"
                    } else {
                        ""
                    }) +
                    " ${sanitizeRaw(raw)}" +
                    if (causes.isNotBlank()) {
                        " cause=${sanitizeRaw(causes)}"
                    } else {
                        ""
                    }
            )
        }
        // 285 mpv 失败 END 后文件已卸载、curPosMs() 归零，
        // 只取它恢复重装会从 0 重播；轮询 positionMs 是
        // 卸载前最后位置（切集/重装时已同步重置，不串集）
        val keepPos = maxOf(curPosMs(), positionMs, highWaterPosMs)
        if (isLocalSource && !(mpvEngine == null &&
                reason != "early_completion" &&
                variant?.let {
                    it.isPlayable && !usesMpvKernel(it) &&
                        it.url !in mpvFallbackUrls
                } == true)
        ) {
            // 本地下载无重取址可用，直接落失败页（Flutter 口径）；
            // 系统核失败先同址切内置核（见下方双核切换）
            terminalFailure(reason, raw)
            return
        }
        val is403 = generateSequence(error as Throwable?) { it.cause }
            .any {
                it is androidx.media3.datasource.HttpDataSource
                    .InvalidResponseCodeException && it.responseCode == 403
            }
        // 10114 主线 5xx（日记#715《新聊斋》19集 HTTP 502）：
        // 网关/源站已明确拒绝，同址切 libmpv 只会再吃一个
        // Failed to open 白等一轮。5xx 与 403 同口径：跳过
        // 同址换核、主机立即判死、恢复链首轮直接换异主机
        // 备线/重取址，不等首帧看门狗。raw 兜底认 mpv/
        // 系统核把状态码写进文案的情况。
        val is5xx = generateSequence(error as Throwable?) { it.cause }
            .any {
                it is androidx.media3.datasource.HttpDataSource
                    .InvalidResponseCodeException &&
                    it.responseCode in 500..599
            } || Regex("HTTP[/ ] ?5\\d\\d|response code:? 5\\d\\d")
            .containsMatchIn(raw)
        // 10114 恢复链已换过的备线首帧超时（swap_no_start
        // 且已有排除线）：同址再切 libmpv 等于把死线再试
        // 一遍，直接进链换下一条异线/重取址。
        val skipMpvSameUrl = is403 || is5xx ||
            (reason == "swap_no_start" && excludedUrls.isNotEmpty())
        // 双核自动切换（420 手机/TV 同口径）：系统核播不好（报错/起播超时/
        // 停滞）先同址切内置 libmpv 试播，不先换线重取址；
        // 403 是节点拒绝、换核同址无用，直接走恢复链换线；
        // 提前结束同理。内置核失败后 url 已在此集，不再
        // 切回，落恢复链换线（新线系统核优先）。
        val failedNow = variant
        if (mpvEngine == null && failedNow != null &&
            failedNow.isPlayable && !usesMpvKernel(failedNow) &&
            failedNow.url !in mpvFallbackUrls && !skipMpvSameUrl &&
            reason != "early_completion"
        ) {
            mpvFallbackUrls = mpvFallbackUrls + failedNow.url
            DiaryStore.add(
                "播放器自动切换：系统内核播不好（$reason），" +
                    "同址切内置libmpv试播 主机 ${hostOf(failedNow.url)}",
            )
            buffering = true
            reloadWith(failedNow, keepPos)
            return
        }
        // 368 日记#340：CONTAINER_UNSUPPORTED/MANIFEST_
        // UNSUPPORTED 同为确定性格式失败，旧名单漏了它，
        // 恢复链当瞬时错误同计划刷新 3 轮同题空转才换线。
        // 列入格式类：最多重取址确认 1 次，同址直接终止。
        val isFormat = error != null && error.errorCode in setOf(
            PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED,
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
            PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED,
            PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED,
        )
        // 走到这里 = 内置核也播不好/403/提前结束：走重取址/
        // 换变体恢复链，新线仍系统核优先（加密 MP4 只有
        // mpv 能解，不切系统核）
        val failedVariant = variant
        // 294：本地错误（ytdl 子进程/内核）不记主机账，
        // 免误判整台主机坏（日记#230-232）
        val isLocalError = "Subprocess failed" in raw ||
            "ytdl" in raw || "内核创建失败" in raw
        // 375 首帧后停滞记主机账：同主机二次停滞判死换线
        if (reason.startsWith("position_stalled") &&
            failedVariant != null
        ) {
            val host = hostOf(failedVariant.url)
            if (host.isNotBlank()) {
                val count = (stallHostCounts[host] ?: 0) + 1
                stallHostCounts = stallHostCounts + (host to count)
                if (count >= 2 && host !in deadHosts) {
                    DiaryStore.add(
                        "恢复链换主机：$host 首帧后停滞 $count 次，判死换线",
                    )
                    deadHosts = deadHosts + host
                    excludedUrls = excludedUrls + failedVariant.url
                }
            }
        }
        // 504 坏线记账（本会话降权 + 重取址回传模块）：
        // 首帧前失败/403/5xx/首帧后停滞都算这条线坏；
        // 本地内核错误不记（同主机账口径）。只降权不判
        // 死：唯一线仍可选（见 chooseVariant）。
        if (failedVariant != null && !isLocalError &&
            (!firstFrameSeen || is403 || is5xx ||
                reason.startsWith("position_stalled"))
        ) {
            siteKeyOf(failedVariant).takeIf { it.isNotEmpty() }
                ?.let { failedSiteKeys = failedSiteKeys + it }
        }
        // 首帧前失败的变体记入排除集；同主机 ≥2 或实播 403 整台判死
        if (!firstFrameSeen && failedVariant != null && !isLocalError) {
            excludedUrls = excludedUrls + failedVariant.url
            val host = hostOf(failedVariant.url)
            if (host.isNotBlank()) {
                val count = (hostFailCounts[host] ?: 0) + 1
                hostFailCounts = hostFailCounts + (host to count)
                if (count >= 2 || is403 || is5xx) {
                    if (host !in deadHosts) {
                        DiaryStore.add(
                            "恢复链换主机：排除主机 $host" +
                                when {
                                    is403 -> "（403 判死）"
                                    is5xx -> "（5xx 判死）"
                                    else -> "（累计 $count 个变体失败）"
                                }
                        )
                    }
                    deadHosts = deadHosts + host
                }
            }
        }
        if (chainStartedAt == 0L) chainStartedAt = System.currentTimeMillis()
        lastReason = reason
        recovering = true
        recoveryInFlight = true
        val generation = ++recoveryGeneration
        val recoveryChapter = chapterIndex
        scope.launch {
            var currentRaw = raw
            var current403 = is403 || is5xx
            var currentFormat = isFormat
            // 代际/章节已变 = 本轮恢复作废，静默退出不碰状态
            fun stale(): Boolean =
                generation != recoveryGeneration ||
                    recoveryChapter != chapterIndex
            while (recovering) {
                if (stale()) break
                attempts++
                val elapsedSec =
                    (System.currentTimeMillis() - chainStartedAt) / 1000
                if (attempts > 12 || elapsedSec > 120) { // 523 聚合11线逐条串行容错
                    if (elapsedSec > 75) {
                        DiaryStore.add("恢复链已达总时限 120 秒，停止重试")
                    }
                    terminalFailure(lastReason, currentRaw, current403)
                    break
                }
                // 格式类确定性失败：同计划最多再重取 1 次确认、不轮换
                if (currentFormat) {
                    if (formatConfirmUsed) {
                        terminalFailure(lastReason, currentRaw, current403)
                        break
                    }
                    formatConfirmUsed = true
                    recoveryText = "正在重新获取播放地址确认"
                    val resolved = withTimeoutOrNull(20_000L) {
                        runCatching { onRecoverResolve(recoveryChapter, failedVariant?.siteId.orEmpty(), failedVariant?.lineName.orEmpty()) }.getOrNull()
                    }
                    if (stale()) break
                    val chosen = resolved?.firstOrNull { it.isDefault }
                        ?: resolved?.firstOrNull()
                    if (chosen == null) {
                        terminalFailure(lastReason, currentRaw, current403)
                        break
                    }
                    if (chosen.url == failedVariant?.url &&
                        chosen.decryptionKeyHex ==
                        failedVariant.decryptionKeyHex &&
                        chosen.probeContainer == failedVariant.probeContainer
                    ) {
                        // 重取址还是同一地址同一密钥：格式类确定性
                        // 失败重装同流只会同错空转，干净终止（用户
                        // 可手动重试/换清晰度），不烧恢复预算。
                        // 同址但补了密钥/容器结论变了是真不同的
                        // 重试，放行
                        DiaryStore.add(
                            "恢复链：重取址仍是同一地址，格式类失败" +
                                "不再同错重试，停止恢复"
                        )
                        terminalFailure(lastReason, currentRaw, current403)
                        break
                    }
                    refreshes++
                    reloadWith(chosen, keepPos)
                    break
                }
                val backoffs = listOf(800L, 1500L, 2500L, 4000L, 6000L, 6000L)
                // 首帧前失败且已有异主机备线（网飞猫双
                // 1080 线）：第一轮直接换线，跳过退避+
                // force 重取址（旧版等 attempt>3，转圈
                // 多拖 6-18s+重取+重 prepare）
                val earlyAlternative = if (
                    !firstFrameSeen &&
                    request.variantsChapterIndex == chapterIndex
                ) {
                    // 504 异主机备线中优先非坏线（同线备用
                    // CDN 次之），档内保持 variants 顺序
                    request.variants.firstOrNull {
                        it.url != variant?.url &&
                            hostOf(it.url) != hostOf(variant?.url ?: "") &&
                            it.url !in excludedUrls &&
                            hostOf(it.url) !in deadHosts &&
                            it.probeReachable != false &&
                            it.isPlayable &&
                            siteKeyOf(it).let { key ->
                                key.isEmpty() ||
                                    key !in failedSiteKeys
                            }
                    } ?: request.variants.firstOrNull {
                        it.url != variant?.url &&
                            hostOf(it.url) != hostOf(variant?.url ?: "") &&
                            it.url !in excludedUrls &&
                            hostOf(it.url) !in deadHosts &&
                            it.probeReachable != false &&
                            it.isPlayable
                    }
                } else {
                    null
                }
                if (earlyAlternative != null) {
                    DiaryStore.add(
                        "恢复链首轮换备线：${earlyAlternative.label}" +
                            "（主机 ${hostOf(earlyAlternative.url)}）",
                    )
                    recoveryText = "正在切换备用线路"
                    reloadWith(earlyAlternative, keepPos)
                    break
                }
                // 失败自动换源（老板批准）：本源无异主机
                // 备线或已试一轮仍失败时，查同组其他源
                // 同剧同集变体自动切过去（进度保留），
                // 不等恢复链穷尽才落失败页
                val paidEpisode = listOf(
                    "金币", "付费", "解锁", "购买", "会员专享",
                ).any { it in (lastReason + currentRaw) }
                if (attempts >= 2 || paidEpisode ||
                    hostOf(variant?.url ?: "") in deadHosts
                ) {
                    runCatching {
                        loadSharedQuality(recoveryChapter)
                    }
                    if (stale()) break
                    val otherSource = sharedQualityGroups
                        .filter {
                            it.sourceId != request.drama.source
                        }
                        .flatMap { it.variants }
                        .filter {
                            it.isPlayable &&
                                it.url.isNotBlank() &&
                                it.url !in excludedUrls &&
                                hostOf(it.url) !in deadHosts &&
                                it.probeReachable != false
                        }
                        .maxByOrNull {
                            com.lvguo.video.data.LineSpeedCache
                                .score(hostOf(it.url)) * 1000 +
                                it.quality
                        }
                    if (otherSource != null) {
                        DiaryStore.add(
                            "失败自动换源：切到同组其他源线路" +
                                "（主机 ${hostOf(otherSource.url)}" +
                                " ${otherSource.label}）",
                        )
                        recoveryText = if (paidEpisode) "付费集，正在跨源找免费线路" else "正在切换其他源线路"
                        reloadWith(otherSource, keepPos)
                        break
                    }
                }
                if (current403) {
                    DiaryStore.add("恢复链：上轮为 403/5xx 明确拒绝，跳过退避立即重取址")
                } else {
                    delay(backoffs[(attempts - 1).coerceIn(0, 5)])
                }
                if (stale()) break
                DiaryStore.add(
                    "[Play] 自动恢复 原因=$lastReason " +
                        "处理=${if (attempts <= 3) "refresh" else "alternative"} " +
                        "线路=$attempts/12"
                )
                recoveryText = if (refreshes >= 3 && attempts > 3) {
                    "正在切换备用线路"
                } else {
                    "正在重新获取播放地址"
                }
                val currentUrl = variant?.url ?: ""
                val currentQuality = variant?.quality ?: 0
                // attempt 4-6 先取第一个 quality 不同的可播变体作备用线路
                // 261: 变体须属本集，旧版切集后恢复链可能
                // 把上一集变体当本集播
                // 375 当前主机已判死时不等 attempt>3 立即换线；
                // 同画质异主机也算备用线（网飞猫双 1080 线）
                val alternative = if (
                    (attempts > 3 ||
                        hostOf(currentUrl) in deadHosts) &&
                    request.variantsChapterIndex == chapterIndex
                ) {
                    // 504 异主机中优先非坏线，档内保序；
                    // 无非坏线异主机才退同线备用 CDN
                    request.variants.firstOrNull {
                        hostOf(it.url) != hostOf(currentUrl) &&
                            it.url !in excludedUrls &&
                            hostOf(it.url) !in deadHosts &&
                            it.probeReachable != false &&
                            siteKeyOf(it).let { key ->
                                key.isEmpty() ||
                                    key !in failedSiteKeys
                            }
                    } ?: request.variants.firstOrNull {
                        hostOf(it.url) != hostOf(currentUrl) &&
                            it.url !in excludedUrls &&
                            hostOf(it.url) !in deadHosts &&
                            it.probeReachable != false
                    } ?: request.variants.firstOrNull {
                        it.quality != currentQuality &&
                            it.url !in excludedUrls &&
                            hostOf(it.url) !in deadHosts &&
                            it.probeReachable != false
                    }
                } else {
                    null
                }
                if (alternative != null) {
                    DiaryStore.add(
                        "恢复链换变体：排除主机 ${hostOf(currentUrl)}，" +
                            "改选 ${alternative.label}（主机 ${hostOf(alternative.url)}）"
                    )
                    reloadWith(alternative, keepPos)
                    break
                }
                val resolved = withTimeoutOrNull(20_000L) {
                    runCatching { onRecoverResolve(recoveryChapter, failedVariant?.siteId.orEmpty(), failedVariant?.lineName.orEmpty()) }.getOrNull()
                }
                if (stale()) break
                if (resolved.isNullOrEmpty()) {
                    currentRaw = "重新取址未取到播放地址"
                    continue
                }
                refreshes++
                val defaultResolved =
                    resolved.firstOrNull { it.isDefault }
                // 504 模块降权后默认仍是本会话坏线（换新
                // 签名 URL 绕过 excludedUrls）且有非坏线
                // 可选时，宿主再轮换避开；全同线不轮换，
                // 照旧用默认（唯一线不判死）
                val needRotate = defaultResolved != null &&
                    (defaultResolved.url in excludedUrls ||
                        hostOf(defaultResolved.url) in deadHosts ||
                        (siteKeyOf(defaultResolved).let { key ->
                            key.isNotEmpty() &&
                                key in failedSiteKeys
                        } && resolved.any {
                            it.isPlayable &&
                                it.url !in excludedUrls &&
                                hostOf(it.url) !in deadHosts &&
                                it.probeReachable != false &&
                                siteKeyOf(it).let { key ->
                                    key.isEmpty() ||
                                        key !in failedSiteKeys
                                }
                        }))
                val chosen = if (needRotate) {
                    chooseVariant(resolved, currentUrl)
                } else {
                    resolved.firstOrNull { it.isDefault } ?: resolved.firstOrNull()
                }
                if (chosen != null && chosen.url !in excludedUrls) {
                    if (needRotate) {
                        DiaryStore.add(
                            "恢复链换变体：改选 ${chosen.label}" +
                                "（主机 ${hostOf(chosen.url)}）"
                        )
                    }
                    reloadWith(chosen, keepPos)
                    break
                }
                // 轮换耗尽：重取址档位（每链最多 2 次）
                if (reresolveUsed < 2) {
                    reresolveUsed++
                    DiaryStore.add(
                        "恢复链重取址：第 $reresolveUsed 次" +
                            "（轮换无变体可换，经模块重新取址换新计划）"
                    )
                    val again = withTimeoutOrNull(20_000L) {
                        runCatching { onRecoverResolve(recoveryChapter, failedVariant?.siteId.orEmpty(), failedVariant?.lineName.orEmpty()) }.getOrNull()
                    }
                    if (stale()) break
                    val againChosen = again?.let { chooseVariant(it, currentUrl) }
                    if (againChosen != null && againChosen.url !in excludedUrls) {
                        reloadWith(againChosen, keepPos)
                        break
                    }
                    DiaryStore.add("恢复链重取址：未取到新路线")
                    continue
                }
                DiaryStore.add("恢复链换变体：无剩余变体可换")
                // 491 当前主机已判死（TLS 握手失败类，日记
                // #694）：同地址等待重试只会同错空转约 70 秒
                // 才落失败页；重取址已带 forceRefresh 清模块
                // 缓存仍无异主机路线时快速落失败页，用户重试
                // 即新取址。主机未判死的瞬时故障保留等待口径
                if (hostOf(currentUrl) in deadHosts) {
                    DiaryStore.add(
                        "恢复链：当前主机已判死且无异主机路线，" +
                            "不再同地址空等，落失败页"
                    )
                    terminalFailure(lastReason, currentRaw, current403)
                    break
                }
                // 死路等待再重装同计划（封顶剩余预算）
                val remainingSec = (120 - elapsedSec).coerceAtLeast(0)
                val waitSec = if (resolved.size <= 1) {
                    listOf(10L, 15L, 20L, 25L)[(attempts - 1).coerceIn(0, 3)]
                } else {
                    minOf(15L, maxOf(3L, remainingSec / (7 - attempts).coerceAtLeast(1)))
                }.coerceAtMost(remainingSec)
                if (waitSec <= 0) {
                    terminalFailure(lastReason, currentRaw, current403)
                    break
                }
                DiaryStore.add(
                    "恢复链：无新路线可换，同地址等待节点恢复" +
                        "（第 $attempts 次，等待 $waitSec 秒，预算剩余约 $remainingSec 秒）"
                )
                delay(waitSec * 1000L)
                if (stale()) break
                variant?.let { reloadWith(it, keepPos) }
                break
            }
        }
    }
    recoveryTrigger.fn = { reason, raw, error -> startRecovery(reason, raw, error) }
    pipActionTrigger.fn = { act ->
        when (act) {
            "toggle" -> doToggle()
            "next" -> switchChapter(chapterIndex + 1)
            "prev" -> switchChapter(chapterIndex - 1)
        }
    }
    DisposableEffect(chapterIndex, request.chapters.size) {
        PlaybackHolder.hasNext = chapterIndex < request.chapters.lastIndex
        PlaybackHolder.hasPrevious = chapterIndex > 0
        PlaybackHolder.onNextEpisode = {
            if (chapterIndex < request.chapters.lastIndex) {
                switchChapter(chapterIndex + 1); true
            } else {
                false
            }
        }
        PlaybackHolder.onPreviousEpisode = {
            if (chapterIndex > 0) {
                switchChapter(chapterIndex - 1); true
            } else {
                false
            }
        }
        onDispose {
            PlaybackHolder.onNextEpisode = null
            PlaybackHolder.onPreviousEpisode = null
        }
    }
    endedTrigger.fn = {
        // 285 门闩：迟到（切集后旧流才结束）/重复 ended 吞掉，
        // 见 endedGate。A-B 循环不记门闩（回跳后还要再循环），
        // 其余分支先记门闩再执行，防执行中重入/次触发串集
        val abA = abAMs
        val abB = abBMs
        if (endedGate.chapter == chapterIndex &&
            endedGate.loadMark == loadStartedAt
        ) {
            Unit
        } else if (sleepEndEpisode) {
            endedGate.chapter = chapterIndex
            endedGate.loadMark = loadStartedAt
            endedGate.consumed = true
            sleepEndEpisode = false
            doPause()
        } else if (mpvEngine == null && abA != null && abB != null &&
            abB > abA && maxOf(curPosMs(), positionMs) >= abB - 2_000L
        ) {
            // A-B 的 B 点贴到片尾时轮询回跳赶不上 ended：
            // 系统内核 seek 回 A 继续循环，不自动下一集。
            // mpv 播完已卸载文件（keep-open=no）seek 无效，
            // 仍走下方正常结束分支，不在此拦
            doSeek(abA)
            positionMs = abA
            doPlay()
        } else {
            endedGate.chapter = chapterIndex
            endedGate.loadMark = loadStartedAt
            endedGate.consumed = true
            when {
                // 285 mpv 的 onEnded 已由引擎按 eof/最后已知
                // 位置判定为自然结束（失败走 onError 不到这里），
                // UI 不再复判提前结束：播完文件卸载后轮询会把
                // positionMs 刷成 0、durationMs 可能残留，复判
                // 会误进恢复链重播本集、永不自动下一集。
                // 系统内核 STATE_ENDED 无此分类，保留提前结束
                // 判定（截断流位置停在截断点）
                // 未出首帧/刚起播就 STATE_ENDED 不是播完：
                // 截断清单时长小、位置贴尾时旧判定
                // （duration-pos<=30s）直接自动下一集，
                // 坏集被跳过丢集且掩盖线路问题（网飞猫
                // 19/20 集进不去自动跳 21 即此）。先走
                // 恢复链重试/换线/换核，穷尽落失败页
                // 明示，绝不自动跳集；真播完（出过首帧
                // 且位置已推进）才走下方 autoAdvance
                mpvEngine == null && !isLocalSource &&
                    ((!firstFrameSeen &&
                        (durationMs <= 0 ||
                            durationMs -
                            maxOf(curPosMs(), positionMs) >
                            10_000L)) ||
                        (maxOf(curPosMs(), positionMs) <
                            loadStartPosMs + 5_000L &&
                            durationMs -
                            maxOf(curPosMs(), positionMs) >
                            30_000L)) ->
                    startRecovery(
                        "early_completion",
                        "视频未开始播放就结束",
                        null,
                    )
                mpvEngine == null && durationMs > 0 &&
                    durationMs - maxOf(curPosMs(), positionMs) >
                    30_000L && !isLocalSource ->
                    startRecovery("early_completion", "视频提前结束", null)
                autoAdvance &&
                    chapterIndex < request.chapters.lastIndex ->
                    switchChapter(chapterIndex + 1)
                else -> doPause()
            }
        }
    }

    // 首播取址：TV 20s 硬超时失败隔 1.5s 重试一次；
    // 490 手机单轮：onRecoverResolve 内已含首路等待
    // (<=15s)+force 一次(<=15s)，外层再重试只叠假等，
    // 失败快速落失败页给手动重试。外层封顶 32s 盖住
    // 首路+force 全程，防中途取消丢发布
    LaunchedEffect(chapterIndex, variant == null, failureText) {
        if (isLocalSource || variant != null || failureText.isNotBlank()) {
            return@LaunchedEffect
        }
        recoveryText = "正在准备播放"
        onNeedVariants(chapterIndex)
        var ok = false
        var lastResolveError = ""
        for (tryIndex in 0..(if (isTv) 2 else 0)) {
            val resolved = withTimeoutOrNull(
                if (isTv) 45_000L else 32_000L,
            ) {
                runCatching {
                    onRecoverResolve(chapterIndex, "", "")
                }
                    .onFailure { lastResolveError = it.message ?: "" }
                    .getOrNull()
            }
            if (!resolved.isNullOrEmpty()) {
                ok = true
                break
            }
            // 下架/官方空返回冷却期重试只会放大限流，直接落失败页透传原因
            if (Regex("下架|返回为空|冷却中|限流|稍后重试|请求频繁|操作频繁|访问频繁").containsMatchIn(lastResolveError)) break
            // 内部取消绝不进失败页：串行再取一次
            if (Regex("已取消|DeferredCoroutine|cancelled|canceled", RegexOption.IGNORE_CASE)
                    .containsMatchIn(lastResolveError)
            ) {
                DiaryStore.add("首播取流内部取消，串行重试不落失败页")
                lastResolveError = ""
                delay(800L)
                continue
            }
            if (tryIndex < 2) delay(1500L)
        }
        // 266 取址成功即撤「正在准备播放」：旧版只在首帧+
        // 位置越过起点 1s 时清，首帧信号一丢/低速位置慢，
        // 画面已出文字还挂着转圈（截图症状）
        if (ok && recoveryText == "正在准备播放") recoveryText = ""
        if (!ok && variant == null) {
            terminalFailure(
                "open_exception",
                lastResolveError
                    .takeUnless {
                        Regex("已取消|DeferredCoroutine|cancelled|canceled", RegexOption.IGNORE_CASE)
                            .containsMatchIn(it)
                    }
                    ?.ifBlank { "取播放地址失败" }
                    ?: "取播放地址失败，请重试",
            )
        }
    }

    // TV 准备态看门狗（进展感知）：首播取址最长 41.5s、
    // 恢复链最长 75s，旧版准备态持续 30s 一刀切落失败页，
    // 会杀掉正在推进的恢复链。改认进展：attempts 变化
    // （恢复链进下一轮）、loadStartedAt 变化（新一轮装载）、
    // 缓冲末端推进、变体到达，任一发生即重置 30s 计时；
    // 只在准备态连续 30s 无任何进展时停圈落失败页，给
    // 重试（重新取流）/返回，焦点落重试。失败文案如实：
    // 有变体是线路无供给、无变体是取址无响应，不报模块
    // 超时。手机口径不变（不跑此看门狗）。
    LaunchedEffect(isTv, chapterIndex) {
        if (!isTv || isLocalSource) return@LaunchedEffect
        var lastProgressAt = System.currentTimeMillis()
        var seenAttempts = attempts
        // 单轮恢复链内两次 20s 取址靠 refreshes/
        // reresolveUsed 变化分段认进展，防 46s 无信号误杀
        var seenRefreshes = refreshes
        var seenReresolveUsed = reresolveUsed
        var seenLoadStartedAt = loadStartedAt
        var seenVariantUrl = variantState.value?.url ?: ""
        var seenBufferedMs = curBufferedMs()
        // 字节供给也算进展（同首帧看门狗口径）：分片
        // 未下完时缓冲末端不涨、字节在到，不误杀；
        // 无限转由恢复链 75s/取址超时封顶兜底
        var seenRxBytes = TrafficStats.getTotalRxBytes()
        while (true) {
            delay(1_000L)
            val now = System.currentTimeMillis()
            val preparing = recovering ||
                recoveryText.isNotBlank() ||
                variantState.value == null
            if (!preparing || firstFrameSeen ||
                failureText.isNotBlank() || !appForeground
            ) {
                // 非准备态/已出首帧/已落失败页/后台：不计时，
                // 回到准备态从零计，不拿这段时间扣预算
                lastProgressAt = now
                seenAttempts = attempts
                seenRefreshes = refreshes
                seenReresolveUsed = reresolveUsed
                seenLoadStartedAt = loadStartedAt
                seenVariantUrl = variantState.value?.url ?: ""
                seenBufferedMs = curBufferedMs()
                seenRxBytes = TrafficStats.getTotalRxBytes()
                continue
            }
            val bufferedMs = curBufferedMs()
            val variantUrl = variantState.value?.url ?: ""
            val rxBytes = TrafficStats.getTotalRxBytes()
            val bytesProgress = rxBytes >= 0 &&
                seenRxBytes >= 0 &&
                rxBytes - seenRxBytes >= 256_000L
            if (attempts != seenAttempts ||
                refreshes != seenRefreshes ||
                reresolveUsed != seenReresolveUsed ||
                loadStartedAt != seenLoadStartedAt ||
                variantUrl != seenVariantUrl ||
                bufferedMs >= seenBufferedMs + 500L ||
                bytesProgress
            ) {
                // 有进展：恢复链/装载/取址/缓冲/字节任一
                // 在推进，重置计时，不杀 75s 恢复链
                lastProgressAt = now
                seenAttempts = attempts
                seenRefreshes = refreshes
                seenReresolveUsed = reresolveUsed
                seenLoadStartedAt = loadStartedAt
                seenVariantUrl = variantUrl
                seenBufferedMs = bufferedMs
                seenRxBytes = rxBytes
                continue
            }
            if (bufferedMs < seenBufferedMs) {
                // 换线/重装缓冲回退不算推进，但基准跟上，
                // 防回退后小涨幅被误认大推进
                seenBufferedMs = bufferedMs
            }
            if (now - lastProgressAt >= 30_000L) {
                DiaryStore.add(
                    "TV 准备态 30 秒无进展（attempts=$attempts " +
                        "变体=${if (variantUrl.isEmpty()) "无" else "有"} " +
                        "缓冲末端=${bufferedMs}ms），停转圈落失败页供重试",
                )
                // 作废在跑的恢复协程，防它迟到 reloadWith 盖掉失败页
                recoveryGeneration++
                buffering = false
                terminalFailure(
                    "open_exception",
                    if (variantUrl.isEmpty()) {
                        "取播放地址长时间无响应，请重试"
                    } else {
                        "线路长时间无供给，请重试"
                    },
                )
                return@LaunchedEffect
            }
        }
    }

    // mpv 事件处理（每帧刷新闭包）：首帧续预取/影子链，
    // 播完走与系统内核相同的 endedTrigger，报错进恢复链
    mpvEventTrigger.onFirstFrame = {
        firstFrameSeen = true
        buffering = false
        // 301 首帧即作废旧恢复链,防迟到恢复切回上一集(#248)
        recoveryGeneration++
        recovering = false; recoveryInFlight = false
        // 379 首帧不清恢复预算（同系统内核口径）：清零
        // 只认 375 成功门槛推进30s/缓冲领先10s，防停滞-
        // 恢复-首帧无限循环；链时钟重基准免误算 75s
        if (chainStartedAt != 0L) {
            chainStartedAt = System.currentTimeMillis()
        }
        recoveryText = "" // 374 首帧无条件清恢复文字，防残留盖画面双圈
        if (prefetchedChapter != chapterIndex &&
            request.chapterVariants.isEmpty()
        ) {
            prefetchedChapter = chapterIndex
            onPrefetchNeighbors(chapterIndex)
            shadowTrigger.fn?.invoke(chapterIndex + 1)
        }
    }
    mpvEventTrigger.onEnded = { endedTrigger.fn?.invoke() }
    mpvEventTrigger.onError = { message ->
        buffering = false
        recoveryTrigger.fn?.invoke("open_exception", message, null)
    }

    LaunchedEffect(chapterIndex, variant?.url, loadTick) {
        if (variant == null || variant.url.isBlank()) return@LaunchedEffect
        // 影子接管消费：variant 未到时上面已早退、登记不被吃掉；
        // 到达且同址 = 影子内容就是要播的，不重装源不 prepare，
        // 只补音量/播放意图/续播点。异址（切画质/地址刷新）放弃接管，
        // 落回正常装载覆盖影子内容。
        if (shadow.adoptedChapter == chapterIndex) {
            val adoptedUrl = shadow.adoptedUrl
            shadow.adoptedChapter = -1; shadow.adoptedUrl = ""
            if (variant.url == adoptedUrl) {
                player.volume = if (muted) 0f else 1f
                if (pendingStartMs > 0 &&
                    player.currentPosition < pendingStartMs
                ) {
                    player.seekTo(pendingStartMs)
                }
                // 379 续播点消费即清零：旧版不清，后续重装/
                // 变体刷新再跑装载会跳回旧续播点
                pendingStartMs = 0L
                player.playWhenReady = intentPlaying
                return@LaunchedEffect
            }
        }
        if (recoveryText == "正在准备播放") recoveryText = ""
        firstFrameSeen = false
        // 379 每代装载重新武装 375 成功门槛（同 reloadWith）
        successCleared = false
        loadStartedAt = System.currentTimeMillis()
        val start = maxOf(pendingStartMs, skipIntroSec * 1000L)
            .takeIf { pendingStartMs > 1000L || skipIntroSec > 0 } ?: 0L
        // 379 续播点消费即清零：旧版不清，变体 url 刷新/
        // loadTick 再跑装载会跳回旧续播点（恢复/切画质/
        // 重试路径都会在重装前重设 pendingStartMs）
        pendingStartMs = 0L
        loadStartPosMs = start
        // 双核优先级（用户定）：优先系统内核、其次内置
        // libmpv，谁好播用谁自动切换。带密钥 MP4 系统核
        // 解不了恒走 libmpv；其余先系统核，失败同址切
        // libmpv（mpvFallbackUrls，见 startRecovery）。
        if (usesMpvKernel(variant) ||
            variant.url in mpvFallbackUrls
        ) {
            // 系统内核停住让位，免双声道/抢 surface
            player.pause()
            player.clearMediaItems()
            val engine = mpvEngine ?: MpvEngine.create(
                context,
                object : MpvEngine.Listener {
                    override fun onFirstFrame() {
                        mpvEventTrigger.onFirstFrame?.invoke()
                    }
                    override fun onPlayingChanged(isPlaying: Boolean) {
                        playing = isPlaying
                    }
                    override fun onBufferingChanged(isBuffering: Boolean) {
                        buffering = isBuffering
                    }
                    override fun onVideoSize(width: Int, height: Int) {
                        if (height > 0) {
                            videoAspect = width.toFloat() / height
                            videoHeightPx = height
                            videoWidthPx = width
                        }
                    }
                    override fun onEnded() {
                        mpvEventTrigger.onEnded?.invoke()
                    }
                    override fun onError(message: String) {
                        mpvEventTrigger.onError?.invoke(message)
                    }
                },
            )?.also { mpvEngine = it }
            if (engine == null) {
                // .so 载入失败：明确进恢复链换变体/终止，
                // 不许静默黑屏
                recoveryTrigger.fn?.invoke(
                    "open_exception", "libmpv内核创建失败", null,
                )
                return@LaunchedEffect
            }
            buffering = intentPlaying
            engine.load(
                url = variant.url,
                headers = sanitizeHeaders(variant.headers),
                keyHex = mpvKeyHex(variant) ?: "",
                startMs = start,
                loop = false,
                autoplay = intentPlaying,
                muted = muted,
                speed = speed,
                tlsInsecure = variant.tlsInsecure,
                proxyUrl = mpvProxyFor(
                    request.drama.source.ifEmpty { null },
                ),
            )
            return@LaunchedEffect
        }
        // 系统内核路径：先放掉 mpv（切集/换清晰度跨核时）
        releaseMpv()
        if (player !== PlaybackHolder.peek()) {
            player = PlaybackHolder.acquire(context)
            player.volume = if (muted) 0f else 1f
            player.setPlaybackParameters(PlaybackParameters(speed))
            player.playWhenReady = intentPlaying
        }
        // Exo 路径同 mpv 先置缓冲，消准备圈消失到
        // STATE_BUFFERING 回调之间的黑屏空窗
        buffering = intentPlaying
        val source = mediaSourceFor(
            context, variant,
            title = request.drama.title,
            episodeLabel = request.chapters.getOrNull(chapterIndex)
                ?.let { it.episodeLabel.ifBlank { it.title } } ?: "",
            coverUrl = request.drama.coverUrl,
            sourceId = request.drama.source.ifEmpty { null },
        )
        // 带起始位置装载：旧 prepare 后再 seekTo 续播点
        // 多一次 seek 缓冲（27 分钟续播转圈久即此）
        if (start > 0) {
            player.setMediaSource(source, start)
        } else {
            player.setMediaSource(source)
        }
        player.prepare()
        player.volume = if (muted) 0f else 1f
        // 装载完成认播放意图：暂停切集/暂停换线不自己出声
        player.playWhenReady = intentPlaying
    }
    // 画面 EQ：全零摘除滤镜走直通（对齐 iOS）
    val sharpenOn = com.lvguo.video.playback
        .PlaybackTuning.superResolutionSharpen
    LaunchedEffect(
        player, mpvEngine, eqBrightness, eqContrast,
        eqSaturation, sharpenOn,
    ) {
        // 527 超分锐化（Exo 路径）：对比/饱和轻增强
        // 叠加用户 EQ；mpv 路径走 vf unsharp
        val effContrast = eqContrast + if (sharpenOn) 12 else 0
        val effSaturation = eqSaturation + if (sharpenOn) 8 else 0
        mpvEngine?.setPictureEq(eqBrightness, eqContrast, eqSaturation)
        runCatching {
            if (eqBrightness == 0 && effContrast == 0 && effSaturation == 0) {
                player.setVideoEffects(emptyList())
            } else {
                player.setVideoEffects(
                    listOf(PictureEqEffect(eqBrightness, effContrast, effSaturation))
                )
            }
        }.onFailure {
            DiaryStore.add("画面调节应用失败，已回退无滤镜：${it.message ?: ""}")
            runCatching { player.setVideoEffects(emptyList()) }
        }
    }
    LaunchedEffect(player) {
        // 播放轮询分档（TV 优化）：采样值与状态写入解耦——
        // 看门狗/AB/跳片尾/落盘一律用本轮采样原值判定，
        // 精度不随降频打折；positionMs 等根状态只在变化
        // 够大时才写，免隐藏 chrome 时整屏周期重组。
        // 档位（见循环末 delay）：AB 100ms 保底、后台 2s、
        // 暂停 1s、稳定播放且 chrome 隐藏 1s、其余前台
        // 活跃期 TV 500ms / 手机 250ms（原口径）。
        var lastProgressSavedAt = System.currentTimeMillis()
        var lastProgressSavedChapter = chapterIndex
        var lastProgressSavedPosMs = -1L
        var lastAdvancePos = 0L
        var lastAdvanceAt = System.currentTimeMillis()
        var lastBuffered = 0L
        // 首帧看门狗字节供给基准：TrafficStats 总接收差值
        // （-1=不支持，差值喂 0 只认缓冲涨幅）
        var lastRxBytes = TrafficStats.getTotalRxBytes()
        var watchdogExtensions = 0
        var watchdogForLoad = 0L
        // 379 Exo 状态日记限频限量（对齐 mpv 5s/40条）：
        // 旧版 ticks%20 无上限，AB 循环 100ms tick 时
        // 2s 一条、长卡顿刷爆 500 条环形日记
        var exoDiaryCount = 0
        var exoDiaryForLoad = 0L
        var lastExoDiaryAt = 0L
        while (true) {
            // 本轮采样原值（scrub 中沿用状态值，不拿引擎
            // 旧位置覆盖预览）；下方判定全用采样值
            var sampledPosMs = positionMs
            var sampledDurationMs = durationMs
            if (!scrubbing) {
                sampledPosMs = curPosMs()
                val engine = mpvEngine
                sampledDurationMs = if (engine != null) {
                    engine.durationMs()
                } else {
                    player.duration.takeIf { it != C.TIME_UNSET }
                        ?.coerceAtLeast(0) ?: 0L
                }
                // 位置小变化不写状态：UI 在看（chrome/面板/
                // 控件焦点）门槛 250ms 保进度条顺滑，隐藏时
                // 1000ms；归零/贴片尾强制同步，免末帧位置
                // 被门槛吞掉。seek/切集/AB 回跳均已直写状态，
                // 不经此门槛。highWater 随位置写一并更新，
                // 恢复 keepPos 另有 curPosMs() 兜底不丢精度
                val uiNeedsPosition = chromeVisible ||
                    tvControlsFocus || showSettings ||
                    showEpisodes || showQualityPanel ||
                    showSpeedPanel || showCast
                val posWriteThresholdMs =
                    if (uiNeedsPosition) 250L else 1_000L
                if (abs(sampledPosMs - positionMs) >=
                    posWriteThresholdMs ||
                    (sampledPosMs == 0L && positionMs != 0L) ||
                    (sampledDurationMs > 0L &&
                        sampledPosMs >= sampledDurationMs - 1_000L &&
                        sampledPosMs != positionMs)
                ) {
                    positionMs = sampledPosMs
                    if (sampledPosMs > highWaterPosMs) {
                        highWaterPosMs = sampledPosMs
                    }
                }
                if (sampledDurationMs != durationMs) {
                    durationMs = sampledDurationMs
                }
                // 521 实际宽高轮询兜底（影子接管尺寸回调
                // 不重放）：首帧后才认，换线清零后旧流
                // 尺寸不许串成新线实际档
                if (firstFrameSeen && mpvEngine == null &&
                    player.videoSize.width > 0 &&
                    player.videoSize.height > 0
                ) {
                    val rotated = player.videoSize
                        .unappliedRotationDegrees % 180 == 90
                    val w = if (rotated) {
                        player.videoSize.height
                    } else {
                        player.videoSize.width
                    }
                    val h = if (rotated) {
                        player.videoSize.width
                    } else {
                        player.videoSize.height
                    }
                    if (w != videoWidthPx) videoWidthPx = w
                    if (h != videoHeightPx) videoHeightPx = h
                }
                // mpv 播放态轮询兜底（pause 属性回调为主）；
                // 无变化不写状态
                if (engine != null && playing != engine.isPlaying) {
                    playing = engine.isPlaying
                }
                // seek 乐观置的 buffering 兜底清：缓存内
                // seek 不发 BUFFERING 状态变化，轮询确认
                // 已 READY 在播（Exo）/非等缓存在播（mpv）
                // 即清，防转圈卡死盖画面
                if (buffering && firstFrameSeen) {
                    // 暂停态也算 settle（引擎已不缓冲/
                    // READY）：旧版要求在播，mpv 暂停
                    // seek 后转圈永不清
                    val settled = if (engine != null) {
                        !engine.isBuffering &&
                            (engine.isPlaying || !intentPlaying)
                    } else {
                        player.playbackState ==
                            Player.STATE_READY &&
                            (player.isPlaying || !intentPlaying)
                    }
                    if (settled) buffering = false
                }
                // 379 首帧轮询判定收紧：mpv 须真实视频帧
                // 信号（vo 出画/hwdec 实际启用+尺寸），位置
                // 推进 alone 不撤遮挡——纯音频位置照样推进，
                // 旧口径认假首帧露黑屏。Exo 须在播+视频
                // 尺寸+位置越过起点（回调为首要信号，轮询
                // 只兜底回调丢失）
                if (!firstFrameSeen && failureText.isBlank()) {
                    val pictureOut = if (engine != null) {
                        engine.isPlaying && engine.hasRealVideoFrame()
                    } else {
                        player.isPlaying &&
                            player.videoSize.width > 0 &&
                            sampledPosMs > loadStartPosMs + 250L
                    }
                    if (pictureOut) {
                        firstFrameSeen = true
                        buffering = false
                        // 379 轮询认帧与回调同口径：作废旧
                        // 恢复链+重武装停滞看门狗，但不清
                        // 预算（清零只认 375 成功门槛）
                        recoveryGeneration++
                        recovering = false
                        recoveryInFlight = false
                        if (chainStartedAt != 0L) {
                            chainStartedAt =
                                System.currentTimeMillis()
                        }
                        // 374 画面已出无条件清恢复文字，防残留盖画面
                        recoveryText = ""
                    }
                }
                if (firstFrameSeen && playing &&
                    recoveryText.isNotEmpty()
                ) {
                    recoveryText = ""
                }
            }
            val now = System.currentTimeMillis()
            if (watchdogForLoad != loadStartedAt) {
                watchdogForLoad = loadStartedAt
                watchdogExtensions = 0
                lastBuffered = curBufferedMs()
                lastRxBytes = TrafficStats.getTotalRxBytes()
                lastAdvancePos = sampledPosMs
                lastAdvanceAt = now
            }
            // 375 成功清零门槛抬高：越过起始点 30s 或缓冲
            // 领先 10s 才清。旧 1s 口径下每代播 4 秒即清零，
            // 恢复永远 attempt=1 同主机同位置重演（日记#358）
            if (firstFrameSeen && !successCleared &&
                (sampledPosMs > loadStartPosMs + 30_000L ||
                    curBufferedMs() - sampledPosMs >= 10_000L)
            ) {
                successCleared = true
                attempts = 0; refreshes = 0; chainStartedAt = 0L
                recovering = false; recoveryText = ""

            }
            // 停滞看门狗推进判定用采样原值：暂停时间不计
            // 入停滞（降频后恢复播放首轮位置未及推进也不
            // 误判）；位移取绝对值，回退 seek / AB 回跳
            // 同样算活动，免长 AB 片段被误判停滞进恢复链
            val intentPlaying =
                mpvEngine?.isPlaying ?: player.playWhenReady
            if (!intentPlaying) {
                lastAdvancePos = sampledPosMs
                lastAdvanceAt = now
            } else if (abs(sampledPosMs - lastAdvancePos) > 250L) {
                lastAdvancePos = sampledPosMs
                lastAdvanceAt = now
            }
            // 首帧看门狗起判：手机 6s、TV 放宽 10s（电视
            // SoC/网络慢启动常态，6s 误杀进恢复链反而
            // 更慢）。延长判定走 StallPolicy.
            // firstFrameShouldExtend：一轮内缓冲末端实涨
            // >=1.5s 或在途字节（TrafficStats 差值）>=256KB
            // 说明还在供数才延长，最多 3 次；涨速不够的链
            // 本就供不上实时播放，陪等不如换源。恢复链
            // 已派发重装（inFlight=false）但新源迟迟不出
            // 首帧也要再进链，不能被 recovering 挡住干等
            val firstFrameBaseMs = if (isTv) 10_000L else 6_000L
            if (appForeground && loadStartedAt > 0 && !firstFrameSeen &&
                !recoveryInFlight && failureText.isBlank() &&
                now - loadStartedAt >
                firstFrameBaseMs * (watchdogExtensions + 1)
            ) {
                val buffered = curBufferedMs()
                val rxBytes = TrafficStats.getTotalRxBytes()
                val bytesGrowth = if (rxBytes >= 0 &&
                    lastRxBytes >= 0 && rxBytes >= lastRxBytes
                ) {
                    rxBytes - lastRxBytes
                } else {
                    0L
                }
                val bufferedGrowthMs = buffered - lastBuffered
                if (firstFrameShouldExtend(
                        bufferedGrowthMs = bufferedGrowthMs,
                        bytesGrowth = bytesGrowth,
                        extensionsUsed = watchdogExtensions,
                    )
                ) {
                    watchdogExtensions++
                    lastBuffered = buffered
                    lastRxBytes = rxBytes
                    DiaryStore.add(
                        "起播首帧看门狗延长第 $watchdogExtensions 次" +
                            "（缓冲涨 ${bufferedGrowthMs}ms " +
                            "字节涨 ${bytesGrowth}B），继续等首帧",
                    )
                } else if (mpvEngine != null ||
                    player.playbackState != Player.STATE_ENDED
                ) {
                    DiaryStore.add(
                        "起播首帧超时 " +
                            "${firstFrameBaseMs / 1000 * (watchdogExtensions + 1)} 秒（" +
                            (if (mpvEngine != null) "libmpv" else "ExoPlayer") +
                            " 缓冲涨 ${bufferedGrowthMs}ms" +
                            " 字节涨 ${bytesGrowth}B），进入恢复链",
                    )
                    startRecovery("swap_no_start", "起播首帧超时", null)
                }
            }
            // 位置停滞 10s（意图播放 + ready + 未播完）
            if ((mpvEngine?.isPlaying == true ||
                    (mpvEngine == null && player.playWhenReady &&
                        player.playbackState == Player.STATE_READY)) &&
                firstFrameSeen && !recovering && failureText.isBlank() &&
                now - lastAdvanceAt > 10_000L && sampledDurationMs > 0 &&
                sampledPosMs < sampledDurationMs - 1000L
            ) {
                lastAdvanceAt = now
                startRecovery("position_stalled_20s", "画面长时间没有进度", null)
            }
            // A-B 循环（优先于跳片尾判定）
            val abA = abAMs
            val abB = abBMs
            if (abA != null && abB != null && abB > abA && sampledPosMs >= abB) {
                doSeek(abA)
                positionMs = abA
                sampledPosMs = abA
            } else if (autoAdvance && skipOutroSec > 0 &&
                firstFrameSeen &&
                sampledDurationMs > skipOutroSec * 1000L &&
                sampledPosMs >=
                sampledDurationMs - skipOutroSec * 1000L &&
                chapterIndex < request.chapters.lastIndex &&
                outroSkippedChapter != chapterIndex
            ) {
                outroSkippedChapter = chapterIndex
                switchChapter(chapterIndex + 1)
                // 切集已直写新集位置/时长，采样值同步过来，
                // 免下方落盘把旧集位置记到新集头上
                sampledPosMs = positionMs
                sampledDurationMs = durationMs
            }
            // 进度落盘 10s 一次（墙钟计时，分档后 tick
            // 间隔不一不能再按 tick 数）：全表
            // publishHistory+回推源是播放周期掉帧源，
            // 10s 兼顾断电续播精度。切集/退页另有即时
            // 落盘（switchChapter/onDispose）；同集同位置
            // （暂停/后台静止）不重复写，只顺延计时
            if (chapterIndex != lastProgressSavedChapter) {
                lastProgressSavedChapter = chapterIndex
                lastProgressSavedPosMs = -1L
                lastProgressSavedAt = now
            } else if (now - lastProgressSavedAt >= 10_000L) {
                lastProgressSavedAt = now
                if (sampledPosMs > 0 && recordHistory &&
                    sampledPosMs != lastProgressSavedPosMs
                ) {
                    lastProgressSavedPosMs = sampledPosMs
                    onProgress(
                        chapterIndex, sampledPosMs, sampledDurationMs,
                    )
                }
            }
            // 375 Exo 周期状态日记（对齐 mpv 5s 状态行）：
            // 只在缓冲领先 <5s 或缓冲中记，正常播放不刷屏；
            // 下轮卡顿可看供给速率（缓冲末端推进 vs 实时）。
            // 379 限频 5s、每代装载上限 40 条；主机取当前
            // 变体（variantState，旧捕获快照记上一集）
            if (exoDiaryForLoad != loadStartedAt) {
                exoDiaryForLoad = loadStartedAt
                exoDiaryCount = 0
            }
            if (mpvEngine == null && firstFrameSeen &&
                sampledPosMs > 0 && exoDiaryCount < 40 &&
                now - lastExoDiaryAt >= 5_000L &&
                (buffering || curBufferedMs() - sampledPosMs < 5_000L)
            ) {
                exoDiaryCount++
                lastExoDiaryAt = now
                DiaryStore.add(
                    "Exo状态#$exoDiaryCount：位置=${sampledPosMs}ms " +
                        "缓冲末端=${curBufferedMs()}ms " +
                        "领先=${curBufferedMs() - sampledPosMs}ms " +
                        "缓冲中=$buffering " +
                        "主机=${hostOf(variantState.value?.url ?: "")}",
                )
            }
            // 轮询分档（判定全用采样原值，降频只推迟
            // 下一轮采样，不改看门狗/AB 阈值口径）：
            // AB 循环 100ms 保底（B 点回跳精度优先于
            // 暂停/后台降频）；后台 2s（PiP 算前台，
            // 音频后台续播的停滞/跳片尾判定至多晚 2s）；
            // 暂停 1s（首帧未出/缓冲/恢复中不降，保首帧
            // 看门狗 6s 判定节奏；失败页静止可降）；
            // 稳定播放且 chrome/面板全隐藏 1s（临近跳
            // 片尾点 10s 内回活跃档，免切集晚 1s）；
            // 其余前台活跃期 TV 500ms / 手机 250ms
            // （267/ TV 原口径，chrome 在看保进度顺滑）
            val nearOutroSkip = autoAdvance && skipOutroSec > 0 &&
                sampledDurationMs > skipOutroSec * 1000L &&
                sampledPosMs >= sampledDurationMs -
                skipOutroSec * 1000L - 10_000L
            val stableHidden = playing && firstFrameSeen &&
                !buffering && !scrubbing && !recovering &&
                failureText.isBlank() && !chromeVisible &&
                !tvControlsFocus && !showSettings &&
                !showEpisodes && !showQualityPanel &&
                !showSpeedPanel && !showCast && !nearOutroSkip
            delay(
                when {
                    abAMs != null && abBMs != null -> 100L
                    !appForeground -> 2_000L
                    !intentPlaying && !buffering && !recovering &&
                        (firstFrameSeen ||
                            failureText.isNotBlank()) -> 1_000L
                    stableHidden -> 1_000L
                    isTv -> 500L
                    else -> 250L
                },
            )
        }
    }
    LaunchedEffect(mpvEngine, appForeground) {
        mpvEngine?.appForeground = appForeground
    }
    LaunchedEffect(player, mpvEngine, speed) { applySpeed(speed) }

    // 定时停止
    LaunchedEffect(sleepMinutes) {
        if (sleepMinutes > 0) {
            delay(sleepMinutes * 60_000L)
            doPause()
            sleepMinutes = 0
        }
    }
    // 286 时钟叠加；右上不显网速（showSpeedMeter 参数保留兼容
    // 调用方，不再轮询 TrafficStats 也不渲染网速文字）。
    // 286 验线：时钟须守「显示时钟」开关（旧版 showClock
    // 从未被读、关了照显），关时清字且不轮询
    LaunchedEffect(showClock) {
        if (!showClock) {
            clockText = ""
            return@LaunchedEffect
        }
        while (true) {
            clockText = SimpleDateFormat("HH:mm", Locale.getDefault())
                .format(Date())
            delay(1000)
        }
    }
    LaunchedEffect(showSpeedMeter) {
        if (!showSpeedMeter) {
            netSpeedText = ""
            return@LaunchedEffect
        }
        var lastRx = TrafficStats.getTotalRxBytes()
        var lastAt = System.currentTimeMillis()
        while (true) {
            delay(1000)
            val rx = TrafficStats.getTotalRxBytes()
            val now = System.currentTimeMillis()
            val bps = if (rx >= lastRx && now > lastAt) {
                (rx - lastRx) * 1000 / (now - lastAt)
            } else 0L
            lastRx = rx; lastAt = now
            netSpeedText = when {
                bps >= 1024 * 1024 -> "%.1f MB/s".format(bps / 1048576.0)
                bps >= 1024 -> "${bps / 1024} KB/s"
                else -> "$bps B/s"
            }
        }
    }
    LaunchedEffect(gestureText, tvNumberBuffer) {
        if (gestureText.isNotEmpty()) {
            // TV 数字选集提示停留到跳集完成（1.2s 缓冲）之后
            delay(if (tvNumberBuffer.isNotEmpty()) 1_300 else 900)
            gestureText = ""
        }
    }
    // TV 长按 scrub 看门狗：KeyUp 丢失（焦点转移/遥控断连）
    // 时 scrubbing 会永久 true，进度冻结、chrome 不隐藏。
    // 目标 4s 无更新即按当前目标提交，不回退到起始位置
    LaunchedEffect(tvKeyScrubTargetMs) {
        val target = tvKeyScrubTargetMs ?: return@LaunchedEffect
        delay(4_000L)
        if (tvKeyScrubTargetMs == target) tvCommitSeek(target)
    }
    // 路由/换核提示停留久一点，够用户看清换了什么
    LaunchedEffect(noticeText) {
        if (noticeText.isNotEmpty()) {
            delay(3500)
            noticeText = ""
        }
    }

    // TV 数字键选集（11.6）：连按数字攒集号，1.2 秒无新键即跳集
    LaunchedEffect(tvNumberBuffer) {
        if (tvNumberBuffer.isEmpty()) return@LaunchedEffect
        delay(1_200)
        val target = tvNumberBuffer.toIntOrNull()?.minus(1)
        tvNumberBuffer = ""
        if (target != null && target in request.chapters.indices) {
            switchChapter(target)
        } else if (target != null) {
            gestureText = "没有这一集"
        }
    }
    // TV 面板态判定（键处理状态机与焦点归还共用一份）
    val tvPanelOpen = showSettings || showEpisodes ||
        showQualityPanel || showSpeedPanel || showCast ||
        failureText.isNotBlank()
    LaunchedEffect(isTv) {
        if (isTv) runCatching { tvFocusRequester.requestFocus() }
    }
    // TV 焦点归还仲裁（单点，防多 effect 互相抢焦）：
    // 面板关闭归还触发钮（选集/画质/倍速/设置，打开时记
    // target、未记按关闭的面板推导）；投屏关且设置仍开
    // 归还设置内投屏钮；失败卡清除、控件态进出维持原
    // 口径（进落播放钮、退回根节点）。归还触发钮同时进
    // 控件焦点态，方向键归 chrome 不再落播放态 seek。
    val tvPrevPanelState = remember {
        object {
            var settings = false
            var episodes = false
            var quality = false
            var speed = false
            var cast = false
            var failure = false
            var controls = false
            var suppressControls = false
        }
    }
    LaunchedEffect(
        showSettings, showEpisodes, showQualityPanel,
        showSpeedPanel, showCast, failureText,
        tvControlsFocus, isTv,
    ) {
        val prev = tvPrevPanelState
        val failure = failureText.isNotBlank()
        if (isTv) {
            fun request(requester: FocusRequester): Boolean =
                // requestFocus() 无返回值：不抛异常即已发出
                runCatching { requester.requestFocus() }.isSuccess
            val castClosed = prev.cast && !showCast
            val closedTarget = when {
                prev.episodes && !showEpisodes -> "episodes"
                prev.quality && !showQualityPanel -> "quality"
                prev.speed && !showSpeedPanel -> "speed"
                prev.settings && !showSettings -> "settings"
                else -> null
            }
            when {
                // 投屏嵌在设置内：关投屏回设置投屏钮，
                // 不回根节点让用户方向键重新找
                castClosed && showSettings -> {
                    if (!request(tvCastFocusRequester)) {
                        request(tvFocusRequester)
                    }
                }
                closedTarget != null && !tvPanelOpen -> {
                    val target = tvPanelReturnTarget ?: closedTarget
                    tvPanelReturnTarget = null
                    pokeChrome()
                    val landed = when (target) {
                        "episodes" ->
                            request(tvEpisodesFocusRequester)
                        "quality" ->
                            request(tvQualityFocusRequester)
                        "speed" -> request(tvSpeedFocusRequester)
                        "settingsTop" ->
                            request(tvSettingsTopFocusRequester)
                        else ->
                            request(tvSettingsFocusRequester) ||
                                request(tvSettingsTopFocusRequester)
                    }
                    if (!landed) {
                        if (tvControlsFocus) {
                            request(tvControlFocusRequester)
                        } else {
                            request(tvFocusRequester)
                        }
                    }
                    if (!tvControlsFocus) {
                        // 抑制紧接着的控件态分支改落播放钮
                        prev.suppressControls = true
                        tvControlsFocus = true
                    }
                }
                // 面板关但仍有面板/失败卡开着：不归还，
                // 清掉过期 target（设置内开选集除外，
                // target 已记 episodes 等选集关时归还）
                closedTarget != null && tvPanelOpen &&
                    !(closedTarget == "settings" && showEpisodes) ->
                    tvPanelReturnTarget = null
                prev.failure && !failure && !tvPanelOpen -> {
                    tvPanelReturnTarget = null
                    if (tvControlsFocus) {
                        request(tvControlFocusRequester)
                    } else {
                        request(tvFocusRequester)
                    }
                }
                tvControlsFocus != prev.controls && !tvPanelOpen -> {
                    if (prev.suppressControls) {
                        prev.suppressControls = false
                    } else if (tvControlsFocus) {
                        request(tvControlFocusRequester)
                    } else {
                        request(tvFocusRequester)
                    }
                }
            }
        }
        prev.settings = showSettings
        prev.episodes = showEpisodes
        prev.quality = showQualityPanel
        prev.speed = showSpeedPanel
        prev.cast = showCast
        prev.failure = failure
        prev.controls = tvControlsFocus
    }
    // iOS 对齐：交互后 5 秒自动隐藏 chrome（220ms 淡出）；
    // 仅播放中/就绪/未卡顿/无面板/未拖进度时隐藏。
    // TV 同样自动隐藏（大屏常驻控件遮挡+烧屏），遥控按键
    // pokeChrome 唤出；控件焦点态导航中不隐藏
    LaunchedEffect(
        chromeVisible, playing, buffering, scrubbing, locked,
        showSettings, showEpisodes, showCast,
        showQualityPanel, showSpeedPanel,
        failureText, recovering, interactionTick, isTv,
        tvControlsFocus,
    ) {
        if (chromeVisible && playing && !buffering && !scrubbing &&
            !locked && !showSettings && !showEpisodes &&
            !showQualityPanel && !showSpeedPanel &&
            !showCast && failureText.isBlank() &&
            !recovering && !tvControlsFocus
        ) {
            delay(5_000)
            chromeVisible = false
        }
    }

    val chapter = request.chapters.getOrNull(chapterIndex)
    // 音频模式（4.28）：手动覆盖优先；自动 = 章节标 audio / 音频
    // 扩展名 / 无视频轨（首帧前 hasVideoTrack 默认 true 防误判闪烁，
    // 轨道到达后 onTracksChanged 纠正）
    val audioOnly = audioModeOverride ?: run {
        val mediaType = chapter?.mediaType?.lowercase().orEmpty()
        val url = variant?.url?.substringBefore("?")?.lowercase().orEmpty()
        mediaType.contains("audio") ||
            listOf(".mp3", ".m4a", ".aac", ".flac", ".wav", ".ogg")
                .any { url.endsWith(it) } ||
            (!hasVideoTrack && firstFrameSeen)
    }
    // 305 音频模式优化：同步引用给生命周期回调；音频时不
    // 强制常亮（可息屏听），切回视频恢复常亮口径
    LaunchedEffect(audioOnly, playing) {
        audioOnlyRef.v = audioOnly
        if (audioOnly) {
            context.findActivity()?.window?.clearFlags(
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
            )
        }
    }
    val aspect = ASPECT_OPTIONS[aspectIndex]
    // iOS 对齐：全屏黑底 + overlay chrome，安全区取系统栏/刘海并集
    val configuration = LocalConfiguration.current
    val isLandscape = configuration.orientation ==
        android.content.res.Configuration.ORIENTATION_LANDSCAPE
    val density = LocalDensity.current
    val safeInsets = WindowInsets.systemBars.union(WindowInsets.displayCutout)
    val safeTop = with(density) { safeInsets.getTop(this).toDp() }
    val safeBottom = with(density) { safeInsets.getBottom(this).toDp() }
    val safeLeft = with(density) {
        safeInsets.getLeft(this, LayoutDirection.Ltr).toDp()
    }
    val safeRight = with(density) {
        safeInsets.getRight(this, LayoutDirection.Ltr).toDp()
    }
    // 横屏左右对称取大边（iOS 同口径），顶距 max(safeTop,10)
    val sideStart = if (isLandscape) maxOf(safeLeft, safeRight) else safeLeft
    val sideEnd = if (isLandscape) maxOf(safeLeft, safeRight) else safeRight
    val topPad = if (isLandscape) maxOf(safeTop, 10.dp) else safeTop + 2.dp
    // 278 实测底栏高，设置/选集面板锚其上方不压控件
    var chromeHeight by remember { mutableStateOf(150.dp) }
    // PiP 内只渲染视频（隐藏标题/控件/选集/弹幕），回前台恢复全 UI
    if (isInPip) {
        Box(Modifier.fillMaxSize().background(Color.Black), Alignment.Center) {
            // 画面层双核分工：mpv 走裸 SurfaceView（比例
            // 档映射 fit/fill/stretch，固定宽高/原始/4:3/
            // 16:9 在 mpv 上近似 fit），系统内核走 PlayerView
            val surfaceEngine = mpvEngine
            if (surfaceEngine != null) {
                MpvSurface(
                    engine = surfaceEngine,
                    aspectMode = when (aspectIndex) {
                        1 -> "stretch"
                        2 -> "fill"
                        6 -> "4:3"
                        7 -> "16:9"
                        else -> "fit"
                    },
                    modifier = Modifier.fillMaxSize(),
                    onView = { mpvSurfaceView = it },
                )
            } else {
                AndroidView(
                    factory = { ctx ->
                        PlayerView(ctx).apply {
                            this.player = player; useController = false
                            setResizeMode(aspect.resizeMode)
                            playerViewRef = this
                        }
                    },
                    update = {
                        it.setResizeMode(aspect.resizeMode)
                        if (it.player !== player) it.player = player
                        // 305 字幕显示已删：内置字幕视图恒藏
                        it.subtitleView?.visibility = View.GONE
                    },
                    // 固定比例档真生效：原始/4:3/16:9 按容器比例居中，
                    // 旧版三档同为 FIT 点了没变化
                    modifier = if (aspectIndex >= 5) {
                        Modifier.aspectRatio(
                            if (aspectIndex == 5 && videoAspect > 0f) {
                                videoAspect
                            } else {
                                aspect.ratio
                            },
                        )
                    } else {
                        Modifier.fillMaxSize()
                    },
                )
            }
        }
        return
    }
    // 275 BoxWithConstraints 实测页高：切集拖拽/目标卡位移
    // 只认实测高，不拿 screenHeightDp 猜（insets/分屏下会错位）
    BoxWithConstraints(
        Modifier.fillMaxSize().background(Color.Black)
            .then(
                if (isTv) {
                    Modifier.focusRequester(tvFocusRequester).focusable()
                        .onPreviewKeyEvent { event ->
                            // TV 遥控键处理状态机：
                            // 面板态方向键放行 Compose 焦点（选集/清晰度/
                            // 倍速/设置/投屏/失败页可遥控操作），只拦
                            // BACK/MENU/媒体播停；控件焦点态方向键归
                            // chrome 控件；播放态左右快退快进（长按
                            // scrub 松手提交）、上下调出控件焦点；
                            // 锁定态只认 BACK/确认解锁；音量键不拦截
                            // 交系统 OSD（电视/CEC 本职）
                            val code = event.nativeKeyEvent.keyCode
                            val repeat = event.nativeKeyEvent.repeatCount
                            if (code == KeyEvent.KEYCODE_VOLUME_UP ||
                                code == KeyEvent.KEYCODE_VOLUME_DOWN ||
                                code == KeyEvent.KEYCODE_VOLUME_MUTE
                            ) {
                                return@onPreviewKeyEvent false
                            }
                            if (event.type == KeyEventType.KeyUp) {
                                // 松手提交：播放态长按目标与进度条
                                // 焦点预览都在根层兜底提交。旧版
                                // 进度条预览只认确认键，松手不提交、
                                // 焦点一移预览取消回到起始位置
                                val isScrubKey =
                                    code == KeyEvent.KEYCODE_DPAD_LEFT ||
                                        code == KeyEvent.KEYCODE_DPAD_RIGHT ||
                                        code == KeyEvent.KEYCODE_MEDIA_REWIND ||
                                        code ==
                                        KeyEvent.KEYCODE_MEDIA_FAST_FORWARD
                                val target = tvKeyScrubTargetMs
                                if (isScrubKey && target != null &&
                                    (tvKeyScrubCode == null ||
                                        code == tvKeyScrubCode)
                                ) {
                                    tvCommitSeek(target)
                                    return@onPreviewKeyEvent true
                                }
                                if (isScrubKey && tvSliderScrubbing &&
                                    durationMs > 0
                                ) {
                                    tvCommitSeek(
                                        (scrubValue * durationMs).toLong(),
                                    )
                                    return@onPreviewKeyEvent true
                                }
                                return@onPreviewKeyEvent false
                            }
                            if (event.type != KeyEventType.KeyDown) {
                                return@onPreviewKeyEvent false
                            }
                            fun closeTopPanel() {
                                when {
                                    showCast -> showCast = false
                                    showQualityPanel ->
                                        showQualityPanel = false
                                    showSpeedPanel -> showSpeedPanel = false
                                    showEpisodes -> showEpisodes = false
                                    showSettings -> showSettings = false
                                }
                                pokeChrome()
                            }
                            fun mediaKey(): Boolean? = when (code) {
                                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> {
                                    if (repeat == 0) { doToggle(); pokeChrome() }
                                    true
                                }
                                KeyEvent.KEYCODE_MEDIA_PLAY -> {
                                    if (repeat == 0) { doPlay(); pokeChrome() }
                                    true
                                }
                                KeyEvent.KEYCODE_MEDIA_PAUSE,
                                KeyEvent.KEYCODE_MEDIA_STOP -> {
                                    if (repeat == 0) { doPause(); pokeChrome() }
                                    true
                                }
                                KeyEvent.KEYCODE_MEDIA_NEXT,
                                KeyEvent.KEYCODE_PAGE_DOWN,
                                KeyEvent.KEYCODE_CHANNEL_UP -> {
                                    if (repeat == 0) {
                                        if (chapterIndex <
                                            request.chapters.lastIndex
                                        ) {
                                            switchChapter(chapterIndex + 1)
                                        } else {
                                            gestureText = "已经是最后一集"
                                        }
                                        pokeChrome()
                                    }
                                    true
                                }
                                KeyEvent.KEYCODE_MEDIA_PREVIOUS,
                                KeyEvent.KEYCODE_PAGE_UP,
                                KeyEvent.KEYCODE_CHANNEL_DOWN -> {
                                    if (repeat == 0) {
                                        if (chapterIndex > 0) {
                                            switchChapter(chapterIndex - 1)
                                        } else {
                                            gestureText = "已经是第一集"
                                        }
                                        pokeChrome()
                                    }
                                    true
                                }
                                else -> null
                            }
                            // 锁定态：只认 BACK/确认解锁，其余吞掉
                            if (locked) {
                                if (repeat == 0 &&
                                    (code == KeyEvent.KEYCODE_BACK ||
                                        code == KeyEvent.KEYCODE_DPAD_CENTER ||
                                        code == KeyEvent.KEYCODE_ENTER)
                                ) {
                                    locked = false; pokeChrome()
                                }
                                return@onPreviewKeyEvent true
                            }
                            // 面板态：只拦 BACK/MENU/媒体键，其余放行焦点
                            if (tvPanelOpen) {
                                mediaKey()?.let {
                                    return@onPreviewKeyEvent it
                                }
                                return@onPreviewKeyEvent when (code) {
                                    KeyEvent.KEYCODE_BACK -> {
                                        if (repeat == 0) {
                                            if (failureText.isNotBlank() &&
                                                !showSettings && !showEpisodes &&
                                                !showQualityPanel &&
                                                !showSpeedPanel && !showCast
                                            ) {
                                                releaseMpv()
                                                PlaybackHolder.release(context)
                                                onBack()
                                            } else {
                                                closeTopPanel()
                                            }
                                        }
                                        true
                                    }
                                    KeyEvent.KEYCODE_MENU -> {
                                        if (repeat == 0) closeTopPanel()
                                        true
                                    }
                                    else -> false
                                }
                            }
                            // 控件焦点态：方向键/确认归 chrome 控件焦点，
                            // BACK 先取消进度 scrub、再退回播放态藏 chrome
                            if (tvControlsFocus) {
                                mediaKey()?.let {
                                    return@onPreviewKeyEvent it
                                }
                                return@onPreviewKeyEvent when (code) {
                                    KeyEvent.KEYCODE_BACK -> {
                                        if (repeat == 0) {
                                            if (tvSliderScrubbing) {
                                                tvSliderScrubbing = false
                                                scrubbing = false
                                            } else {
                                                tvControlsFocus = false
                                                chromeVisible = false
                                            }
                                        }
                                        true
                                    }
                                    KeyEvent.KEYCODE_MENU -> {
                                        if (repeat == 0) {
                                            tvControlsFocus = false
                                            tvPanelReturnTarget =
                                                "settings"
                                            showSettings = true
                                            pokeChrome()
                                        }
                                        true
                                    }
                                    else -> false
                                }
                            }
                            // 播放态
                            mediaKey()?.let {
                                return@onPreviewKeyEvent it
                            }
                            when (code) {
                                KeyEvent.KEYCODE_DPAD_LEFT,
                                KeyEvent.KEYCODE_MEDIA_REWIND,
                                KeyEvent.KEYCODE_DPAD_RIGHT,
                                KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> {
                                    val dir = if (
                                        code == KeyEvent.KEYCODE_DPAD_LEFT ||
                                        code == KeyEvent.KEYCODE_MEDIA_REWIND
                                    ) -1L else 1L
                                    // 短按 ∓10s、长按步长递增累加目标，
                                    // 均在 KeyUp 一次提交绝对 seek，
                                    // 避免相对 seek 逐条排队/rebuffer。
                                    // 旧版按 repeat 计数步进：repeat
                                    // 约 20 次/秒 × 60s 步长 = 1200s/秒
                                    // 必然冲过头。改按时间节流 180ms
                                    // 一步、步长随按住时长递增
                                    val nowMs = System.currentTimeMillis()
                                    if (repeat == 0) {
                                        // 新按下：旧目标是丢 KeyUp 的
                                        // 残留，作废从当前位置重算
                                        tvKeyScrubCode = code
                                        tvKeyScrubStartedAt = nowMs
                                        tvKeyScrubLastStepAt = nowMs
                                    } else {
                                        // 无起始的 repeat（状态已切换）
                                        // 或反方向键同时按下：忽略，
                                        // 防目标被另一键带偏/松手跳错
                                        if (tvKeyScrubTargetMs == null ||
                                            code != tvKeyScrubCode
                                        ) {
                                            return@onPreviewKeyEvent true
                                        }
                                        if (nowMs -
                                            tvKeyScrubLastStepAt < 180L
                                        ) {
                                            return@onPreviewKeyEvent true
                                        }
                                        tvKeyScrubLastStepAt = nowMs
                                    }
                                    val heldMs = nowMs -
                                        tvKeyScrubStartedAt
                                    val step = when {
                                        repeat == 0 -> 10_000L
                                        heldMs < 2_500L -> 10_000L
                                        heldMs < 6_000L -> 20_000L
                                        else -> 30_000L
                                    }
                                    val base = if (repeat == 0) {
                                        curPosMs()
                                    } else {
                                        tvKeyScrubTargetMs ?: curPosMs()
                                    }
                                    var target = base + dir * step
                                    target = if (durationMs > 4_000L) {
                                        target.coerceIn(
                                            0L, durationMs - 2_000L,
                                        )
                                    } else if (durationMs > 0) {
                                        target.coerceIn(0L, durationMs)
                                    } else {
                                        target.coerceAtLeast(0L)
                                    }
                                    tvKeyScrubTargetMs = target
                                    if (durationMs > 0) {
                                        scrubbing = true
                                        scrubValue =
                                            target.toFloat() / durationMs
                                    }
                                    gestureText = (if (dir < 0) {
                                        "« "
                                    } else {
                                        "» "
                                    }) + formatTime(target)
                                    pokeChrome()
                                    true
                                }
                                KeyEvent.KEYCODE_DPAD_UP,
                                KeyEvent.KEYCODE_DPAD_DOWN -> {
                                    // 调出 chrome 并进入控件焦点态
                                    pokeChrome()
                                    tvControlsFocus = true
                                    true
                                }
                                KeyEvent.KEYCODE_DPAD_CENTER,
                                KeyEvent.KEYCODE_ENTER,
                                KeyEvent.KEYCODE_SPACE -> {
                                    if (repeat == 0) {
                                        doToggle(); pokeChrome()
                                    }
                                    true
                                }
                                KeyEvent.KEYCODE_MENU -> {
                                    if (repeat == 0) {
                                        tvPanelReturnTarget = "settings"
                                        showSettings = true; pokeChrome()
                                    }
                                    true
                                }
                                KeyEvent.KEYCODE_CAPTIONS -> {
                                    if (repeat == 0) {
                                        danmakuOverride = !effectiveDanmaku
                                        gestureText = if (effectiveDanmaku) {
                                            "弹幕关"
                                        } else {
                                            "弹幕开"
                                        }
                                        pokeChrome()
                                    }
                                    true
                                }
                                KeyEvent.KEYCODE_BACK -> {
                                    if (repeat == 0) {
                                        releaseMpv()
                                        PlaybackHolder.release(context)
                                        onBack()
                                    }
                                    true
                                }
                                in KeyEvent.KEYCODE_0..KeyEvent.KEYCODE_9 -> {
                                    if (repeat == 0) {
                                        val digit = code - KeyEvent.KEYCODE_0
                                        tvNumberBuffer =
                                            (tvNumberBuffer + digit).takeLast(4)
                                        gestureText = "第 $tvNumberBuffer 集"
                                        pokeChrome()
                                    }
                                    true
                                }
                                in KeyEvent.KEYCODE_NUMPAD_0..
                                    KeyEvent.KEYCODE_NUMPAD_9 -> {
                                    if (repeat == 0) {
                                        val digit =
                                            code - KeyEvent.KEYCODE_NUMPAD_0
                                        tvNumberBuffer =
                                            (tvNumberBuffer + digit).takeLast(4)
                                        gestureText = "第 $tvNumberBuffer 集"
                                        pokeChrome()
                                    }
                                    true
                                }
                                else -> false
                            }
                        }
                } else {
                    Modifier
                }
            )
    ) {
        val pageHeightPx = with(density) { maxHeight.toPx() }
        // 视频+弹幕+手势内层整块跟手（chrome 在下方同速平移+
        // 淡出，控件状态保留不重置）
        Box(
            Modifier.fillMaxSize().background(Color.Black)
                .graphicsLayer {
                    translationY = episodeDragY.value
                },
            Alignment.Center,
        ) {
            // 画面层双核分工：mpv 走裸 SurfaceView（比例
            // 档映射 fit/fill/stretch，固定宽高/原始/4:3/
            // 16:9 在 mpv 上近似 fit），系统内核走 PlayerView
            val surfaceEngine = mpvEngine
            if (surfaceEngine != null) {
                MpvSurface(
                    engine = surfaceEngine,
                    aspectMode = when (aspectIndex) {
                        1 -> "stretch"
                        2 -> "fill"
                        6 -> "4:3"
                        7 -> "16:9"
                        else -> "fit"
                    },
                    modifier = Modifier.fillMaxSize(),
                    onView = { mpvSurfaceView = it },
                )
            } else {
                AndroidView(
                    factory = { ctx ->
                        PlayerView(ctx).apply {
                            this.player = player; useController = false
                            setResizeMode(aspect.resizeMode)
                            playerViewRef = this
                        }
                    },
                    update = {
                        it.setResizeMode(aspect.resizeMode)
                        if (it.player !== player) it.player = player
                        // 305 字幕显示已删：内置字幕视图恒藏
                        it.subtitleView?.visibility = View.GONE
                    },
                    modifier = if (aspectIndex >= 5) {
                        Modifier.aspectRatio(
                            if (aspectIndex == 5 && videoAspect > 0f) {
                                videoAspect
                            } else {
                                aspect.ratio
                            },
                        )
                    } else {
                        Modifier.fillMaxSize()
                    },
                )
            }
            // 弹幕层（不拦截触摸，位于手势层之下）
            if (effectiveDanmaku && danmakuItems.isNotEmpty()) {
                DanmakuOverlay(
                    items = danmakuItems,
                    prefs = danmakuPrefs,
                    positionMsProvider = { curPosMs() },
                )
            }
            // 音频模式封面层（4.28）：纯音频源没有画面，封面+标题
            // 居中呈现（控件仍在下方玻璃条，进度/倍速照常）
            if (audioOnly && (!isTv || audioModeOverride == true)) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier.align(Alignment.Center).padding(16.dp),
                ) {
                    if (request.drama.coverUrl.isNotBlank()) {
                        CoverImage(
                            request.drama.coverUrl, request.drama.title,
                            Modifier.size(190.dp) // 305 音频封面加大
                                .clip(RoundedCornerShape(20.dp)),
                        )
                        Spacer(Modifier.height(12.dp))
                    }
                    Text(
                        request.drama.title, color = Color.White,
                        fontSize = 16.sp, fontWeight = FontWeight.Bold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    if (chapter != null) {
                        Text(
                            chapter.title, color = Color.White.copy(alpha = 0.75f),
                            fontSize = 13.sp, maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Spacer(Modifier.height(8.dp))
                    Text(
                        if (intentPlaying) "音频播放中 · 可息屏/后台听" else "已暂停",
                        color = Color.White, fontSize = 12.sp,
                        modifier = Modifier
                            .background(
                                Color.Black.copy(alpha = 0.55f),
                                RoundedCornerShape(50),
                            )
                            .padding(horizontal = 12.dp, vertical = 5.dp),
                    )
                }
            }
            // 手势层（对齐 iOS 仲裁）：双击外侧 1/4 快进退/中间播停，
            // 长按倍速（开关+区域），竖滑：竖屏多集全宽切集、横屏
            // 中间大区切集（285 扩至两侧各留 12%/≤72dp 亮度音量
            // 边带，旧中间带仅 boostZoneWidth 默认 34% 宽）、边带
            // 亮度/音量，其余 swipeLevels 优先于 swipeEpisodes。
            // 锁定后禁用。全屏手势域（对齐 iOS）；单击切换 chrome
            // 显隐。chrome 按钮/进度/面板在手势层之上，点按与
            // 进度拖动优先，不被切集抢
            if (!locked) {
                // 285 起拖门槛：touchSlop 压到 60%，轻滑即跟手
                // 切集；单击/双击静止点按不受影响，移动即取消
                // 点按让给拖动。只作用于手势层，不动全局
                val baseViewConfig = LocalViewConfiguration.current
                val gestureViewConfig = remember(baseViewConfig) {
                    object : ViewConfiguration by baseViewConfig {
                        override val touchSlop: Float =
                            baseViewConfig.touchSlop * 0.6f
                    }
                }
                CompositionLocalProvider(
                    LocalViewConfiguration provides gestureViewConfig,
                ) {
                Box(
                    Modifier.fillMaxSize()
                        .pointerInput(
                            longPressSpeed, speed, swipeLevels, swipeEpisodes,
                            doubleTapSeek, longPressBoostEnabled, boostZone,
                            boostZoneWidth, isLandscape, isLandscapeVideo,
                            chapterIndex,
                            episodeSettling, pageHeightPx,
                        ) {
                            coroutineScope {
                                launch {
                                    var longPressed = false
                                    detectTapGestures(
                                        onTap = {
                                            chromeVisible = !chromeVisible
                                            interactionTick++
                                        },
                                        onDoubleTap = { offset ->
                                            // 355 三场景（横版竖屏/
                                            // 横版横屏/竖版竖屏）统一
                                            // 左30%快退/中央40%播停/
                                            // 右30%快进，立即 seek
                                            // 不攒批，连点累加
                                            val fraction =
                                                offset.x / size.width
                                            when {
                                                !doubleTapSeek ||
                                                    fraction in 0.3f..0.7f -> {
                                                    doToggle()
                                                    gestureText =
                                                        if (intentPlaying) {
                                                            "播放"
                                                        } else {
                                                            "暂停"
                                                        }
                                                }
                                                fraction < 0.3f -> {
                                                    doSeekBy(-10_000L)
                                                    gestureText = "快退 10 秒"
                                                }
                                                else -> {
                                                    doSeekBy(10_000L)
                                                    gestureText = "快进 10 秒"
                                                }
                                            }
                                            interactionTick++
                                        },
                                        onLongPress = { offset ->
                                            // 301 竖版左右15%长按2倍速
                                            if (!isLandscape &&
                                                (offset.x < size.width * 0.15f ||
                                                    offset.x > size.width * 0.85f)
                                            ) {
                                                longPressed = true
                                                applySpeed(2f)
                                                gestureText = "2.0x 倍速中"
                                                return@detectTapGestures
                                            }
                                            val inZone = if (isLandscape) {
                                                true
                                            } else if (boostZone == "sides") {
                                                val centerHalf =
                                                    size.width * boostZoneWidth / 2f
                                                val outsideCenter =
                                                    abs(offset.x - size.width / 2f) > centerHalf
                                                val midVertical = offset.y in
                                                    (size.height * 0.25f)..(size.height * 0.75f)
                                                outsideCenter && midVertical
                                            } else {
                                                abs(offset.x - size.width / 2f) <=
                                                    size.width * boostZoneWidth / 2f
                                            }
                                            if (longPressBoostEnabled && inZone) {
                                                longPressed = true
                                                applySpeed(longPressSpeed)
                                                gestureText = "${longPressSpeed}x 倍速中"
                                            }
                                        },
                                        onPress = {
                                            tryAwaitRelease()
                                            if (longPressed) {
                                                longPressed = false
                                                applySpeed(speed)
                                                gestureText = ""
                                            }
                                        },
                                    )
                                }
                                launch {
                                    val audioManager = context.getSystemService(
                                        Context.AUDIO_SERVICE,
                                    ) as? AudioManager
                                    // mode: 0 未定 1 亮度/音量 2 切集 3 忽略
                                    var mode = 0
                                    var brightnessSide = true
                                    var startFraction = 0f
                                    var totalDrag = 0f
                                    var startX = 0f
                                    // 275 甩速判定 + 上一集影子意图去重
                                    val velocityTracker = VelocityTracker()
                                    var shadowTriggeredFor = Int.MIN_VALUE
                                    detectDragGestures(
                                        onDragStart = { offset ->
                                            // settling 动画中锁手势
                                            mode = if (episodeSettling) 3 else 0
                                            totalDrag = 0f
                                            startX = offset.x
                                            velocityTracker.resetTracking()
                                            shadowTriggeredFor = Int.MIN_VALUE
                                            brightnessSide = offset.x < size.width / 2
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
                                                                context.contentResolver,
                                                                android.provider.Settings
                                                                    .System.SCREEN_BRIGHTNESS,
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
                                                if (max > 0) current.toFloat() / max else 0f
                                            }
                                        },
                                        onDragEnd = {
                                            if (mode == 2) {
                                                // 275 抖音判定、285 降门槛：
                                                // 位移过 14% 屏高（旧
                                                // 1/4 屏，慢拖常回弹）
                                                // 或甩速达标 (750px/s，
                                                // 旧 1000) 即切集，
                                                // 方向以甩速为准（快
                                                // 甩可反转慢拖方向）
                                                val velocityY =
                                                    velocityTracker
                                                        .calculateVelocity().y
                                                val fling =
                                                    abs(velocityY) > 750f
                                                val direction = when {
                                                    fling && velocityY < 0 -> -1
                                                    fling && velocityY > 0 -> 1
                                                    totalDrag < 0 -> -1
                                                    else -> 1
                                                }
                                                val target = chapterIndex -
                                                    direction
                                                val commit =
                                                    target in request
                                                        .chapters.indices &&
                                                        (fling ||
                                                            abs(totalDrag) >
                                                            pageHeightPx *
                                                            0.14f)
                                                episodeDragging = false
                                                episodeSettling = true
                                                if (commit) {
                                                    episodeDragTarget =
                                                        target
                                                    scope.launch {
                                                        episodeDragY
                                                            .animateTo(
                                                                if (direction < 0) {
                                                                    -pageHeightPx
                                                                } else {
                                                                    pageHeightPx
                                                                },
                                                                tween(240),
                                                            )
                                                        switchChapter(target)
                                                        episodeDragY
                                                            .snapTo(0f)
                                                        episodeDragTarget =
                                                            -1
                                                        episodeSettling =
                                                            false
                                                        gestureText = ""
                                                    }
                                                } else {
                                                    if (target !in request
                                                            .chapters.indices
                                                    ) {
                                                        gestureText =
                                                            if (direction < 0) {
                                                                "已经是最后一集"
                                                            } else {
                                                                "已经是第一集"
                                                            }
                                                    }
                                                    scope.launch {
                                                        episodeDragY
                                                            .animateTo(
                                                                0f,
                                                                spring(
                                                                    dampingRatio =
                                                                        0.85f,
                                                                    stiffness =
                                                                        Spring
                                                                            .StiffnessMediumLow,
                                                                ),
                                                                initialVelocity =
                                                                    velocityY,
                                                            )
                                                        episodeDragTarget =
                                                            -1
                                                        episodeSettling =
                                                            false
                                                    }
                                                }
                                            }
                                            mode = 0
                                        },
                                        onDragCancel = {
                                            if (mode == 2) {
                                                episodeDragging = false
                                                episodeSettling = true
                                                scope.launch {
                                                    episodeDragY.animateTo(
                                                        0f,
                                                        spring(
                                                            dampingRatio =
                                                                0.85f,
                                                            stiffness = Spring
                                                                .StiffnessMediumLow,
                                                        ),
                                                    )
                                                    episodeDragTarget = -1
                                                    episodeSettling = false
                                                    gestureText = ""
                                                }
                                            }
                                            mode = 0
                                        },
                                    ) { change, dragAmount ->
                                        if (mode == 0) {
                                            val verticalDominant =
                                                abs(dragAmount.y) >= abs(dragAmount.x)
                                            if (!verticalDominant) {
                                                mode = 3 // 横滑进度不在本批，留仲裁位
                                            } else {
                                                val multiEpisode =
                                                    request.chapters.size > 1
                                                // 285 横屏切集区扩大：
                                                // 旧中间带 = boostZoneWidth
                                                // （默认 34% 宽），两侧
                                                // 66% 全被亮度/音量占，
                                                // 偏一点滑就调音量不切集。
                                                // 改两侧各留 12% 宽、
                                                // 封顶 72dp 的边带给
                                                // 亮度/音量（横屏手机约
                                                // 72dp 一侧足够起手），
                                                // 中间约 76%~82% 全切集；
                                                // swipeLevels 关时边带
                                                // 为 0、全宽切集。竖屏
                                                // 多集本就全宽不变；
                                                // 单集无切集，竖滑仍全
                                                // 宽亮度/音量。长按倍速
                                                // 区仍认 boostZoneWidth
                                                val levelEdge = if (swipeLevels) {
                                                    (size.width * 0.12f)
                                                        .coerceAtMost(
                                                            72.dp.toPx(),
                                                        )
                                                } else {
                                                    0f
                                                }
                                                val inEpisodeZone =
                                                    startX in levelEdge..
                                                        (size.width - levelEdge)
                                                mode = when {
                                                    multiEpisode &&
                                                        (!isLandscape ||
                                                            inEpisodeZone) -> 2
                                                    swipeLevels -> 1
                                                    swipeEpisodes && multiEpisode -> 2
                                                    else -> 3
                                                }
                                            }
                                        }
                                        if (mode == 1 || mode == 2) change.consume()
                                        totalDrag += dragAmount.y
                                        when (mode) {
                                            1 -> {
                                                val fraction = (startFraction -
                                                    totalDrag / size.height)
                                                    .coerceIn(0f, 1f)
                                                if (brightnessSide) {
                                                    context.findActivity()
                                                        ?.window?.let { window ->
                                                            val attrs = window.attributes
                                                            attrs.screenBrightness =
                                                                fraction.coerceIn(0.01f, 1f)
                                                            window.attributes = attrs
                                                        }
                                                    gestureText =
                                                        "亮度 ${(fraction * 100).toInt()}%"
                                                } else {
                                                    val max = audioManager
                                                        ?.getStreamMaxVolume(
                                                            AudioManager.STREAM_MUSIC,
                                                        ) ?: 0
                                                    if (max > 0) {
                                                        audioManager?.setStreamVolume(
                                                            AudioManager.STREAM_MUSIC,
                                                            (fraction * max).toInt()
                                                                .coerceIn(0, max),
                                                            0,
                                                        )
                                                    }
                                                    if (fraction > 0f && muted) {
                                                        muted = false
                                                        applyMuted(false)
                                                    }
                                                    gestureText =
                                                        "音量 ${(fraction * 100).toInt()}%"
                                                }
                                            }
                                            2 -> {
                                                episodeDragging = true
                                                // 速度按累计位移喂：
                                                // 整块跟手平移后
                                                // change.position
                                                // 局部坐标几乎不动，
                                                // 直接喂会算出零速
                                                velocityTracker
                                                    .addPosition(
                                                        change.uptimeMillis,
                                                        Offset(
                                                            0f,
                                                            totalDrag,
                                                        ),
                                                    )
                                                val target = when {
                                                    totalDrag < 0 ->
                                                        chapterIndex + 1
                                                    totalDrag > 0 ->
                                                        chapterIndex - 1
                                                    else -> -1
                                                }
                                                val targetValid = target in
                                                    request.chapters.indices
                                                episodeDragTarget =
                                                    if (targetValid) {
                                                        target
                                                    } else {
                                                        -1
                                                    }
                                                // 拖向上一集即预开上一
                                                // 集影子（意图信号强，
                                                // 单影子槽换方向）
                                                if (targetValid &&
                                                    target < chapterIndex &&
                                                    shadowTriggeredFor !=
                                                    target
                                                ) {
                                                    shadowTriggeredFor =
                                                        target
                                                    shadowTrigger.fn
                                                        ?.invoke(target)
                                                }
                                                // 首/末集橡皮筋阻尼：
                                                // 无目标方向只跟手
                                                // 35% 且封顶 30% 屏高
                                                val shownDrag =
                                                    if (targetValid) {
                                                        totalDrag.coerceIn(
                                                            -pageHeightPx,
                                                            pageHeightPx,
                                                        )
                                                    } else {
                                                        (totalDrag * 0.35f)
                                                            .coerceIn(
                                                                -pageHeightPx *
                                                                    0.3f,
                                                                pageHeightPx *
                                                                    0.3f,
                                                            )
                                                    }
                                                scope.launch {
                                                    episodeDragY
                                                        .snapTo(shownDrag)
                                                }
                                                // 285 提示门槛与提交门槛
                                                // 同步 14%（旧 25%）
                                                val threshold =
                                                    pageHeightPx * 0.14f
                                                gestureText = when {
                                                    totalDrag < -threshold ->
                                                        if (chapterIndex <
                                                            request.chapters.lastIndex
                                                        ) {
                                                            "松手播放下一集"
                                                        } else {
                                                            "已经是最后一集"
                                                        }
                                                    totalDrag > threshold ->
                                                        if (chapterIndex > 0) {
                                                            "松手播放上一集"
                                                        } else {
                                                            "已经是第一集"
                                                        }
                                                    else -> ""
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                )
                } // CompositionLocalProvider（285 touchSlop）
            }
            // 374 双圈：准备态（恢复/准备文字/无变体）统一走下方
            // 转圈+文字，裸缓冲圈只在非准备态出现，永不同现
            val preparing = recovering ||
                recoveryText.isNotBlank() || variant == null
            // 390 首帧前封面衔接：黑屏+转圈生硬跳变改
            // 封面（缓存命中直显）压暗垫底，首帧到撤下；
            // 切集同口径。只垫图不挡手势（无 clickable）
            if (!firstFrameSeen &&
                request.drama.coverUrl.isNotBlank()
            ) {
                CoverImage(
                    request.drama.coverUrl,
                    request.drama.title,
                    Modifier.fillMaxSize(),
                    maxPixelSize = 720,
                    fade = false,
                )
                Box(
                    Modifier.fillMaxSize().background(
                        Color.Black.copy(alpha = 0.45f),
                    ),
                )
            }
            if (bufferingShown && failureText.isBlank() && !preparing &&
                !(firstFrameSeen && !buffering)
            ) {
                CircularProgressIndicator(color = Color.White)
            }
            if (gestureText.isNotEmpty()) {
                Text(
                    gestureText, color = Color.White, fontSize = 15.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.align(Alignment.Center)
                        .background(
                            Color.Black.copy(alpha = 0.65f),
                            RoundedCornerShape(50),
                        )
                        .padding(horizontal = 18.dp, vertical = 9.dp),
                )
            }
            // 内核路由/自动换核提示（样式同手势提示，靠上不挡画面中心）
            if (noticeText.isNotEmpty()) {
                Text(
                    noticeText, color = Color.White, fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.align(Alignment.TopCenter)
                        .padding(top = topPad + 52.dp)
                        .background(
                            Color.Black.copy(alpha = 0.65f),
                            RoundedCornerShape(50),
                        )
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                )
            }
            // 473 左上角画质角标已去掉（主人定），底排画质按钮保留可切；
            // TV 设置开 tvShowQualityBadge 才在左上角显当前档角标，
            // 默认关不显。只读展示不抢焦点、不挡手势
            if (isTv && tvShowQualityBadge && variant != null) {
                Text(
                    qualityLabelOf(variant),
                    color = Color.White,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1, softWrap = false,
                    modifier = Modifier.align(Alignment.TopStart)
                        .padding(
                            start = sideStart + 28.dp,
                            top = topPad + 52.dp,
                        )
                        .background(
                            Color.Black.copy(alpha = 0.65f),
                            RoundedCornerShape(50),
                        )
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                )
            }
            // 466 锁屏解锁钮进出动画（原硬出现/消失，chrome
            // 本身 300ms 淡出）：左滑入+淡入+微缩放 250ms，
            // 解锁时反向 200ms 收走；系统关动画时长归零直达
            AnimatedVisibility(
                visible = locked,
                modifier = Modifier.align(Alignment.CenterStart),
                enter = slideInHorizontally(
                    tween<androidx.compose.ui.unit.IntOffset>(
                        lvMotionDuration(LvMotion.MEDIUM),
                        easing = LvMotion.enter,
                    ),
                ) { -it } + fadeIn(
                    tween<Float>(lvMotionDuration(LvMotion.MEDIUM)),
                ) + scaleIn(
                    tween<Float>(
                        lvMotionDuration(LvMotion.MEDIUM),
                        easing = LvMotion.enter,
                    ),
                    initialScale = 0.85f,
                ),
                exit = slideOutHorizontally(
                    tween<androidx.compose.ui.unit.IntOffset>(
                        lvMotionDuration(200), easing = LvMotion.exit,
                    ),
                ) { -it } + fadeOut(
                    tween<Float>(lvMotionDuration(200)),
                ) + scaleOut(
                    tween<Float>(
                        lvMotionDuration(200), easing = LvMotion.exit,
                    ),
                    targetScale = 0.85f,
                ),
            ) {
                // 496 解锁钮单层：只留 GlassButton 一层玻璃底，
                // 去掉外套黑底（原玻璃+黑底两层）
                GlassButton(
                    onClick = { locked = false; pokeChrome() },
                    modifier = Modifier.padding(start = sideStart + 10.dp)
                        .size(if (configuration.screenWidthDp < 360) 42.dp else 46.dp), // 471 锁钮54->46
                    style = lvGlassStyle(
                        reflection = LvReflection.CRYSTAL,
                        onDark = true, radiusDp = 23f,
                    ),
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        LvIconView(LvIcon.UNLOCK, size = 18.dp, tint = Color.White)
                        Text("解锁", color = Color.White, fontSize = 9.sp, lineHeight = 10.sp)
                    }
                }
            }
            if (failureText.isNotBlank()) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = if (isTv) {
                        // TV 紧凑实体错误卡：限宽不占满屏，
                        // 重试初始焦点、方向键可达返回
                        Modifier.widthIn(max = 640.dp)
                            .background(
                                Color(0xFF2B2126),
                                RoundedCornerShape(14.dp),
                            )
                            .padding(horizontal = 24.dp, vertical = 18.dp)
                    } else {
                        Modifier.padding(20.dp)
                    },
                ) {
                    Text(
                        "暂时无法播放", color = Color.White, fontSize = 16.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(failureText, color = Color.White, fontSize = 13.sp)
                    Spacer(Modifier.height(6.dp))
                    // 版本号透出失败页（10.7，同 iOS AppVersion 全场景）
                    Text(
                        "绿果视频 ${BuildConfig.VERSION_NAME}",
                        color = Color.White.copy(alpha = 0.55f), fontSize = 11.sp,
                    )
                    Spacer(Modifier.height(12.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            modifier = Modifier.tvInitialFocus(failureText)
                                .tvFocusHighlight(RoundedCornerShape(50)),
                            onClick = {
                            // 手动重试：清预算，走重新取址
                            val keepPos = curPosMs()
                            resetRecoveryBudget()
                            failureText = ""
                            // 重试即回准备态：有转圈反馈，
                            // TV 看门狗重新计时防再次无限转
                            recoveryText = "正在准备播放"
                            intentPlaying = true
                            buffering = true
                            pendingStartMs = keepPos
                            if (isLocalSource) {
                                loadTick++
                            } else {
                                // TV 重试先通知父级重新取变体，
                                // 再走恢复取址重新取流播放
                                if (isTv) onNeedVariants(chapterIndex)
                                scope.launch {
                                    val resolved = withTimeoutOrNull(20_000L) {
                                        runCatching {
                                            onRecoverResolve(chapterIndex, variant?.siteId.orEmpty(), variant?.lineName.orEmpty())
                                        }.getOrNull()
                                    }
                                    val chosen = resolved
                                        ?.firstOrNull { it.isDefault }
                                        ?: resolved?.firstOrNull()
                                    if (chosen != null) {
                                        reloadWith(chosen, keepPos)
                                    } else {
                                        terminalFailure(
                                            "open_exception", "取播放地址失败",
                                        )
                                    }
                                }
                            }
                        }) { Text("重试") }
                        if (curPosMs() > 0) {
                            OutlinedButton(
                                modifier = Modifier.tvFocusHighlight(
                                    RoundedCornerShape(50),
                                ),
                                onClick = {
                                resetRecoveryBudget()
                                failureText = ""
                                pendingStartMs = 0L
                                positionMs = 0L
                                if (isLocalSource) {
                                    loadTick++
                                } else {
                                    scope.launch {
                                        val resolved = withTimeoutOrNull(20_000L) {
                                            runCatching {
                                                onRecoverResolve(chapterIndex, variant?.siteId.orEmpty(), variant?.lineName.orEmpty())
                                            }.getOrNull()
                                        }
                                        val chosen = resolved
                                            ?.firstOrNull { it.isDefault }
                                            ?: resolved?.firstOrNull()
                                        if (chosen != null) {
                                            reloadWith(chosen, 0L)
                                        } else {
                                            terminalFailure(
                                                "open_exception", "取播放地址失败",
                                            )
                                        }
                                    }
                                }
                            }) { Text("从头播放") }
                        }
                        OutlinedButton(
                            modifier = Modifier.tvFocusHighlight(
                                RoundedCornerShape(50),
                            ),
                            onClick = {
                                releaseMpv()
                                PlaybackHolder.release(context)
                                onBack()
                            },
                        ) { Text("返回") }
                    }
                }
            } else if (preparing &&
                // 266 画面已出/正在播就不许准备提示盖画面
                // TV 出首帧即撤, 暂停态也不盖画面
                !(firstFrameSeen && !buffering)
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier.padding(20.dp),
                ) {
                    CircularProgressIndicator(color = Color.White)
                    Spacer(Modifier.height(10.dp))
                    Text(
                        recoveryText.ifBlank { "正在准备播放" },
                        color = Color.White, fontSize = 13.sp,
                    )
                }
            }
        }
        // 275 目标集封面卡：与视频整块同速平移（dragY ± 实测
        // 页高），在内层块之外避免双重位移；拖拽/结算期才组合
        if ((episodeDragging || episodeSettling) &&
            episodeDragTarget in request.chapters.indices
        ) {
            val targetIndex = episodeDragTarget
            val target = request.chapters[targetIndex]
            Box(
                Modifier.fillMaxSize()
                    .graphicsLayer {
                        translationY = episodeDragY.value +
                            if (targetIndex > chapterIndex) {
                                pageHeightPx
                            } else {
                                -pageHeightPx
                            }
                    }
                    .background(Color.Black),
            ) {
                // 301 上下切集不要封面,黑底+集名流畅切换
                Column(
                    Modifier.align(Alignment.BottomStart)
                        .padding(20.dp)
                        .background(
                            Color.Black.copy(alpha = 0.45f),
                            RoundedCornerShape(16.dp),
                        )
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                ) {
                    Text(
                        target.title.ifBlank {
                            "第 ${targetIndex + 1} 集"
                        },
                        color = Color.White, fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        if (targetIndex > chapterIndex) {
                            "松手播放下一集"
                        } else {
                            "松手播放上一集"
                        },
                        color = Color.White.copy(alpha = 0.75f),
                        fontSize = 13.sp,
                    )
                }
            }
        }
        // ===== iOS 对齐 overlay chrome（渐变+顶栏胶囊+底栏胶囊+锁定钮）=====
        // 275 chrome 与视频整块同速平移、随拖拽进度淡出；
        // 控件状态保留（不重置 chromeVisible/面板），回弹即恢复
        AnimatedVisibility(
            visible = chromeVisible && !locked,
            enter = fadeIn(tween(300)), // 301 控件淡入淡出
            exit = fadeOut(tween(300)),
            // 面板开时整棵 chrome 封堵焦点：方向键只在
            // 面板内走，不落进被面板盖住的底栏/顶栏钮；
            // 手机不封（isTv 门控），触摸路径不变
            modifier = Modifier.fillMaxSize()
                .tvBlockFocus(isTv && tvPanelOpen)
                .graphicsLayer {
                    translationY = episodeDragY.value
                    alpha = 1f - (abs(episodeDragY.value) /
                        (pageHeightPx * 0.35f).coerceAtLeast(1f))
                        .coerceIn(0f, 1f)
                },
        ) {
            Box(Modifier.fillMaxSize()) {
                // 顶/底渐变（iOS 原值：顶黑 .45→透，底透→黑 .78）
                Box(
                    Modifier.align(Alignment.TopCenter).fillMaxWidth()
                        .height(if (isTv) 72.dp else if (isLandscape) 110.dp else 130.dp)
                        // 260 有限 endY（默认 ∞ 魅族 GPU 错乱）
                        .drawWithCache {
                            val brush = Brush.verticalGradient(
                                listOf(
                                    Color.Black.copy(alpha = 0.45f),
                                    Color.Transparent,
                                ),
                                startY = 0f,
                                endY = size.height,
                            )
                            onDrawBehind { drawRect(brush) }
                        }
                )
                Box(
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                        .height(if (isTv) 96.dp else if (isLandscape) 150.dp else 220.dp)
                        .drawWithCache {
                            val brush = Brush.verticalGradient(
                                listOf(
                                    Color.Transparent,
                                    Color.Black.copy(alpha = 0.78f),
                                ),
                                startY = 0f,
                                endY = size.height,
                            )
                            onDrawBehind { drawRect(brush) }
                        }
                )
                // 465 顶栏左右两胶囊（对齐 iOS）：左胶囊返回+标题
                // weight 占剩余宽尾部省略，右胶囊定时+设置固定宽，
                // 两胶囊间留 10dp 缝，不再一整条
                // 471 顶胶囊收一档：48->40（小屏44->38，TV不动）
                val topBarH = when {
                    isTv -> 42.dp
                    isLandscape -> 40.dp
                    configuration.screenWidthDp < 360 -> 38.dp
                    else -> 40.dp
                }
                Row(
                    Modifier.align(Alignment.TopCenter).fillMaxWidth()
                        .padding(
                            start = (if (isTv) 28.dp else 12.dp) + sideStart,
                            end = (if (isTv) 28.dp else 12.dp) + sideEnd,
                            top = if (isTv) topPad + 10.dp else topPad,
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(if (!isTv && !isLandscape) 12.dp else 8.dp), // 472 竖屏顶胶囊留缝12
                ) {
                Row(
                    Modifier.weight(1f).height(topBarH)
                        // 496 手机顶胶囊单层：深色实心玻璃一层底，
                        // 去外套黑底；TV 保持原玻璃+黑底不变
                        .glassSurface(RoundedCornerShape(50), elevation = 2.dp, specular = true, solid = !isTv, reflection = LvReflection.CRYSTAL, onDark = !isTv)
                        .then(if (isTv) Modifier.background(Color.Black.copy(alpha = 0.58f), RoundedCornerShape(50)) else Modifier)
                        .padding(start = 2.dp, end = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    PlayerControlButton(
                        modifier = Modifier.size(40.dp), // 471 返回钮44->40
                        shape = RoundedCornerShape(50),
                        onClick = {
                            releaseMpv()
                            PlaybackHolder.release(context); onBack()
                        },
                    ) {
                        LvIconView(LvIcon.CHEVRON_LEFT, size = 16.dp, tint = Color.White)
                    }
                    Text(
                        request.drama.title +
                            " · 第${chapter?.episodeLabel?.ifBlank { "${chapterIndex + 1}" } ?: (chapterIndex + 1)}集" +
                            if (request.chapters.isNotEmpty()) {
                                "/共${request.chapters.size}集"
                            } else {
                                ""
                            },
                        color = Color.White,
                        fontSize = 14.sp, fontWeight = FontWeight.SemiBold, // 471 标题15->14
                        maxLines = 1, softWrap = false,
                        overflow = TextOverflow.Ellipsis,
                        style = TextStyle(
                            shadow = Shadow(
                                Color.Black.copy(alpha = 0.6f),
                                Offset(0f, 1f), 4f,
                            )
                        ),
                        modifier = Modifier.weight(1f)
                            .padding(start = 2.dp, end = 8.dp),
                    )
                }
                Row(
                    Modifier.height(topBarH)
                        // 496 手机顶胶囊单层（同左胶囊），TV 不变
                        .glassSurface(RoundedCornerShape(50), elevation = 2.dp, specular = true, solid = !isTv, reflection = LvReflection.CRYSTAL, onDark = !isTv)
                        .then(if (isTv) Modifier.background(Color.Black.copy(alpha = 0.58f), RoundedCornerShape(50)) else Modifier)
                        .padding(start = 2.dp, end = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // 467 顶右胶囊补网速+时钟（参考图/iOS 同序：
                    // 网速、当前时间、定时、设置；各自守开关）
                    if (!isTv && showSpeedMeter && netSpeedText.isNotEmpty()) {
                        Text(
                            netSpeedText, color = Color.White.copy(alpha = 0.9f),
                            fontSize = 10.sp, maxLines = 1, softWrap = false, // 471 网速11->10
                            modifier = Modifier.padding(start = 8.dp, end = 2.dp),
                        )
                    }
                    if (!isTv && showClock && clockText.isNotEmpty()) {
                        Text(
                            clockText, color = Color.White.copy(alpha = 0.9f),
                            fontSize = 10.sp, maxLines = 1, softWrap = false, // 471 时钟11->10
                            modifier = Modifier.padding(start = 4.dp, end = 2.dp),
                        )
                    }
                    // 461 定时（对齐 iOS 顶栏右胶囊）：直达定时面板，
                    // 已设定时显示分钟/播完本集，不再埋设置底部
                    if (!isTv) PlayerControlButton(
                        modifier = Modifier.size(width = 44.dp, height = 40.dp), // 471 定时钮44->40
                        shape = RoundedCornerShape(50),
                        onClick = {
                            pokeChrome(); showSleepPanel = true
                        },
                    ) {
                        // 468 右胶囊：网速、当前时间、月亮（定时）、设置
                        PlayerLabeledGlyph(
                            PlayerGlyphKind.MOON,
                            when {
                                sleepEndEpisode -> "播完"
                                sleepMinutes > 0 -> "${sleepMinutes}分"
                                else -> "定时"
                            },
                        )
                    }
                    // 305 设置与小窗互换：设置上移顶栏右端
                    // （横屏顶栏同样显示设置，底栏小窗在右端）
                    PlayerControlButton(
                        modifier = Modifier.size(40.dp) // 471 设置钮44->40
                            .focusRequester(tvSettingsTopFocusRequester),
                        shape = RoundedCornerShape(50),
                        onClick = {
                            pokeChrome()
                            tvPanelReturnTarget = "settingsTop"
                            showSettings = true
                        },
                    ) { PlayerLabeledGlyph(PlayerGlyphKind.GEAR, "设置") }
                }
                }
                // 锁定钮：左中，安全区 +10（TV 无触摸误触，隐藏）
                // 496 锁定钮单层：只留 GlassButton 一层玻璃底去黑底
                if (!isTv) GlassButton(
                    onClick = { locked = true },
                    modifier = Modifier.align(Alignment.CenterStart)
                        .padding(start = sideStart + 8.dp)
                        .size(if (configuration.screenWidthDp < 360) 42.dp else 46.dp), // 471 锁钮54->46
                    style = lvGlassStyle(
                        reflection = LvReflection.CRYSTAL,
                        onDark = true, radiusDp = 23f,
                    ),
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        LvIconView(LvIcon.LOCK, size = 16.dp, tint = Color.White) // 470
                        Text("锁定", color = Color.White, fontSize = 9.sp, lineHeight = 10.sp)
                    }
                }
                // 底栏胶囊：边距 12，内边距 h12/v6，圆角 24，底距 safe+2
                Column(
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                        .padding(
                            start = (if (isTv) 28.dp else if (isLandscape) 12.dp else 10.dp) + sideStart,
                            end = (if (isTv) 28.dp else if (isLandscape) 12.dp else 10.dp) + sideEnd,
                            // TV overscan 安全边距, 控件不被切
                            bottom = safeBottom + if (isTv) 18.dp else 0.dp,
                        )
                        .onSizeChanged { chromeHeight = with(density) { it.height.toDp() } }
                        // 496 手机底胶囊单层：深色实心玻璃一层底去黑底，
                        // 内钮透明不再叠第二层；TV 保持原样不变
                        .glassSurface(RoundedCornerShape(22.dp), elevation = 2.dp, specular = true, solid = !isTv, reflection = LvReflection.CRYSTAL, onDark = !isTv)
                        .then(if (isTv) Modifier.background(Color.Black.copy(alpha = 0.62f), RoundedCornerShape(22.dp)) else Modifier)
                        // 471 底胶囊内边距 h16->12 v6->4、圆角28->22
                        .padding(horizontal = if (!isTv && !isLandscape) 8.dp else 12.dp, vertical = if (isTv) 3.dp else 4.dp), // 472 竖屏内边距让给底排间距
                ) {
                    val toolbarHeight = 40.dp // 471 工具钮高44->40
                    val timeText = formatTime(
                        if (scrubbing) (scrubValue * durationMs).toLong()
                        else positionMs
                    ) + " / " + formatTime(durationMs)
                    val speedLabel = "%.1fx".format(speed)
                    // 275 上/下一集按钮删除（抖音竖滑切集替代），
                    // 只留播放/暂停 + 时间，控件本身保留
                    @Composable
                    fun PlayTimeControls() {
                        // 301 去暂停控件,双击播放/暂停;下方只留时间
                        Text(
                            timeText, color = Color.White.copy(alpha = 0.86f),
                            fontSize = 14.sp, maxLines = 1, softWrap = false,
                        )
                    }
                    @Composable
                    fun SpeedButton() {
                        PlayerControlButton(
                            modifier = Modifier
                                .size(width = 40.dp, height = toolbarHeight)
                                .focusRequester(tvSpeedFocusRequester),
                            onClick = {
                                // 305 点倍速只弹倍速（原点击轮换）
                                pokeChrome()
                                tvPanelReturnTarget = "speed"
                                showSpeedPanel = true
                            },
                        ) {
                            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                Text(
                                    speedLabel, color = Color.White, fontSize = 13.sp, // 471 倍速15->13
                                    fontWeight = FontWeight.Bold, maxLines = 1,
                                    softWrap = false,
                                    lineHeight = 16.sp,
                                )
                                Text("倍速", color = Color.White, fontSize = 9.sp, lineHeight = 10.sp)
                            }
                        }
                    }
                    @Composable
                    fun FullscreenButton() {
                        // TV 恒横屏：横竖屏钮隐藏（点了只会弹错误提示）
                        if (isTv) return
                        // 461 全屏钮常显（对齐 iOS）；竖版视频点按给提示
                        // 475 全屏钮恒可手动切方向：竖版默认竖屏，
                        // 但比例误判（横版被判竖版）时不许锁死，
                        // 手动选择跨集保留。TV 不参与方向。
                        PlayerControlButton(
                            modifier = Modifier.size(width = if (isLandscape) 40.dp else 36.dp, height = toolbarHeight), // 472 竖屏全屏钮36给间距
                            onClick = {
                                    pokeChrome()
                                    // 471 手动切方向守卫防自动回弹
                                    manualOrientation = true
                                    context.findActivity()?.requestedOrientation =
                                        if (isLandscape) {
                                            ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                                        } else {
                                            ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                                        }
                            },
                        ) {
                            Box {
                                PlayerLabeledGlyph(
                                    PlayerGlyphKind.FULLSCREEN,
                                    if (isLandscape) "竖屏" else "全屏",
                                )
                            }
                        }
                    }
                    @Composable
                    fun SliderRow(modifier: Modifier = Modifier) {
                        // 305 进度条细一点，横屏更细；容器高保触摸面积
                        val trackH = if (isLandscape) 2.dp else 3.dp
                        val thumbW = if (isLandscape) 20.dp else 24.dp // 471 滑块收
                        val thumbH = if (isLandscape) 8.dp else 12.dp
                        if (!isTv) {
                            // 493 手机 Kyant GlassSlider:deferred
                            // 拖动只 onPreview(气泡显目标时间),松手
                            // 提交才 seek;不传 backdrop 分层光影。
                            // TV 走下方原 Material Slider+遥控步进。
                            val fraction = if (scrubbing) {
                                scrubValue
                            } else if (durationMs > 0) {
                                positionMs.toFloat() / durationMs
                            } else {
                                0f
                            }
                            Box(
                                modifier.height(
                                    if (isLandscape) 26.dp else 30.dp,
                                ), // 471 进度行36/30->30/26
                                contentAlignment = Alignment.Center,
                            ) {
                                GlassSlider(
                                    value = fraction.coerceIn(0f, 1f),
                                    onValueChange = { f ->
                                        if (durationMs > 0) {
                                            doSeek(
                                                (f * durationMs).toLong(),
                                            )
                                        }
                                        scrubbing = false; pokeChrome()
                                    },
                                    deferred = true,
                                    onPreview = { f ->
                                        scrubbing = true; scrubValue = f
                                    },
                                    onCancel = { scrubbing = false },
                                    modifier = Modifier.fillMaxWidth()
                                        .height(
                                            if (isLandscape) {
                                                26.dp
                                            } else {
                                                30.dp
                                            },
                                        ),
                                    style = lvGlassStyle(
                                        reflection =
                                            LvReflection.CRYSTAL,
                                        onDark = true,
                                    ),
                                )
                                // 缓冲段细线压在玻璃轨中心
                                val bufferedFraction =
                                    if (durationMs > 0) {
                                        (curBufferedMs().toFloat() /
                                            durationMs).coerceIn(0f, 1f)
                                    } else {
                                        0f
                                    }
                                Box(
                                    Modifier.align(Alignment.CenterStart)
                                        .fillMaxWidth(bufferedFraction)
                                        .height(trackH)
                                        .background(
                                            Color.White
                                                .copy(alpha = 0.45f),
                                            RoundedCornerShape(50),
                                        ),
                                )
                                // onPreview 气泡:拖动中拇指上方显
                                // 目标时间,松手才 seek
                                if (scrubbing && durationMs > 0) {
                                    BoxWithConstraints(
                                        Modifier.fillMaxWidth(),
                                    ) {
                                        GlassSurface(
                                            modifier = Modifier
                                                .align(
                                                    Alignment.CenterStart,
                                                )
                                                .offset(
                                                    x = ((maxWidth - 64.dp) *
                                                        fraction
                                                            .coerceIn(
                                                                0f, 1f,
                                                            )),
                                                    y = (-30).dp,
                                                )
                                                // 496 气泡单层：只留 GlassSurface
                                                // 一层玻璃底，去外套黑底
                                                ,
                                            style = lvGlassStyle(
                                                reflection = LvReflection.CRYSTAL,
                                                onDark = true,
                                                radiusDp = 50f,
                                            ),
                                        ) {
                                            Text(
                                                formatTime(
                                                    (scrubValue *
                                                        durationMs)
                                                        .toLong(),
                                                ),
                                                color = Color.White,
                                                fontSize = 11.sp,
                                                maxLines = 1,
                                                modifier = Modifier.padding(
                                                    horizontal = 10.dp,
                                                    vertical = 4.dp,
                                                ),
                                            )
                                        }
                                    }
                                }
                            }
                            return
                        }
                        Box(
                            modifier
                                .height(if (isTv) 24.dp else if (isLandscape) 26.dp else 30.dp) // 471 进度行36/30->30/26
                                .then(
                                    if (isTv) {
                                        Modifier.tvFocusHighlight(
                                            RoundedCornerShape(12.dp),
                                        )
                                    } else {
                                        Modifier
                                    }
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            // 轨道白 .22 / 缓冲白 .45 / 已播自绘白
                            Box(
                                Modifier.fillMaxWidth()
                                    .height(trackH)
                                    .background(
                                        Color.White.copy(alpha = 0.22f),
                                        RoundedCornerShape(50),
                                    )
                            )
                            val bufferedFraction = if (durationMs > 0) {
                                (curBufferedMs().toFloat() / durationMs)
                                    .coerceIn(0f, 1f)
                            } else 0f
                            Box(
                                Modifier.fillMaxWidth()
                                    .height(trackH),
                            ) {
                                Box(
                                    Modifier.fillMaxWidth(bufferedFraction)
                                        .height(trackH)
                                        .background(
                                            Color.White.copy(alpha = 0.45f),
                                            RoundedCornerShape(50),
                                        )
                                )
                            }
                            val fraction = if (scrubbing) {
                                scrubValue
                            } else if (durationMs > 0) {
                                positionMs.toFloat() / durationMs
                            } else 0f
                            // 305 已播段自绘细轨，M3 轨道全透明
                            // （默认轨道高盖不住/对不齐细轨道）
                            Box(
                                Modifier.fillMaxWidth()
                                    .height(trackH),
                            ) {
                                Box(
                                    Modifier
                                        .fillMaxWidth(
                                            fraction.coerceIn(0f, 1f)
                                        )
                                        .height(trackH)
                                        .background(
                                            Color.White,
                                            RoundedCornerShape(50),
                                        )
                                )
                            }
                            Slider(
                                value = if (scrubbing) {
                                    scrubValue
                                } else if (durationMs > 0) {
                                    positionMs.toFloat() / durationMs
                                } else 0f,
                                onValueChange = {
                                    // 355 拖拽不每帧 tick 全页
                                    scrubbing = true; scrubValue = it
                                },
                                onValueChangeFinished = {
                                    if (durationMs > 0) {
                                        doSeek((scrubValue * durationMs).toLong())
                                    }
                                    scrubbing = false; pokeChrome()
                                },
                                colors = SliderDefaults.colors(
                                    thumbColor = Color.Transparent,
                                    activeTrackColor = Color.Transparent, // 305 已播段自绘
                                    inactiveTrackColor = Color.Transparent,
                                ),
                                modifier = Modifier.fillMaxWidth()
                                    // TV 进度条获焦：左右自算步长
                                    // max(10s, 时长/100) 预览目标，
                                    // 确认提交、返回取消（根层处理）；
                                    // 上下放行移焦（失焦取消未提交）
                                    .onFocusChanged { state ->
                                        // 失焦只取消预览不提交：
                                        // 上下移焦离开进度条不该
                                        // 触发 seek。提交认松手
                                        // KeyUp/确认键（根层+此处
                                        // 都有），长按拉到的位置
                                        // 松手即提交，不靠失焦兜底
                                        if (!state.isFocused &&
                                            tvSliderScrubbing
                                        ) {
                                            tvClearScrub()
                                            gestureText = ""
                                        }
                                    }
                                    .onPreviewKeyEvent { event ->
                                        if (!isTv || durationMs <= 0) {
                                            return@onPreviewKeyEvent false
                                        }
                                        // 松手提交（根层已兜底，此处
                                        // 防根层未收到 KeyUp 时漏提交）
                                        if (event.type ==
                                            KeyEventType.KeyUp
                                        ) {
                                            val upCode = event.nativeKeyEvent
                                                .keyCode
                                            if (tvSliderScrubbing &&
                                                (upCode ==
                                                    KeyEvent.KEYCODE_DPAD_LEFT ||
                                                    upCode ==
                                                    KeyEvent.KEYCODE_DPAD_RIGHT)
                                            ) {
                                                tvCommitSeek(
                                                    (scrubValue * durationMs)
                                                        .toLong(),
                                                )
                                                return@onPreviewKeyEvent true
                                            }
                                            return@onPreviewKeyEvent false
                                        }
                                        if (event.type !=
                                            KeyEventType.KeyDown
                                        ) {
                                            return@onPreviewKeyEvent false
                                        }
                                        // 长按节流：repeat 约 20 次/秒，
                                        // 每 4 次步进一次防冲过头
                                        val repeatCount = event
                                            .nativeKeyEvent.repeatCount
                                        val stepMs = maxOf(
                                            10_000L,
                                            minOf(
                                                30_000L, durationMs / 200,
                                            ),
                                        )
                                        when (event.nativeKeyEvent.keyCode) {
                                            KeyEvent.KEYCODE_DPAD_LEFT,
                                            KeyEvent.KEYCODE_DPAD_RIGHT -> {
                                                if (repeatCount > 0 &&
                                                    repeatCount % 4 != 0
                                                ) {
                                                    return@onPreviewKeyEvent true
                                                }
                                                val dir = if (
                                                    event.nativeKeyEvent
                                                        .keyCode ==
                                                    KeyEvent.KEYCODE_DPAD_LEFT
                                                ) -1L else 1L
                                                val base = if (scrubbing) {
                                                    (scrubValue * durationMs)
                                                        .toLong()
                                                } else {
                                                    curPosMs()
                                                }
                                                val maxTarget =
                                                    if (durationMs > 4_000L) {
                                                        durationMs - 2_000L
                                                    } else {
                                                        durationMs
                                                    }
                                                val target = (base +
                                                    dir * stepMs).coerceIn(
                                                    0L, maxTarget,
                                                )
                                                scrubbing = true
                                                tvSliderScrubbing = true
                                                scrubValue =
                                                    target.toFloat() /
                                                        durationMs
                                                gestureText =
                                                    formatTime(target)
                                                pokeChrome()
                                                true
                                            }
                                            KeyEvent.KEYCODE_DPAD_CENTER,
                                            KeyEvent.KEYCODE_ENTER -> {
                                                // 长按确认不重复提交
                                                if (tvSliderScrubbing &&
                                                    repeatCount == 0
                                                ) {
                                                    tvCommitSeek(
                                                        (scrubValue *
                                                            durationMs)
                                                            .toLong(),
                                                    )
                                                    true
                                                } else {
                                                    tvSliderScrubbing
                                                }
                                            }
                                            else -> false
                                        }
                                    },
                            )
                            BoxWithConstraints(Modifier.fillMaxWidth()) {
                                // 492 拖动预览气泡(手机):拖动中在拇指
                                // 上方显目标时间,松手才 seek(延迟提交)
                                if (scrubbing && !isTv && durationMs > 0) {
                                    Box(
                                        Modifier.align(Alignment.CenterStart)
                                            .offset(
                                                x = ((maxWidth - 64.dp) *
                                                    fraction.coerceIn(0f, 1f)),
                                                y = (-30).dp,
                                            )
                                            .glassSurface(
                                                RoundedCornerShape(50),
                                                elevation = 2.dp,
                                                specular = true, solid = true,
                                                reflection =
                                                    LvReflection.CRYSTAL,
                                            )
                                            .padding(
                                                horizontal = 10.dp,
                                                vertical = 4.dp,
                                            ),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Text(
                                            formatTime(
                                                (scrubValue * durationMs)
                                                    .toLong(),
                                            ),
                                            color = Color.White,
                                            fontSize = 11.sp, maxLines = 1,
                                        )
                                    }
                                }
                                Box(
                                    Modifier.align(Alignment.CenterStart)
                                        .offset(x = (maxWidth - thumbW) * fraction.coerceIn(0f, 1f))
                                        .size(width = thumbW, height = thumbH)
                                        // 492 玻璃拇指:实心白+crystal
                                        // 高光环,拖动弹簧放大(Kyant press)
                                        .graphicsLayer {
                                            val sc = if (scrubbing && !isTv) {
                                                1.25f
                                            } else {
                                                1f
                                            }
                                            scaleX = sc; scaleY = sc
                                        }
                                        .background(Color.White, RoundedCornerShape(50))
                                        .border(
                                            1.dp,
                                            Color.White.copy(alpha = 0.85f),
                                            RoundedCornerShape(50),
                                        )
                                )
                            }
                        }
                    }
                    @Composable
                    fun TimeSliderRow() {
                        // 467 下排：当前时间 + 进度条 + 总时长（参考图/iOS）
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                formatTime(
                                    if (scrubbing) (scrubValue * durationMs).toLong()
                                    else positionMs
                                ),
                                color = Color.White.copy(alpha = 0.9f),
                                fontSize = 10.sp, maxLines = 1, softWrap = false, // 471 时间11->10
                            )
                            SliderRow(Modifier.weight(1f).padding(horizontal = 6.dp))
                            Text(
                                formatTime(durationMs),
                                color = Color.White.copy(alpha = 0.9f),
                                fontSize = 10.sp, maxLines = 1, softWrap = false,
                            )
                        }
                    }
                    // 468 底栏统一口径（竖屏/横屏同序，对齐参考图）：
                    // 选集左，上一集/暂停/下一集中（暂停居中），
                    // 倍速/画质/全屏/小窗右；下排时间在进度条两端。
                    // 横屏原比例/设置钮撤下底栏（设置在顶右胶囊，
                    // 比例在设置面板），不再两处重复。
                    @Composable
                    fun BottomControlRow() {
                        val btnW = if (isLandscape) 46.dp else 36.dp // 472 竖屏钮40->36，省出间距匀分
                        Row(
                            Modifier.fillMaxWidth()
                                .height(if (isTv) 42.dp else 42.dp), // 471 控制行48->42
                            verticalAlignment = Alignment.CenterVertically,
                            // 472 竖屏底排间距匀分（SpaceBetween），
                            // 不再靠两处 weight 弹性缝被挤到零致字粘；
                            // 横屏/TV 保持原三组布局
                            horizontalArrangement = if (!isTv && !isLandscape) {
                                Arrangement.SpaceBetween
                            } else {
                                Arrangement.Start
                            },
                        ) {
                            PlayerControlButton(
                                modifier = Modifier
                                    .size(
                                        width = if (isLandscape) btnW else 44.dp,
                                        height = 40.dp,
                                    ) // 472 选集保40不挤字
                                    .focusRequester(tvEpisodesFocusRequester),
                                onClick = {
                                    pokeChrome()
                                    tvPanelReturnTarget = "episodes"
                                    showEpisodes = true
                                },
                            ) {
                                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                    LvIconView(LvIcon.GRID, size = 16.dp, tint = Color.White)
                                    Text(
                                        "选集·${chapter?.episodeLabel?.ifBlank { "${chapterIndex + 1}" } ?: (chapterIndex + 1)}",
                                        color = Color.White, fontSize = 9.sp,
                                        lineHeight = 10.sp, maxLines = 1, softWrap = false,
                                    )
                                }
                            }
                            if (isTv || isLandscape) Spacer(Modifier.weight(1f))
                            listOf(
                                "上一集",
                                if (intentPlaying) "暂停" else "播放",
                                "下一集",
                            ).forEachIndexed { idx, label ->
                                PlayerControlButton(
                                    modifier = Modifier
                                        .size(width = btnW, height = 42.dp)
                                        .then(
                                            if (idx == 1) {
                                                Modifier.focusRequester(
                                                    tvControlFocusRequester,
                                                )
                                            } else {
                                                Modifier
                                            }
                                        ),
                                    onClick = {
                                            pokeChrome()
                                            when (idx) {
                                                0 -> if (chapterIndex > 0) {
                                                    switchChapter(chapterIndex - 1)
                                                } else {
                                                    gestureText = "已经是第一集"
                                                }
                                                1 -> doToggle()
                                                else -> if (
                                                    chapterIndex <
                                                    request.chapters.lastIndex
                                                ) {
                                                    switchChapter(chapterIndex + 1)
                                                } else {
                                                    gestureText = "已经是最后一集"
                                                }
                                            }
                                    },
                                ) {
                                    Column(
                                        horizontalAlignment =
                                            Alignment.CenterHorizontally,
                                    ) {
                                        LvIconView(
                                            when (idx) {
                                                0 -> LvIcon.CHEVRON_LEFT
                                                1 -> if (intentPlaying) {
                                                    LvIcon.PAUSE
                                                } else {
                                                    LvIcon.PLAY
                                                }
                                                else -> LvIcon.CHEVRON_RIGHT
                                            },
                                            size = 16.dp, tint = Color.White,
                                        )
                                        Text(
                                            label, color = Color.White,
                                            fontSize = 9.sp, lineHeight = 10.sp,
                                        )
                                    }
                                }
                            }
                            if (isTv || isLandscape) Spacer(Modifier.weight(1f))
                            SpeedButton()
                            PlayerControlButton(
                                modifier = Modifier
                                    .size(width = 44.dp, height = 40.dp)
                                    .focusRequester(tvQualityFocusRequester),
                                onClick = {
                                    pokeChrome()
                                    if (variant == null) {
                                        gestureText = "画质加载中"
                                    } else {
                                        tvPanelReturnTarget = "quality"
                                        showQualityPanel = true
                                    }
                                },
                            ) {
                                Column(
                                    horizontalAlignment =
                                        Alignment.CenterHorizontally,
                                ) {
                                    // 521 底栏钮与面板选中线
                                    // 同函数：实际档纠正标签
                                    Text(
                                        variant?.let {
                                            qualityLabelOf(it)
                                        } ?: "自动",
                                        color = Color.White, fontSize = 13.sp, // 471 画质14->13
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 1, softWrap = false,
                                        lineHeight = 15.sp,
                                    )
                                    Text(
                                        "画质", color = Color.White,
                                        fontSize = 9.sp, lineHeight = 10.sp,
                                    )
                                }
                            }
                            FullscreenButton()
                            if (!isTv) {
                                PlayerControlButton(
                                    modifier = Modifier.size(width = if (isLandscape) 40.dp else 36.dp, height = 42.dp), // 472 竖屏小窗钮36给间距
                                    onClick = {
                                        pokeChrome()
                                        val pipOk = runCatching {
                                            context.findActivity()
                                                ?.enterPictureInPictureMode(
                                                    buildPipParams(),
                                                ) == true
                                        }.getOrDefault(false)
                                        if (!pipOk) {
                                            gestureText = "小窗暂不可用"
                                        }
                                    },
                                ) {
                                    PlayerLabeledGlyph(
                                        PlayerGlyphKind.PIP, "小窗",
                                    )
                                }
                            }
                        }
                    }
                    BottomControlRow()
                    TimeSliderRow()
                }
            }
        }
        // 275 拖拽/结算期 chrome 禁用：透明层吃掉点按（已在
        // 进行的拖拽指针归手势层，新层不抢），控件状态保留
        if (episodeDragging || episodeSettling) {
            Box(
                Modifier.fillMaxSize().pointerInput(Unit) {
                    detectTapGestures(onTap = {})
                }
            )
        }
        // ===== 305 快捷小弹窗：点画质只弹画质、点倍速只弹倍速
        if (showSpeedPanel || showQualityPanel) {
            Box(
                Modifier.fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.35f))
                    .focusProperties { canFocus = false }
                    .clickable {
                        showSpeedPanel = false; showQualityPanel = false
                    }
            )
            Column(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .padding(
                        start = 12.dp + sideStart, end = 12.dp + sideEnd,
                        bottom = safeBottom + chromeHeight + 12.dp,
                    )
                    .glassSurface(
                        RoundedCornerShape(24.dp),
                        elevation = 2.dp, specular = true, solid = true, reflection = LvReflection.CRYSTAL, // 492 播放器 crystal 实心
                    )
                    .background(
                        Color(0xFF14161A).copy(alpha = 0.72f), // 307 微信胶囊半透面板
                        RoundedCornerShape(24.dp),
                    )
                    .border(
                        1.dp, Color.White.copy(alpha = 0.16f),
                        RoundedCornerShape(24.dp),
                    )
                    // 521 手机画质弹窗限高+滚动（共用
                    // 多源多线全显不撑出屏）；倍速/TV 原样
                    .then(
                        if (!isTv && showQualityPanel) {
                            Modifier.heightIn(
                                max = if (isLandscape) {
                                    300.dp
                                } else {
                                    520.dp
                                },
                            ).verticalScroll(
                                rememberScrollState(),
                            )
                        } else {
                            Modifier
                        },
                    )
                    .padding(horizontal = 14.dp, vertical = 12.dp),
            ) {
                CompositionLocalProvider(LocalContentColor provides Color.White) {
                Text(
                    if (showSpeedPanel) "倍速" else "画质",
                    fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    color = Color.White,
                )
                Spacer(Modifier.height(10.dp))
                // 525 手机画质当前源秒显+共用后台补，
                // 只显画质；TV/倍速走 FlowRow 同口径
                if (!isTv && showQualityPanel &&
                    variant != null
                ) {
                    SharedQualityGroups(closeAfterPick = true)
                } else FlowRow(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (showSpeedPanel) {
                        listOf(0.5f, 0.75f, 1f, 1.1f, 1.25f, 1.5f, 2f, 3f)
                            .forEach { sp ->
                                PlayerSettingsChip(
                                    "${sp}x", selected = speed == sp,
                                    modifier = if (speed == sp ||
                                        (sp == 1f && speed !in listOf(
                                            0.5f, 0.75f, 1f, 1.1f,
                                            1.25f, 1.5f, 2f, 3f,
                                        ))
                                    ) {
                                        Modifier.tvInitialFocus(showSpeedPanel)
                                    } else {
                                        Modifier
                                    },
                                ) {
                                    speed = sp; onSpeedChange(sp)
                                    showSpeedPanel = false
                                }
                            }
                    } else if (variant != null) {
                        if (request.chapterVariants.isEmpty() &&
                            request.variants.size > 1 &&
                            request.variantsChapterIndex == chapterIndex
                        ) {
                            // 525 TV 选项同样只显画质：
                            // 同档多线折叠一颗，点选轮换
                            // 线不显线路名，档位高到低
                            val groups = request.variants
                                .withIndex()
                                .groupBy {
                                    qualityOnlyLabelOf(it.value)
                                }
                                .entries
                                .sortedByDescending {
                                    qualityTierOf(
                                        it.value.first()
                                            .value.quality,
                                    )
                                }
                            groups.forEach { (label, group) ->
                                val selectedLabel =
                                    qualityOnlyLabelOf(variant)
                                PlayerSettingsChip(
                                    label,
                                    selected =
                                        label == selectedLabel,
                                    modifier = if (
                                        label == selectedLabel ||
                                        (group ===
                                            groups.first().value &&
                                            groups.none {
                                                it.key ==
                                                    selectedLabel
                                            })
                                    ) {
                                        Modifier.tvInitialFocus(
                                            showQualityPanel,
                                        )
                                    } else {
                                        Modifier
                                    },
                                ) {
                                    val cur = group.indexOfFirst {
                                        it.index == variantIndex
                                    }
                                    val pick = if (cur >= 0) {
                                        group[(cur + 1) % group.size]
                                    } else {
                                        group.first()
                                    }
                                    pendingStartMs = curPosMs()
                                    overrideVariant = null
                                    overrideChapter = -1
                                    userPickedQuality = true
                                    autoQualityCap = 0
                                    if (pick.value.quality > 0) {
                                        preferredQuality =
                                            pick.value.quality
                                    }
                                    intentPlaying = true
                                    variantIndex = pick.index
                                    loadTick++
                                    // 同档多线路连点轮换，不关弹窗
                                    if (group.size <= 1) {
                                        showQualityPanel = false
                                    }
                                }
                            }
                        } else {
                            PlayerSettingsChip(
                                qualityLabelOf(variant),
                                selected = true,
                                modifier = Modifier.tvInitialFocus(
                                    showQualityPanel,
                                ),
                            ) { showQualityPanel = false }
                        }
                    }
                }
                }
            }
        }
        // ===== 齿轮设置面板：286 深色实体液态玻璃（近不透明
        // 深底+高光边+描边），不再透白大板；锚底部控件上方
        if (showSettings) {
            Box(
                Modifier.fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.35f))
                    .focusProperties { canFocus = false }
                    .clickable { showSettings = false }
            )
            Column(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .padding(
                        start = 12.dp + sideStart, end = 12.dp + sideEnd,
                        bottom = safeBottom + chromeHeight + 12.dp,
                    )
                    .heightIn(max = if (isLandscape) 300.dp else 440.dp)
                    .glassSurface(
                        RoundedCornerShape(24.dp),
                        elevation = 2.dp, specular = true, solid = true, reflection = LvReflection.CRYSTAL, // 492 播放器 crystal 实心
                    )
                    .background(
                        Color(0xFF14161A).copy(alpha = 0.72f), // 307 微信胶囊半透面板
                        RoundedCornerShape(24.dp),
                    )
                    .border(
                        1.dp, Color.White.copy(alpha = 0.16f),
                        RoundedCornerShape(24.dp),
                    )
                    .verticalScroll(rememberScrollState())
                    .padding(bottom = 12.dp),
            ) {
                CompositionLocalProvider(LocalContentColor provides Color.White) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(start = 14.dp, end = 4.dp, top = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "播放设置", fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = Color.White,
                        modifier = Modifier.weight(1f),
                    )
                    Box(
                        Modifier.size(44.dp).tvFocusHighlight(RoundedCornerShape(50)).clickable { showSettings = false },
                        contentAlignment = Alignment.Center,
                    ) {
                        LvIconView(
                            LvIcon.CLOSE, size = 16.dp,
                            tint = Color.White,
                        )
                    }
                }
                // 286 FlowRow 全显不横滑截断，紧凑胶囊中性色
                FlowRow(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    PlayerActionChip(
                        if (isFavorite) LvIcon.STAR_FILL else LvIcon.STAR,
                        if (isFavorite) "已收藏" else "收藏",
                        selected = isFavorite,
                        modifier = Modifier.tvInitialFocus(showSettings),
                    ) { onToggleFavorite() }
                    // TV 下载已删，下载本集只手机
                    if (!isTv) PlayerActionChip(LvIcon.DOWNLOAD, "下载本集") {
                        onDownloadChapter(chapterIndex)
                    }
                    PlayerSettingsChip(
                        if (muted) "恢复声音" else "静音",
                        selected = muted,
                    ) { muted = !muted; applyMuted(muted) }
                    // 弹幕开关（本地覆盖仿 audioModeOverride，
                    // TV 遥控可达；不改全局弹幕设置）
                    PlayerSettingsChip(
                        if (effectiveDanmaku) "弹幕开" else "弹幕关",
                        selected = effectiveDanmaku,
                    ) { danmakuOverride = !effectiveDanmaku }
                    PlayerSettingsChip("后退10秒") { doSeekBy(-10_000) }
                    PlayerSettingsChip("前进10秒") { doSeekBy(10_000) }
                    PlayerActionChip(LvIcon.GRID, "选集") {
                        tvPanelReturnTarget = "episodes"
                        showSettings = false; showEpisodes = true
                    }
                }
        // 286 倍速/画质/比例：左标签 + FlowRow 全显，
        // 不再横滑（画质行左右截断、选中项定位把左侧滚没）
        Row(
            Modifier.fillMaxWidth().padding(start = 14.dp, top = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                "倍速", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                color = Color.White,
                modifier = Modifier.size(width = 40.dp, height = 20.dp),
            )
            FlowRow(
                Modifier.weight(1f).padding(end = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                listOf(0.5f, 0.75f, 1f, 1.1f, 1.25f, 1.5f, 2f, 3f).forEach { sp ->
                    PlayerSettingsChip("${sp}x", selected = speed == sp) {
                        speed = sp; onSpeedChange(sp)
                    }
                }
            }
        }
        // 画质（常显；525 只显画质，同档多线折叠
        // 一颗，手机当前源秒显+共用后台补）
        if (variant != null) {
          if (!isTv) {
            Column(
                Modifier.fillMaxWidth()
                    .padding(start = 14.dp, end = 14.dp, top = 6.dp),
            ) {
                Text(
                    "画质", fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White,
                )
                Spacer(Modifier.height(8.dp))
                SharedQualityGroups(closeAfterPick = false)
            }
          } else Row(
                Modifier.fillMaxWidth().padding(start = 14.dp, top = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "画质", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                    color = Color.White,
                    modifier = Modifier.size(width = 40.dp, height = 20.dp),
                )
                FlowRow(
                    Modifier.weight(1f).padding(end = 14.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (request.chapterVariants.isEmpty() &&
                        request.variants.size > 1 &&
                        request.variantsChapterIndex == chapterIndex
                    ) {
                        // 525 只显画质：同档多线折叠
                        // 一颗，已选该档再点轮换下一条
                        // 线（不显线路名），档位高到低
                        val groups = request.variants
                            .withIndex()
                            .groupBy {
                                qualityOnlyLabelOf(it.value)
                            }
                            .entries
                            .sortedByDescending {
                                qualityTierOf(
                                    it.value.first().value.quality,
                                )
                            }
                        groups.forEach { (label, group) ->
                            PlayerSettingsChip(
                                label,
                                selected = label ==
                                    qualityOnlyLabelOf(variant),
                            ) {
                                val cur = group.indexOfFirst {
                                    it.index == variantIndex
                                }
                                val pick = if (cur >= 0) {
                                    group[(cur + 1) % group.size]
                                } else {
                                    group.first()
                                }
                                pendingStartMs = curPosMs()
                                overrideVariant = null; overrideChapter = -1
                                userPickedQuality = true
                                autoQualityCap = 0
                                if (pick.value.quality > 0) {
                                    preferredQuality =
                                        pick.value.quality
                                }
                                intentPlaying = true
                                variantIndex = pick.index
                                loadTick++
                            }
                        }
                    } else {
                        PlayerSettingsChip(
                            qualityLabelOf(variant),
                            selected = true,
                        ) {}
                    }
                }
            }
        }
        // 画面比例 8 档
        Row(
            Modifier.fillMaxWidth().padding(start = 14.dp, top = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                "比例", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                color = Color.White,
                modifier = Modifier.size(width = 40.dp, height = 20.dp),
            )
            FlowRow(
                Modifier.weight(1f).padding(end = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                ASPECT_OPTIONS.forEachIndexed { i, option ->
                    PlayerSettingsChip(option.label, selected = i == aspectIndex) {
                        aspectIndex = i
                        gestureText = "画面比例 ${option.label}"
                    }
                }
            }
        }
        // 画面调节（对齐 iOS sheet 顺序：画面比例后）
        Text(
            "画面调节", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
            color = Color.White,
            modifier = Modifier.padding(start = 14.dp, top = 10.dp),
        )
        Column(Modifier.padding(horizontal = 14.dp)) {
            listOf(
                Triple("亮度", eqBrightness) { v: Int -> eqBrightness = v },
                Triple("对比度", eqContrast) { v: Int -> eqContrast = v },
                Triple("饱和度", eqSaturation) { v: Int -> eqSaturation = v },
            ).forEach { (label, value, setValue) ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(label, fontSize = 13.sp, maxLines = 1, softWrap = false, modifier = Modifier.size(width = 44.dp, height = 20.dp))
                    if (!isTv) {
                        // 493 Kyant玻璃滑杆(crystal,压视频面板上,
                        // 不传 backdrop 分层光影)
                        GlassSlider(
                            value = value.toFloat(),
                            onValueChange = { setValue(it.toInt()) },
                            valueRange = -100f..100f,
                            modifier = Modifier.weight(1f).height(40.dp),
                            style = lvGlassStyle(
                                reflection =
                                    LvReflection.CRYSTAL,
                                onDark = true,
                            ),
                        )
                    } else Slider(
                        value = value.toFloat(),
                        onValueChange = { setValue(it.toInt()) },
                        valueRange = -100f..100f,
                        colors = SliderDefaults.colors(
                            thumbColor = Color.White,
                            activeTrackColor = Color.Transparent, // 305 已播段自绘
                            inactiveTrackColor = Color.White.copy(alpha = 0.25f),
                        ),
                        modifier = Modifier.weight(1f).height(40.dp)
                            .tvFocusHighlight(RoundedCornerShape(12.dp))
                            // TV EQ 获焦左右步长 5，上下放行移焦
                            .onPreviewKeyEvent { event ->
                                if (!isTv ||
                                    event.type != KeyEventType.KeyDown
                                ) {
                                    return@onPreviewKeyEvent false
                                }
                                when (event.nativeKeyEvent.keyCode) {
                                    KeyEvent.KEYCODE_DPAD_LEFT -> {
                                        setValue((value - 5).coerceIn(-100, 100))
                                        true
                                    }
                                    KeyEvent.KEYCODE_DPAD_RIGHT -> {
                                        setValue((value + 5).coerceIn(-100, 100))
                                        true
                                    }
                                    else -> false
                                }
                            },
                    )
                    Text(
                        "$value", fontSize = 13.sp, maxLines = 1, softWrap = false,
                        modifier = Modifier.size(width = 36.dp, height = 20.dp)
                            .padding(start = 4.dp),
                    )
                }
            }
        }
        if (eqBrightness != 0 || eqContrast != 0 || eqSaturation != 0) {
            FlowRow(
                Modifier.padding(horizontal = 14.dp, vertical = 2.dp),
            ) {
                PlayerSettingsChip("画面调节重置", selected = false) {
                    eqBrightness = 0; eqContrast = 0; eqSaturation = 0
                    gestureText = "画面调节已重置"
                }
            }
        }
        // A-B 循环
        Text(
            "A-B 循环", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
            color = Color.White,
            modifier = Modifier.padding(start = 14.dp, top = 6.dp),
        )
            FlowRow(
            Modifier.fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            PlayerSettingsChip(
                abAMs?.let { "A ${formatTime(it)}" } ?: "设 A 点",
                selected = abAMs != null,
            ) {
                abAMs = curPosMs()
                if (abBMs != null && abBMs!! <= abAMs!!) abBMs = null
                gestureText = "A 点 ${formatTime(abAMs!!)}"
            }
            PlayerSettingsChip(
                abBMs?.let { "B ${formatTime(it)}" } ?: "设 B 点",
                selected = abBMs != null,
            ) {
                val a = abAMs
                when {
                    a == null -> gestureText = "先设 A 点"
                    curPosMs() <= a -> gestureText = "B 点须在 A 点之后"
                    else -> {
                        abBMs = curPosMs()
                        gestureText = "A-B 循环 ${formatTime(a)} - ${formatTime(abBMs!!)}"
                    }
                }
            }
            if (abAMs != null || abBMs != null) {
                PlayerSettingsChip("清除", selected = false) {
                    abAMs = null; abBMs = null
                    gestureText = "A-B 循环已清除"
                }
            }
        }
        // 截图（PixelCopy 纯视频帧，PNG 存应用文件 screenshots/，对齐 iOS）
        // TV 存应用私有目录用户拿不到，隐藏不摆无效控件
        if (!isTv) FlowRow(
            Modifier.padding(horizontal = 14.dp, vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            OutlinedButton(modifier = Modifier.height(36.dp).tvFocusHighlight(RoundedCornerShape(50)), colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), onClick = {
                val surfaceView = mpvSurfaceView
                    ?: playerViewRef?.videoSurfaceView
                        as? android.view.SurfaceView
                if (surfaceView == null || surfaceView.width <= 0) {
                    Toast.makeText(context, "截图失败", Toast.LENGTH_SHORT).show()
                    return@OutlinedButton
                }
                val bitmap = Bitmap.createBitmap(
                    surfaceView.width, surfaceView.height, Bitmap.Config.ARGB_8888,
                )
                PixelCopy.request(
                    surfaceView, bitmap,
                    { result ->
                        if (result != PixelCopy.SUCCESS) {
                            Toast.makeText(context, "截图失败", Toast.LENGTH_SHORT).show()
                            return@request
                        }
                        scope.launch(kotlinx.coroutines.Dispatchers.IO) {
                            val saved = runCatching {
                                // 按视频比例裁掉黑边
                                val cropped = if (videoAspect > 0f) {
                                    val viewRatio =
                                        bitmap.width.toFloat() / bitmap.height
                                    when {
                                        viewRatio > videoAspect -> {
                                            val w = (bitmap.height * videoAspect).toInt()
                                            Bitmap.createBitmap(
                                                bitmap, (bitmap.width - w) / 2, 0,
                                                w, bitmap.height,
                                            )
                                        }
                                        viewRatio < videoAspect -> {
                                            val h = (bitmap.width / videoAspect).toInt()
                                            Bitmap.createBitmap(
                                                bitmap, 0, (bitmap.height - h) / 2,
                                                bitmap.width, h,
                                            )
                                        }
                                        else -> bitmap
                                    }
                                } else {
                                    bitmap
                                }
                                val dir = File(context.filesDir, "screenshots")
                                dir.mkdirs()
                                val file = File(
                                    dir,
                                    "shot-${System.currentTimeMillis() / 1000}.png",
                                )
                                FileOutputStream(file).use { out ->
                                    cropped.compress(Bitmap.CompressFormat.PNG, 100, out)
                                }
                                file.absolutePath
                            }.getOrNull()
                            scope.launch(kotlinx.coroutines.Dispatchers.Main) {
                                Toast.makeText(
                                    context,
                                    if (saved != null) "已保存：$saved" else "截图失败",
                                    Toast.LENGTH_LONG,
                                ).show()
                            }
                        }
                    },
                    Handler(Looper.getMainLooper()),
                )
            }) { Text("截图") }
            Text(
                "保存当前帧到应用文件", fontSize = 12.sp,
                color = Color.White.copy(alpha = 0.62f),
                modifier = Modifier.padding(top = 10.dp),
            )
        }
        // 更多：横屏/小窗/锁定/定时
        FlowRow(
            Modifier.fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            // TV 恒横屏且不进小窗：横/竖屏/小窗钮 TV 隐藏
            if (!isTv) {
            // 475 横屏恒可手动选，比例误判不锁死
            OutlinedButton(modifier = Modifier.height(36.dp).tvFocusHighlight(RoundedCornerShape(50)), colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), enabled = !isTv, onClick = {
                manualOrientation = true
                context.findActivity()?.requestedOrientation =
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            }) { Text("横屏") }
            OutlinedButton(modifier = Modifier.height(36.dp).tvFocusHighlight(RoundedCornerShape(50)), colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), enabled = !isTv, onClick = {
                manualOrientation = true
                context.findActivity()?.requestedOrientation =
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
            }) { Text("竖屏") }
            OutlinedButton(modifier = Modifier.height(36.dp).tvFocusHighlight(RoundedCornerShape(50)), colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), onClick = {
                    buildPipParams().let { params ->
                        context.findActivity()?.let { runCatching { it.enterPictureInPictureMode(params) } }
                    }
                }) { Text("小窗") }
            }
            if (!isTv) OutlinedButton(modifier = Modifier.height(36.dp).tvFocusHighlight(RoundedCornerShape(50)), colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), onClick = { locked = true; showSettings = false }) { Text("锁定") }
            // 514 老板键从我的页「更多」移来播放页：暂停并退后台快速隐藏
            if (!isTv) OutlinedButton(modifier = Modifier.height(36.dp).tvFocusHighlight(RoundedCornerShape(50)), colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), onClick = { doPause(); showSettings = false; context.findActivity()?.moveTaskToBack(true) }) { Text("老板键") }
            // TV 投屏/音频模式已删（电视本身就是大屏，
            // 音频息屏听在电视无意义），只手机保留
            if (!isTv) OutlinedButton(
                modifier = Modifier.height(36.dp)
                    .focusRequester(tvCastFocusRequester)
                    .tvFocusHighlight(RoundedCornerShape(50)),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), onClick = { showCast = !showCast },
                enabled = variant != null,
            ) { Text("投屏") }
            if (!isTv) OutlinedButton(modifier = Modifier.height(36.dp).tvFocusHighlight(RoundedCornerShape(50)), colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), onClick = {
                audioModeOverride = !audioOnly
                gestureText = if (!audioOnly) {
                    "音频模式 · 可息屏后台听"
                } else {
                    "视频模式"
                }
            }) { Text(if (audioOnly) "视频模式" else "音频模式") }
            if (!isTv) OutlinedButton(
                modifier = Modifier.height(36.dp).tvFocusHighlight(RoundedCornerShape(50)),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White), border = BorderStroke(1.dp, Color.White.copy(alpha = 0.35f)), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp), // libmpv 引擎随页释放、不进迷你窗（系统小窗 PiP 可用）；TV 隐藏迷你窗
                enabled = mpvEngine == null,
                onClick = {
                // 应用内迷你窗（4.29）：不释放播放器，登记状态后退页，
                // MainActivity 在其他页渲染小窗（PiP 是系统小窗，另一个）
                onMiniPlayer(
                    MiniPlayerState(
                        drama = request.drama,
                        chapterIndex = chapterIndex,
                        chapterTitle = chapter?.title ?: "",
                        positionMs = curPosMs(),
                        durationMs = durationMs,
                        playing = playing,
                    )
                )
                onBack()
            }) { Text("迷你窗") }
        }
        // 投屏面板（4.27 DLNA；带头流经回环代理局域网地址转发）
        if (!isTv && showCast && variant != null) {
            CastSheet(
                variantUrl = variant.url,
                headers = variant.headers,
                title = request.drama.title,
                sourceId = request.drama.source.ifEmpty { null },
                startPositionMs = curPosMs(),
                onDismiss = { showCast = false },
                onCastingStarted = { deviceName ->
                    doPause()
                    noticeText = "已投到「$deviceName」，本机暂停"
                },
            )
        }
        Text(
            "定时停止", fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(start = 14.dp, top = 6.dp),
        )
        FlowRow(
            Modifier.fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            PlayerSettingsChip("播完本集", selected = sleepEndEpisode) {
                sleepEndEpisode = !sleepEndEpisode
                if (sleepEndEpisode) sleepMinutes = 0
            }
            listOf(0, 15, 30, 60, 90).forEach { minutes ->
                PlayerSettingsChip(
                    if (minutes == 0) "关闭" else "$minutes 分钟",
                    selected = !sleepEndEpisode && sleepMinutes == minutes,
                ) { sleepMinutes = minutes; sleepEndEpisode = false }
            }
        }
        // 305 字幕/音轨面板已删
        // 276 设置内不再重复铺全部选集格（选集钮开专用面板），省屏
        if (request.drama.desc.isNotBlank()) {
            Text(
                request.drama.desc, fontSize = 12.sp, maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                color = Color.White.copy(alpha = 0.62f),
                modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp),
            )
        }
        Spacer(Modifier.height(8.dp))
                }
            }
        }
        // ===== 461 定时面板（顶栏直达，对齐 iOS 定时菜单）=====
        if (showSleepPanel) {
            Box(
                Modifier.fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.35f))
                    .clickable { showSleepPanel = false }
            )
            Column(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .padding(start = 12.dp + sideStart, end = 12.dp + sideEnd, bottom = safeBottom + chromeHeight + 12.dp)
                    .glassSurface(RoundedCornerShape(24.dp), elevation = 2.dp, specular = true, solid = true, reflection = LvReflection.CRYSTAL) // 492 播放器 crystal 实心
                    .background(Color(0xFF14161A).copy(alpha = 0.72f), RoundedCornerShape(24.dp))
                    .border(1.dp, Color.White.copy(alpha = 0.16f), RoundedCornerShape(24.dp))
                    .padding(horizontal = 14.dp, vertical = 12.dp),
            ) {
                Text("定时停止", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
                Spacer(Modifier.height(10.dp))
                FlowRow(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    PlayerSettingsChip("播完本集", selected = sleepEndEpisode) {
                        sleepEndEpisode = !sleepEndEpisode
                        if (sleepEndEpisode) sleepMinutes = 0
                        showSleepPanel = false
                        gestureText = if (sleepEndEpisode) "定时：播完本集停止" else "定时已关闭"
                    }
                    listOf(0, 15, 30, 60, 90).forEach { minutes ->
                        PlayerSettingsChip(
                            if (minutes == 0) "关闭" else "$minutes 分钟",
                            selected = !sleepEndEpisode && sleepMinutes == minutes,
                        ) {
                            sleepMinutes = minutes; sleepEndEpisode = false
                            showSleepPanel = false
                            gestureText = if (minutes == 0) "定时已关闭" else "定时：$minutes 分钟后停止"
                        }
                    }
                }
            }
        }
        // ===== 选集面板：286 深色实体玻璃，竖屏 6 列矮格
        // （横屏 10 列），当前集白底黑字中性色非绿，打开定位当前集
        if (showEpisodes) {
            Box(
                Modifier.fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.35f))
                    .focusProperties { canFocus = false }
                    .clickable { showEpisodes = false }
            )
            Column(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .padding(
                        start = 12.dp + sideStart, end = 12.dp + sideEnd,
                        bottom = safeBottom + chromeHeight + 12.dp,
                    )
                    .heightIn(max = if (isLandscape) 300.dp else 440.dp)
                    .glassSurface(
                        RoundedCornerShape(24.dp),
                        elevation = 2.dp, specular = true, solid = true, reflection = LvReflection.CRYSTAL, // 492 播放器 crystal 实心
                    )
                    .background(
                        Color(0xFF14161A).copy(alpha = 0.72f), // 307 微信胶囊半透面板
                        RoundedCornerShape(24.dp),
                    )
                    .border(
                        1.dp, Color.White.copy(alpha = 0.16f),
                        RoundedCornerShape(24.dp),
                    )
                    .padding(bottom = 12.dp),
            ) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(start = 16.dp, end = 4.dp, top = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "选集（${request.chapters.size}集）· 当前第 " +
                            "${chapter?.episodeLabel?.ifBlank { "${chapterIndex + 1}" } ?: (chapterIndex + 1)} 集",
                        fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                        color = Color.White, maxLines = 1, softWrap = false,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Box(
                        Modifier.size(44.dp)
                            // 选集为空/当前集不在列表时没有当前集
                            // 初始焦点，落关闭钮防整面板无焦点
                            .then(
                                if (request.chapters.isEmpty() ||
                                    chapterIndex !in
                                    request.chapters.indices
                                ) {
                                    Modifier.tvInitialFocus(showEpisodes)
                                } else {
                                    Modifier
                                }
                            )
                            .tvFocusHighlight(RoundedCornerShape(50))
                            .clickable { showEpisodes = false },
                        contentAlignment = Alignment.Center,
                    ) {
                        LvIconView(
                            LvIcon.CLOSE, size = 16.dp,
                            tint = Color.White,
                        )
                    }
                }
                val episodeColumns = if (isLandscape) 10 else 6
                val episodeGridState = rememberLazyGridState()
                // 定位当前集：当前行上方留两行上下文，不贴顶
                LaunchedEffect(showEpisodes, chapterIndex, episodeColumns) {
                    if (showEpisodes && request.chapters.isNotEmpty()) {
                        episodeGridState.scrollToItem(
                            (chapterIndex - episodeColumns * 2)
                                .coerceIn(0, request.chapters.lastIndex),
                        )
                    }
                }
                LazyVerticalGrid(
                    columns = GridCells.Fixed(episodeColumns),
                    state = episodeGridState,
                    modifier = Modifier.weight(1f, fill = false),
                    contentPadding = PaddingValues(
                        start = 14.dp, end = 14.dp, top = 4.dp, bottom = 2.dp,
                    ),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    itemsIndexed(request.chapters, key = { i, _ -> i }) { i, ch ->
                        val current = i == chapterIndex
                        Box(
                            Modifier.fillMaxWidth().height(40.dp)
                                .then(
                                    if (current) {
                                        Modifier.tvInitialFocus(chapterIndex)
                                    } else {
                                        Modifier
                                    }
                                )
                                .tvFocusHighlight(
                                    RoundedCornerShape(10.dp),
                                    focusedBorderColor = if (current) {
                                        Color.Black.copy(alpha = 0.85f)
                                    } else {
                                        Color.White.copy(alpha = 0.95f)
                                    },
                                )
                                .clip(RoundedCornerShape(10.dp))
                                .background(
                                    if (current) Color.White
                                    else Color.White.copy(alpha = 0.08f),
                                )
                                .border(
                                    1.dp,
                                    if (current) Color.Transparent
                                    else Color.White.copy(alpha = 0.10f),
                                    RoundedCornerShape(10.dp),
                                )
                                .clickable { showEpisodes = false; pokeChrome(); switchChapter(i) }
                                .padding(horizontal = 4.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                ch.episodeLabel.ifBlank { "${i + 1}" },
                                fontSize = 13.sp, maxLines = 1, softWrap = false,
                                overflow = TextOverflow.Ellipsis,
                                fontWeight = if (current) {
                                    FontWeight.SemiBold
                                } else {
                                    FontWeight.Normal
                                },
                                color = if (current) {
                                    Color.Black
                                } else {
                                    Color.White.copy(alpha = 0.88f)
                                },
                            )
                        }
                    }
                    if (request.drama.desc.isNotBlank()) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            Text(
                                request.drama.desc, fontSize = 12.sp,
                                color = Color.White.copy(alpha = 0.62f),
                                modifier = Modifier.padding(top = 6.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * 496 播放器控件按钮单层：手机按钮本身透明无底（顶/底胶囊
 * 已是一层玻璃底，按钮再套 GlassButton 就是老板指出的双层），
 * 只留图标文字+按压缩放反馈；TV 走原 Box+焦点环路径不变。
 * modifier 里的 focusRequester 两路都生效。
 */
@Composable
private fun PlayerControlButton(
    modifier: Modifier = Modifier,
    shape: androidx.compose.ui.graphics.Shape =
        RoundedCornerShape(12.dp),
    onClick: () -> Unit,
    content: @Composable () -> Unit,
) {
    if (LocalIsTv.current) {
        Box(
            modifier.tvFocusHighlight(shape).clickable { onClick() },
            contentAlignment = Alignment.Center,
        ) { content() }
    } else {
        val interaction = remember { MutableInteractionSource() }
        val pressed by interaction.collectIsPressedAsState()
        Box(
            modifier.clip(shape)
                .graphicsLayer {
                    val sc = if (pressed) 0.92f else 1f
                    scaleX = sc; scaleY = sc
                }
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                ) { onClick() },
            contentAlignment = Alignment.Center,
        ) { content() }
    }
}

/** 286 设置面板胶囊（深色实体玻璃上）：选中白底黑字，未选白 8% 底。 */
@Composable
private fun PlayerSettingsChip(
    text: String,
    selected: Boolean = false,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    // 521 手机画质等宽三颗：长标签省略不溢出；
    // 默认关，TV/其余芯片原样
    ellipsis: Boolean = false,
    onClick: () -> Unit,
) {
    if (!LocalIsTv.current) {
        // 496 手机芯片单层：去掉 GlassButton 玻璃层，只留一层
        // 填充+描边（选中白底口径保留），不再玻璃+填充双层
        Box(
            modifier = modifier.height(34.dp)
                .background(
                    if (selected) {
                        Color.White
                    } else {
                        Color.White.copy(alpha = 0.08f)
                    },
                    RoundedCornerShape(50),
                )
                .border(
                    1.dp,
                    if (selected) {
                        Color.Transparent
                    } else {
                        Color.White.copy(alpha = 0.14f)
                    },
                    RoundedCornerShape(50),
                )
                .clip(RoundedCornerShape(50))
                .clickable(enabled = enabled) { onClick() },
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text, fontSize = 13.sp, maxLines = 1, softWrap = false,
                overflow = if (ellipsis) {
                    TextOverflow.Ellipsis
                } else {
                    TextOverflow.Clip
                },
                fontWeight = if (selected) {
                    FontWeight.SemiBold
                } else {
                    FontWeight.Normal
                },
                color = when {
                    !enabled -> Color.White.copy(alpha = 0.35f)
                    selected -> Color.Black
                    else -> Color.White
                },
                modifier = Modifier.padding(horizontal = 12.dp),
            )
        }
        return
    }
    Box(
        modifier.height(34.dp)
            // 选中白底传黑框，未选保持白框
            .tvFocusHighlight(
                RoundedCornerShape(50),
                focusedBorderColor = if (selected) {
                    Color.Black.copy(alpha = 0.85f)
                } else {
                    Color.White.copy(alpha = 0.95f)
                },
            )
            .clip(RoundedCornerShape(50))
            .background(
                if (selected) Color.White else Color.White.copy(alpha = 0.08f),
                RoundedCornerShape(50),
            )
            .border(
                1.dp,
                if (selected) Color.Transparent else Color.White.copy(alpha = 0.14f),
                RoundedCornerShape(50),
            )
            .clickable(enabled = enabled) { onClick() }
            .padding(horizontal = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text, fontSize = 13.sp, maxLines = 1, softWrap = false,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = when {
                !enabled -> Color.White.copy(alpha = 0.35f)
                selected -> Color.Black
                else -> Color.White
            },
        )
    }
}

/** 286 设置面板真图标+文字胶囊（中性色，紧凑 38 高）。 */
@Composable
private fun PlayerActionChip(
    icon: LvIcon,
    label: String,
    selected: Boolean = false,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    if (!LocalIsTv.current) {
        // 496 手机芯片单层（同 PlayerSettingsChip）
        Box(
            modifier = modifier.height(38.dp)
                .background(
                    if (selected) {
                        Color.White
                    } else {
                        Color.White.copy(alpha = 0.08f)
                    },
                    RoundedCornerShape(50),
                )
                .border(
                    1.dp,
                    if (selected) {
                        Color.Transparent
                    } else {
                        Color.White.copy(alpha = 0.14f)
                    },
                    RoundedCornerShape(50),
                )
                .clip(RoundedCornerShape(50))
                .clickable { onClick() },
            contentAlignment = Alignment.Center,
        ) {
            Row(
                Modifier.padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                LvIconView(
                    icon, size = 16.dp,
                    tint = if (selected) Color.Black else Color.White,
                )
                Text(
                    label, fontSize = 13.sp, maxLines = 1,
                    softWrap = false,
                    fontWeight = if (selected) {
                        FontWeight.SemiBold
                    } else {
                        FontWeight.Normal
                    },
                    color = if (selected) Color.Black else Color.White,
                )
            }
        }
        return
    }
    Row(
        modifier.height(38.dp)
            // 选中白底传黑框，未选保持白框
            .tvFocusHighlight(
                RoundedCornerShape(50),
                focusedBorderColor = if (selected) {
                    Color.Black.copy(alpha = 0.85f)
                } else {
                    Color.White.copy(alpha = 0.95f)
                },
            )
            .clip(RoundedCornerShape(50))
            .background(
                if (selected) Color.White else Color.White.copy(alpha = 0.08f),
                RoundedCornerShape(50),
            )
            .border(
                1.dp,
                if (selected) Color.Transparent else Color.White.copy(alpha = 0.14f),
                RoundedCornerShape(50),
            )
            .clickable { onClick() }
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        LvIconView(
            icon, size = 16.dp,
            tint = if (selected) Color.Black else Color.White,
        )
        Text(
            label, fontSize = 13.sp, maxLines = 1, softWrap = false,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = if (selected) Color.Black else Color.White,
        )
    }
}

/** 276 图标+小字标签，一眼懂（小窗/设置/比例/横竖屏）。 */
@Composable
private fun PlayerLabeledGlyph(kind: PlayerGlyphKind, label: String) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        PlayerGlyph(kind, 16.dp, Color.White) // 471 图标18->16
        Text(
            label, color = Color.White, fontSize = 9.sp,
            lineHeight = 10.sp, maxLines = 1,
        )
    }
}

private enum class PlayerGlyphKind { GEAR, PIP, FULLSCREEN, ASPECT, MOON }

/** iOS SF Symbol 对应字形（Canvas 绘制，Icons.kt 无此几枚）。 */
@Composable
private fun PlayerGlyph(kind: PlayerGlyphKind, size: androidx.compose.ui.unit.Dp, tint: Color) {
    Canvas(Modifier.size(size)) {
        val w = this.size.width
        val h = this.size.height
        fun x(f: Float) = w * f
        fun y(f: Float) = h * f
        val stroke = Stroke(width = w * 0.09f, cap = StrokeCap.Round)
        when (kind) {
            PlayerGlyphKind.GEAR -> {
                for (i in 0 until 8) {
                    val a = i * Math.PI / 4
                    drawLine(
                        tint,
                        Offset(x(0.5f) + cos(a).toFloat() * x(0.27f),
                            y(0.5f) + sin(a).toFloat() * y(0.27f)),
                        Offset(x(0.5f) + cos(a).toFloat() * x(0.42f),
                            y(0.5f) + sin(a).toFloat() * y(0.42f)),
                        strokeWidth = w * 0.11f, cap = StrokeCap.Round,
                    )
                }
                drawCircle(tint, radius = x(0.17f), style = stroke)
            }
            PlayerGlyphKind.PIP -> {
                drawRect(
                    tint, Offset(x(0.06f), y(0.18f)),
                    androidx.compose.ui.geometry.Size(x(0.88f), y(0.64f)), style = stroke,
                )
                drawRect(
                    tint, Offset(x(0.52f), y(0.46f)),
                    androidx.compose.ui.geometry.Size(x(0.32f), y(0.26f)),
                )
            }
            PlayerGlyphKind.FULLSCREEN -> {
                val corners = listOf(
                    listOf(0.38f to 0.12f, 0.12f to 0.12f, 0.12f to 0.38f),
                    listOf(0.62f to 0.12f, 0.88f to 0.12f, 0.88f to 0.38f),
                    listOf(0.88f to 0.62f, 0.88f to 0.88f, 0.62f to 0.88f),
                    listOf(0.38f to 0.88f, 0.12f to 0.88f, 0.12f to 0.62f),
                )
                corners.forEach { pts ->
                    drawPath(Path().apply {
                        moveTo(x(pts[0].first), y(pts[0].second))
                        lineTo(x(pts[1].first), y(pts[1].second))
                        lineTo(x(pts[2].first), y(pts[2].second))
                    }, tint, style = stroke)
                }
            }
            PlayerGlyphKind.MOON -> {
                // 468 月亮（定时）：外弧 + 内弧挖出月牙
                val moon = Path().apply {
                    moveTo(x(0.72f), y(0.08f))
                    cubicTo(x(0.38f), y(0.14f), x(0.14f), y(0.38f), x(0.14f), y(0.55f))
                    cubicTo(x(0.14f), y(0.78f), x(0.36f), y(0.94f), x(0.62f), y(0.94f))
                    cubicTo(x(0.72f), y(0.94f), x(0.82f), y(0.90f), x(0.90f), y(0.84f))
                    cubicTo(x(0.68f), y(0.80f), x(0.52f), y(0.64f), x(0.52f), y(0.42f))
                    cubicTo(x(0.52f), y(0.26f), x(0.60f), y(0.14f), x(0.72f), y(0.08f))
                    close()
                }
                drawPath(moon, tint)
            }
            PlayerGlyphKind.ASPECT -> {
                drawRect(
                    tint, Offset(x(0.06f), y(0.24f)),
                    androidx.compose.ui.geometry.Size(x(0.88f), y(0.52f)), style = stroke,
                )
                drawLine(tint, Offset(x(0.06f), y(0.50f)), Offset(x(0.94f), y(0.50f)),
                    strokeWidth = w * 0.07f)
            }
        }
    }
}
