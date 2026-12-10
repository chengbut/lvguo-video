package com.lvguo.video.playback

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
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
 */
object PlaybackHolder {
    @Volatile private var player: ExoPlayer? = null
    @Volatile var onNextEpisode: (() -> Boolean)? = null
    @Volatile var onPreviousEpisode: (() -> Boolean)? = null
    @Volatile var hasNext: Boolean = false
    @Volatile var hasPrevious: Boolean = false

    @Synchronized
    fun acquire(context: Context): ExoPlayer {
        player?.let { return it }
        val created = ExoPlayer.Builder(context.applicationContext).build().apply {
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
        player = created
        return created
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

    override fun onCreate() {
        super.onCreate()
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
            .setMediaButtonPreferences(ImmutableList.of(prevButton, nextButton))
            .build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        mediaSession

    override fun onDestroy() {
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
