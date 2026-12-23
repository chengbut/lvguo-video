package com.lvguo.video.data

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import com.lvguo.video.ui.DownloadState
import com.lvguo.video.ui.UiDownloadItem

/**
 * 后台下载前台服务（5.13）：下载进行中常驻通知（进度 +
 * 全部暂停/继续动作），切后台/息屏进程不被轻易回收。
 * Android 14（targetSdk 34）规则：类型 dataSync，清单
 * 声明 foregroundServiceType="dataSync" + 权限
 * FOREGROUND_SERVICE_DATA_SYNC；startForeground 带类型
 * 参数（API 29+ 重载，低版本走无类型重载）。
 *
 * 服务本身不跑下载（引擎仍在 DownloadStore 协程里），
 * 只做保活 + 通知；DownloadStore 在 publish 时调
 * DownloadService.sync() 启停与刷新。通知权限未授予时
 * （API 33+）通知不展示但服务照常前台运行，权限申请
 * 由主界面负责。
 */
class DownloadService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int,
    ): Int {
        when (intent?.action) {
            ACTION_PAUSE_ALL ->
                DownloadDirSettings.store?.pauseAll()
            ACTION_RESUME_ALL ->
                DownloadDirSettings.store?.resumeAll()
        }
        val items = DownloadDirSettings.store?.items().orEmpty()
        val active = items.filter {
            it.state == DownloadState.DOWNLOADING ||
                it.state == DownloadState.QUEUED ||
                it.state == DownloadState.CONVERTING
        }
        if (active.isEmpty()) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        val notification = buildNotification(this, items)
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(
                NOTIFICATION_ID, notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_STICKY
    }

    companion object {
        private const val CHANNEL_ID = "downloads"
        private const val NOTIFICATION_ID = 4201
        const val ACTION_PAUSE_ALL =
            "com.lvguo.video.download.PAUSE_ALL"
        const val ACTION_RESUME_ALL =
            "com.lvguo.video.download.RESUME_ALL"

        /**
         * 与引擎状态对齐：有活跃任务就起服务刷通知，
         * 没有就停。后台启动 FGS 受限（API 31+）时
         * 静默放弃保活，下载本身不受影响。
         */
        @Volatile private var lastSyncAt = 0L
        @Volatile private var lastActive = false

        fun sync(context: Context, items: List<UiDownloadItem>) {
            val app = context.applicationContext
            val active = items.any {
                it.state == DownloadState.DOWNLOADING ||
                    it.state == DownloadState.QUEUED ||
                    it.state == DownloadState.CONVERTING
            }
            // 进度发布很密：启停变化立即同步，纯进度刷新
            // 节流到 1 秒一次，避免通知重建刷屏
            val now = System.currentTimeMillis()
            if (active == lastActive && now - lastSyncAt < 1_000) {
                return
            }
            lastActive = active
            lastSyncAt = now
            runCatching {
                if (active) {
                    val intent = Intent(app, DownloadService::class.java)
                    if (Build.VERSION.SDK_INT >= 26) {
                        app.startForegroundService(intent)
                    } else {
                        app.startService(intent)
                    }
                } else {
                    app.stopService(
                        Intent(app, DownloadService::class.java),
                    )
                }
            }
        }

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < 26) return
            val manager = context.getSystemService(
                Context.NOTIFICATION_SERVICE,
            ) as? NotificationManager ?: return
            if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID, "下载",
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply {
                        description = "下载进度与后台下载保活"
                        setShowBadge(false)
                    },
                )
            }
        }

        private fun buildNotification(
            context: Context,
            items: List<UiDownloadItem>,
        ): Notification {
            ensureChannel(context)
            val downloading = items.filter {
                it.state == DownloadState.DOWNLOADING ||
                    it.state == DownloadState.CONVERTING
            }
            val queued = items.count {
                it.state == DownloadState.QUEUED
            }
            val first = downloading.firstOrNull()
            val title = when {
                first != null ->
                    "正在下载 ${first.drama.title} ${first.chapterTitle}"
                        .trim()
                queued > 0 -> "下载排队中"
                else -> "绿果视频下载"
            }
            val parts = ArrayList<String>()
            if (downloading.isNotEmpty()) {
                parts.add("${downloading.size} 个进行中")
            }
            if (queued > 0) parts.add("$queued 个排队")
            first?.sizeText?.takeIf { it.isNotBlank() }
                ?.let { parts.add(it) }
            val percent = if (downloading.isNotEmpty()) {
                (downloading.map { it.progress }.average() * 100)
                    .toInt().coerceIn(0, 100)
            } else {
                0
            }
            val launch = context.packageManager
                .getLaunchIntentForPackage(context.packageName)
            val contentIntent = launch?.let {
                PendingIntent.getActivity(
                    context, 0, it,
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        PendingIntent.FLAG_IMMUTABLE,
                )
            }
            fun actionIntent(action: String, code: Int): PendingIntent =
                PendingIntent.getService(
                    context, code,
                    Intent(context, DownloadService::class.java)
                        .setAction(action),
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        PendingIntent.FLAG_IMMUTABLE,
                )
            val builder = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title)
                .setContentText(parts.joinToString(" · "))
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setProgress(100, percent, downloading.isEmpty())
                .setContentIntent(contentIntent)
            if (downloading.isNotEmpty() || queued > 0) {
                builder.addAction(
                    android.R.drawable.ic_media_pause, "全部暂停",
                    actionIntent(ACTION_PAUSE_ALL, 1),
                )
            }
            if (items.any {
                    it.state == DownloadState.PAUSED ||
                        it.state == DownloadState.FAILED
                }
            ) {
                builder.addAction(
                    android.R.drawable.ic_media_play, "全部继续",
                    actionIntent(ACTION_RESUME_ALL, 2),
                )
            }
            return builder.build()
        }
    }
}
