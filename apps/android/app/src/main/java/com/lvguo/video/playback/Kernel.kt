package com.lvguo.video.playback

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Point
import android.os.SystemClock
import android.view.WindowManager
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.analytics.AnalyticsListener
import com.lvguo.video.BuildConfig
import com.lvguo.video.data.DiaryStore
import com.lvguo.video.data.LowEndTier

/**
 * 系统内核工厂（255 起双核按流分工、不可互换）：
 * 无密钥与 HLS/DASH ClearKey 走 ExoPlayer + MediaCodec
 * 硬解（本文件）；带密钥 progressive MP4 走 libmpv
 * （[MpvEngine]，FFmpeg 原生 CENC 解密）。旧软件内核
 * （NextLib FFmpeg 渲染器）、内核偏好/记忆/失败换核与
 * 手写 CENC 解密层已全部删除——它们对加密 MP4 均无
 * 解密通路，留着只会误导路由。
 */
/** 527 播放调优（设置注入）：缓冲档位+超分锐化。
 *  缓冲档借 guoapp 思路只借概念：fast 起播快垫子薄、
 *  balanced 均衡、deep 深垫子防卡、auto 按设备档。 */
object PlaybackTuning {
    @Volatile var bufferTier: String = "auto"
    @Volatile var superResolutionSharpen: Boolean = false
    @Volatile var remuxPriority: Boolean = true
    @Volatile var dolbyPassthrough: Boolean = true
    /** 当前变体是否原盘级（大缓存流畅口径）。 */
    @Volatile var remuxMode: Boolean = false
    fun isRemuxLabel(text: String): Boolean {
        val t = text.lowercase()
        return listOf(
            "原盘", "remux", "蓝光", "bluray", "blu-ray",
            "4k", "uhd", "2160", "杜比", "dolby", "atmos",
            "全景声", "truehd", "dts",
        ).any { it in t }
    }
    /** min/max 倍率（feed/影子不放大防抢带宽）。 */
    fun scale(feed: Boolean, shadow: Boolean): Pair<Float, Float> =
        when {
            feed || shadow -> 1f to 1f
            bufferTier == "fast" -> 0.6f to 0.5f
            bufferTier == "deep" -> 1.5f to 2f
            bufferTier == "balanced" -> 1f to 1.25f
            else -> 1f to 1f
        }
}

@UnstableApi
object KernelPlayerFactory {
    private val decoderLogLock = Any()
    private var lastDecoderName = ""
    private var lastDecoderLogAt = 0L

    /**
     * 缓冲口径（feed 当前页/影子页/详情/影子预开共用）：
     * Media3 默认起播门槛 2.5s、重缓冲门槛 5s，feed 短剧
     * 首帧要等满门槛才出画，黑屏体感长；降到 1.5s/3s。
     * min/max 20s/60s：影子预开与当前页并行拉流时，影子
     * 不必囤满默认 50s 抢当前页带宽。prioritizeTime 让
     * 高码率流按时长而非字节数判缓冲充足。
     */
    private fun loadControl(
        context: Context,
        feed: Boolean = false,
        shadow: Boolean = false,
    ): DefaultLoadControl {
        // 低端档（按内存分档，见 LowEndTier）：全屏缓冲
        // 20/60s -> 15/30s 并加字节上限，防高码率流 60s
        // 缓冲在 32 位进程里吃掉上百 MB；重缓冲门槛 5s
        // 不降（375 教训：2s 是放2秒卡2秒的放大器）。
        // feed/影子口径不变，只加字节上限兜底。
        val lowEnd = LowEndTier.isLowEnd(context)
        // TV 受限档（2GB 主流电视，非真低端）：曾收紧到
        // 15/30s+64MiB+重缓冲 4s，晚高峰网飞猫垫子太薄
        // 反复欠载卡顿；垫子对齐手机 20/60s+重缓冲 5s，
        // 字节上限放宽 64->96MiB 兜内存（60s×12Mbps
        // 封顶约 90MB，96MiB 不先于时长截断正常档，
        // 超高码率仍封顶防 32 位进程 OOM/GC）。
        val constrained = !lowEnd &&
            LowEndTier.isConstrained(context)
        val (baseMin, baseMax) =
            PlaybackTuning.scale(feed, shadow)
        // 原盘大缓存：原盘/4K 高码率垫子加倍保流畅
        // （feed/影子不放大防抢带宽）
        val remuxBoost = if (
            PlaybackTuning.remuxMode && !feed && !shadow
        ) 2f else 1f
        val minScale = baseMin * remuxBoost
        val maxScale = baseMax * remuxBoost
        return DefaultLoadControl.Builder()
            // 260 feed 限缓存：当前+下一条两引擎封顶 30 秒，
            // 不与当前页抢带宽囤 60 秒（全屏播放页仍 60 秒）
            // 262: feed 再收紧 8/20 秒——影子页暂停也照样
            // 缓冲到上限，旧 30 秒与当前页抢带宽
            // 266 低速起播阈值再降：起播 1.5s->1s、重缓冲
            // 3s->2s，10KB/s 级也先出画/先恢复，转圈闪烁
            // 由 UI 持续门槛压住，不靠攒缓冲硬等。起播
            // 阈值已低于常见 HLS 分片时长，再降无益，
            // 首帧慢卡在分片下载不在阈值
            // feed/影子再收紧 6/12 秒：暂停预载照样拉到
            // max 上限，12s 足够首帧+起步余量，少囤的
            // 带宽留给当前条取流/首分片
            // 375 无感播放：重缓冲门槛 2s 是「放2秒卡2秒」
            // 的放大器（攒2秒就播、立刻欠载再卡）。全屏页
            // 回 Media3 默认重缓冲 5s，起播仍 1s 保首帧；
            // feed 影子抢带宽口径不变 1s/2s。
            .setBufferDurationsMs(
                when {
                    shadow -> 12_000
                    feed -> 6_000
                    lowEnd -> 12_000
                    constrained -> 20_000
                    else -> 20_000
                }.let { (it * minScale).toInt() },
                when {
                    shadow -> 24_000
                    feed -> 12_000
                    lowEnd -> 24_000
                    constrained -> 60_000
                    else -> 60_000
                }.let { (it * maxScale).toInt() },
                1_000,
                when {
                    // 影子接管后沿用整集：旧 feed 口径
                    // 6/12s+重缓冲2s 使第二集起放-卡-转圈，
                    // 影子档提到 12/24s+3.5s
                    shadow -> 3_500
                    feed -> 2_000
                    lowEnd -> 3_500
                    constrained -> 5_000
                    else -> 5_000
                },
            )
            .apply {
                val capMiB = when {
                    shadow -> 32
                    feed && lowEnd -> 16
                    feed -> 0
                    lowEnd -> 32
                    constrained -> 96
                    else -> 0
                }
                if (capMiB > 0) {
                    // 字节上限要生效须关 prioritizeTime，
                    // 否则时长口径优先、字节数不封顶。
                    setTargetBufferBytes(capMiB shl 20)
                    setPrioritizeTimeOverSizeThresholds(false)
                } else {
                    setPrioritizeTimeOverSizeThresholds(true)
                }
            }
            .build()
    }

    /**
     * TV/低端档分辨率封顶：HLS master 会爬到最高 rendition，
     * 4K/HEVC10bit 档喂给只支持 1080p 的盒子就是黑屏或
     * 软解。按面板长边封顶 maxVideoSize（宽高同封长边：
     * 竖版短剧 1080x1920 在 1080p 电视上不被误降档，
     * 4K 横版长边超面板才被拦）。只对 TV 形态（tv flavor/
     * UiMode 电视/leanback/无触摸屏，同 UpdateChecker 与
     * TvSupport 口径）或低端档生效，手机正常档不封顶、
     * 不回归画质。
     *
     * 面板长边取 Display 真实/支持模式，不取
     * displayMetrics：4K 电视常把逻辑分辨率报成 1920x1080
     * （密度缩放），按 metrics 封顶会把 4K 档误封掉。
     * supportedModes 的 physical 尺寸是面板/输出真实
     * 像素；取不到真实模式时封顶下限 3840——宁可放行
     * 4K 也不误封，只拦超 4K 的档。手动切档越顶（单
     * 变体 URL 无面板内轨道）靠 exceed-if-necessary
     * 放行不报错，master 自适应仍优先面板内档。
     */
    private fun trackSelector(
        context: Context,
    ): DefaultTrackSelector {
        val appContext = context.applicationContext
        val uiMode = appContext
            .getSystemService(Context.UI_MODE_SERVICE)
            as? UiModeManager
        val pm = appContext.packageManager
        val tvForm = BuildConfig.FLAVOR == "tv" ||
            uiMode?.currentModeType ==
            Configuration.UI_MODE_TYPE_TELEVISION ||
            pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            !pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
        val lowEnd = LowEndTier.isLowEnd(appContext)
        // 受限档 = 低端或 TV（LowEndTier 口径）
        val constrained = LowEndTier.isConstrained(appContext)
        return DefaultTrackSelector(appContext).apply {
            parameters = buildUponParameters().apply {
                // 420 画质默认最高：master 自适应不再从低档
                // 爬坡，起播即选解码器支持的最高码率档。
                // TV/受限档不强制最高：电视 SoC/带宽扛不住
                // 最高档就是整机卡+反复缓冲，保留自适应
                // 爬坡并封顶码率（见下），流畅优先。
                if (!lowEnd && !tvForm && !constrained) {
                    setForceHighestSupportedBitrate(true)
                }
                if (tvForm || constrained) {
                    // TV/受限档码率封顶 12Mbps：1080P 高码率
                    // 档够用，超高码率档只压解码/内存/带宽。
                    setMaxVideoBitrate(12_000_000)
                    // 无封顶内可选轨道时（如手动切高码率/
                    // 4K 单变体）放行越顶轨道，手动切档
                    // 不因封顶无轨报错黑屏
                    setExceedRendererCapabilitiesIfNecessary(true)
                }
                if (tvForm || lowEnd) {
                    val longEdge = panelLongEdge(appContext)
                    setMaxVideoSize(longEdge, longEdge)
                }
                // 杜比直通全景声：优先 EAC3/AC3 音轨，
                // 设备支持时 Media3 走 AudioTrack 直通，
                // 不支持自动回落解码，不黑屏无声
                if (PlaybackTuning.dolbyPassthrough) {
                    setPreferredAudioMimeTypes(
                        "audio/eac3", "audio/ac3",
                        "audio/vnd.dts", "audio/truehd",
                    )
                }
                // 原盘不封码率（TV 封顶只拦自适应爬坡，
                // 原盘单变体靠 exceed 放行，见上）
                if (PlaybackTuning.remuxMode) {
                    setExceedRendererCapabilitiesIfNecessary(true)
                }
            }.build()
        }
    }

    /** 面板长边：Display 支持模式/真实尺寸优先，取不到下限 3840。 */
    private fun panelLongEdge(context: Context): Int {
        val display = runCatching {
            @Suppress("DEPRECATION")
            (context.getSystemService(Context.WINDOW_SERVICE)
                as? WindowManager)?.defaultDisplay
        }.getOrNull()
        var longEdge = 0
        if (display != null) {
            // 支持模式的 physical 尺寸：4K 面板逻辑报
            // 1080p 时这里仍是 3840
            runCatching {
                display.supportedModes.forEach { mode ->
                    longEdge = maxOf(
                        longEdge,
                        mode.physicalWidth,
                        mode.physicalHeight,
                    )
                }
            }
            if (longEdge <= 0) {
                runCatching {
                    val size = Point()
                    @Suppress("DEPRECATION")
                    display.getRealSize(size)
                    longEdge = maxOf(size.x, size.y)
                }
            }
        }
        if (longEdge <= 0) {
            val metrics = context.resources.displayMetrics
            longEdge = maxOf(
                metrics.widthPixels, metrics.heightPixels,
            )
            // metrics 可能是密度缩放后的逻辑值，真实面板
            // 只会更大：下限 3840 防 4K 误封，只拦超 4K 档
            longEdge = maxOf(longEdge, 3840)
        }
        return longEdge
    }

    fun build(
        context: Context,
        logFirstFrame: Boolean = true,
        feed: Boolean = false,
        shadow: Boolean = false,
    ): ExoPlayer {
        val appContext = context.applicationContext
        val renderersFactory = DefaultRenderersFactory(appContext)
            .setExtensionRendererMode(
                DefaultRenderersFactory.EXTENSION_RENDERER_MODE_OFF,
            )
            .setEnableDecoderFallback(true)
        val builtAt = SystemClock.elapsedRealtime()
        DiaryStore.add("播放器创建：系统内核")
        return ExoPlayer.Builder(appContext)
            .setRenderersFactory(renderersFactory)
            .setLoadControl(loadControl(appContext, feed, shadow))
            .setTrackSelector(trackSelector(appContext))
            .build()
            .apply {
                // 解码器日记：TV 盒子软解是卡顿/掉帧主嫌，
                // 日记记解码器名+硬/软判读，下轮卡顿可直接
                // 对号（OMX.google/c2.android 为系统软解，
                // 厂商 OMX/c2.*.hw 等为硬件）。同名 30s 内
                // 只记一次，防切轨/恢复重装刷屏
                addAnalyticsListener(object : AnalyticsListener {
                    override fun onVideoDecoderInitialized(
                        eventTime: AnalyticsListener.EventTime,
                        decoderName: String,
                        initializedTimestampMs: Long,
                        initializationDurationMs: Long,
                    ) {
                        val now = SystemClock.elapsedRealtime()
                        synchronized(decoderLogLock) {
                            if (decoderName == lastDecoderName &&
                                now - lastDecoderLogAt < 30_000L
                            ) {
                                return
                            }
                            lastDecoderName = decoderName
                            lastDecoderLogAt = now
                        }
                        val software = decoderName.startsWith(
                            "OMX.google.",
                        ) || decoderName.startsWith("c2.android.") ||
                            "ffmpeg" in decoderName.lowercase() ||
                            "dav1d" in decoderName.lowercase() ||
                            "libvpx" in decoderName.lowercase()
                        DiaryStore.add(
                            "视频解码器：$decoderName " +
                                if (software) "软件解码" else "硬件解码",
                        )
                    }
                })
                if (logFirstFrame) {
                    // 首帧日记：feed 黑屏时日记有「播放器创建/
                    // 媒体源创建」无「首帧」= 卡在拉流/解码；
                    // 有首帧仍黑 = surface/布局层问题。监听
                    // 触发一次即自摘，不留泄漏
                    val self = this
                    addListener(object : Player.Listener {
                        override fun onRenderedFirstFrame() {
                            DiaryStore.add(
                                "播放器首帧：系统内核 创建后 " +
                                    "${SystemClock.elapsedRealtime() - builtAt}ms",
                            )
                            self.removeListener(this)
                        }
                    })
                }
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(C.USAGE_MEDIA)
                        .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                        .build(),
                    true,
                )
                setHandleAudioBecomingNoisy(true)
                setWakeMode(C.WAKE_MODE_NETWORK)
            }
    }

    /** 影子预开用（对齐 iOS 切集影子）：静音、不自动
     * 播放，预开到首帧就绪后由 PlaybackHolder.adopt
     * 整体接管。加密 MP4 不预开（mpv 无影子接管）。 */
    fun buildShadow(context: Context): ExoPlayer =
        // 影子无 surface 永不出首帧，不挂首帧日记免误读缺失。
        // shadow 档 12/24s+32MiB：不囤满 60s 抢当前集
        // 带宽，接管后沿用整集也不再是 feed 小缓冲
        build(context, logFirstFrame = false, shadow = true).apply {
            volume = 0f
            playWhenReady = false
        }
}
