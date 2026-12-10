package com.lvguo.video.playback

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.CommandButton
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.lvguo.video.MainActivity

/**
 * 播放器所有权（对齐 iOS PlaybackKeepAlive）：ExoPlayer 归进程单例持有，
 * 播放页只借用；显式退出/PiP 关闭才 release，退后台/小窗/锁屏续播。
 * 上下集 handler 由播放页注册（切集要回数据层 resolve），页销毁后注销——
 * 划掉任务后只剩本集播完，属已知边界（章节状态机搬移留后续批次）。
 *
 * 双内核（批次 7）：holder 同时记住当前播放器的内核。路由选出的
 * 内核与现播放器一致就直接复用；不一致就按新内核重建并换掉旧的
 * （旧播放器 stop/clear/release），换人经 onPlayerSwapped 通知
 * PlaybackService 把 MediaSession 的 player 指过去，通知/锁屏
 * 播控不中断。影子预开的播放器经 adopt 整体接管，同一条路。
 */
object PlaybackHolder {
    @Volatile private var player: ExoPlayer? = null
    @Volatile private var playerKernel: PlaybackKernel = PlaybackKernel.SYSTEM
    @Volatile var onNextEpisode: (() -> Boolean)? = null
    @Volatile var onPreviousEpisode: (() -> Boolean)? = null
    @Volatile var hasNext: Boolean = false
    @Volatile var hasPrevious: Boolean = false

    /** 当前持有播放器的内核；还没有播放器时是默认系统内核。 */
    val currentKernel: PlaybackKernel
        get() = playerKernel

    /** 持有播放器被换掉（换核重建/影子接管）时回调新播放器；
     * PlaybackService 在 onCreate 注册、onDestroy 注销。 */
    @Volatile var onPlayerSwapped: ((ExoPlayer) -> Unit)? = null

    /**
     * 取持有播放器：现播放器内核与所要一致直接返回；否则按
     * 所要内核新建、换上 holder、通知 onPlayerSwapped，再释放
     * 旧播放器。不传 kernel = 沿用当前内核（旧调用点行为不变）。
     */
    @Synchronized
    fun acquire(
        context: Context,
        kernel: PlaybackKernel = currentKernel,
    ): ExoPlayer {
        KernelMemory.init(context)
        player?.let { if (playerKernel == kernel) return it }
        val created = KernelPlayerFactory.build(context, kernel)
        val old = player
        player = created
        playerKernel = kernel
        onPlayerSwapped?.invoke(created)
        old?.let {
            it.stop()
            it.clearMediaItems()
            it.release()
        }
        return created
    }

    /**
     * 影子接管（对齐 iOS 切集影子）：预开好的影子播放器整体
     * 成为持有播放器，通知 onPlayerSwapped，之前的持有播放器
     * （与影子不是同一个时）释放掉。
     */
    @Synchronized
    fun adopt(
        context: Context,
        shadow: ExoPlayer,
        kernel: PlaybackKernel,
    ): ExoPlayer {
        KernelMemory.init(context)
        val old = player
        player = shadow
        playerKernel = kernel
        onPlayerSwapped?.invoke(shadow)
        if (old !== shadow) {
            old?.let {
                it.stop()
                it.clearMediaItems()
                it.release()
            }
        }
        return shadow
    }

    fun peek(): ExoPlayer? = player

    @Synchronized
    fun release(context: Context) {
        onNextEpisode = null
        onPreviousEpisode = null
        hasNext = false
        hasPrevious = false
        player?.let {
            it.stop()
            it.clearMediaItems()
            it.release()
        }
        player = null
        // 显式退出后内核回到默认系统内核，下次 acquire
        // 不带 kernel 时不沿用上一条的软件内核
        playerKernel = PlaybackKernel.SYSTEM
        runCatching {
            context.applicationContext.stopService(
                Intent(context.applicationContext, PlaybackService::class.java)
            )
        }
    }
}

/**
 * MediaSession 前台服务：媒体通知 + 锁屏播控（iOS Live Activity/NowPlaying
 * 的 Android 等价物）。单条目时间线，上下集走自定义命令转播放页 handler。
 */
@UnstableApi
class PlaybackService : MediaSessionService() {
    private var mediaSession: MediaSession? = null

    // 换核/影子接管换掉持有播放器时，MediaSession 跟着
    // 指到新播放器，媒体通知与锁屏播控不中断
    private val playerSwapCallback: (ExoPlayer) -> Unit = { swapped ->
        mediaSession?.setPlayer(swapped)
    }

    override fun onCreate() {
        super.onCreate()
        PlaybackHolder.onPlayerSwapped = playerSwapCallback
        val player = PlaybackHolder.acquire(this)
        val sessionActivity = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val prevButton = CommandButton.Builder(CommandButton.ICON_PREVIOUS)
            .setDisplayName("上一集")
            .setSessionCommand(SessionCommand(ACTION_PREVIOUS, Bundle.EMPTY))
            .build()
        val nextButton = CommandButton.Builder(CommandButton.ICON_NEXT)
            .setDisplayName("下一集")
            .setSessionCommand(SessionCommand(ACTION_NEXT, Bundle.EMPTY))
            .build()
        mediaSession = MediaSession.Builder(this, player)
            .setCallback(SessionCallback())
            .setSessionActivity(sessionActivity)
            .setCustomLayout(ImmutableList.of(prevButton, nextButton))
            .build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        mediaSession

    override fun onDestroy() {
        // 只清自己注册的回调，别误删后来者注册的
        if (PlaybackHolder.onPlayerSwapped === playerSwapCallback) {
            PlaybackHolder.onPlayerSwapped = null
        }
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    private inner class SessionCallback : MediaSession.Callback {
        override fun onConnect(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
        ): MediaSession.ConnectionResult {
            val commands = MediaSession.ConnectionResult.DEFAULT_SESSION_COMMANDS
                .buildUpon()
                .add(SessionCommand(ACTION_NEXT, Bundle.EMPTY))
                .add(SessionCommand(ACTION_PREVIOUS, Bundle.EMPTY))
                .build()
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                .setAvailableSessionCommands(commands)
                .build()
        }

        override fun onCustomCommand(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
            customCommand: SessionCommand,
            args: Bundle,
        ): ListenableFuture<SessionResult> {
            val handled = when (customCommand.customAction) {
                ACTION_NEXT -> PlaybackHolder.onNextEpisode?.invoke() == true
                ACTION_PREVIOUS -> PlaybackHolder.onPreviousEpisode?.invoke() == true
                else -> false
            }
            return Futures.immediateFuture(
                SessionResult(
                    if (handled) SessionResult.RESULT_SUCCESS
                    else SessionResult.RESULT_ERROR_NOT_SUPPORTED
                )
            )
        }
    }

    companion object {
        const val ACTION_NEXT = "com.lvguo.video.NEXT_EPISODE"
        const val ACTION_PREVIOUS = "com.lvguo.video.PREVIOUS_EPISODE"
    }
}
