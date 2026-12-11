package com.lvguo.video.playback

import android.content.Context
import android.os.SystemClock
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.Player
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import com.lvguo.video.data.AppData
import com.lvguo.video.data.DiaryStore
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.NextRenderersFactory
import org.json.JSONObject
import java.io.File
import java.net.URI

/**
 * 双播放内核（批次 7，对齐 iOS KernelMemory.swift 的
 * PlaybackKernel）：系统内核 = ExoPlayer + MediaCodec
 * 硬解（iOS 侧是 AVPlayer，raw 值沿用 "avplayer"，
 * 两端 kernel-memory.json 备份互通）；软件内核 =
 * ExoPlayer + NextLib FFmpeg 解码渲染器（iOS 侧是
 * KSPlayer 的 FFmpeg 内核），兜底硬解不认的容器/编码。
 */
enum class PlaybackKernel(val raw: String, val displayName: String) {
    SYSTEM("avplayer", "系统内核"),
    SOFTWARE("software", "软件内核");

    companion object {
        fun fromRaw(raw: String?): PlaybackKernel? =
            entries.firstOrNull { it.raw == raw }
    }
}

/**
 * 播放内核偏好（对齐 iOS KernelPreference，设置键
 * kernelPreference）：自动 = 按来源记忆选核、失败自动
 * 换核；系统 / 软件 = 强制档，所有内容先走所选内核。
 * 结构上播不了的组合不静默换核：明确提示后才回退
 * （见 KernelRouter）。
 */
enum class KernelPreference(val raw: String, val label: String) {
    AUTO("auto", "自动"),
    SYSTEM("system", "系统内核"),
    SOFTWARE("software", "软件内核");

    companion object {
        fun fromRaw(raw: String?): KernelPreference =
            entries.firstOrNull { it.raw == raw } ?: AUTO
    }
}

/**
 * 按来源记住「上次哪个内核播成功了」（对齐 iOS
 * KernelMemoryStore），落盘 kernel-memory.json（与
 * 其他应用数据同在 filesDir，备份 zip 同构带走）。
 * 记忆键以来源（模块）id 为主，来源为空时用主机名；
 * 值是 PlaybackKernel.raw，与 iOS 文件格式一致。
 * 「播成功」的判定在播放页侧（进入 ready 且位置确实
 * 推进），这里只管存取。线程安全：record 可能从播放
 * 回调的非主线程进来。
 */
object KernelMemory {
    /** 记忆条数上限（同 iOS）：host 键随 CDN 主机名
     * 增长无上限时文件会一直膨胀；超限先淘汰 host
     * 键、再淘汰 src 键，刚记的键永不淘汰。 */
    private const val MAX_ENTRIES = 256
    private const val MAX_KEY_LENGTH = 256

    private val lock = Any()
    private val entries = LinkedHashMap<String, String>()
    private var file: File? = null
    // init 前就 clear 过：init 时不许把文件里的旧记忆
    // 读回来复活，直接落盘空表
    private var clearedBeforeInit = false

    /** 幂等：首次调用载入落盘记忆，之后直接返回。 */
    fun init(context: Context) {
        synchronized(lock) {
            if (file != null) return
            val target = File(
                context.applicationContext.filesDir,
                "kernel-memory.json",
            )
            file = target
            if (clearedBeforeInit) {
                clearedBeforeInit = false
                entries.clear()
                persistLocked()
                return
            }
            // init 前 record 的条目比文件新，载入后盖回去
            val pending = LinkedHashMap(entries)
            entries.clear()
            val text = AppData.readTextWithBak(target)
            val json = text?.let {
                runCatching { JSONObject(it) }.getOrNull()
            }
            if (json != null) {
                val keys = json.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    val value = json.optString(key)
                    // 只收合法内核值与合理长度的键，旧文件
                    // 里的脏数据不进内存（同 iOS）
                    if (key.length <= MAX_KEY_LENGTH &&
                        PlaybackKernel.fromRaw(value) != null
                    ) {
                        entries[key] = value
                    }
                }
            }
            entries.putAll(pending)
            trimLocked(keeping = null)
        }
    }

    fun kernelFor(sourceId: String?, url: String?): PlaybackKernel? {
        val key = keyFor(sourceId, url) ?: return null
        return synchronized(lock) {
            PlaybackKernel.fromRaw(entries[key])
        }
    }

    fun record(sourceId: String?, url: String?, kernel: PlaybackKernel) {
        val key = keyFor(sourceId, url) ?: return
        if (key.length > MAX_KEY_LENGTH) return
        synchronized(lock) {
            if (entries[key] == kernel.raw) return
            entries[key] = kernel.raw
            trimLocked(keeping = key)
            persistLocked()
        }
    }

    fun entryCount(): Int = synchronized(lock) { entries.size }

    fun clear() {
        synchronized(lock) {
            entries.clear()
            if (file == null) {
                clearedBeforeInit = true
            } else {
                persistLocked()
            }
        }
    }

    /**
     * 播放请求的记忆键：来源 id 优先，其次主机名；
     * 都没有（如本地文件）返回 null = 不记。
     */
    private fun keyFor(sourceId: String?, url: String?): String? {
        val source = sourceId?.trim().orEmpty()
        if (source.isNotEmpty()) return "src:$source"
        val host = url?.trim()?.takeIf { it.isNotEmpty() }?.let {
            runCatching { URI(it).host }.getOrNull()
        }?.trim()?.lowercase()
        if (!host.isNullOrEmpty()) return "host:$host"
        return null
    }

    /** 超限淘汰：host 键优先（CDN 主机名最易膨胀）、
     * 同类按字典序确定性淘汰（同 iOS trim）。调用方
     * 须已持 lock。 */
    private fun trimLocked(keeping: String?) {
        if (entries.size <= MAX_ENTRIES) return
        val victims = entries.keys
            .filter { it != keeping }
            .sortedWith { a, b ->
                val aHost = a.startsWith("host:")
                val bHost = b.startsWith("host:")
                if (aHost != bHost) {
                    if (aHost) -1 else 1
                } else {
                    a.compareTo(b)
                }
            }
        victims.take(entries.size - MAX_ENTRIES)
            .forEach { entries.remove(it) }
    }

    /** 调用方须已持 lock；init 前 file 为空，只记内存，
     * init 载入时 pending 覆盖逻辑会保住这些条目。 */
    private fun persistLocked() {
        val target = file ?: return
        val json = JSONObject()
        for ((key, value) in entries) json.put(key, value)
        runCatching {
            AppData.atomicWrite(
                target,
                json.toString().toByteArray(Charsets.UTF_8),
            )
        }
    }
}

/**
 * 双内核路由（对齐 iOS PlaybackEngine.openWithRouting
 * 的选核顺序，但加密流一条与 iOS 相反，是 Android
 * 平台真值）：iOS 系统内核 AVPlayer 没有 CENC 解密
 * 口、软件内核 FFmpeg 有，所以带密钥固定走软件；
 * Android 反过来——系统内核 ExoPlayer 自带 ClearKey
 * 解密，NextLib 的 FFmpeg 解码渲染器没有解密口，
 * 所以带密钥固定走系统。强制档与结构冲突时不静默
 * 换核：Decision.notice 带明确提示文案，播放页负责
 * 展示后再回退。
 */
object KernelRouter {
    data class Decision(val kernel: PlaybackKernel, val notice: String?)

    fun decide(
        preference: KernelPreference,
        sourceId: String?,
        url: String?,
        hasKey: Boolean,
        // 影子预开的选核预测不写日记（同 iOS predictedShadowKernel）
        log: Boolean = true,
    ): Decision {
        // 加密流 + 强制软件：结构上播不了，提示后回退
        // 系统内核（镜像 iOS「已选系统内核，但这条是
        // 加密流…」的措辞，内核对调）
        if (hasKey && preference == KernelPreference.SOFTWARE) {
            if (log) DiaryStore.add(
                "路由：计划自带密钥，加密流固定走系统内核" +
                    "（软件内核无解密口），与所选软件内核冲突，已提示后回退",
            )
            return Decision(
                PlaybackKernel.SYSTEM,
                "已选软件内核，但这条是加密流、软件内核没有解密口，" +
                    "已改用系统内核播放",
            )
        }
        // 计划自带密钥：加密流固定走系统内核，优先级
        // 高于内核记忆（镜像 iOS 同一条链路，内核对调）
        if (hasKey) {
            if (log) DiaryStore.add(
                "路由：计划自带密钥，加密流固定走系统内核" +
                    "（软件内核无 CENC 解密口）",
            )
            return Decision(PlaybackKernel.SYSTEM, null)
        }
        when (preference) {
            KernelPreference.SYSTEM -> {
                if (log) DiaryStore.add("路由：用户强制系统内核")
                return Decision(PlaybackKernel.SYSTEM, null)
            }
            KernelPreference.SOFTWARE -> {
                if (log) DiaryStore.add("路由：用户强制软件内核")
                return Decision(PlaybackKernel.SOFTWARE, null)
            }
            KernelPreference.AUTO -> Unit
        }
        // 自动：有记忆先用记忆的内核，没记忆先走系统
        // 内核（失败自动换核在播放页侧）
        val memoryKernel = KernelMemory.kernelFor(sourceId, url)
        if (memoryKernel != null) {
            if (log) DiaryStore.add(
                "路由：来源已记住${memoryKernel.displayName}，优先使用",
            )
            return Decision(memoryKernel, null)
        }
        return Decision(PlaybackKernel.SYSTEM, null)
    }
}

/**
 * 按内核建 ExoPlayer：两核共用同一套音频属性/拔耳机
 * 暂停/网络唤醒（与原 PlaybackHolder.acquire 一致），
 * 差别只在渲染器工厂——系统内核关扩展渲染器、纯
 * MediaCodec 硬解；软件内核用 NextLib 的 FFmpeg
 * 解码渲染器并设为优先，FFmpeg 解不了的再回落
 * MediaCodec（decoder fallback）。
 */
@UnstableApi
object KernelPlayerFactory {
    /**
     * 缓冲口径（feed 当前页/影子页/详情/影子预开共用）：
     * Media3 默认起播门槛 2.5s、重缓冲门槛 5s，feed 短剧
     * 首帧要等满门槛才出画，黑屏体感长；降到 1.5s/3s。
     * min/max 20s/60s：影子预开与当前页并行拉流时，影子
     * 不必囤满默认 50s 抢当前页带宽。prioritizeTime 让
     * 高码率流按时长而非字节数判缓冲充足。
     */
    private fun loadControl(): DefaultLoadControl =
        DefaultLoadControl.Builder()
            .setBufferDurationsMs(20_000, 60_000, 1_500, 3_000)
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()

    fun build(
        context: Context,
        kernel: PlaybackKernel,
        logFirstFrame: Boolean = true,
    ): ExoPlayer {
        val appContext = context.applicationContext
        val renderersFactory = when (kernel) {
            PlaybackKernel.SYSTEM -> DefaultRenderersFactory(appContext)
                .setExtensionRendererMode(
                    DefaultRenderersFactory.EXTENSION_RENDERER_MODE_OFF,
                )
                .setEnableDecoderFallback(true)
            PlaybackKernel.SOFTWARE -> NextRenderersFactory(appContext)
                .setExtensionRendererMode(
                    DefaultRenderersFactory.EXTENSION_RENDERER_MODE_PREFER,
                )
                .setEnableDecoderFallback(true)
        }
        val builtAt = SystemClock.elapsedRealtime()
        DiaryStore.add("播放器创建：${kernel.displayName}")
        return ExoPlayer.Builder(appContext)
            .setRenderersFactory(renderersFactory)
            .setLoadControl(loadControl())
            .build()
            .apply {
                if (logFirstFrame) {
                    // 首帧日记：feed 黑屏时日记有「播放器创建/
                    // 媒体源创建」无「首帧」= 卡在拉流/解码；
                    // 有首帧仍黑 = surface/布局层问题。监听
                    // 触发一次即自摘，不留泄漏
                    val self = this
                    addListener(object : Player.Listener {
                        override fun onRenderedFirstFrame() {
                            DiaryStore.add(
                                "播放器首帧：${kernel.displayName} " +
                                    "创建后 " +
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
     * 整体接管。 */
    fun buildShadow(context: Context, kernel: PlaybackKernel): ExoPlayer =
        // 影子无 surface 永不出首帧，不挂首帧日记免误读缺失
        build(context, kernel, logFirstFrame = false).apply {
            volume = 0f
            playWhenReady = false
        }
}
