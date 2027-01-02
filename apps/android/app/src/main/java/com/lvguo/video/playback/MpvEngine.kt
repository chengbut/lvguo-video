package com.lvguo.video.playback

import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import com.lvguo.video.data.DiaryStore
import com.lvguo.video.data.LowEndTier
import dev.jdtech.mpv.MPVLib
import java.net.URI
import java.util.Locale

/**
 * libmpv 内核（255 起）：带密钥的 progressive MP4 专用。
 *
 * 背景：手写 CENC 解密层（CencMp4/CencDecryptDataSource）
 * 在真机上因 tenc IV 布局差异整线失败，已删除；ExoPlayer
 * 对 progressive MP4 又不触发 ClearKey。mpv/FFmpeg 的
 * mov demuxer 原生支持 CENC（demuxer-lavf-o 的
 * decryption_key），与 iOS 软件内核同源，是唯一现成通路。
 * 无密钥 / HLS / DASH（ClearKey）仍走系统内核 ExoPlayer，
 * 两核按流分工、不可互换，不再有用户选核/失败换核。
 *
 * 密钥只进 mpv 选项内存，绝不落盘、不进日记（日志脱敏
 * 见 sanitizeLog）。回调统一切主线程。
 */
class MpvEngine private constructor(
    private val mpv: MPVLib,
    @Volatile private var listener: Listener,
) {
    interface Listener {
        fun onFirstFrame() {}
        fun onPlayingChanged(playing: Boolean) {}
        fun onBufferingChanged(buffering: Boolean) {}
        fun onVideoSize(width: Int, height: Int) {}
        fun onEnded() {}
        fun onError(message: String) {}
    }

    private data class LoadRequest(
        val url: String,
        val headers: Map<String, String>,
        val keyHex: String,
        val startMs: Long,
        val loop: Boolean,
        val autoplay: Boolean,
        val muted: Boolean,
        val speed: Float,
        val proxyUrl: String?,
        val preload: Boolean = false,
        /** 366 IP 证书线：关 tls-verify（每条重设，不串）。 */
        val tlsInsecure: Boolean = false,
    )

    private val main = Handler(Looper.getMainLooper())
    @Volatile private var released = false
    @Volatile private var surfaceAttached = false
    // 301 日记#247:后台无surface强行loadfile必失败并空耗恢复链。
    // UI生命周期同步此标记;后台挂起载入等回前台attach再执行。
    @Volatile var appForeground = true
    // 266 desired 状态：预载（autoplay=false/muted=true）转当前时
    // UI 先调 play()/setMuted(false)，此时 load 可能还挂在
    // pendingLoad 等 surface；旧版 play 只改 mpv pause 属性，
    // 随后 attach executeLoad 又按旧请求 pause=true/volume=0
    // 覆盖，停在 0 秒不播。desired 是唯一真相，executeLoad
    // 以它为准，play/pause/setMuted 同步改写 pendingLoad。
    @Volatile private var desiredAutoplay: Boolean? = null
    @Volatile private var desiredMuted: Boolean? = null
    // 266 detach 身份校验：只摘自己挂上的那张 surface，
    // PiP/换引擎晚到的 detach 不许摘掉新 surface
    @Volatile private var attachedSurface: Surface? = null
    @Volatile private var pendingLoad: LoadRequest? = null
    @Volatile private var currentLoad: LoadRequest? = null
    @Volatile private var firstFrameSeen = false
    @Volatile private var fileLoaded = false
    @Volatile private var loadStartedAt = 0L
    @Volatile private var hwdecIndex = 0
    // libmpv 1.0.0 的 EventObserver 只有 event(id)，无
    // eventEndFile(reason,error)（1.1.0 才有，而 1.1.0 要求
    // compileSdk 37、CI 装不到）。主动 loadfile replace 时
    // 上一条的 END_FILE 须吞掉，否则误进恢复链。
    // 285 generation 口径：每次 executeLoad 一代；只有上一代
    // 仍活动（END 未消费）时 replace 才欠一个待吞 END。
    // 旧版只看 currentLoad!=null：error END 已消费后 hwdec
    // 重载仍 suppress++，新源真 END 被吞、既不结束也不报错。
    // mpv 事件有序：旧代 END 必在新代 FILE_LOADED 之前，
    // suppress>0 期间的 loaded/restart/属性一律按旧代忽略。
    @Volatile private var suppressEndFileCount = 0
    private val endFileLock = Any()
    @Volatile private var loadGeneration = 0L
    @Volatile private var loadActive = false
    @Volatile private var loadRequestGeneration = 0L
    // 285 自然结束判定不能只读 END 时刻的 pos/dur：keep-open=no
    // 时文件已卸载、属性重置为 0，短片播完误判 error=-1。
    // 播放中持续记最后已知位置/时长/eof，END 时取较大者。
    @Volatile private var lastKnownPositionMs = 0L
    @Volatile private var lastKnownDurationMs = 0L
    @Volatile private var lastEofReached = false
    // 285 vo 恢复按代去重（play() 复制 currentLoad 对象，
    // 旧版 === 身份校验使预载转当前后恢复直接失效）；
    // detach/超时后可重新调度。
    @Volatile private var voRecoveryGeneration = -1L
    @Volatile private var voRecoveryStartedAt = 0L
    // detach 后同代 re-attach 会重新调度 vo 恢复，旧链的延迟
    // runnable 仍挂着且 stillValid 在 re-attach 后重新成立，
    // 两条链叠加重复 video-reload/记日记。detach 递增 epoch
    // 作废旧链，只认最新一条。
    @Volatile private var voRecoveryEpoch = 0L
    @Volatile private var lastVoEnableAt = 0L
    // enableVo 同代同来源去重状态（detach/release 清零，
    // detach 后 vo=null 必须能重新启用）
    @Volatile private var lastVoEnableSource: String? = null
    @Volatile private var lastVoEnableGeneration = -1L
    // 285 vo 整条重载上限：每次重载都会再挂复检，vo 持续
    // 失败时不许 1.2 秒一轮无限重载抢带宽；load() 清零
    @Volatile private var voReloadCount = 0
    // 379 350ms video-reload 上限：attach/play 反复调度时
    // 旧版每轮都 video-reload 无上限，闪断+抢带宽；每条
    // load 最多 3 次，调度延迟随次数退避（350/700/1400ms）
    @Volatile private var videoReloadCount = 0
    // 285 文件未载入时 vo 复检延后轮次上限（慢网 >3s
    // 载入不许放弃复检、载入后纯音频无人管；load 清零）
    @Volatile private var voRecoveryReschedules = 0
    @Volatile private var parked = false
    private var surfaceWait: Runnable? = null
    @Volatile private var decoderHintSeen = false
    @Volatile private var lastErrorLog = ""
    @Volatile private var aspectMode = "fit"
    @Volatile private var silentFallbackTried = false
    private var statsCount = 0
    private var statsRunnable: Runnable? = null

    private val observer = object : MPVLib.EventObserver {
        override fun event(eventId: Int) {
            when (eventId) {
                MPVLib.MpvEvent.MPV_EVENT_FILE_LOADED -> {
                    // 285 suppress>0 时 loaded 必是旧代（事件
                    // 有序，旧 END 在新 loaded 前），不许给新代
                    // 置 fileLoaded 冒充已载入
                    if (suppressEndFileCount > 0 || !loadActive) {
                        DiaryStore.add(
                            "mpv FILE_LOADED忽略(旧代/无活动) gen=$loadGeneration " +
                                "suppress=$suppressEndFileCount active=$loadActive",
                        )
                    } else {
                        fileLoaded = true
                        DiaryStore.add(
                            "mpv文件已载入：gen=$loadGeneration 主机 ${hostOf(currentLoad?.url)} " +
                                "耗时 ${loadElapsedText(loadStartedAt)} " +
                                "vo=${propString("current-vo")}",
                        )
                        reportVideoSize()
                    }
                }
                MPVLib.MpvEvent.MPV_EVENT_PLAYBACK_RESTART -> {
                    // load/seek 后首帧真正上屏的信号（mpv 语义）；
                    // 无 surface 的预载 restart 不算首帧（261 修
                    // 首页下滑有声无画：预载 vo 初始化失败变纯
                    // 音频，旧版仍报首帧撤海报只剩黑 surface）
                    // 285 旧代 restart 不许给新代认首帧/撤转圈
                    if (suppressEndFileCount == 0 && loadActive) {
                        checkFirstFrame("restart")
                        post { listener.onBufferingChanged(false) }
                    }
                }
                MPVLib.MpvEvent.MPV_EVENT_VIDEO_RECONFIG -> {
                    if (suppressEndFileCount == 0 && loadActive) {
                        reportVideoSize()
                        // 263: restart 可能在 surface 挂上前已发过，
                        // 之后不再补发——画面已出声也出了，海报+转圈
                        // 却一直盖着。reconfig 时 vo 在+有视频尺寸
                        // 即认首帧。
                        checkFirstFrame("reconfig")
                    }
                }
                MPVLib.MpvEvent.MPV_EVENT_END_FILE -> handleEndFile()
            }
        }

        override fun eventProperty(property: String) = Unit

        override fun eventProperty(property: String, value: Long) {
            if (property == "video-params/w" || property == "video-params/h") {
                reportVideoSize()
            }
        }

        override fun eventProperty(property: String, value: Double) {
            // 285 旧代位置/时长不许写进新代（END 判定依据）
            if (suppressEndFileCount > 0 || !loadActive) return
            when (property) {
                "time-pos" ->
                    lastKnownPositionMs = (value * 1000).toLong()
                        .coerceAtLeast(0L)
                "duration" ->
                    lastKnownDurationMs = (value * 1000).toLong()
                        .coerceAtLeast(0L)
            }
        }

        override fun eventProperty(property: String, value: Boolean) {
            if (property == "eof-reached") {
                if (suppressEndFileCount == 0 && loadActive) {
                    lastEofReached = value
                }
                return
            }
            if (suppressEndFileCount > 0) return
            when (property) {
                "pause" -> post { listener.onPlayingChanged(!value) }
                "paused-for-cache" ->
                    post { listener.onBufferingChanged(value) }
            }
        }

        override fun eventProperty(property: String, value: String) = Unit
    }

    private val logObserver = object : MPVLib.LogObserver {
        override fun logMessage(prefix: String, level: Int, text: String) {
            val clean = sanitizeLog(text)
            if (clean.isBlank()) return
            val lower = clean.lowercase(Locale.US)
            // 261: 只认明确硬解失败，旧版见 codec 字样即置位
            // 使纯网络失败也逐档重载 hwdec 堵恢复链 ~60s
            if (("mediacodec" in lower && ("fail" in lower || "error" in lower)) ||
                "hwdec" in lower && "fail" in lower ||
                "decoder init" in lower || "could not open codec" in lower
            ) {
                decoderHintSeen = true
            }
            // 只收 error/fatal 进日记：mpv warn 刷屏会把 500
            // 条日记上限冲掉。error 同样会刷（hevc 参考帧
            // 错误每帧一条），旧版每代限 6 条、多引擎/多条
            // 流叠加仍淹没日记（292 日记单条 75-98 行）。
            // 改同类聚合：签名（prefix+数字归一文本）全局
            // （跨代/跨引擎）每分钟最多记一条带合并计数，
            // 首条必记，窗口末自动汇总已合并条数。
            if (level <= MPVLib.MpvLogLevel.MPV_LOG_LEVEL_ERROR) {
                // 294：ytdl_hook 子进程噪声不是播放失败
                // 原因，不许覆盖 lastErrorLog 冒充真因
                // （日记照记聚合，诊断不丢）
                val isYtdlNoise = "ytdl" in prefix.lowercase(Locale.US) ||
                    clean.startsWith("Subprocess failed") ||
                    "youtube-dl failed" in lower
                if (!isYtdlNoise) lastErrorLog = clean
                diaryAggregated(
                    logSignature(prefix, clean),
                    "mpv日志[$prefix] $clean",
                    main,
                )
            }
        }
    }

    /**
     * 285 END_FILE 判定：1.0.0 无 reason/error，只能靠
     * suppress 计数认旧代、靠 eof/最后已知位置认自然结束，
     * 其余按失败（error 记 -1，细节看 mpv 日志行）。
     * fileLoaded 已置位说明新代真载入过，此后 END 必是
     * 本代的（旧 END 在新 loaded 前），suppress 残留
     * （replace 被合并未发 END）直接清掉不吞真结束。
     */
    private fun handleEndFile() {
        // 285 判定与状态迁移同锁原子完成：旧版锁外再读
        // currentLoad/loadActive 并置非活动，END 线程与
        // 主线程 executeLoad 交错时能把新代置非活动、
        // 拿旧 END 给新源判结束/失败，新源此后全被忽略
        var suppressCleared = 0
        var outcome = "ignored"
        var captured: Pair<Long, LoadRequest>? = null
        // 日记字段与判定同锁快照：锁外再读 loadGeneration/
        // loadStartedAt 会与主线程 executeLoad 交错，记出
        // 新代 gen 配旧代起始时刻（或 release 清零后的 0，
        // 相减得开机时长级荒谬值，292 日记 319739034ms）
        var genSnapshot = 0L
        var suppressRemaining = 0
        var startedAtSnapshot = 0L
        var fileLoadedSnapshot = false
        var firstFrameSnapshot = false
        var loadActiveSnapshot = false
        synchronized(endFileLock) {
            genSnapshot = loadGeneration
            startedAtSnapshot = loadStartedAt
            fileLoadedSnapshot = fileLoaded
            firstFrameSnapshot = firstFrameSeen
            loadActiveSnapshot = loadActive
            val request = currentLoad
            when {
                suppressEndFileCount > 0 && !fileLoaded -> {
                    suppressEndFileCount--
                    suppressRemaining = suppressEndFileCount
                    outcome = "suppressed"
                }
                released || parked || request == null ||
                    !loadActive -> {
                    if (suppressEndFileCount > 0) {
                        suppressCleared = suppressEndFileCount
                        suppressEndFileCount = 0
                    }
                    outcome = "ignored"
                }
                else -> {
                    if (suppressEndFileCount > 0) {
                        suppressCleared = suppressEndFileCount
                        suppressEndFileCount = 0
                    }
                    // 先置非活动：handleLoadError 的 hwdec
                    // 重载走 executeLoad 时不再欠 suppress
                    loadActive = false
                    captured = loadGeneration to request
                    outcome = "current"
                }
            }
        }
        if (outcome == "suppressed") {
            DiaryStore.add(
                "mpv END_FILE旧代已吞：gen=$genSnapshot " +
                    "剩余suppress=$suppressRemaining " +
                    "距当前代载入 ${loadElapsedText(startedAtSnapshot)}",
            )
            return
        }
        val (gen, request) = captured ?: run {
            DiaryStore.add(
                "mpv END_FILE忽略(无活动载入)：gen=$genSnapshot " +
                    "active=$loadActiveSnapshot released=$released parked=$parked",
            )
            return
        }
        val dur = maxOf(durationMs(), lastKnownDurationMs)
        val pos = maxOf(positionMs(), lastKnownPositionMs)
        val eof = lastEofReached || runCatching {
            mpv.getPropertyBoolean("eof-reached")
        }.getOrNull() == true
        val natural = eof || (dur > 0 && pos >= dur - 1_500)
        DiaryStore.add(
            "mpv END_FILE判定：gen=$gen 主机 ${hostOf(request.url)} " +
                "结论=${if (natural) "自然结束" else "失败"} " +
                "fileLoaded=$fileLoadedSnapshot 首帧=$firstFrameSnapshot " +
                "位置=${pos}ms 时长=${dur}ms eof=$eof " +
                "vo=${propString("current-vo")} " +
                "hwdec=${propString("hwdec-current")} " +
                "预载=${request.preload} suppress清=$suppressCleared " +
                "载入后 ${loadElapsedText(startedAtSnapshot)}",
        )
        if (natural) {
            post {
                if (gen == loadGeneration && currentLoad != null) {
                    listener.onEnded()
                }
            }
        } else {
            handleLoadError(-1, gen, request)
        }
    }

    init {
        mpv.addObserver(observer)
        mpv.addLogObserver(logObserver)
        // 1.0.0 无 requestLogMessages，日志级别走默认，
        // logObserver 里只收 error/fatal 进日记。
        // 选项必须在 init 前定（vo/gpu-context/hwdec/ao 是
        // 初始化期选项，init 后改不生效或需重建 vo）
        // 256 流畅/起播（学习 iOS/Flutter 策略）：255 用
        // vo=gpu+hwdec=mediacodec——mediacodec 直出只配
        // mediacodec_embed vo，配 gpu 极可能回落软解/拷贝
        // 异常，HEVC 不流畅。Flutter 默认 optimized 在
        // Android 即 auto-safe（mediacodec-copy）+gpu，
        // 且下发 hwdec-codecs=all、skiploopfilter=nonkey、
        // vd-lavc-fast、threads=4、video-sync=audio、
        // framedrop=vo、readahead=20、cache-secs=60、
        // bufferSize=64MB——256 原样对齐，再加 fast 档
        // 缩放（bilinear/无抖动/无去带）减 GPU 负担。
        setOption("vo", "gpu")
        setOption("gpu-context", "android")
        setOption("profile", "fast")
        setOption("hwdec", HWDEC_CHAIN[0])
        setOption("hwdec-codecs", "all")
        setOption("vd-lavc-skiploopfilter", "nonkey")
        setOption("vd-lavc-fast", "yes")
        setOption("vd-lavc-threads", "0")
        setOption("video-sync", "audio")
        setOption("framedrop", "vo")
        setOption("interpolation", "no")
        // 262: 显式关高成本后处理（profile=fast 未必全覆盖
        // 本构建默认值），缩放统一 bilinear 减 GPU 负担
        setOption("scale", "bilinear")
        setOption("cscale", "bilinear")
        setOption("dscale", "bilinear")
        setOption("dither", "no")
        setOption("deband", "no")
        setOption("deinterlace", "no")
        setOption("hdr-compute-peak", "no")
        setOption("ao", "audiotrack")
        // 杜比直通全景声：spdif 直通 AC3/EAC3/DTS，
        // 设备不支持 mpv 自动回落解码
        if (PlaybackTuning.dolbyPassthrough) {
            setOption(
                "audio-spdif", "ac3,eac3,dts,dts-hd,truehd",
            )
            setOption("audio-channels", "auto-safe")
        }
        setOption("audio-buffer", "0.5")
        // 不走 curl 流：其 TLS CA 包在 Android 上不可靠，
        // FFmpeg lavf 的 http/https 已够用
        setOption("curl-enabled", "no")
        // 294 日记#230-232：Android 无 youtube-dl，关
        // ytdl_hook，免开流失败后它拉子进程兜底报
        // Subprocess failed: init 盖住真因还白等一轮；
        // 本内核只播加密 MP4 直链，永不需要 yt-dlp
        setOption("ytdl", "no")
        // 420 内置核画质默认最高：HLS master 直接选最高档，
        // 不从低码率爬坡（单变体 URL 不受影响）
        setOption("hls-bitrate", "max")
        setOption("sid", "no") // 305 字幕显示已删
        setOption("cache", "yes")
        // 低端档缓存减半（15s/16MiB，见 applyCacheProfile）；
        // 运行时 load/play 还会按预载/当前再设一遍。
        // 低端 12s/24MiB：旧 16MiB 把 15Mbps 垫子砍到
        // 8.9s 是重缓冲主因，升字节、降时长、back 减半
        // 对冲内存。TV 受限档 20s/48MiB（旧走正常档
        // 30s/32MiB，时长虚高、字节先截断）。
        // readahead 与 cache-secs 同值（cache 开时前者被
        // 后者覆盖，旧小值是死配置易误调）。
        when {
            lowEndCache -> {
                setOption("cache-secs", "12")
                setOption("demuxer-max-bytes", "24MiB")
                setOption("demuxer-max-back-bytes", "2MiB")
                setOption("demuxer-readahead-secs", "12")
            }
            constrainedCache -> {
                setOption("cache-secs", "20")
                setOption("demuxer-max-bytes", "48MiB")
                setOption("demuxer-max-back-bytes", "4MiB")
                setOption("demuxer-readahead-secs", "20")
            }
            else -> {
                setOption("cache-secs", "30")
                setOption("demuxer-max-bytes", "32MiB")
                setOption("demuxer-max-back-bytes", "8MiB")
                setOption("demuxer-readahead-secs", "30")
            }
        }
        // 起播不等缓存攒够：首帧尽快，卡顿时只等 1 秒
        setOption("cache-pause-initial", "no")
        // 375 cache-pause 后等 3 秒缓存再恢复：1 秒口径是
        // 放2秒卡2秒的放大器（攒1秒播、立刻欠载）；UI 转圈另有
        // 持续门槛防闪烁（PlayerScreen bufferingShown）
        setOption("cache-pause-wait", if (lowEndCache) "2.5" else "3")
        setOption("stream-buffer-size", if (lowEndCache || constrainedCache) "2MiB" else "4MiB")
        setOption("network-timeout", "12") // 305 死链快失败换源，原20s
        setOption("hr-seek", "no")
        // 不让 mpv 自己抢音频焦点策略/音量键，UI 层管
        setOption("keep-open", "no")
        setOption("idle", "yes")
        mpv.init()
        observe("pause", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
        observe("paused-for-cache", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
        observe("duration", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
        observe("time-pos", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
        observe("eof-reached", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
        observe("video-params/w", MPVLib.MpvFormat.MPV_FORMAT_INT64)
        observe("video-params/h", MPVLib.MpvFormat.MPV_FORMAT_INT64)
        DiaryStore.add("mpv内核创建（libmpv，加密MP4专用）")
    }

    private fun setOption(name: String, value: String) {
        // setOptionString 返回 mpv error code，个别选项在
        // 本构建不存在（如 curl-enabled）只记一行不阻断
        val code = runCatching { mpv.setOptionString(name, value) }
            .getOrDefault(-1)
        if (code != 0 && name !in OPTIONAL_OPTIONS) {
            DiaryStore.add("mpv选项设置失败：$name code=$code")
        }
    }

    private fun observe(name: String, format: Int) {
        runCatching { mpv.observeProperty(name, format) }
    }

    private fun post(block: () -> Unit) {
        if (released) return
        main.post { if (!released) block() }
    }

    private fun propString(name: String): String =
        runCatching { mpv.getPropertyString(name) }.getOrNull() ?: "?"

    /**
     * 载入耗时日记文本守卫：loadStartedAt 在 release/池复用
     * 时清零、executeLoad 前为 0，停放期迟到的旧代 END 若
     * 直接拿 elapsedRealtime 相减得开机时长（292 日记
     * 319739034ms≈3.7 天）。起始时刻无效/结果异常一律记
     * 未知，不打荒谬值；正常长片 END 在 24h 上限内。
     */
    private fun loadElapsedText(startedAt: Long): String {
        if (startedAt <= 0L) return "未知（无载入起始时刻）"
        val elapsed = SystemClock.elapsedRealtime() - startedAt
        return if (elapsed in 0L..MAX_PLAUSIBLE_LOAD_ELAPSED_MS) {
            "${elapsed}ms"
        } else {
            "未知（起始时刻异常）"
        }
    }

    private fun reportVideoSize() {
        // 285 旧代尺寸不许报给新代 UI（比例错乱）
        if (suppressEndFileCount > 0 || !loadActive) return
        // 300 显示尺寸 dw/dh 含旋转/比例修正,横竖判定认它;
        // 取不到回落编码尺寸 w/h
        val w = runCatching { mpv.getPropertyInt("video-params/dw") }
            .getOrNull()?.takeIf { it > 0 }
            ?: runCatching { mpv.getPropertyInt("video-params/w") }
                .getOrNull() ?: 0
        val h = runCatching { mpv.getPropertyInt("video-params/dh") }
            .getOrNull()?.takeIf { it > 0 }
            ?: runCatching { mpv.getPropertyInt("video-params/h") }
                .getOrNull() ?: 0
        if (w > 0 && h > 0) post { listener.onVideoSize(w, h) }
    }

    /**
     * 装载一条加密 MP4。surface 未就绪时先挂起，attach 后
     * 立即执行（vo=gpu 无 surface 时 loadfile 会起不来或
     * 黑屏）；3 秒仍无 surface 则照样载入（至少出声，
     * surface 到达后 mpv 会补画面）。
     */
    fun load(
        url: String,
        headers: Map<String, String>,
        keyHex: String,
        startMs: Long = 0L,
        loop: Boolean = false,
        autoplay: Boolean = true,
        muted: Boolean = false,
        speed: Float = 1f,
        proxyUrl: String? = null,
        preload: Boolean = false,
        tlsInsecure: Boolean = false,
    ) {
        if (released || parked) return
        // 267 hwdec 成功档记忆：本机 mediacodec 直出若
        // 每条都失败回退 copy，旧版每条重演一遍闪断；
        // 从上次首帧成功的档位起步
        hwdecIndex = lastGoodHwdecIndex
        silentFallbackTried = false
        voReloadCount = 0
        videoReloadCount = 0
        voRecoveryReschedules = 0
        desiredAutoplay = autoplay
        desiredMuted = muted
        val request = LoadRequest(
            url, headers, keyHex, startMs, loop, autoplay,
            muted, speed, proxyUrl, preload, tlsInsecure,
        )
        // 285 挂起请求代次：同 url 二次 load 时旧 surfaceWait
        // 不许提前执行新 pending（旧版只按 url 对号）
        val requestGen = ++loadRequestGeneration
        DiaryStore.add(
            "mpv路由：${if (tlsInsecure) "IP证书线" else "加密MP4"}走libmpv 主机 ${hostOf(url)} " +
                "循环=$loop 起播=${startMs}ms surface=$surfaceAttached " +
                "预载=$preload",
        )
        if (surfaceAttached) {
            surfaceWait?.let { main.removeCallbacks(it) }
            surfaceWait = null
            pendingLoad = null
            executeLoad(request)
        } else {
            pendingLoad = request
            surfaceWait?.let { main.removeCallbacks(it) }
            lateinit var wait: Runnable
            wait = Runnable {
                val pending = pendingLoad
                // 265 日记#164实锤：预载无surface loadfile必
                // Missing surface->vo初始化失败降纯音频，滑到
                // 有声没画面+12s看门狗换源。预载宁可等surface
                // (pager预组合很快挂上)绝不无surface载入；
                // 当前页超时才先行载入保起播。
                // pending 可能已被 play() 改写（autoplay=true/
                // preload=false，对象身份变了），按请求代次对号+
                // 以 pending 现值判预载，不认旧 request
                if (!released && !parked && pending != null &&
                    requestGen == loadRequestGeneration &&
                    !surfaceAttached && !pending.preload
                ) {
                    if (!appForeground) {
                        // 301 后台切集:挂起等回前台attach执行,
                        // 不无surface载入、不触发失败恢复链
                        diaryAggregated(
                            "bg-pending-load",
                            "mpv后台切集挂起：等回前台attach再载入",
                            main,
                        )
                        main.postDelayed(wait, SURFACE_WAIT_MS)
                    } else {
                        DiaryStore.add("mpv等待surface超时，先行载入（画面后补）")
                        pendingLoad = null
                        executeLoad(pending)
                    }
                }
            }
            surfaceWait = wait
            main.postDelayed(wait, SURFACE_WAIT_MS)
        }
    }

    /** current-vo 读不到（"?"=属性不可用）即无 vo，纯音频。 */
    private fun voMissing(): Boolean =
        propString("current-vo") in setOf("", "?", "null")

    /**
     * 285 启用 vo 去重：attach 刚设 vo=gpu 后 executeLoad
     * 立刻再设一次会重建正在初始化的 vo（异步），可能把
     * vo 打回空、整条纯音频。700ms 内只设一次，恢复复检
     * 在 350/1200ms 再判。
     * 同代同来源再加 3.5 秒去重（与 vo 恢复调度同窗口）：
     * attach/play 反复触发时 vo 还在异步初始化、current-vo
     * 仍读空，重复设 vo=gpu 只会反复打断初始化并刷日记；
     * 不同来源（vo复检350 等恢复链）不受此限。detach 后
     * 状态清零，vo=null 的 re-attach 必能重新启用。
     * 日记同类聚合（每来源每分钟一条带合并计数）。
     */
    private fun enableVo(source: String): Boolean {
        if (!surfaceAttached || !voMissing()) return false
        val now = SystemClock.elapsedRealtime()
        if (now - lastVoEnableAt < 700L) return false
        if (source == lastVoEnableSource &&
            loadGeneration == lastVoEnableGeneration &&
            now - lastVoEnableAt < VO_ENABLE_SAME_SOURCE_DEDUP_MS
        ) return false
        lastVoEnableAt = now
        lastVoEnableSource = source
        lastVoEnableGeneration = loadGeneration
        runCatching { mpv.setPropertyString("vo", "gpu") }
        diaryAggregated(
            "enable-vo|$source",
            "mpv启用vo：来源=$source gen=$loadGeneration " +
                "主机 ${hostOf(currentLoad?.url)}",
            main,
        )
        return true
    }

    private fun executeLoad(rawRequest: LoadRequest) {
        if (released || parked) return
        // 266 以 desired 为准：预载挂起期间 play()/setMuted()
        // 已改意向，旧请求的 autoplay/muted/preload 作废
        val request = rawRequest.copy(
            autoplay = desiredAutoplay ?: rawRequest.autoplay,
            muted = desiredMuted ?: rawRequest.muted,
            preload = rawRequest.preload && desiredAutoplay != true,
        )
        // 285 新一代：只有上一代仍活动才欠待吞 END（error/
        // 自然结束已消费 END 后重载不欠）；计数、代次与
        // 本代状态清零同锁原子迁移——旧版 fileLoaded 等
        // 在锁外清，旧代 END 抢在清零前到达会误读旧
        // fileLoaded=true、清掉 suppress 拿旧 END 判新源
        val gen = synchronized(endFileLock) {
            if (loadActive) suppressEndFileCount++
            loadActive = true
            currentLoad = request
            firstFrameSeen = false
            fileLoaded = false
            lastKnownPositionMs = request.startMs.coerceAtLeast(0L)
            lastKnownDurationMs = 0L
            lastEofReached = false
            voRecoveryGeneration = -1L
            // 起始时刻与代次同锁原子迁移：旧版锁外赋值，
            // 旧代 END/loaded 抢在赋值前到达会读到上一代
            // 起始时刻或池复用清零后的 0，耗时日记荒谬
            loadStartedAt = SystemClock.elapsedRealtime()
            ++loadGeneration
        }
        decoderHintSeen = false
        lastErrorLog = ""
        statsCount = 0
        stopStatsDiary()
        // 每条流独立选项：解密密钥/请求头/代理/循环/起播点
        // 都在 loadfile 前重设，上一条的绝不串到下一条
        setOption("hwdec", HWDEC_CHAIN[hwdecIndex])
        setOption("loop-file", if (request.loop) "inf" else "no")
        setOption(
            "start",
            if (request.startMs > 0) {
                (request.startMs / 1000.0).toString()
            } else {
                "none"
            },
        )
        val userAgent = request.headers.entries.firstOrNull {
            it.key.equals("User-Agent", ignoreCase = true)
        }?.value
        setOption("user-agent", userAgent ?: DEFAULT_USER_AGENT)
        val headerFields = request.headers.entries
            .filter { !it.key.equals("User-Agent", ignoreCase = true) }
            .joinToString(",") { (name, value) ->
                // mpv 字符串列表以逗号分隔，Cookie 值常含逗号/
                // 分号：用 %字节数% 长度引用整条，防拆错位
                mpvQuote("$name: $value")
            }
        setOption("http-header-fields", headerFields)
        // 手动代理透传（http-proxy）；直连显式清空防环境
        // 变量残留；auto 不设（mpv 不读 Android 系统代理，
        // 与 ExoPlayer auto 的差异记入已知边界）
        // 261: null 也显式清空，池复用不串上一条手动代理
        setOption("http-proxy", request.proxyUrl ?: "")
        // 369 日记#346-349：366 对普通流显式 tls-verify=yes
        // 把红果全线打死（78 连败、mbedtls flags:8 证书不受
        // 信任、364 同主机首帧正常）。本 libmpv 构建无 CA
        // 证书包，yes=所有 HTTPS 流必拒；366 前不设此项时
        // 实际即不校验。故恒 no 恢复 366 前行为，IP 证书线
        // 与普通加密流同口径；域名严格校验仍由 Exo/模块
        // 请求层承担，mpv 只播模块已取到的流地址。
        setOption("tls-verify", "no")
        setOption(
            "demuxer-lavf-o",
            "seg_max_retry=3,strict=experimental," +
                "buffer_size=1048576,reconnect=1," +
                "reconnect_streamed=1,reconnect_delay_max=5," +
                "probesize=524288,analyzeduration=500000," +
                "allowed_extensions=ALL," +
                "protocol_whitelist=[http,https,tcp,tls,crypto,data,file]" +
                // 无密钥（IP 证书 HLS）不带空 decryption_key，
                // 免 lavf 把空串当密钥报错；tls_verify 同步关
                // 覆盖分片/子列表子请求
                (if (request.keyHex.isNotBlank()) {
                    ",decryption_key=${request.keyHex}"
                } else {
                    ""
                }) +
                (if (request.tlsInsecure) ",tls_verify=0" else ""),
        )
        // 266 vo=gpu 只在缺失时设：已开着再设会重建 vo，
        // 首帧/画面闪断（attach 后同口径）；285 再加 700ms
        // 去重，attach 刚启用不许 loadfile 前重复打断初始化
        enableVo("loadfile前")
        applyAspectMode()
        // 预载限缓存（260 起、262 再收紧）：变当前页 play()
        // 时放宽回当前档。cache-secs 等为 mpv 运行时选项，
        // load 前后改均生效（mpv 手册口径）。
        // 262 预载再收紧：5 秒/8MiB 只够起播，绝不与当前页
        // 抢带宽囤流；当前页 30 秒/32MiB 亦减半
        applyCacheProfile(request.preload)
        DiaryStore.add(
            "mpv载入：gen=$gen 主机 ${hostOf(request.url)} " +
                "预载=${request.preload} surface=$surfaceAttached " +
                "vo=${propString("current-vo")} suppress=$suppressEndFileCount " +
                "起播=${request.startMs}ms",
        )
        runCatching {
            mpv.setPropertyBoolean("pause", !request.autoplay)
            mpv.setPropertyDouble("volume", if (request.muted) 0.0 else 100.0)
            mpv.setPropertyDouble("speed", request.speed.toDouble())
        }
        runCatching { mpv.command(arrayOf("loadfile", request.url, "replace")) }
            .onFailure {
                // 命令本身抛异常不会再有 END_FILE，本代置非活动
                // 防下次 load 误欠 suppress；旧代异常不报新代
                if (gen == loadGeneration) loadActive = false
                DiaryStore.add(
                    "mpv loadfile异常：gen=$gen ${sanitizeLog(it.message ?: "")}",
                )
                post {
                    if (gen == loadGeneration) listener.onError("mpv载入失败")
                }
            }
        // 285 有 surface 的载入一律挂 vo 复检：vo 初始化失败
        // 降纯音频时 350ms 重绑/1200ms 重载，不干等看门狗；
        // vo 正常时复检只读属性不打扰起播
        if (surfaceAttached) scheduleVoRecovery(gen, "loadfile后", false)
    }


    /**
     * 262 静默回退：首帧后 hwdec-current 为 no = 硬解没
     * 真正启用（无 error 日志、旧恢复链永不触发，整条软解
     * 卡顿）。延迟 800ms 复核（避开属性未就绪瞬间），未到
     * 链尾则进一档重载一次；每条流只试一次防循环。379
     * 未知值重试、vo 复检同步核，见下。静默回退重载
     * 每条流只试一次，位置保留整条重载进一档。
     */
    private fun silentHwdecFallback(
        request: LoadRequest,
        actual: String,
        source: String,
    ): Boolean {
        if (silentFallbackTried ||
            hwdecIndex >= HWDEC_CHAIN.lastIndex
        ) return false
        silentFallbackTried = true
        val failed = HWDEC_CHAIN[hwdecIndex]
        hwdecIndex++
        DiaryStore.add(
            "mpv硬解静默回退：$failed 首帧后 hwdec-current=$actual，" +
                "改 ${HWDEC_CHAIN[hwdecIndex]} 重载 来源=$source " +
                "主机 ${hostOf(request.url)}",
        )
        executeLoad(
            (currentLoad ?: request).copy(startMs = positionMs()),
        )
        return true
    }

    private fun scheduleSilentHwdecCheck(attempt: Int, gen: Long) {
        val request = currentLoad ?: return
        if (request.preload || silentFallbackTried) return
        main.postDelayed({
            if (released || gen != loadGeneration || !loadActive ||
                !surfaceAttached || silentFallbackTried ||
                currentLoad?.preload == true
            ) return@postDelayed
            val actual = propString("hwdec-current")
            when {
                actual.startsWith("mediacodec") -> {
                    lastGoodHwdecIndex = hwdecIndex
                    persistLastGoodHwdec(hwdecIndex)
                }
                // 266 只有明确 "no"（真软解）才进一档；
                // 链尾 "no" 是软解兜底档本身，标记已试
                // 防 vo 复检反复核
                actual == "no" -> {
                    if (!silentHwdecFallback(
                            currentLoad ?: request, actual, "首帧复检",
                        )
                    ) {
                        silentFallbackTried = true
                    }
                }
                // 379 "?"（属性读不到）/空/null 是未知不是
                // 软解：旧版查一次就放弃，hwdec 迟到变 "no"
                // 再无人管、整条软解卡顿。800ms 间隔重试
                // 共 4 次，仍未知才放弃（不盲目重载闪断）
                attempt < 3 -> {
                    diaryAggregated(
                        "hwdec-unknown-retry",
                        "mpv hwdec未知重试：gen=$gen " +
                            "hwdec-current=$actual 第${attempt + 1}次",
                        main,
                    )
                    scheduleSilentHwdecCheck(attempt + 1, gen)
                }
                else -> diaryAggregated(
                    "hwdec-unknown-giveup",
                    "mpv hwdec未知放弃：gen=$gen " +
                        "hwdec-current=$actual 重试4次仍未知",
                    main,
                )
            }
        }, 800)
    }

    /** 379 vo 复检（1200/3000ms）同步核 hwdec：旧版只看
     * vo，vo 在但 hwdec 静默变 "no"/未知时复检直接放行。
     * 只在首帧已出（解码器已定型）时核，免起播瞬态误重载；
     * 预载不重载抢带宽，转当前时 play() 再核。 */
    private fun auditHwdecAtVoRecheck(gen: Long, source: String) {
        val request = currentLoad ?: return
        if (request.preload || silentFallbackTried ||
            !firstFrameSeen
        ) return
        when (val actual = propString("hwdec-current")) {
            "no" -> {
                if (!silentHwdecFallback(request, actual, source)) {
                    silentFallbackTried = true
                }
            }
            "", "?", "null" ->
                scheduleSilentHwdecCheck(0, gen)
            else -> if (actual.startsWith("mediacodec")) {
                lastGoodHwdecIndex = hwdecIndex
                persistLastGoodHwdec(hwdecIndex)
            }
        }
    }

    /**
     * 262 周期播放日记：当前页播放中每 5 秒一条（每条流
     * 上限 40 条约 200 秒，防冲掉 500 条环形日记），带硬解/
     * vo/丢帧/缓存水位——253-261 无日记无从定位卡顿，此后
     * 启动补发即可见。预载/暂停不记。
     */
    private fun startStatsDiary() {
        if (statsRunnable != null) return
        val runnable = object : Runnable {
            override fun run() {
                if (released || currentLoad == null) {
                    statsRunnable = null
                    return
                }
                if (currentLoad?.preload != true && firstFrameSeen &&
                    surfaceAttached && isPlaying && statsCount < 40
                ) {
                    statsCount++
                    DiaryStore.add(
                        "mpv播放状态#$statsCount：gen=$loadGeneration 位置=${positionMs()}ms " +
                            "hwdec=${propString("hwdec-current")} " +
                            "vo=${propString("current-vo")} " +
                            "丢帧=${propString("frame-drop-count")} " +
                            "解码丢帧=${propString("decoder-frame-drop-count")} " +
                            "缓存=${propString("demuxer-cache-duration")}s " +
                            "等缓存=${propString("paused-for-cache")}",
                    )
                }
                main.postDelayed(this, 5_000)
            }
        }
        statsRunnable = runnable
        main.postDelayed(runnable, 5_000)
    }

    private fun stopStatsDiary() {
        statsRunnable?.let { main.removeCallbacks(it) }
        statsRunnable = null
    }

    /**
     * 首帧前失败且疑似硬解问题：mediacodec ->
     * mediacodec-copy -> no 逐档重载同一条（位置保留），
     * 全档失败才上报 UI 进恢复链。纯网络错误（文件没载
     * 入且日志无解码线索）不烧 hwdec 档位、直接上报。
     */
    private fun handleLoadError(error: Int, gen: Long, request: LoadRequest) {
        val decoderSuspect = decoderHintSeen
        if (!firstFrameSeen && decoderSuspect &&
            hwdecIndex < HWDEC_CHAIN.lastIndex
        ) {
            val failed = HWDEC_CHAIN[hwdecIndex]
            hwdecIndex++
            DiaryStore.add(
                "mpv硬解回退：gen=$gen $failed 失败（error=$error），" +
                    "改 ${HWDEC_CHAIN[hwdecIndex]} 重载 主机 ${hostOf(request.url)}",
            )
            val resumeMs = maxOf(positionMs(), lastKnownPositionMs)
            main.post {
                // 285 按代校验（旧版 === 被 play() 复制打断，
                // 重载被丢弃且不上报、整页静默卡死）
                if (!released && !parked && gen == loadGeneration) {
                    executeLoad(
                        (currentLoad ?: request).copy(startMs = resumeMs),
                    )
                }
            }
            return
        }
        val detail = lastErrorLog.ifBlank { "mpv加载错误（error=$error）" }
        // 294：预载/可换源恢复的加载错误不落「播放失败：」
        // 触发词，免每次预载挂一条就建失败日记（#231）；
        // 终局失败由 UI 层落触发行
        DiaryStore.add(
            "mpv加载错误：gen=$gen 主机 ${hostOf(request.url)} error=$error " +
                "fileLoaded=$fileLoaded 首帧=$firstFrameSeen " +
                "解码线索=$decoderSuspect 预载=${request.preload} $detail",
        )
        post {
            if (gen == loadGeneration) listener.onError(detail)
        }
    }

    /** 视频尺寸已知（video-params>0）。 */
    fun videoParamsReady(): Boolean {
        if (released) return false
        val w = runCatching { mpv.getPropertyInt("video-params/w") }
            .getOrNull() ?: 0
        val h = runCatching { mpv.getPropertyInt("video-params/h") }
            .getOrNull() ?: 0
        return w > 0 && h > 0
    }

    /** 画面真在出：vo 已开且视频尺寸已知（纯音频 vo 为空）。 */
    fun hasVideoFrame(): Boolean {
        if (released) return false
        if (voMissing()) return false
        return videoParamsReady()
    }

    /** hwdec 实际值有效：mediacodec 已真正启用（"no" 软解/
     * "?" 未知/空都不算）。 */
    fun hwdecActualValid(): Boolean =
        !released && propString("hwdec-current")
            .startsWith("mediacodec")

    /** 379 真实视频帧信号：视频尺寸已知且（vo 已出画或
     * hwdec 实际启用）。位置推进/video-params 单独成立
     * 不算——纯音频位置照样推进、参数 demux 阶段就有，
     * 旧口径认假首帧撤遮挡露黑屏。vo 属性偶发读不到
     * （266）时 hwdec 实际值兜底；软解档 vo 可读走前者。 */
    fun hasRealVideoFrame(): Boolean =
        !released && videoParamsReady() &&
            (!voMissing() || hwdecActualValid())

    /**
     * 379 首帧判定收紧：须真实视频帧信号
     * （hasRealVideoFrame：尺寸+vo 出画/hwdec 实际启用）。
     * 266 的 isPlaying+video-params 口径会认假首帧——纯
     * 音频/vo 未开时位置推进、参数已知，遮挡撤掉露黑屏。
     * 预载暂停 vo+尺寸仍可认（不要求 isPlaying）。
     */
    fun checkFirstFrame(source: String = ""): Boolean {
        // 285 suppress 残留自愈：载入 3 秒后画面已在出，
        // 旧代 END 若会发早已在新代 loaded 前到达，残留
        // 必是 replace 合并未发 END，清掉不挡首帧/真结束
        if (suppressEndFileCount > 0 && loadActive &&
            loadStartedAt > 0L &&
            (SystemClock.elapsedRealtime() - loadStartedAt in
                3_001L..MAX_PLAUSIBLE_LOAD_ELAPSED_MS) &&
            hasRealVideoFrame()
        ) {
            synchronized(endFileLock) { suppressEndFileCount = 0 }
            fileLoaded = true
            DiaryStore.add(
                "mpv suppress残留已清：gen=$loadGeneration 来源=$source",
            )
        }
        // 285 suppress>0 时画面参数可能还是旧代的，不认首帧；
        // END 已消费（loadActive=false）后残留参数不认
        if (released || firstFrameSeen || !surfaceAttached ||
            currentLoad == null || !loadActive ||
            suppressEndFileCount > 0
        ) return firstFrameSeen
        if (!hasRealVideoFrame()) return false
        firstFrameSeen = true
        if (propString("hwdec-current").startsWith("mediacodec")) {
            lastGoodHwdecIndex = hwdecIndex
            persistLastGoodHwdec(hwdecIndex)
        }
        DiaryStore.add(
            "mpv首帧：gen=$loadGeneration 主机 ${hostOf(currentLoad?.url)} " +
                "载入后 ${loadElapsedText(loadStartedAt)} " +
                "来源=$source 预载=${currentLoad?.preload} " +
                "hwdec请求=${HWDEC_CHAIN[hwdecIndex]} " +
                "hwdec实际=${propString("hwdec-current")} " +
                "vo=${propString("current-vo")} " +
                "丢帧=${propString("frame-drop-count")}",
        )
        post { listener.onFirstFrame() }
        scheduleSilentHwdecCheck(0, loadGeneration)
        startStatsDiary()
        return true
    }

    fun attachSurface(surface: Surface) {
        if (released || parked) return
        // 285 surface 身份变化（未 detach 直接换新 surface，
        // PiP/重建）：vo 还绑着旧 surface，current-vo 非空
        // 旧版不恢复、画面黑死。须 vo=null->gpu 重绑。
        val surfaceChanged = attachedSurface != null &&
            attachedSurface !== surface
        attachedSurface = surface
        runCatching { mpv.attachSurface(surface) }
        surfaceAttached = true
        // mpv-android BaseMPVView 口径：attach 后 force-window
        // 保证 vo 往新 surface 渲染
        runCatching { mpv.setPropertyString("force-window", "yes") }
        applyAspectMode()
        val pending = pendingLoad
        if (pending != null) {
            // detach 时 vo=null，池复用引擎 attach 后先恢复
            // vo 再 load，否则整条纯音频；285 enableVo 去重，
            // executeLoad 不再重复打断 vo 初始化
            surfaceWait?.let { main.removeCallbacks(it) }
            surfaceWait = null
            // 285 换了 surface 时 vo 还绑旧 surface（current-vo
            // 非空，enableVo 不动手）：与下方 currentLoad
            // 分支同口径先 null 再 gpu 重绑，否则黑屏
            if (surfaceChanged && !voMissing()) {
                runCatching { mpv.setPropertyString("vo", "null") }
                lastVoEnableAt = 0L
                runCatching { mpv.setPropertyString("vo", "gpu") }
                lastVoEnableAt = SystemClock.elapsedRealtime()
                lastVoEnableSource = "attach换surface"
                lastVoEnableGeneration = loadGeneration
            } else {
                enableVo("attach挂起载入")
            }
            applyAspectMode()
            pendingLoad = null
            executeLoad(pending)
        } else if (currentLoad != null && loadActive &&
            (voMissing() || surfaceChanged)
        ) {
            // 261 首页下滑有声无画根因：下一条预载无 surface
            // 先 loadfile，vo=gpu 初始化失败后 mpv 降为纯
            // 音频，滑到只 attachSurface 不会自己重开 vo。
            // 285 按代调度恢复：预载转当前 play() 复制对象
            // 不再作废；1200ms 时以届时 preload 现值判重载。
            // attach 反复触发（pager detach/attach 循环、多
            // 引擎）时此行曾反复刷日记：同类聚合每分钟一条
            // 带合并计数，恢复动作本身不受聚合影响照常执行
            diaryAggregated(
                "attach-vo-empty|changed=$surfaceChanged",
                "mpv attach时vo为空，重新启用vo：gen=$loadGeneration " +
                    "主机 ${hostOf(currentLoad?.url)} " +
                    "vo=${propString("current-vo")} 换surface=$surfaceChanged " +
                    "fileLoaded=$fileLoaded 首帧=$firstFrameSeen " +
                    "预载=${currentLoad?.preload} 位置=${positionMs()}ms",
                main,
            )
            if (surfaceChanged && !voMissing()) {
                runCatching { mpv.setPropertyString("vo", "null") }
                lastVoEnableAt = 0L
                runCatching { mpv.setPropertyString("vo", "gpu") }
                lastVoEnableAt = SystemClock.elapsedRealtime()
                lastVoEnableSource = "attach换surface"
                lastVoEnableGeneration = loadGeneration
            } else {
                // detach 后 lastVoEnableAt 已清零，必能启用
                enableVo("attach恢复")
            }
            applyAspectMode()
            scheduleVoRecovery(loadGeneration, "attach", surfaceChanged)
        }
        checkFirstFrame("attach")
        // 266 attach 后 300/800ms 复检：vo 重开/首帧信号
        // 都是异步的，attach 瞬间查不到不等于没画面，
        // 别等 UI 轮询/看门狗才撤海报
        for (delayMs in longArrayOf(100L, 200L, 400L, 800L)) { // 305 首帧认帧加密，少晚一拍
            main.postDelayed({
                if (!released && surfaceAttached &&
                    attachedSurface === surface
                ) {
                    checkFirstFrame("attach+${delayMs}ms")
                }
            }, delayMs)
        }
    }

    /**
     * 285 vo 恢复复检（按代去重，3.5 秒后可重调度）：
     * 350ms vo 仍空且文件已载入 -> vid=auto+video-reload
     * 重绑视频轨（vo 失败时视频轨已被禁用，只开 vo 不出画）；
     * 1200ms 仍空且非预载 -> 整条重载兜底（位置保留）；
     * 文件未载入（慢网）不重载打断取流，延到 3000ms 再判；
     * 预载不重载抢带宽，清去重等 play() 转当前再触发。
     * forceFrameCheck=surface 换绑场景：vo 非空但无帧也干预。
     */
    private fun scheduleVoRecovery(
        gen: Long,
        source: String,
        forceFrameCheck: Boolean,
    ) {
        val now = SystemClock.elapsedRealtime()
        if (voRecoveryGeneration == gen &&
            now - voRecoveryStartedAt < 3_500L
        ) return
        voRecoveryGeneration = gen
        voRecoveryStartedAt = now
        val epoch = voRecoveryEpoch
        fun stillValid(): Boolean = !released && !parked &&
            gen == loadGeneration && epoch == voRecoveryEpoch &&
            loadActive && surfaceAttached &&
            currentLoad != null
        fun needsRecovery(): Boolean =
            voMissing() || (forceFrameCheck && !hasVideoFrame())
        // 379 video-reload 退避：已重绑次数越多等越久
        // （350/700/1400/2800ms），上限在 runnable 内判
        val videoReloadDelay =
            350L shl videoReloadCount.coerceAtMost(3)
        main.postDelayed({
            if (!stillValid()) return@postDelayed
            if (!needsRecovery()) {
                checkFirstFrame("vo复检350")
                return@postDelayed
            }
            // 未载入时 vo 本就可能未初始化，不 video-reload
            // 打断 opening；1200/3000ms 阶段再判
            if (!fileLoaded && positionMs() <= 0L) return@postDelayed
            // 379 video-reload 上限 3 次/条：超限不再重绑，
            // 交 1200/3000ms 整条重载（已有 2 次上限）与
            // UI 看门狗恢复链，不无限闪断
            if (videoReloadCount >= 3) {
                diaryAggregated(
                    "video-reload-cap",
                    "mpv video-reload已达上限3次：gen=$gen " +
                        "来源=$source vo=${propString("current-vo")}",
                    main,
                )
                return@postDelayed
            }
            videoReloadCount++
            DiaryStore.add(
                "mpv vo复检350仍无画面：gen=$gen 来源=$source " +
                    "vo=${propString("current-vo")} " +
                    "尺寸就绪=${videoParamsReady()} 预载=${currentLoad?.preload} " +
                    "位置=${positionMs()}ms，video-reload重绑" +
                    "第$videoReloadCount 次",
            )
            enableVo("vo复检350")
            runCatching { mpv.setPropertyString("vid", "auto") }
            runCatching { mpv.command(arrayOf("video-reload")) }
            // seek exact 逼帧：暂停时必 seek；播放中只在
            // 缓存领先时 seek，低速不丢缓存反复转圈
            val pos = positionMs()
            if (!isPlaying || bufferedMs() > pos + 1_000L) {
                runCatching {
                    mpv.command(
                        arrayOf(
                            "seek", (pos / 1000.0).toString(),
                            "absolute+exact",
                        ),
                    )
                }
            }
        }, videoReloadDelay)
        for (delayMs in longArrayOf(1_200L, 3_000L)) {
            main.postDelayed({
                if (!stillValid()) return@postDelayed
                if (!needsRecovery()) {
                    // 379 复检同步核 hwdec（旧版只看 vo 直接
                    // 放行，hwdec 静默 "no"/未知无人管）
                    auditHwdecAtVoRecheck(gen, "vo复检${delayMs}ms")
                    checkFirstFrame("vo复检${delayMs}ms")
                    return@postDelayed
                }
                if (!fileLoaded && positionMs() <= 0L) {
                    if (delayMs >= 3_000L) {
                        voRecoveryGeneration = -1L
                        // 285 慢网文件未载入不等于 vo 没问题：
                        // 延后重挂复检（上限 4 轮约 12s），
                        // 否则载入后纯音频只剩 8s 看门狗换源
                        if (voRecoveryReschedules < 4) {
                            voRecoveryReschedules++
                            DiaryStore.add(
                                "mpv vo复检延后(文件未载入)：gen=$gen " +
                                    "第$voRecoveryReschedules 轮 " +
                                    "vo=${propString("current-vo")}",
                            )
                            scheduleVoRecovery(gen, source, forceFrameCheck)
                        } else {
                            DiaryStore.add(
                                "mpv vo复检放弃(文件未载入)：gen=$gen 来源=$source " +
                                    "vo=${propString("current-vo")}",
                            )
                        }
                    }
                    return@postDelayed
                }
                if (currentLoad?.preload == true) {
                    // 预载不整条重载；清去重，play() 转当前
                    // 时重新触发恢复（285 身份失效修复配套）
                    voRecoveryGeneration = -1L
                    DiaryStore.add(
                        "mpv vo复检预载暂缓重载：gen=$gen 来源=$source " +
                            "vo=${propString("current-vo")}",
                    )
                    return@postDelayed
                }
                if (voReloadCount >= 2) {
                    voRecoveryGeneration = -1L
                    DiaryStore.add(
                        "mpv vo恢复放弃(重载已$voReloadCount 次)：gen=$gen " +
                            "来源=$source vo=${propString("current-vo")}",
                    )
                    return@postDelayed
                }
                voReloadCount++
                DiaryStore.add(
                    "mpv vo恢复失败，整条重载兜底：gen=$gen 来源=$source " +
                        "第$voReloadCount 次 vo=${propString("current-vo")} " +
                        "位置=${positionMs()}ms",
                )
                val request = currentLoad ?: return@postDelayed
                executeLoad(request.copy(startMs = positionMs()))
            }, delayMs)
        }
    }

    /** surface 尺寸必须告知 mpv（256 布局修复）：不设
     * android-surface-size，vo 按默认/旧尺寸渲染，比例、
     * 黑边、横竖屏、PiP 全错且缩放浪费。 */
    fun setSurfaceSize(width: Int, height: Int) {
        if (released || width <= 0 || height <= 0) return
        runCatching {
            mpv.setPropertyString("android-surface-size", "${width}x$height")
        }
    }

    fun detachSurface(surface: Surface? = null) {
        if (released) return
        // 266 身份校验：传了 surface 就只摘这一张，晚到的
        // 旧 detach 不许把新 surface 的 vo 关掉
        if (surface != null && attachedSurface !== surface) return
        attachedSurface = null
        surfaceAttached = false
        // 285 detach 后 vo 必空：清恢复去重与启用节流，
        // 下次 attach 同代也能重新启用+调度恢复；
        // epoch 递增作废旧恢复链的延迟 runnable，防
        // re-attach 后新旧两条链叠加重复干预
        voRecoveryGeneration = -1L
        voRecoveryEpoch++
        lastVoEnableAt = 0L
        lastVoEnableSource = null
        lastVoEnableGeneration = -1L
        // mpv-android 口径：先 vo=null 等 VO 反初始化完成
        // 再 detach，否则下次 attach vo 仍绑死旧 surface
        runCatching { mpv.setPropertyString("vo", "null") }
        runCatching { mpv.detachSurface() }
    }

    /**
     * 缓存档：预载 5s/8MiB 不与当前页抢带宽（两档同）；
     * 当前页正常档 30s/32MiB，低端档 15s/16MiB
     * （32 位盒子单引擎缓存上限减半，见 LowEndTier）。
     */
    private fun applyCacheProfile(preload: Boolean) {
        when {
            // 原盘大缓存流畅：120s/256MiB 深垫子
            // （低端机减半防 OOM）
            !preload && PlaybackTuning.remuxMode -> {
                if (lowEndCache) {
                    setOption("cache-secs", "60")
                    setOption("demuxer-max-bytes", "96MiB")
                    setOption("demuxer-max-back-bytes", "8MiB")
                    setOption("demuxer-readahead-secs", "60")
                } else {
                    setOption("cache-secs", "120")
                    setOption("demuxer-max-bytes", "256MiB")
                    setOption("demuxer-max-back-bytes", "16MiB")
                    setOption("demuxer-readahead-secs", "120")
                }
            }
            preload -> {
                setOption("cache-secs", "5")
                setOption("demuxer-max-bytes", "8MiB")
                setOption("demuxer-max-back-bytes", "2MiB")
                setOption("demuxer-readahead-secs", "5")
            }
            lowEndCache -> {
                setOption("cache-secs", "12")
                setOption("demuxer-max-bytes", "24MiB")
                setOption("demuxer-max-back-bytes", "2MiB")
                setOption("demuxer-readahead-secs", "12")
            }
            constrainedCache -> {
                setOption("cache-secs", "20")
                setOption("demuxer-max-bytes", "48MiB")
                setOption("demuxer-max-back-bytes", "4MiB")
                setOption("demuxer-readahead-secs", "20")
            }
            else -> {
                setOption("cache-secs", "30")
                setOption("demuxer-max-bytes", "32MiB")
                setOption("demuxer-max-back-bytes", "8MiB")
                setOption("demuxer-readahead-secs", "30")
            }
        }
    }

    fun play() {
        if (released || parked) return
        desiredAutoplay = true
        // 266 同步改写挂起的预载请求：变当前后 attach 才
        // executeLoad 时按新意向播+出声，不被旧
        // autoplay=false/muted=true 暂停在 0 秒
        pendingLoad = pendingLoad?.copy(
            autoplay = true, preload = false,
            muted = desiredMuted ?: pendingLoad?.muted ?: false,
        )
        // 285 surface 已挂却还有挂起载入（attach/load 时序
        // 错位）直接执行，不等 surfaceWait 超时先行载入
        val pending = pendingLoad
        if (pending != null && surfaceAttached) {
            surfaceWait?.let { main.removeCallbacks(it) }
            surfaceWait = null
            pendingLoad = null
            enableVo("play挂起载入")
            executeLoad(pending)
        }
        // 预载页变当前页：缓存上限放宽回正常档（见 executeLoad）
        if (currentLoad?.preload == true) {
            applyCacheProfile(preload = false)
            currentLoad = currentLoad?.copy(
                preload = false, autoplay = true,
                muted = desiredMuted ?: currentLoad?.muted ?: false,
            )
            DiaryStore.add(
                "mpv预载转当前：gen=$loadGeneration 主机 ${hostOf(currentLoad?.url)} " +
                    "预载后 ${loadElapsedText(loadStartedAt)} " +
                    "vo=${propString("current-vo")} surface=$surfaceAttached",
            )
            // 379 预载期首帧的 hwdec 复检被 preload 挡掉，
            // 转当前后补核（未知重试/"no" 静默回退）
            if (firstFrameSeen) {
                scheduleSilentHwdecCheck(0, loadGeneration)
            }
        }
        // 285 转当前/恢复播放时 vo 空（预载期恢复暂缓或
        // 失败）立即重新启用+调度，不等下次 attach；
        // 去重保证普通 play() 不重复打扰
        if (surfaceAttached && loadActive && currentLoad != null &&
            voMissing()
        ) {
            enableVo("play恢复")
            scheduleVoRecovery(loadGeneration, "play", false)
        }
        runCatching { mpv.setPropertyBoolean("pause", false) }
    }

    fun pause() {
        if (released) return
        desiredAutoplay = false
        pendingLoad = pendingLoad?.copy(autoplay = false)
        runCatching { mpv.setPropertyBoolean("pause", true) }
    }

    val isPlaying: Boolean
        get() = !released &&
            runCatching { mpv.getPropertyBoolean("pause") }.getOrNull() == false

    val isBuffering: Boolean
        get() = !released &&
            runCatching { mpv.getPropertyBoolean("paused-for-cache") }
                .getOrNull() == true

    fun positionMs(): Long {
        if (released) return 0L
        val sec = runCatching { mpv.getPropertyDouble("time-pos") }
            .getOrNull() ?: return 0L
        return (sec * 1000).toLong().coerceAtLeast(0L)
    }

    fun durationMs(): Long {
        if (released) return 0L
        val sec = runCatching { mpv.getPropertyDouble("duration") }
            .getOrNull() ?: return 0L
        return (sec * 1000).toLong().coerceAtLeast(0L)
    }

    /** 已缓冲到的位置（demuxer-cache-time），进度条缓冲段用。 */
    fun bufferedMs(): Long {
        if (released) return 0L
        val sec = runCatching { mpv.getPropertyDouble("demuxer-cache-time") }
            .getOrNull() ?: return positionMs()
        return (sec * 1000).toLong().coerceAtLeast(positionMs())
    }

    fun seekTo(ms: Long) {
        if (released) return
        runCatching {
            mpv.command(
                arrayOf("seek", (ms.coerceAtLeast(0L) / 1000.0).toString(), "absolute"),
            )
        }
    }

    fun seekBy(deltaMs: Long) {
        if (released) return
        runCatching {
            mpv.command(
                arrayOf("seek", (deltaMs / 1000.0).toString(), "relative"),
            )
        }
    }

    fun setSpeed(speed: Float) {
        if (!released) {
            runCatching { mpv.setPropertyDouble("speed", speed.toDouble()) }
        }
    }

    fun setMuted(muted: Boolean) {
        if (released) return
        desiredMuted = muted
        pendingLoad = pendingLoad?.copy(muted = muted)
        runCatching {
            mpv.setPropertyDouble("volume", if (muted) 0.0 else 100.0)
        }
    }

    /** fit=等比留黑边 / fill=裁切填满(panscan) / stretch=拉伸。 */
    fun setAspectMode(mode: String) {
        aspectMode = mode
        applyAspectMode()
    }

    private fun applyAspectMode() {
        if (released) return
        runCatching {
            // 固定比例档走 video-aspect-override（-1=不覆盖）
            val override = when (aspectMode) {
                "4:3" -> 4.0 / 3.0
                "16:9" -> 16.0 / 9.0
                else -> -1.0
            }
            mpv.setPropertyDouble("video-aspect-override", override)
            when (aspectMode) {
                "fill" -> {
                    mpv.setPropertyBoolean("keepaspect", true)
                    mpv.setPropertyDouble("panscan", 1.0)
                }
                "stretch" -> {
                    mpv.setPropertyBoolean("keepaspect", false)
                    mpv.setPropertyDouble("panscan", 0.0)
                }
                else -> {
                    mpv.setPropertyBoolean("keepaspect", true)
                    mpv.setPropertyDouble("panscan", 0.0)
                }
            }
        }
    }

    /** 画面 EQ：mpv brightness/contrast/saturation 同为 -100..100。 */
    fun setPictureEq(brightness: Int, contrast: Int, saturation: Int) {
        if (released) return
        runCatching {
            mpv.setPropertyInt("brightness", brightness)
            mpv.setPropertyInt("contrast", contrast)
            mpv.setPropertyInt("saturation", saturation)
            // 527 超分锐化：mpv vf unsharp 轻锐化，
            // 关则摘滤镜；失败静默不挡播
            if (PlaybackTuning.superResolutionSharpen) {
                mpv.setPropertyString(
                    "vf", "lavfi=[unsharp=5:5:0.8:5:5:0.0]",
                )
            } else {
                mpv.setPropertyString("vf", "")
            }
        }
    }


    /**
     * 释放回单例池（256 起播优化）：libmpv 创建+init 是
     * 起播大头，feed 每滑一页/进详情都重建太慢。停播摘
     * surface 后停放复用，下次 create 换 listener 直接
     * load；池满（已有停放）才真销毁。
     */
    fun release() {
        if (released || parked) return
        surfaceWait?.let { main.removeCallbacks(it) }
        surfaceWait = null
        stopStatsDiary()
        pendingLoad = null
        // 285 只有活动载入 stop 才欠 END；已结束/已报错后
        // release 不欠，suppress 不带到池复用新源吞真结束。
        // 代次递增作废所有延迟回调（vo恢复/静默回退/上报）
        synchronized(endFileLock) {
            if (loadActive) suppressEndFileCount++
            loadActive = false
            loadGeneration++
        }
        currentLoad = null
        surfaceAttached = false
        attachedSurface = null
        voRecoveryGeneration = -1L
        voRecoveryEpoch++
        lastVoEnableAt = 0L
        lastVoEnableSource = null
        lastVoEnableGeneration = -1L
        lastKnownPositionMs = 0L
        lastKnownDurationMs = 0L
        lastEofReached = false
        // 266 池复用状态清零：desired/首帧/硬解档/错误
        // 线索一律不带到下一条（suppressEndFileCount 除外，
        // 它是防迟到 END_FILE 误杀新源的保护计数）
        desiredAutoplay = null
        desiredMuted = null
        firstFrameSeen = false
        fileLoaded = false
        decoderHintSeen = false
        silentFallbackTried = false
        videoReloadCount = 0
        hwdecIndex = 0
        lastErrorLog = ""
        statsCount = 0
        loadStartedAt = 0L
        aspectMode = "fit"
        listener = object : Listener {}
        runCatching { mpv.command(arrayOf("stop")) }
        runCatching { mpv.setPropertyString("vo", "null") }
        runCatching { mpv.detachSurface() }
        synchronized(poolLock) {
            // 305 停放2台（feed当前+下一页各一台免冷建）；
            // 低端档停放1台，少一份常驻 native 内存。
            if (parkedEngines.size < parkLimit() &&
                this !in parkedEngines
            ) {
                parked = true
                parkedEngines.add(this)
                return
            }
        }
        released = true
        runCatching { mpv.removeObserver(observer) }
        runCatching { mpv.removeLogObserver(logObserver) }
        runCatching { mpv.destroy() }
    }

    companion object {
        // 262: mediacodec 直出优先（旧 copy 首选每帧 CPU 拷贝，
        // 首页卡顿主因）；copy 仅作回退，no 为软解兜底
        private val HWDEC_CHAIN = listOf("mediacodec", "mediacodec-copy", "no")
        private val OPTIONAL_OPTIONS = setOf("curl-enabled", "cache-pause-initial", "profile", "stream-buffer-size", "hr-seek")
        // 同类日记聚合窗口：每签名每分钟最多一条（首条必记，
        // 窗口末汇总合并条数）；签名表上限防 distinct 错误
        // 无界增长，超限淘汰最久未记的签名
        private const val DIARY_AGG_WINDOW_MS = 60_000L
        private const val MAX_DIARY_AGGREGATES = 64
        private const val VO_ENABLE_SAME_SOURCE_DEDUP_MS = 3_500L
        private const val MAX_PLAUSIBLE_LOAD_ELAPSED_MS =
            24L * 60L * 60L * 1_000L
        private const val SURFACE_WAIT_MS = 3_000L
        private const val DEFAULT_USER_AGENT =
            "Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"

        @Volatile private var lastGoodHwdecIndex = 0
        private val poolLock = Any()
        private val parkedEngines = ArrayDeque<MpvEngine>()

        // 低端档状态（create/prewarm 时按 LowEndTier 定，
        // 进程内不变）：预热/停放台数与缓存档共用一份。
        @Volatile private var lowEndCache = false
        @Volatile private var constrainedCache = false
        @Volatile private var appContextRef: Context? = null
        @Volatile private var companionStateReady = false

        private fun parkLimit(): Int = if (lowEndCache) 1 else 2

        // 落盘硬解档有效期：瞬时失败（驱动忙/内存紧）降的
        // 档不能永久软解，过期后逐档上探更高档；系统指纹
        // 变了（OTA/换固件）直接从最高档重探。探失败仍有
        // 逐档回退兜底，成功档重新落盘刷新时间戳。
        private const val HWDEC_PERSIST_TTL_MS =
            30L * 24L * 60L * 60L * 1_000L

        /**
         * 首次 create/prewarm 时定低端档、读落盘的成功硬解
         * 档、注册内存回收回调。硬解档落盘：盒子每次冷启
         * 不再从 mediacodec 直出重演一遍回退闪断（成功档
         * 进程内记忆的持久化版）。落盘带时间戳+系统指纹：
         * 超 TTL 逐档上探一档、指纹变从最高档重探，防
         * 瞬时失败把设备永久钉在软解档。
         */
        private fun ensureCompanionState(context: Context) {
            if (companionStateReady) return
            synchronized(poolLock) {
                if (companionStateReady) return
                val app = context.applicationContext
                appContextRef = app
                lowEndCache = LowEndTier.isLowEnd(app)
                constrainedCache = !lowEndCache &&
                    LowEndTier.isConstrained(app)
                lastGoodHwdecIndex = runCatching {
                    val prefs = app.getSharedPreferences(
                        "mpv_engine", Context.MODE_PRIVATE,
                    )
                    val saved = prefs.getInt(
                        "lastGoodHwdecIndex", 0,
                    ).coerceIn(0, HWDEC_CHAIN.lastIndex)
                    if (saved == 0) {
                        0
                    } else if (
                        prefs.getString(
                            "lastGoodHwdecFingerprint", null,
                        ) != Build.FINGERPRINT
                    ) {
                        // 系统升级/换固件或旧版无指纹记录：
                        // 解码能力可能已变，从最高档重探
                        0
                    } else if (
                        System.currentTimeMillis() -
                        prefs.getLong(
                            "lastGoodHwdecAtMs", 0L,
                        ) > HWDEC_PERSIST_TTL_MS
                    ) {
                        // 过期逐档上探一档，不一次跳回最高
                        // 档重演整条回退闪断
                        saved - 1
                    } else {
                        saved
                    }
                }.getOrDefault(0)
                    .coerceIn(0, HWDEC_CHAIN.lastIndex)
                runCatching {
                    app.registerComponentCallbacks(
                        trimCallbacks,
                    )
                }
                companionStateReady = true
            }
        }

        private fun persistLastGoodHwdec(index: Int) {
            val app = appContextRef ?: return
            runCatching {
                app.getSharedPreferences(
                    "mpv_engine", Context.MODE_PRIVATE,
                ).edit()
                    .putInt("lastGoodHwdecIndex", index)
                    .putLong(
                        "lastGoodHwdecAtMs",
                        System.currentTimeMillis(),
                    )
                    .putString(
                        "lastGoodHwdecFingerprint",
                        Build.FINGERPRINT,
                    )
                    .apply()
            }
        }

        // 内存吃紧时销毁停放引擎（此前 mpv 池无 trim 回收，
        // 低端盒子后台被系统杀进程前先自救一份常驻内存）。
        private val trimCallbacks = object : ComponentCallbacks2 {
            override fun onTrimMemory(level: Int) {
                if (level >=
                    ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW
                ) {
                    destroyParkedEngines()
                }
            }

            override fun onLowMemory() {
                destroyParkedEngines()
            }

            override fun onConfigurationChanged(
                newConfig: Configuration,
            ) = Unit
        }

        private fun destroyParkedEngines() {
            val drained = synchronized(poolLock) {
                val copy = parkedEngines.toList()
                parkedEngines.clear()
                copy
            }
            drained.forEach { engine ->
                engine.parked = false
                engine.released = true
                runCatching {
                    engine.mpv.removeObserver(engine.observer)
                }
                runCatching {
                    engine.mpv.removeLogObserver(
                        engine.logObserver,
                    )
                }
                runCatching { engine.mpv.destroy() }
            }
            if (drained.isNotEmpty()) {
                DiaryStore.add(
                    "mpv内存回收：销毁停放引擎 ${drained.size} 台",
                )
            }
        }

        // 同类日记聚合（全局跨代/跨引擎：feed 多引擎多条流
        // 各记各的正是刷屏来源）。key -> 状态；首条立即记，
        // 窗口内重复只计数，窗口末由主线程汇总一条带合并
        // 条数，持续刷屏时约每分钟一条。sample 始终更新为
        // 最新一条，汇总行字段不陈旧。
        private class DiaryAggregate(
            var lastDiaryAt: Long,
            var sample: String,
            var suppressed: Int = 0,
            var flushScheduled: Boolean = false,
        )

        private val diaryAggLock = Any()
        private val diaryAggregates =
            LinkedHashMap<String, DiaryAggregate>()
        private val LOG_HEX_REGEX = Regex("0x[0-9a-f]+")
        private val LOG_DIGIT_REGEX = Regex("\\d+")

        /** mpv 日志聚合签名：数字/十六进制归一，POC 号等
         * 逐帧变化的数值不拆成不同签名。 */
        private fun logSignature(prefix: String, clean: String): String =
            "mpvlog|$prefix|" + clean.lowercase(Locale.US)
                .replace(LOG_HEX_REGEX, "0x#")
                .replace(LOG_DIGIT_REGEX, "#")

        private fun diaryAggregated(
            key: String,
            message: String,
            handler: Handler,
        ) {
            var toWrite: String? = null
            var scheduleFlush = false
            synchronized(diaryAggLock) {
                val now = SystemClock.elapsedRealtime()
                val state = diaryAggregates[key]
                if (state == null) {
                    diaryAggregates[key] = DiaryAggregate(
                        lastDiaryAt = now,
                        sample = message,
                        flushScheduled = true,
                    )
                    toWrite = message
                    scheduleFlush = true
                    if (diaryAggregates.size > MAX_DIARY_AGGREGATES) {
                        val oldestKey = diaryAggregates.entries
                            .filter { it.key != key }
                            .minByOrNull { it.value.lastDiaryAt }
                            ?.key
                        if (oldestKey != null) {
                            diaryAggregates.remove(oldestKey)
                        }
                    }
                } else {
                    state.sample = message
                    if (now - state.lastDiaryAt >= DIARY_AGG_WINDOW_MS) {
                        toWrite = if (state.suppressed > 0) {
                            "$message（同类聚合：${state.suppressed}" +
                                "条已合并未逐条记）"
                        } else {
                            message
                        }
                        state.suppressed = 0
                        state.lastDiaryAt = now
                        if (!state.flushScheduled) {
                            state.flushScheduled = true
                            scheduleFlush = true
                        }
                    } else {
                        state.suppressed++
                    }
                }
            }
            toWrite?.let { DiaryStore.add(it) }
            if (scheduleFlush) {
                handler.postDelayed(
                    { flushDiaryAggregate(key, handler) },
                    DIARY_AGG_WINDOW_MS,
                )
            }
        }

        private fun flushDiaryAggregate(key: String, handler: Handler) {
            var toWrite: String? = null
            var rescheduleMs = 0L
            synchronized(diaryAggLock) {
                val state = diaryAggregates[key] ?: return
                val now = SystemClock.elapsedRealtime()
                val elapsed = now - state.lastDiaryAt
                if (elapsed < DIARY_AGG_WINDOW_MS) {
                    // 窗口内刚记过（到达触发的汇总），等满窗口
                    // 再汇总，避免一分钟内连记两条
                    rescheduleMs = DIARY_AGG_WINDOW_MS - elapsed
                } else {
                    state.flushScheduled = false
                    if (state.suppressed > 0) {
                        toWrite = "${state.sample}（同类聚合汇总：" +
                            "${state.suppressed}条已合并未逐条记）"
                        state.suppressed = 0
                        state.lastDiaryAt = now
                    }
                }
            }
            toWrite?.let { DiaryStore.add(it) }
            if (rescheduleMs > 0L) {
                handler.postDelayed(
                    { flushDiaryAggregate(key, handler) },
                    rescheduleMs,
                )
            }
        }

        /** 应用启动后后台预热引擎进池，首播+预载免 init。 */
        fun prewarm(context: Context) {
            ensureCompanionState(context)
            Thread {
                // 305 预热2台：feed 当前页与下一页预载各需一台，
                // 原只预热1台，预载引擎现冷建文件载入慢一倍。
                // 低端档预热1台（TV 无 feed 第二台纯浪费）。
                repeat(parkLimit()) {
                    synchronized(poolLock) {
                        if (parkedEngines.size >= parkLimit()) {
                            return@Thread
                        }
                    }
                    create(context, object : Listener {})?.release()
                }
            }.apply { isDaemon = true; name = "mpv-prewarm" }.start()
        }

        /** 创建失败（.so 缺失/ABI 不符）返回 null，UI 走恢复链。 */
        fun create(context: Context, listener: Listener): MpvEngine? {
            ensureCompanionState(context)
            synchronized(poolLock) {
                parkedEngines.removeLastOrNull()?.let { engine ->
                    engine.parked = false
                    engine.listener = listener
                    // 266 池复用状态清零（release 已清一遍，
                    // 取出时再清防停放期间迟到事件写脏）
                    engine.hwdecIndex = 0
                    engine.firstFrameSeen = false
                    engine.fileLoaded = false
                    engine.decoderHintSeen = false
                    engine.silentFallbackTried = false
                    engine.videoReloadCount = 0
                    engine.desiredAutoplay = null
                    engine.desiredMuted = null
                    engine.attachedSurface = null
                    engine.surfaceAttached = false
                    engine.lastErrorLog = ""
                    engine.statsCount = 0
                    engine.loadStartedAt = 0L
                    engine.aspectMode = "fit"
                    engine.currentLoad = null
                    engine.pendingLoad = null
                    // 285 suppress 不清：stop 的迟到 END 可能
                    // 在复用后才到，靠它吞；loadActive 已在
                    // release 置假，新载入不额外欠
                    engine.loadActive = false
                    engine.voRecoveryGeneration = -1L
                    engine.lastVoEnableAt = 0L
                    engine.lastVoEnableSource = null
                    engine.lastVoEnableGeneration = -1L
                    engine.lastKnownPositionMs = 0L
                    engine.lastKnownDurationMs = 0L
                    engine.lastEofReached = false
                    return engine
                }
            }
            return runCatching {
                MPVLib.create(context.applicationContext)?.let {
                    MpvEngine(it, listener)
                }
            }.onFailure {
                DiaryStore.add(
                    "mpv内核创建失败：${it.javaClass.simpleName} " +
                        sanitizeLog(it.message ?: ""),
                )
            }.getOrNull()
        }

        private fun hostOf(url: String?): String =
            url?.let { runCatching { URI(it).host }.getOrNull() }
                ?.ifBlank { null } ?: "?"

        /** mpv 选项字符串长度引用：%字节数%原文。 */
        private fun mpvQuote(text: String): String =
            "%${text.toByteArray(Charsets.UTF_8).size}%$text"

        /** 日记脱敏：地址/密钥/凭证头值一律不进日志。 */
        fun sanitizeLog(raw: String): String = raw
            .replace(Regex("https?://\\S+"), "<地址>")
            .replace(Regex("(?i)decryption_key=[0-9a-fx]+"), "decryption_key=<已隐藏>")
            .replace(
                Regex("(?i)(cookie|authorization|token|key)[:=]\\s*[^\\s,;]+"),
                "$1=<已隐藏>",
            )
            .trim()
            .take(300)
    }
}
