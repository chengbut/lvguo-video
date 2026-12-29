package com.lvguo.video.ui

import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import com.lvguo.video.playback.PlaybackHolder

/**
 * 推荐流影子预备池（1.7，对齐 iOS StationFeed 的
 * FeedShadowRegistry）：滑走的页不立即释放播放器，而是暂停静音
 * 停回池中（上限 2 个，LRU 淘汰并释放），滑回/滑到下一条时
 * 直接复用已 prepare 的播放器，免重新拉流缓冲。激活门控不在
 * 这里——池中播放器恒暂停静音，只有 FeedPage 的 shouldPlay
 * 仲裁经 setActivated 唯一出口才允许解静音出声，池子本身
 * 从不 play。静音污染治理：acquire/park 恒复位
 * 静音+暂停+1x+不循环，预热静音绝不带进当前条、长按倍速
 * 绝不带进下一条；解静音只许 setActivated(true)。
 *
 * 所有权约定：acquire 把播放器所有权交给调用页（同时从池中
 * 摘除，池里只放无主的）；调用页离开时 park 交回，或出错时
 * evict+自行 release。同一 key 池中至多一个。
 *
 * 线程：仅主线程调用（Compose 组合/效应与 ComponentCallbacks2
 * 回调都在主线程），内部不做同步。
 */
object FeedShadowRegistry {

    private const val MAX_POOL = 2

    // accessOrder=true：迭代序即 LRU 序，队首最久未用
    private val pool = LinkedHashMap<String, ExoPlayer>(4, 0.75f, true)
    private var callbacksRegistered = false

    private fun key(dramaId: String, url: String): String =
        "$dramaId\n$url"

    /** 注册内存回收回调（幂等）：系统吃紧时整池释放。 */
    fun init(context: Context) {
        if (callbacksRegistered) return
        callbacksRegistered = true
        context.applicationContext.registerComponentCallbacks(
            object : ComponentCallbacks2 {
                override fun onTrimMemory(level: Int) {
                    // 临界吃紧才整池放掉；轻度 trim 保留预备成果
                    if (level >= ComponentCallbacks2
                            .TRIM_MEMORY_RUNNING_CRITICAL
                    ) {
                        releaseAll()
                    }
                }

                override fun onConfigurationChanged(
                    newConfig: Configuration,
                ) = Unit

                override fun onLowMemory() = releaseAll()
            }
        )
    }

    /**
     * 取播放器：池中有同 key 的已预备播放器则摘出复用（保持
     * 暂停静音、保留进度）；没有则新建、注入媒体源并 prepare
     * （同样暂停静音）。返回后所有权归调用方。
     */
    @OptIn(UnstableApi::class)
    fun acquire(
        context: Context,
        dramaId: String,
        variant: UiVariant,
        sourceId: String?,
        title: String = "",
        coverUrl: String = "",
    ): ExoPlayer {
        init(context)
        pool.remove(key(dramaId, variant.url))?.let { pooled ->
            // 复用同样全复位：静音/暂停/倍速/循环不许残留
            pooled.repeatMode = Player.REPEAT_MODE_OFF
            pooled.setPlaybackSpeed(1f)
            pooled.volume = 0f
            pooled.playWhenReady = false
            pooled.pause()
            return pooled
        }
        // 池中播放器跨页存活，用 applicationContext 免攥住旧 Activity。
        // 只服务系统内核变体：带密钥 MP4 走 libmpv、不进影子池
        // （HomeScreen 分流）；工厂同时套音频属性/网络唤醒，
        // 与播放页一致（旧裸 Builder 缺这些）
        val appContext = context.applicationContext
        return com.lvguo.video.playback.KernelPlayerFactory
            .build(appContext, feed = true)
            .apply {
            // 只播当前集一遍：播完 STATE_ENDED 交 FeedPage
            // 自动进播放页续播，绝不循环第 1 集
            repeatMode = Player.REPEAT_MODE_OFF
            setPlaybackSpeed(1f)
            volume = 0f
            playWhenReady = false
            setMediaSource(
                mediaSourceFor(
                    appContext, variant,
                    // 标题/封面进 MediaMetadata：后台播放时
                    // 媒体通知/锁屏显示剧名+第1集，不空白
                    title = title,
                    episodeLabel = "第1集",
                    coverUrl = coverUrl,
                    sourceId = sourceId,
                )
            )
            prepare()
        }
    }

    /**
     * 页离开时把播放器停回池中（暂停静音、保留进度待复用）。
     * 池满时 LRU 淘汰最久未用的并释放；同 key 已有另一个则
     * 释放旧的，只留刚停回的这个。
     */
    fun park(dramaId: String, url: String, player: ExoPlayer) {
        // 已报错的播放器绝不回池（复用必再挂、还占池位）
        if (player.playerError != null) {
            runCatching { player.release() }
            return
        }
        player.pause()
        player.playWhenReady = false
        player.volume = 0f
        player.setPlaybackSpeed(1f)
        player.repeatMode = Player.REPEAT_MODE_OFF
        val k = key(dramaId, url)
        pool.remove(k)?.takeIf { it !== player }?.let { old ->
            PlaybackHolder.detachFeedPlayer(old)
            old.release()
        }
        pool[k] = player
        while (pool.size > MAX_POOL) {
            val eldest = pool.entries.first()
            pool.remove(eldest.key)
            PlaybackHolder.detachFeedPlayer(eldest.value)
            eldest.value.release()
        }
    }

    /** 剔除并释放池中同 key 播放器（播放出错后不许复用坏的）。 */
    fun evict(dramaId: String, url: String) {
        pool.remove(key(dramaId, url))?.let { pooled ->
            // 释放前先摘 MediaSession 指向，免通知栏播控
            // 指到已释放实例
            PlaybackHolder.detachFeedPlayer(pooled)
            pooled.release()
        }
    }

    /** 整池释放（内存回收/低内存时）。已借出的不受影响。 */
    fun releaseAll() {
        pool.values.forEach { pooled ->
            PlaybackHolder.detachFeedPlayer(pooled)
            runCatching { pooled.release() }
        }
        pool.clear()
    }

    /**
     * 激活/停放唯一出口（静音污染治理）：FeedPage 仲裁
     * shouldPlay 只许经这里解静音/静音，不许各处直写
     * volume——影子预热静音与当前条出声同源同口径，
     * 切集/切 tab/进详情/手动暂停一律 active=false
     * 立即暂停静音，后台续播 active 保持 true 不动。
     */
    fun setActivated(player: ExoPlayer, active: Boolean) {
        player.volume = if (active) 1f else 0f
        player.playWhenReady = active
        if (!active) player.pause()
    }

}
