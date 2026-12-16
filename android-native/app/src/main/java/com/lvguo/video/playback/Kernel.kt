package com.lvguo.video.playback

import android.content.Context
import android.os.SystemClock
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import com.lvguo.video.data.DiaryStore

/**
 * 系统内核工厂（255 起双核按流分工、不可互换）：
 * 无密钥与 HLS/DASH ClearKey 走 ExoPlayer + MediaCodec
 * 硬解（本文件）；带密钥 progressive MP4 走 libmpv
 * （[MpvEngine]，FFmpeg 原生 CENC 解密）。旧软件内核
 * （NextLib FFmpeg 渲染器）、内核偏好/记忆/失败换核与
 * 手写 CENC 解密层已全部删除——它们对加密 MP4 均无
 * 解密通路，留着只会误导路由。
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
    private fun loadControl(feed: Boolean = false): DefaultLoadControl =
        DefaultLoadControl.Builder()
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
                if (feed) 6_000 else 20_000,
                if (feed) 12_000 else 60_000,
                1_000, if (feed) 2_000 else 5_000,
            )
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()

    fun build(
        context: Context,
        logFirstFrame: Boolean = true,
        feed: Boolean = false,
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
            .setLoadControl(loadControl(feed))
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
        // feed=true 限缓冲 6/12s：旧版影子按全屏口径
        // 暂停囤满 60s，与当前集抢带宽拖其缓冲；接管后
        // 沿用 12s 上限（同 feed 当前页口径，够用）
        build(context, logFirstFrame = false, feed = true).apply {
            volume = 0f
            playWhenReady = false
        }
}
