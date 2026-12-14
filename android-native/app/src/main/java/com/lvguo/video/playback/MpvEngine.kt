package com.lvguo.video.playback

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import com.lvguo.video.data.DiaryStore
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
    )

    private val main = Handler(Looper.getMainLooper())
    @Volatile private var released = false
    @Volatile private var surfaceAttached = false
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
    @Volatile private var suppressEndFileCount = 0
    @Volatile private var parked = false
    private var surfaceWait: Runnable? = null
    @Volatile private var decoderHintSeen = false
    @Volatile private var lastErrorLog = ""
    @Volatile private var aspectMode = "fit"
    private var logDiaryCount = 0
    @Volatile private var silentFallbackTried = false
    private var statsCount = 0
    private var statsRunnable: Runnable? = null

    private val observer = object : MPVLib.EventObserver {
        override fun event(eventId: Int) {
            when (eventId) {
                MPVLib.MpvEvent.MPV_EVENT_FILE_LOADED -> {
                    fileLoaded = true
                    DiaryStore.add(
                        "mpv文件已载入：主机 ${hostOf(currentLoad?.url)} " +
                            "耗时 ${SystemClock.elapsedRealtime() - loadStartedAt}ms",
                    )
                    reportVideoSize()
                }
                MPVLib.MpvEvent.MPV_EVENT_PLAYBACK_RESTART -> {
                    // load/seek 后首帧真正上屏的信号（mpv 语义）；
                    // 无 surface 的预载 restart 不算首帧（261 修
                    // 首页下滑有声无画：预载 vo 初始化失败变纯
                    // 音频，旧版仍报首帧撤海报只剩黑 surface）
                    checkFirstFrame("restart")
                    post { listener.onBufferingChanged(false) }
                }
                MPVLib.MpvEvent.MPV_EVENT_VIDEO_RECONFIG -> {
                    reportVideoSize()
                    // 263: restart 可能在 surface 挂上前已发过，
                    // 之后不再补发——画面已出声也出了，海报+转圈
                    // 却一直盖着。reconfig 时 vo 在+有视频尺寸
                    // 即认首帧。
                    checkFirstFrame("reconfig")
                }
                MPVLib.MpvEvent.MPV_EVENT_END_FILE -> {
                    if (suppressEndFileCount > 0) {
                        suppressEndFileCount--
                    } else if (!released && currentLoad != null) {
                        // 1.0.0 无 reason：以 eof-reached / 播放
                        // 位置贴近时长判自然结束，其余按失败进
                        // 恢复链（error 码未知，记 -1，细节看
                        // mpv 日志行）。
                        val dur = durationMs()
                        val pos = positionMs()
                        val eof = runCatching {
                            mpv.getPropertyBoolean("eof-reached")
                        }.getOrNull() == true
                        if (eof || (dur > 0 && pos >= dur - 1_500)) {
                            post { listener.onEnded() }
                        } else {
                            handleLoadError(-1)
                        }
                    }
                }
            }
        }

        override fun eventProperty(property: String) = Unit

        override fun eventProperty(property: String, value: Long) {
            if (property == "video-params/w" || property == "video-params/h") {
                reportVideoSize()
            }
        }

        override fun eventProperty(property: String, value: Double) = Unit

        override fun eventProperty(property: String, value: Boolean) {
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
            // 只收 error/fatal 进日记且限量：mpv warn 刷屏会
            // 把 500 条日记上限冲掉，排查反而没线索
            if (level <= MPVLib.MpvLogLevel.MPV_LOG_LEVEL_ERROR) {
                lastErrorLog = clean
                synchronized(this@MpvEngine) {
                    if (logDiaryCount < MAX_LOG_DIARY) {
                        logDiaryCount++
                        DiaryStore.add("mpv日志[$prefix] $clean")
                    }
                }
            }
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
        setOption("audio-buffer", "0.5")
        // 不走 curl 流：其 TLS CA 包在 Android 上不可靠，
        // FFmpeg lavf 的 http/https 已够用
        setOption("curl-enabled", "no")
        setOption("cache", "yes")
        setOption("cache-secs", "30")
        setOption("demuxer-max-bytes", "32MiB")
        setOption("demuxer-max-back-bytes", "8MiB")
        setOption("demuxer-readahead-secs", "10")
        // 起播不等缓存攒够：首帧尽快，卡顿时只等 1 秒
        setOption("cache-pause-initial", "no")
        // 266 低速（10KB/s 级）：cache-pause 后只等 1 秒缓存
        // 就恢复出画，不攒满 2 秒反复转圈；UI 侧转圈另有
        // 持续门槛防闪烁（PlayerScreen bufferingShown）
        setOption("cache-pause-wait", "1")
        setOption("stream-buffer-size", "4MiB")
        setOption("network-timeout", "20")
        setOption("hr-seek", "no")
        // 不让 mpv 自己抢音频焦点策略/音量键，UI 层管
        setOption("keep-open", "no")
        setOption("idle", "yes")
        mpv.init()
        observe("pause", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
        observe("paused-for-cache", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
        observe("duration", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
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

    private fun reportVideoSize() {
        val w = runCatching { mpv.getPropertyInt("video-params/w") }
            .getOrNull() ?: 0
        val h = runCatching { mpv.getPropertyInt("video-params/h") }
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
    ) {
        if (released) return
        // 267 hwdec 成功档记忆：本机 mediacodec 直出若
        // 每条都失败回退 copy，旧版每条重演一遍闪断；
        // 从上次首帧成功的档位起步
        hwdecIndex = lastGoodHwdecIndex
        silentFallbackTried = false
        desiredAutoplay = autoplay
        desiredMuted = muted
        val request = LoadRequest(
            url, headers, keyHex, startMs, loop, autoplay,
            muted, speed, proxyUrl, preload,
        )
        DiaryStore.add(
            "mpv路由：加密MP4走libmpv 主机 ${hostOf(url)} " +
                "循环=$loop 起播=${startMs}ms",
        )
        if (surfaceAttached) {
            executeLoad(request)
        } else {
            pendingLoad = request
            surfaceWait?.let { main.removeCallbacks(it) }
            val wait = Runnable {
                val pending = pendingLoad
                // 265 日记#164实锤：预载无surface loadfile必
                // Missing surface->vo初始化失败降纯音频，滑到
                // 有声没画面+12s看门狗换源。预载宁可等surface
                // (pager预组合很快挂上)绝不无surface载入；
                // 当前页超时才先行载入保起播。
                // pending 可能已被 play() 改写（autoplay=true/
                // preload=false，对象身份变了），按 url 对号+
                // 以 pending 现值判预载，不认旧 request
                if (!released && !parked && pending != null &&
                    pending.url == request.url &&
                    !surfaceAttached && !pending.preload
                ) {
                    DiaryStore.add("mpv等待surface超时，先行载入（画面后补）")
                    pendingLoad = null
                    executeLoad(pending)
                }
            }
            surfaceWait = wait
            main.postDelayed(wait, SURFACE_WAIT_MS)
        }
    }

    private fun executeLoad(rawRequest: LoadRequest) {
        if (released) return
        // 266 以 desired 为准：预载挂起期间 play()/setMuted()
        // 已改意向，旧请求的 autoplay/muted/preload 作废
        val request = rawRequest.copy(
            autoplay = desiredAutoplay ?: rawRequest.autoplay,
            muted = desiredMuted ?: rawRequest.muted,
            preload = rawRequest.preload && desiredAutoplay != true,
        )
        if (currentLoad != null) suppressEndFileCount++
        currentLoad = request
        firstFrameSeen = false
        fileLoaded = false
        decoderHintSeen = false
        lastErrorLog = ""
        logDiaryCount = 0
        statsCount = 0
        stopStatsDiary()
        loadStartedAt = SystemClock.elapsedRealtime()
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
        setOption(
            "demuxer-lavf-o",
            "seg_max_retry=3,strict=experimental," +
                "buffer_size=1048576,reconnect=1," +
                "reconnect_streamed=1,reconnect_delay_max=5," +
                "probesize=524288,analyzeduration=500000," +
                "allowed_extensions=ALL," +
                "protocol_whitelist=[http,https,tcp,tls,crypto,data,file]," +
                "decryption_key=${request.keyHex}",
        )
        // 266 vo=gpu 只在缺失时设：已开着再设会重建 vo，
        // 首帧/画面闪断（attach 后同口径）
        if (surfaceAttached &&
            propString("current-vo") in setOf("", "?", "null")
        ) {
            runCatching { mpv.setPropertyString("vo", "gpu") }
        }
        applyAspectMode()
        // 预载限缓存（260 起、262 再收紧）：变当前页 play()
        // 时放宽回当前档。cache-secs 等为 mpv 运行时选项，
        // load 前后改均生效（mpv 手册口径）。
        // 262 预载再收紧：5 秒/8MiB 只够起播，绝不与当前页
        // 抢带宽囤流；当前页 30 秒/32MiB 亦减半
        if (request.preload) {
            setOption("cache-secs", "5")
            setOption("demuxer-max-bytes", "8MiB")
            setOption("demuxer-max-back-bytes", "4MiB")
            setOption("demuxer-readahead-secs", "5")
        } else {
            setOption("cache-secs", "30")
            setOption("demuxer-max-bytes", "32MiB")
            setOption("demuxer-max-back-bytes", "8MiB")
            setOption("demuxer-readahead-secs", "10")
        }
        DiaryStore.add(
            "mpv预载耗时起点：主机 ${hostOf(request.url)} " +
                "预载=${request.preload}",
        )
        runCatching {
            mpv.setPropertyBoolean("pause", !request.autoplay)
            mpv.setPropertyDouble("volume", if (request.muted) 0.0 else 100.0)
            mpv.setPropertyDouble("speed", request.speed.toDouble())
        }
        runCatching { mpv.command(arrayOf("loadfile", request.url, "replace")) }
            .onFailure {
                DiaryStore.add("mpv loadfile异常：${sanitizeLog(it.message ?: "")}")
                post { listener.onError("mpv载入失败") }
            }
    }


    /**
     * 262 静默回退：首帧后 hwdec-current 为 no/空 = 硬解没
     * 真正启用（无 error 日志、旧恢复链永不触发，整条软解
     * 卡顿）。延迟 800ms 复核（避开属性未就绪瞬间），未到
     * 链尾则进一档重载一次；每条流只试一次防循环。
     */
    private fun scheduleSilentHwdecCheck() {
        val request = currentLoad ?: return
        if (request.preload || silentFallbackTried) return
        main.postDelayed({
            if (released || currentLoad !== request ||
                !surfaceAttached || silentFallbackTried
            ) return@postDelayed
            val actual = propString("hwdec-current")
            // 266 hwdec-current="?"（属性读不到）/空/null 是
            // 未知不是软解，不盲目切 mediacodec-copy 整条
            // 重载（重载本身就闪断+可能更卡）；只有明确
            // "no"（真软解）才进一档
            if (actual == "no" &&
                hwdecIndex < HWDEC_CHAIN.lastIndex
            ) {
                silentFallbackTried = true
                val failed = HWDEC_CHAIN[hwdecIndex]
                hwdecIndex++
                DiaryStore.add(
                    "mpv硬解静默回退：$failed 首帧后 hwdec-current=$actual，" +
                        "改 ${HWDEC_CHAIN[hwdecIndex]} 重载 " +
                        "主机 ${hostOf(request.url)}",
                )
                executeLoad(request.copy(startMs = positionMs()))
            }
        }, 800)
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
                        "mpv播放状态#$statsCount：位置=${positionMs()}ms " +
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
    private fun handleLoadError(error: Int) {
        val request = currentLoad ?: return
        val decoderSuspect = decoderHintSeen
        if (!firstFrameSeen && decoderSuspect &&
            hwdecIndex < HWDEC_CHAIN.lastIndex
        ) {
            val failed = HWDEC_CHAIN[hwdecIndex]
            hwdecIndex++
            DiaryStore.add(
                "mpv硬解回退：$failed 失败（error=$error），" +
                    "改 ${HWDEC_CHAIN[hwdecIndex]} 重载 主机 ${hostOf(request.url)}",
            )
            val resumeMs = positionMs()
            main.post {
                if (!released && currentLoad === request) {
                    executeLoad(request.copy(startMs = resumeMs))
                }
            }
            return
        }
        val detail = lastErrorLog.ifBlank { "mpv播放失败（error=$error）" }
        DiaryStore.add(
            "mpv播放失败：主机 ${hostOf(request.url)} error=$error $detail",
        )
        post { listener.onError(detail) }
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
        val vo = propString("current-vo")
        if (vo in setOf("", "?", "null")) return false
        return videoParamsReady()
    }

    /**
     * 266 首帧判定放宽：vo+尺寸（hasVideoFrame）或
     * isPlaying+video-params>0 任一成立即认首帧。旧口径
     * current-vo 属性偶发读不到（"?"）时画面已出、海报/
     * 转圈却一直盖着。纯音频 video-params 为 0 不误认；
     * 预载暂停 isPlaying=false 且无 surface 亦不误认。
     */
    fun checkFirstFrame(source: String = ""): Boolean {
        if (released || firstFrameSeen || !surfaceAttached ||
            currentLoad == null
        ) return firstFrameSeen
        if (!hasVideoFrame() && !(isPlaying && videoParamsReady())) {
            return false
        }
        firstFrameSeen = true
        if (propString("hwdec-current").startsWith("mediacodec")) {
            lastGoodHwdecIndex = hwdecIndex
        }
        DiaryStore.add(
            "mpv首帧：主机 ${hostOf(currentLoad?.url)} " +
                "载入后 ${SystemClock.elapsedRealtime() - loadStartedAt}ms " +
                "来源=$source 预载=${currentLoad?.preload} " +
                "hwdec请求=${HWDEC_CHAIN[hwdecIndex]} " +
                "hwdec实际=${propString("hwdec-current")} " +
                "vo=${propString("current-vo")} " +
                "丢帧=${propString("frame-drop-count")}",
        )
        post { listener.onFirstFrame() }
        scheduleSilentHwdecCheck()
        startStatsDiary()
        return true
    }

    fun attachSurface(surface: Surface) {
        if (released) return
        attachedSurface = surface
        runCatching { mpv.attachSurface(surface) }
        surfaceAttached = true
        // mpv-android BaseMPVView 口径：attach 后 force-window
        // 保证 vo 往新 surface 渲染
        runCatching { mpv.setPropertyString("force-window", "yes") }
        applyAspectMode()
        val pending = pendingLoad
        val voMissing = propString("current-vo") in setOf("", "?", "null")
        if (pending != null) {
            // detach 时 vo=null，池复用引擎 attach 后先恢复
            // vo 再 load，否则整条纯音频
            if (voMissing) {
                runCatching { mpv.setPropertyString("vo", "gpu") }
                applyAspectMode()
            }
            pendingLoad = null
            executeLoad(pending)
        } else if (currentLoad != null && voMissing) {
            // 261 首页下滑有声无画根因：下一条预载无 surface
            // 先 loadfile，vo=gpu 初始化失败后 mpv 降为纯
            // 音频，滑到只 attachSurface 不会自己重开 vo。
            // 重新启用 vo 并 seek 到当前位置逼首帧上屏
            // （缓存已在 demuxer，不重新取流）。
            DiaryStore.add(
                "mpv attach时vo为空，重新启用vo：主机 ${hostOf(currentLoad?.url)}",
            )
            runCatching { mpv.setPropertyString("vo", "gpu") }
            applyAspectMode()
            // vo重开是异步的，立刻seek逼不出帧(264仍有声无画)；
            // 延迟video-reload重绑mediacodec surface，再不行
            // 900ms后整条重载(位置保留)兜底，绝不干等看门狗
            val req = currentLoad
            main.postDelayed({
                if (!released && currentLoad === req && surfaceAttached &&
                    !hasVideoFrame()
                ) {
                    runCatching { mpv.command(arrayOf("video-reload")) }
                    val posSec = positionMs() / 1000.0
                    runCatching {
                        mpv.command(arrayOf("seek", posSec.toString(), "absolute+exact"))
                    }
                }
            }, 350)
            main.postDelayed({
                if (!released && currentLoad === req && surfaceAttached &&
                    req != null && !req.preload && !hasVideoFrame()
                ) {
                    DiaryStore.add("mpv vo恢复失败，整条重载兜底")
                    executeLoad(req.copy(startMs = positionMs()))
                }
            }, 1_200)
        }
        checkFirstFrame("attach")
        // 266 attach 后 300/800ms 复检：vo 重开/首帧信号
        // 都是异步的，attach 瞬间查不到不等于没画面，
        // 别等 UI 轮询/看门狗才撤海报
        for (delayMs in longArrayOf(300L, 800L)) {
            main.postDelayed({
                if (!released && surfaceAttached &&
                    attachedSurface === surface
                ) {
                    checkFirstFrame("attach+${delayMs}ms")
                }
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
        // mpv-android 口径：先 vo=null 等 VO 反初始化完成
        // 再 detach，否则下次 attach vo 仍绑死旧 surface
        runCatching { mpv.setPropertyString("vo", "null") }
        runCatching { mpv.detachSurface() }
    }

    fun play() {
        if (released) return
        desiredAutoplay = true
        // 266 同步改写挂起的预载请求：变当前后 attach 才
        // executeLoad 时按新意向播+出声，不被旧
        // autoplay=false/muted=true 暂停在 0 秒
        pendingLoad = pendingLoad?.copy(
            autoplay = true, preload = false,
            muted = desiredMuted ?: pendingLoad?.muted ?: false,
        )
        // 预载页变当前页：缓存上限放宽回正常档（见 executeLoad）
        if (currentLoad?.preload == true) {
            setOption("cache-secs", "30")
            setOption("demuxer-max-bytes", "32MiB")
            setOption("demuxer-max-back-bytes", "8MiB")
            setOption("demuxer-readahead-secs", "10")
            currentLoad = currentLoad?.copy(
                preload = false, autoplay = true,
                muted = desiredMuted ?: currentLoad?.muted ?: false,
            )
            DiaryStore.add(
                "mpv预载转当前：主机 ${hostOf(currentLoad?.url)} " +
                    "预载后 ${SystemClock.elapsedRealtime() - loadStartedAt}ms",
            )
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
        }
    }

    fun setSubtitleDelayMs(ms: Long) {
        if (!released) {
            runCatching { mpv.setPropertyDouble("sub-delay", ms / 1000.0) }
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
        if (currentLoad != null) suppressEndFileCount++
        currentLoad = null
        surfaceAttached = false
        attachedSurface = null
        // 266 池复用状态清零：desired/首帧/硬解档/错误
        // 线索一律不带到下一条（suppressEndFileCount 除外，
        // 它是防迟到 END_FILE 误杀新源的保护计数）
        desiredAutoplay = null
        desiredMuted = null
        firstFrameSeen = false
        fileLoaded = false
        decoderHintSeen = false
        silentFallbackTried = false
        hwdecIndex = 0
        lastErrorLog = ""
        logDiaryCount = 0
        statsCount = 0
        loadStartedAt = 0L
        aspectMode = "fit"
        listener = object : Listener {}
        runCatching { mpv.command(arrayOf("stop")) }
        runCatching { mpv.setPropertyString("vo", "null") }
        runCatching { mpv.detachSurface() }
        synchronized(poolLock) {
            if (parkedEngines.size < 1 && this !in parkedEngines) {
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
        private const val MAX_LOG_DIARY = 6
        private const val SURFACE_WAIT_MS = 3_000L
        private const val DEFAULT_USER_AGENT =
            "Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"

        @Volatile private var lastGoodHwdecIndex = 0
        private val poolLock = Any()
        private val parkedEngines = ArrayDeque<MpvEngine>()

        /** 应用启动后后台预热一个引擎进池，首播免 init 等待。 */
        fun prewarm(context: Context) {
            Thread {
                synchronized(poolLock) {
                    if (parkedEngines.isNotEmpty()) return@Thread
                }
                create(context, object : Listener {})?.release()
            }.apply { isDaemon = true; name = "mpv-prewarm" }.start()
        }

        /** 创建失败（.so 缺失/ABI 不符）返回 null，UI 走恢复链。 */
        fun create(context: Context, listener: Listener): MpvEngine? {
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
                    engine.desiredAutoplay = null
                    engine.desiredMuted = null
                    engine.attachedSurface = null
                    engine.surfaceAttached = false
                    engine.lastErrorLog = ""
                    engine.logDiaryCount = 0
                    engine.statsCount = 0
                    engine.loadStartedAt = 0L
                    engine.aspectMode = "fit"
                    engine.currentLoad = null
                    engine.pendingLoad = null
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
