package com.lvguo.video.data

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * 设备实时心跳（安卓 454 / TV 1.0.87）：前台每
 * 20 秒向自有 lvguo-sync POST /device-heartbeat
 * 上报一次，绿果管理空间据此实时显示在线/播放
 * 状态。与 iOS 同一契约（v:1）：
 * - deviceId 复用「我的设备」固定编号，已登录
 *   带绿果账号令牌绑账号，未登录报未绑定；
 * - seq 用毫秒时间戳单调递增，服务端旧 seq
 *   幂等忽略；
 * - 退后台上报一次 background 后停报，回前台
 *   立即补报；TV 常亮/遥控器场景同理（前台
 *   即心跳，不依赖触摸/焦点事件）；
 * - 播放状态变化事件即时上报，2.5 秒防抖合并
 *   （服务端单设备限流 2 秒）；
 * - 失败静默退避（20s→40s→…→5min 封顶），
 *   不弹窗、不阻塞播放；只连自有服务器，
 *   不增加任何官方源请求。
 */
object DeviceHeartbeat {
    private val scope =
        CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var loopJob: Job? = null
    @Volatile private var foreground = true
    @Volatile private var failStreak = 0
    @Volatile private var lastSentAt = 0L
    @Volatile private var pendingEvent = false
    @Volatile private var playback: JSONObject? = null
    private var client: LvguoSyncClient? = null
    private var versionsProvider: () -> JSONObject =
        { JSONObject() }

    /** 启动前台心跳循环（AppState 装配时调，
     *  重复调只更新提供者不叠加循环）。 */
    fun start(
        syncClient: LvguoSyncClient,
        sourceVersions: () -> JSONObject,
    ) {
        client = syncClient
        versionsProvider = sourceVersions
        if (loopJob?.isActive == true) return
        loopJob = scope.launch {
            while (true) {
                if (foreground) send("foreground")
                val backoff = minOf(
                    20_000L shl failStreak, 300_000L,
                )
                delay(backoff)
            }
        }
    }

    /** 回前台立即补报；退后台报一次后停报。 */
    fun setForeground(active: Boolean) {
        if (foreground == active) return
        foreground = active
        if (active) failStreak = 0
        scope.launch {
            send(if (active) "foreground" else "background")
        }
    }

    /** 播放状态变化：防抖合并后即时上报。 */
    fun notePlayback(
        source: String,
        title: String,
        episode: String,
        positionSec: Double,
        playing: Boolean,
    ) {
        playback = JSONObject()
            .put("source", source)
            .put("title", title)
            .put("episode", episode)
            .put("positionSec", positionSec)
            .put("playing", playing)
        if (!foreground || pendingEvent) return
        pendingEvent = true
        scope.launch {
            val wait = 2_500L -
                (System.currentTimeMillis() - lastSentAt)
            if (wait > 0) delay(wait)
            pendingEvent = false
            if (foreground) send("foreground")
        }
    }

    private fun send(state: String) {
        val sync = client ?: return
        lastSentAt = System.currentTimeMillis()
        val ok = runCatching {
            sync.sendDeviceHeartbeat(
                state = state,
                playback = playback,
                sourceVersions = runCatching {
                    versionsProvider()
                }.getOrDefault(JSONObject()),
            )
        }.getOrDefault(false)
        failStreak = if (ok) 0 else minOf(failStreak + 1, 4)
    }
}
