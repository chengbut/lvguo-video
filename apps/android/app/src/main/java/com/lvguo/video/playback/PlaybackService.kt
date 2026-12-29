package com.lvguo.video.playback

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.CommandButton
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.MediaNotification
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.lvguo.video.MainActivity

/**
 * 播放器所有权（对齐 iOS PlaybackKeepAlive）：系统内核
 * ExoPlayer 归进程单例持有，播放页只借用；显式退出/PiP
 * 关闭才 release，退后台/小窗/锁屏续播。上下集 handler
 * 由播放页注册（切集要回数据层 resolve），页销毁后注销
 * ——划掉任务后只剩本集播完，属已知边界。影子预开的
 * 播放器经 adopt 整体接管，onPlayerSwapped 通知
 * PlaybackService 把 MediaSession 指过去。libmpv 内核
 * 不进 holder：它归播放页/feed 页所有、随页释放，
 * MediaSession 通知播控只覆盖系统内核（已知边界）。
 */
object PlaybackHolder {
    @Volatile private var player: ExoPlayer? = null
    @Volatile var onNextEpisode: (() -> Boolean)? = null
    @Volatile var onPreviousEpisode: (() -> Boolean)? = null
    @Volatile var hasNext: Boolean = false
    @Volatile var hasPrevious: Boolean = false

    /** 持有播放器被换掉（影子接管）时回调新播放器；
     * PlaybackService 在 onCreate 注册、onDestroy 注销。 */
    @Volatile var onPlayerSwapped: ((ExoPlayer) -> Unit)? = null

    /**
     * 首页推荐流当前条播放器（后台播放替代灵动岛）：
     * FeedPage 当前条 Exo 挂到 MediaSession，退后台/
     * 息屏继续播、通知栏/锁屏可播控；切集/切 tab/
     * 进详情/进播放页即 detach，session 指回持有
     * 播放器，防双声。所有权仍归 FeedShadow 池，
     * 这里只借指向、绝不 release。libmpv 条目不进
     * 这里（无 MediaSession，见 FeedPage 边界注）。
     */
    @Volatile var feedPlayer: ExoPlayer? = null
        private set

    /** feed 播放器挂/摘时回调（null=摘下指回持有播放器）。 */
    @Volatile var onFeedPlayerChanged: ((ExoPlayer?) -> Unit)? = null

    @Synchronized
    fun attachFeedPlayer(player: ExoPlayer) {
        if (feedPlayer === player) return
        feedPlayer = player
        onFeedPlayerChanged?.invoke(player)
    }

    @Synchronized
    fun detachFeedPlayer(player: ExoPlayer) {
        if (feedPlayer !== player) return
        feedPlayer = null
        onFeedPlayerChanged?.invoke(null)
    }

    /** 取持有播放器：已有直接复用，没有才新建。 */
    @Synchronized
    fun acquire(context: Context): ExoPlayer {
        player?.let { return it }
        val created = KernelPlayerFactory.build(context)
        player = created
        onPlayerSwapped?.invoke(created)
        return created
    }

    /**
     * 影子接管（对齐 iOS 切集影子）：预开好的影子播放器整体
     * 成为持有播放器，通知 onPlayerSwapped，之前的持有播放器
     * （与影子不是同一个时）释放掉。
     */
    @Synchronized
    fun adopt(shadow: ExoPlayer): ExoPlayer {
        val old = player
        player = shadow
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
        feedPlayer = null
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
 * 灵动岛/后台播放兼容分层（其他安卓机安装口径）：
 * - Android 16+ 且系统允许提升通知（canPostPromotedNotifications）
 *   时，媒体通知换成 ProgressStyle 实时活动胶囊（状态栏
 *   chip+锁屏置顶，剧名/集数/进度/播控），与 MediaSession
 *   通知同 id（1001）二选一，绝不双发打架；
 * - 其余机型（魅族 Flyme 无公开第三方灵动岛 API、Aicy
 *   灵动环是系统功能；小米/华为等 OEM 提升支持不一）
 *   静默降级为原 MediaStyle 媒体通知+锁屏播控，后台
 *   播放不受影响；画中画兜底见 PlayerScreen PiP 实现。
 * 新 API（API 36/36.1）全部反射+版本守门：compileSdk 36
 * 没有 setRequestPromotedOngoing（36.1 才有），且 OEM
 * 阉割/用户关提升时任一步失败都降级默认通知，不崩。
 * 设置接线（LibraryScreens 另一路）：胶囊无开关、能力
 * 驱动；说明行按 capsuleState 显示，UNSUPPORTED_SDK
 * 时整行隐藏，NOT_ALLOWED 时说明去系统设置开启提升
 * 通知；自动画中画开关在 !supportsPip 时隐藏，勿留
 * 假开关。Manifest 需 POST_PROMOTED_NOTIFICATIONS
 * （非运行时权限）+ MainActivity supportsPictureInPicture。
 */
object LiveCompat {
    enum class CapsuleState { UNSUPPORTED_SDK, NOT_ALLOWED, AVAILABLE }

    fun capsuleState(context: Context): CapsuleState {
        if (Build.VERSION.SDK_INT < 36) {
            return CapsuleState.UNSUPPORTED_SDK
        }
        val allowed = runCatching {
            val manager = context.getSystemService(
                NotificationManager::class.java,
            ) ?: return CapsuleState.NOT_ALLOWED
            manager.javaClass
                .getMethod("canPostPromotedNotifications")
                .invoke(manager) as? Boolean
        }.getOrNull() == true
        return if (allowed) {
            CapsuleState.AVAILABLE
        } else {
            CapsuleState.NOT_ALLOWED
        }
    }

    fun canLiveCapsule(context: Context): Boolean =
        capsuleState(context) == CapsuleState.AVAILABLE

    /** 画中画硬件/系统能力（API 26+ 且声明 FEATURE）：
     * 无此能力的机型进 PiP 必失败，设置开关应隐藏。 */
    fun supportsPip(context: Context): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            runCatching {
                context.packageManager.hasSystemFeature(
                    PackageManager.FEATURE_PICTURE_IN_PICTURE,
                )
            }.getOrDefault(false)
}

/**
 * MediaSession 前台服务：媒体通知 + 锁屏播控（iOS Live Activity/NowPlaying
 * 的 Android 等价物）。单条目时间线，上下集走自定义命令转播放页 handler。
 */
@UnstableApi
class PlaybackService : MediaSessionService() {
    private var mediaSession: MediaSession? = null
    private var prevButton: CommandButton? = null
    private var nextButton: CommandButton? = null
    private var sessionActivityIntent: PendingIntent? = null

    // 胶囊进度刷新：MediaSession 只在播态/切集等事件时
    // 更新通知，进度条要靠周期重发。仅 API 36+ 起循环，
    // 且只在胶囊可用+正在播放时真更新；普通机型零开销，
    // 用户中途去系统设置开提升也能在 5 秒内接上
    private val capsuleHandler = Handler(Looper.getMainLooper())
    private val capsuleTick = object : Runnable {
        override fun run() {
            val session = mediaSession
            if (session != null && session.player.isPlaying &&
                LiveCompat.canLiveCapsule(this@PlaybackService)
            ) {
                // 双参版才真刷新通知（单参版是空钩子）；
                // 正在播放，前台服务必须保持
                runCatching { onUpdateNotification(session, true) }
            }
            capsuleHandler.postDelayed(this, CAPSULE_TICK_MS)
        }
    }

    // 影子接管换掉持有播放器时，MediaSession 跟着
    // 指到新播放器，媒体通知与锁屏播控不中断；
    // feed 当前条挂着时不抢指向（防双声/串控）
    private val playerSwapCallback: (ExoPlayer) -> Unit = { swapped ->
        if (PlaybackHolder.feedPlayer == null) {
            mediaSession?.setPlayer(swapped)
        }
    }

    // 首页 feed 当前条挂/摘：挂上 session 指 feed
    // 播放器（通知栏播控当前条、无上下集钮——feed
    // 只播第 1 集）；摘下指回持有播放器并恢复
    // 上下集钮。持有播放器不存在时停服（不现建空实例
    // 留无标题通知），session 不指已释放实例
    private val feedPlayerCallback: (ExoPlayer?) -> Unit = { feed ->
        val session = mediaSession
        if (session != null) {
            if (feed != null) {
                session.setPlayer(feed)
                session.setCustomLayout(ImmutableList.of())
            } else if (PlaybackHolder.peek() == null) {
                // 首页 feed 是唯一播放源且已摘下：没有持有
                // 播放器可指回，现建空实例只会留一条无标题
                // 媒体通知+前台服务空转。直接停服，播放页
                // 再进时 MediaController 会重新拉起
                stopSelf()
            } else {
                session.setPlayer(PlaybackHolder.acquire(this))
                val prev = prevButton
                val next = nextButton
                if (prev != null && next != null) {
                    session.setCustomLayout(
                        ImmutableList.of(prev, next)
                    )
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        PlaybackHolder.onPlayerSwapped = playerSwapCallback
        PlaybackHolder.onFeedPlayerChanged = feedPlayerCallback
        val player = PlaybackHolder.feedPlayer
            ?: PlaybackHolder.acquire(this)
        val sessionActivity = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        sessionActivityIntent = sessionActivity
        // 通知分工：胶囊可用时同 id 换 ProgressStyle，
        // 否则原样委托默认 MediaStyle（见 CapsuleProvider）
        setMediaNotificationProvider(CapsuleProvider())
        if (Build.VERSION.SDK_INT >= 36) {
            capsuleHandler.postDelayed(capsuleTick, CAPSULE_TICK_MS)
        }
        val prev = CommandButton.Builder(CommandButton.ICON_PREVIOUS)
            .setDisplayName("上一集")
            .setSessionCommand(SessionCommand(ACTION_PREVIOUS, Bundle.EMPTY))
            .build()
        val next = CommandButton.Builder(CommandButton.ICON_NEXT)
            .setDisplayName("下一集")
            .setSessionCommand(SessionCommand(ACTION_NEXT, Bundle.EMPTY))
            .build()
        prevButton = prev
        nextButton = next
        mediaSession = MediaSession.Builder(this, player)
            .setCallback(SessionCallback())
            .setSessionActivity(sessionActivity)
            .setCustomLayout(
                // 服务因 feed 当前条而起时不显上下集钮
                if (PlaybackHolder.feedPlayer != null) {
                    ImmutableList.of()
                } else {
                    ImmutableList.of(prev, next)
                }
            )
            .build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        mediaSession

    override fun onDestroy() {
        capsuleHandler.removeCallbacks(capsuleTick)
        // 只清自己注册的回调，别误删后来者注册的
        if (PlaybackHolder.onPlayerSwapped === playerSwapCallback) {
            PlaybackHolder.onPlayerSwapped = null
        }
        if (PlaybackHolder.onFeedPlayerChanged === feedPlayerCallback) {
            PlaybackHolder.onFeedPlayerChanged = null
        }
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    /**
     * 实时活动胶囊 Provider：包装默认 MediaStyle provider。
     * 胶囊可用（API 36+ 且 canPostPromotedNotifications）
     * 时返回同 id 的 ProgressStyle 通知请求系统提升为
     * 状态栏 chip/锁屏置顶；不可用或构建任一步失败，
     * 原样委托默认 provider——普通安卓的后台播放+通知
     * 栏媒体控制与改前完全一致。MediaStyle 本身不可
     * 提升，故胶囊必须是另一条样式、不能给媒体通知
     * 硬加提升标记。
     */
    private inner class CapsuleProvider : MediaNotification.Provider {
        private val fallback =
            DefaultMediaNotificationProvider(this@PlaybackService)

        override fun createNotification(
            session: MediaSession,
            customLayout: ImmutableList<CommandButton>,
            actionFactory: MediaNotification.ActionFactory,
            callback: MediaNotification.Provider.Callback,
        ): MediaNotification =
            buildCapsule(session, customLayout, actionFactory)
                ?: fallback.createNotification(
                    session, customLayout, actionFactory, callback,
                )

        override fun handleCustomCommand(
            session: MediaSession,
            action: String,
            extras: Bundle,
        ): Boolean = fallback.handleCustomCommand(session, action, extras)

        private fun buildCapsule(
            session: MediaSession,
            customLayout: ImmutableList<CommandButton>,
            actionFactory: MediaNotification.ActionFactory,
        ): MediaNotification? = runCatching {
            if (!LiveCompat.canLiveCapsule(this@PlaybackService)) {
                return null
            }
            val player = session.player
            val metadata = player.mediaMetadata
            // 提升要求 contentTitle 非空；无标题（如空
            // 持有播放器）不硬凑，降级默认通知
            val title = metadata.title?.toString()
                ?.takeIf { it.isNotBlank() } ?: return null
            val episode = metadata.artist?.toString().orEmpty()
            val durationMs = player.duration.takeIf { it > 0 } ?: 0L
            val positionMs = player.currentPosition.coerceAtLeast(0L)
            ensureCapsuleChannel()
            val builder = Notification.Builder(
                this@PlaybackService, CAPSULE_CHANNEL_ID,
            )
                .setSmallIcon(applicationInfo.icon)
                .setContentTitle(title)
                .setContentText(
                    listOf(
                        episode,
                        "${formatClock(positionMs)} / " +
                            formatClock(durationMs),
                    ).filter { it.isNotBlank() }.joinToString(" · "),
                )
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setCategory(Notification.CATEGORY_PROGRESS)
                .setContentIntent(sessionActivityIntent)
                .setDeleteIntent(
                    actionFactory
                        .createNotificationDismissalIntent(session),
                )
            // 上下集钮只在 customLayout 里有时加（feed
            // 当前条布局为空，不显假钮）；播/暂停恒有
            for (button in customLayout) {
                val compat = actionFactory
                    .createCustomActionFromCustomCommandButton(
                        session, button,
                    )
                val icon = compat.iconCompat
                    ?.toIcon(this@PlaybackService)
                    ?: Icon.createWithResource(
                        this@PlaybackService,
                        android.R.drawable.ic_media_next,
                    )
                builder.addAction(
                    Notification.Action.Builder(
                        icon, compat.title, compat.actionIntent,
                    ).build(),
                )
            }
            val playing = player.isPlaying
            builder.addAction(
                Notification.Action.Builder(
                    Icon.createWithResource(
                        this@PlaybackService,
                        if (playing) {
                            android.R.drawable.ic_media_pause
                        } else {
                            android.R.drawable.ic_media_play
                        },
                    ),
                    if (playing) "暂停" else "播放",
                    actionFactory.createMediaActionPendingIntent(
                        session, Player.COMMAND_PLAY_PAUSE.toLong(),
                    ),
                ).build(),
            )
            applyProgressStyle(builder, positionMs, durationMs)
            applyShortCriticalText(
                builder,
                episode.takeIf { it.isNotBlank() }?.take(7)
                    ?: "-${formatClock(durationMs - positionMs)}",
            )
            requestPromotion(builder)
            val notification = builder.build()
            // 结构不合提升要求（OEM 额外门槛等）时不发
            // 半成品胶囊，降级默认媒体通知
            if (!hasPromotableCharacteristics(notification)) {
                return null
            }
            MediaNotification(
                DefaultMediaNotificationProvider.DEFAULT_NOTIFICATION_ID,
                notification,
            )
        }.getOrNull()

        private fun ensureCapsuleChannel() {
            val manager = getSystemService(
                NotificationManager::class.java,
            ) ?: return
            if (manager.getNotificationChannel(CAPSULE_CHANNEL_ID)
                == null
            ) {
                // IMPORTANCE_LOW：无声且非 MIN（MIN 频道
                // 不可提升）；minSdk 26 频道 API 直用
                manager.createNotificationChannel(
                    NotificationChannel(
                        CAPSULE_CHANNEL_ID,
                        "播放进度",
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply { setShowBadge(false) },
                )
            }
        }

        /** ProgressStyle 全反射（API 36）：单段长 1000，
         * progress 按位置比例；无时长时不确定进度。 */
        private fun applyProgressStyle(
            builder: Notification.Builder,
            positionMs: Long,
            durationMs: Long,
        ) {
            val styleClass =
                Class.forName("android.app.Notification\$ProgressStyle")
            val segmentClass = Class.forName(
                "android.app.Notification\$ProgressStyle\$Segment",
            )
            val style = styleClass.getConstructor().newInstance()
            val segment = segmentClass
                .getConstructor(Int::class.javaPrimitiveType)
                .newInstance(PROGRESS_MAX)
            styleClass.getMethod("addProgressSegment", segmentClass)
                .invoke(style, segment)
            if (durationMs > 0) {
                val progress = (positionMs * PROGRESS_MAX / durationMs)
                    .toInt().coerceIn(0, PROGRESS_MAX)
                styleClass.getMethod(
                    "setProgress", Int::class.javaPrimitiveType,
                ).invoke(style, progress)
            } else {
                styleClass.getMethod(
                    "setProgressIndeterminate",
                    Boolean::class.javaPrimitiveType,
                ).invoke(style, true)
            }
            builder.javaClass
                .getMethod("setStyle", Notification.Style::class.java)
                .invoke(builder, style)
        }

        /** 状态栏 chip 短文本（API 36，反射；失败忽略，
         * 胶囊本体仍可提升，只是 chip 无字）。 */
        private fun applyShortCriticalText(
            builder: Notification.Builder,
            text: String,
        ) {
            runCatching {
                builder.javaClass
                    .getMethod("setShortCriticalText", String::class.java)
                    .invoke(builder, text)
            }
        }

        /** 请求提升：setRequestPromotedOngoing 是
         * API 36.1 才有，compileSdk 36 编不过直调，
         * 反射优先、extras 字符串键兜底（等价）。 */
        private fun requestPromotion(builder: Notification.Builder) {
            val reflected = runCatching {
                builder.javaClass.getMethod(
                    "setRequestPromotedOngoing",
                    Boolean::class.javaPrimitiveType,
                ).invoke(builder, true)
            }.isSuccess
            if (!reflected) {
                builder.addExtras(
                    Bundle().apply {
                        putBoolean("android.requestPromotedOngoing", true)
                    },
                )
            }
        }

        private fun hasPromotableCharacteristics(
            notification: Notification,
        ): Boolean = runCatching {
            notification.javaClass
                .getMethod("hasPromotableCharacteristics")
                .invoke(notification) as? Boolean
        }.getOrNull() == true

        private fun formatClock(ms: Long): String {
            val totalSeconds = (ms.coerceAtLeast(0L) / 1000).toInt()
            val hours = totalSeconds / 3600
            val minutes = totalSeconds % 3600 / 60
            val seconds = totalSeconds % 60
            return if (hours > 0) {
                "%d:%02d:%02d".format(hours, minutes, seconds)
            } else {
                "%d:%02d".format(minutes, seconds)
            }
        }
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
        private const val CAPSULE_CHANNEL_ID = "lvguo_live_capsule"
        private const val CAPSULE_TICK_MS = 5_000L
        private const val PROGRESS_MAX = 1000
    }
}
