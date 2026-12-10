package com.lvguo.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lvguo.video.data.FileSource

/* 历史/收藏/下载/我的/资源模块占位模型，与 iOS Stores/Downloads/ModuleStore 对应。 */
data class UiHistoryItem(
    val drama: UiDrama,
    val chapterTitle: String = "",
    val chapterIndex: Int = 0,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val updatedAtText: String = "",
)

enum class DownloadState { QUEUED, DOWNLOADING, PAUSED, DONE, FAILED }

data class UiDownloadItem(
    val id: String = "",
    val drama: UiDrama,
    val chapterTitle: String = "",
    val progress: Float = 0f,
    val state: DownloadState = DownloadState.QUEUED,
    val sizeText: String = "",
    val localPath: String = "",
    val chapterIndex: Int = 0,
)

data class UiModuleItem(
    val id: String = "",
    val name: String = "",
    val version: String = "",
    val desc: String = "",
    val enabled: Boolean = true,
    val isCurrent: Boolean = false,
    val homeModeText: String = "",       // 首页展示：推荐流/网格/片库网格/文件列表
    val hasLogin: Boolean = false,
    val loginStateText: String = "",     // 未登录/已登录/检测中…
    val accountName: String = "",
    val accountAvatarUrl: String = "",
    val isFileSource: Boolean = false,
)

data class UiSettings(
    val backgroundPlay: Boolean = true,
    val autoPip: Boolean = true,
    val defaultSpeed: Float = 1f,
    val longPressSpeed: Float = 2f,
    val skipIntroSec: Int = 0,
    val skipOutroSec: Int = 0,
    val showClock: Boolean = true,
    val showSpeedMeter: Boolean = true,
    val swipeLevels: Boolean = true,
    // 播放设置补全（对齐 iOS Stores.swift 键名/默认值）
    val startMuted: Boolean = false,
    val keepScreenAwake: Boolean = true,
    val recordHistory: Boolean = true,
    val doubleTapSeek: Boolean = true,
    val swipeEpisodes: Boolean = false,
    val longPressBoostEnabled: Boolean = true,
    val boostZone: String = "center", // center / sides
    val boostZoneWidth: Float = 0.34f,
    val videoFit: String = "auto", // auto/stretch/crop/fitWidth/fitHeight/original/4:3/16:9
    val autoAdvance: Boolean = true,
    val diaryUploadEnabled: Boolean = false,
    val diaryUploadRepo: String = "chengbut/lvguo-diary",
    val danmakuEnabled: Boolean = true,
    val danmakuPrefs: DanmakuPrefs = DanmakuPrefs(),
    val appearance: String = "跟随系统",
    val proxyEnabled: Boolean = false,
    val proxyAddress: String = "",
    val downloadWifiOnly: Boolean = true,
    val pureBlack: Boolean = false,
    val themeColor: String = "orange",   // orange/green/blue/purple/pink
    // 外观（对齐 iOS AppearanceStore 键名/默认值）
    val historyTab: Boolean = true,
    val launchOnFavorites: Boolean = false,
    val blurCoversButton: Boolean = false,
    val blurCoversLaunch: String = "off", // off/adult/all
    val blurAllCovers: Boolean = true,
    val storageText: String = "",
    val versionText: String = "",
)

@Composable
private fun PageHeader(title: String, action: String? = null, onAction: () -> Unit = {}) {
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        if (action != null) TextButton(onClick = onAction) { Text(action) }
    }
}

@Composable
fun HistoryScreen(
    items: List<UiHistoryItem>,
    sourceName: String = "",
    blurCovers: Boolean = false,
    onOpen: (UiHistoryItem) -> Unit = {},
    onDelete: (UiHistoryItem) -> Unit = {},
    onClearAll: () -> Unit = {},
    onSyncHistory: (() -> Unit)? = null,
) {
    Column(Modifier.fillMaxSize()) {
        PageHeader("历史", if (items.isEmpty()) null else "清空", onClearAll)
        if (sourceName.isNotBlank() || onSyncHistory != null) {
            Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                if (sourceName.isNotBlank()) Text("当前源：$sourceName", fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f))
                if (onSyncHistory != null) TextButton(onClick = onSyncHistory) { Text("同步历史") }
            }
        }
        if (items.isEmpty()) { EmptyState("还没有观看记录，去首页挑一部吧"); return@Column }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 12.dp, bottom = 96.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(items, key = { it.drama.id + it.chapterIndex }) { item ->
                GlassCard(Modifier.fillMaxWidth().tvFocusHighlight(), onClick = { onOpen(item) }) {
                    Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        CoverImage(item.drama.coverUrl, item.drama.title,
                            Modifier.size(width = 52.dp, height = 78.dp).clip(RoundedCornerShape(10.dp)),
                            blur = blurCovers)
                        Spacer(Modifier.width(12.dp))
                        Column(Modifier.weight(1f)) {
                            Text(item.drama.title, fontWeight = FontWeight.Medium, maxLines = 1,
                                overflow = TextOverflow.Ellipsis)
                            Text(listOf(item.chapterTitle,
                                if (item.positionMs > 0) "看到 ${formatTime(item.positionMs)}" else "",
                                item.updatedAtText).filter { it.isNotBlank() }.joinToString(" · "),
                                fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            if (item.durationMs > 0) {
                                Spacer(Modifier.height(6.dp))
                                LinearProgressIndicator(
                                    progress = { (item.positionMs.toFloat() / item.durationMs)
                                        .coerceIn(0f, 1f) },
                                    modifier = Modifier.fillMaxWidth())
                            }
                        }
                        TextButton(onClick = { onDelete(item) }) { Text("删除") }
                    }
                }
            }
        }
    }
}

@Composable
fun FavoritesScreen(
    items: List<UiDrama>,
    sourceName: String = "",
    blurCovers: Boolean = false,
    onOpen: (UiDrama) -> Unit = {},
    onRemove: (UiDrama) -> Unit = {},
    onClearAll: () -> Unit = {},
) {
    Column(Modifier.fillMaxSize()) {
        PageHeader("收藏", if (items.isEmpty()) null else "清空", onClearAll)
        if (sourceName.isNotBlank()) Text("当前源：$sourceName", fontSize = 12.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 16.dp))
        if (items.isEmpty()) { EmptyState("还没有收藏，详情页点星标收藏"); return@Column }
        LazyVerticalGrid(GridCells.Fixed(gridColumns()), Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 12.dp, bottom = 96.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(items, key = { it.id }) { drama ->
                Column {
                    DramaCard(drama, blurCover = blurCovers) { onOpen(drama) }
                    TextButton(onClick = { onRemove(drama) }) { Text("取消收藏", fontSize = 12.sp) }
                }
            }
        }
    }
}

@Composable
fun DownloadsScreen(
    items: List<UiDownloadItem>,
    blurCovers: Boolean = false,
    onPlay: (UiDownloadItem) -> Unit = {},
    onPauseResume: (UiDownloadItem) -> Unit = {},
    onRetry: (UiDownloadItem) -> Unit = {},
    onDelete: (UiDownloadItem) -> Unit = {},
    onClearDone: () -> Unit = {},
) {
    var segment by remember { mutableStateOf(0) }
    val shown = items.filter {
        if (segment == 0) it.state != DownloadState.DONE else it.state == DownloadState.DONE
    }
    Column(Modifier.fillMaxSize()) {
        PageHeader("下载", if (items.any { it.state == DownloadState.DONE }) "清已完成" else null,
            onClearDone)
        // 对照 iOS 下载页分段：下载中 / 已下载
        Row(Modifier.padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            GlassChip("下载中 ${items.count { it.state != DownloadState.DONE }}",
                selected = segment == 0) { segment = 0 }
            GlassChip("已下载 ${items.count { it.state == DownloadState.DONE }}",
                selected = segment == 1) { segment = 1 }
        }
        if (shown.isEmpty()) {
            EmptyState(if (segment == 0) "没有下载中的任务，在详情页点下载选集"
                else "还没有已下载的视频")
            return@Column
        }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 12.dp, bottom = 96.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(shown, key = { it.id }) { item ->
                GlassCard(Modifier.fillMaxWidth().tvFocusHighlight(), onClick = if (item.state == DownloadState.DONE) ({ onPlay(item) }) else null) {
                    Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        CoverImage(item.drama.coverUrl, item.drama.title,
                            Modifier.size(width = 52.dp, height = 78.dp).clip(RoundedCornerShape(10.dp)),
                            blur = blurCovers)
                        Spacer(Modifier.width(12.dp))
                        Column(Modifier.weight(1f)) {
                            Text(item.drama.title, fontWeight = FontWeight.Medium, maxLines = 1,
                                overflow = TextOverflow.Ellipsis)
                            val stateText = when (item.state) {
                                DownloadState.QUEUED -> "排队中"
                                DownloadState.DOWNLOADING -> "下载中 ${(item.progress * 100).toInt()}%"
                                DownloadState.PAUSED -> "已暂停 ${(item.progress * 100).toInt()}%"
                                DownloadState.DONE -> "已完成"
                                DownloadState.FAILED -> "失败"
                            }
                            Text(listOf(item.chapterTitle, stateText, item.sizeText)
                                .filter { it.isNotBlank() }.joinToString(" · "),
                                fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            if (item.state == DownloadState.DOWNLOADING ||
                                item.state == DownloadState.PAUSED) {
                                Spacer(Modifier.height(6.dp))
                                LinearProgressIndicator(
                                    progress = { item.progress.coerceIn(0f, 1f) },
                                    modifier = Modifier.fillMaxWidth())
                            }
                        }
                        Column(horizontalAlignment = Alignment.End) {
                            when (item.state) {
                                DownloadState.DONE ->
                                    TextButton(onClick = { onPlay(item) }) { Text("播放") }
                                DownloadState.FAILED ->
                                    TextButton(onClick = { onRetry(item) }) { Text("重试") }
                                else -> TextButton(onClick = { onPauseResume(item) }) {
                                    Text(if (item.state == DownloadState.PAUSED) "继续" else "暂停")
                                }
                            }
                            TextButton(onClick = { onDelete(item) }) { Text("删除") }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SwitchRow(title: String, desc: String = "", checked: Boolean,
                      onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp)
        .clip(RoundedCornerShape(12.dp))
        .background(MaterialTheme.colorScheme.surface)
        .padding(horizontal = 16.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 17.sp)
            if (desc.isNotBlank()) Text(desc, fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(checked, onChange)
    }
}

@Composable
private fun ValueRow(title: String, value: String, onClick: () -> Unit = {}) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp)
        .clip(RoundedCornerShape(12.dp))
        .background(MaterialTheme.colorScheme.surface)
        .clickable { onClick() }
        .padding(horizontal = 16.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), fontSize = 17.sp)
        Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 17.sp)
        Spacer(Modifier.width(4.dp))
        LvIconView(LvIcon.CHEVRON_RIGHT, size = 14.dp,
            tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f))
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(text, fontWeight = FontWeight.Normal, fontSize = 13.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(start = 32.dp, top = 22.dp, bottom = 7.dp))
}

/**
 * 我的：模块登录区、资源模块管理入口、播放/外观/弹幕/下载/存储/代理/诊断设置。
 * 设置变更经 onSettingsChange 回传整份 UiSettings，数据层负责落盘。
 */
@Composable
fun MineScreen(
    settings: UiSettings,
    modules: List<UiModuleItem>,
    accountName: String = "",
    onSettingsChange: (UiSettings) -> Unit = {},
    onOpenResources: () -> Unit = {},
    onOpenFileSources: () -> Unit = {},
    onModuleLogin: (UiModuleItem) -> Unit = {},
    onSyncHistory: (UiModuleItem) -> Unit = {},
    onDiagnostics: () -> Unit = {},
    onCheckUpdate: () -> Unit = {},
    onBackup: () -> Unit = {},
    onRestore: () -> Unit = {},
    diaryTokenDraft: String = "",
    diaryTokenSaveFailed: Boolean = false,
    diaryConnStatusText: String = "尚未检测",
    diaryUploadStatusText: String? = null,
    diaryBusy: Boolean = false,
    onDiaryTokenChange: (String) -> Unit = {},
    onDiaryValidate: () -> Unit = {},
    onDiaryManualUpload: () -> Unit = {},
    onOpenHistory: () -> Unit = {},
) {
    var proxyDraft by remember(settings.proxyAddress) { mutableStateOf(settings.proxyAddress) }
    var showDanmakuSettings by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        PageHeader("我的")
        val loginModules = modules.filter { it.hasLogin }
        if (loginModules.isNotEmpty() || accountName.isNotBlank()) {
            SectionTitle("账号")
            if (accountName.isNotBlank()) ValueRow(accountName, "已登录")
            loginModules.forEach { m ->
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    if (m.accountAvatarUrl.isNotBlank()) {
                        CoverImage(m.accountAvatarUrl, m.accountName.ifBlank { m.name },
                            Modifier.size(40.dp).clip(androidx.compose.foundation.shape.CircleShape))
                        Spacer(Modifier.width(10.dp))
                    }
                    Column(Modifier.weight(1f)) {
                        Text(m.accountName.ifBlank { m.name })
                        Text(m.loginStateText.ifBlank { "未登录" }, fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    TextButton(onClick = { onSyncHistory(m) }) { Text("同步历史") }
                    OutlinedButton(onClick = { onModuleLogin(m) }) { Text("登录") }
                }
            }
        }
        SectionTitle("资源")
        ValueRow("资源模块管理", "${modules.size} 个") { onOpenResources() }
        ValueRow("文件源 / 片库", "云盘 · WebDAV · FTP · 本地") { onOpenFileSources() }
        modules.firstOrNull { it.isCurrent }?.let {
            ValueRow("当前源", it.name) { onOpenResources() }
        }
        SectionTitle("播放")
        ValueRow("默认倍速", "${settings.defaultSpeed}x") {
            val speeds = listOf(0.5f, 0.75f, 1f, 1.1f, 1.25f, 1.5f, 2f, 3f)
            val next = speeds[(speeds.indexOf(settings.defaultSpeed) + 1).mod(speeds.size)]
            onSettingsChange(settings.copy(defaultSpeed = next))
        }
        SwitchRow("默认静音播放", "打开后每次进播放先静音，点音量按钮恢复声音", settings.startMuted) {
            onSettingsChange(settings.copy(startMuted = it))
        }
        ValueRow("跳过片头", if (settings.skipIntroSec == 0) "关闭" else "${settings.skipIntroSec} 秒") {
            val opts = listOf(0, 5, 10, 15, 30)
            onSettingsChange(settings.copy(
                skipIntroSec = opts[(opts.indexOf(settings.skipIntroSec) + 1).mod(opts.size)]))
        }
        ValueRow("跳过片尾", if (settings.skipOutroSec == 0) "关闭" else "${settings.skipOutroSec} 秒") {
            val opts = listOf(0, 10, 30, 60, 90)
            onSettingsChange(settings.copy(
                skipOutroSec = opts[(opts.indexOf(settings.skipOutroSec) + 1).mod(opts.size)]))
        }
        SwitchRow("播放时保持屏幕常亮", "", settings.keepScreenAwake) {
            onSettingsChange(settings.copy(keepScreenAwake = it))
        }
        SwitchRow("记录观看历史", "", settings.recordHistory) {
            onSettingsChange(settings.copy(recordHistory = it))
        }
        SwitchRow("后台播放", "退到后台继续出声", settings.backgroundPlay) {
            onSettingsChange(settings.copy(backgroundPlay = it))
        }
        SwitchRow("自动画中画", "仅后台播放开启时生效", settings.autoPip) {
            onSettingsChange(settings.copy(autoPip = it))
        }
        // 日记自动上报（对齐 iOS「我的→播放」同组位置）：默认关；
        // 令牌只存本机加密存储，不进设置 JSON
        SwitchRow(
            "日记自动上报",
            "播放失败后自动把全部调试日记发到上报仓库，也可手动上报，省去手动截图导出",
            settings.diaryUploadEnabled,
        ) {
            onSettingsChange(settings.copy(diaryUploadEnabled = it))
        }
        if (settings.diaryUploadEnabled) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("上报仓库", fontSize = 16.sp, modifier = Modifier.width(84.dp))
                OutlinedTextField(
                    settings.diaryUploadRepo,
                    { onSettingsChange(settings.copy(diaryUploadRepo = it)) },
                    Modifier.weight(1f),
                    placeholder = { Text("owner/repo") },
                    singleLine = true,
                )
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("上报令牌", fontSize = 16.sp, modifier = Modifier.width(84.dp))
                OutlinedTextField(
                    diaryTokenDraft,
                    onDiaryTokenChange,
                    Modifier.weight(1f),
                    placeholder = { Text("GitHub 令牌") },
                    singleLine = true,
                    visualTransformation =
                        androidx.compose.ui.text.input.PasswordVisualTransformation(),
                )
            }
            Text(
                "令牌只存本机加密存储，只发日记原文，不带账号与设备信息；留空则不发送。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 2.dp),
            )
            if (diaryTokenSaveFailed) {
                Text(
                    "令牌保存失败，请重新粘贴",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 2.dp),
                )
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("连接状态", fontSize = 16.sp, modifier = Modifier.weight(1f))
                Text(
                    diaryConnStatusText, fontSize = 14.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(onClick = onDiaryValidate, enabled = !diaryBusy) {
                    Text("检测连接")
                }
                Spacer(Modifier.weight(1f))
                TextButton(onClick = onDiaryManualUpload, enabled = !diaryBusy) {
                    Text("立即上报全部日记")
                }
            }
            if (diaryUploadStatusText != null) {
                Text(
                    diaryUploadStatusText,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 2.dp),
                )
            }
        }
        SectionTitle("手势与显示")
        SwitchRow("双击快进 / 快退", "双击画面外侧快进或快退 10 秒", settings.doubleTapSeek) {
            onSettingsChange(settings.copy(doubleTapSeek = it))
        }
        SwitchRow("滑动调节亮度 / 音量", "左半屏上下滑调亮度，右半屏调音量", settings.swipeLevels) {
            onSettingsChange(settings.copy(swipeLevels = it))
        }
        SwitchRow("滑动切换集数", "上下滑动切换上一集 / 下一集", settings.swipeEpisodes) {
            onSettingsChange(settings.copy(swipeEpisodes = it))
        }
        SwitchRow("显示时钟", "", settings.showClock) {
            onSettingsChange(settings.copy(showClock = it))
        }
        SwitchRow("显示网速", "", settings.showSpeedMeter) {
            onSettingsChange(settings.copy(showSpeedMeter = it))
        }
        SwitchRow("长按倍速", "", settings.longPressBoostEnabled) {
            onSettingsChange(settings.copy(longPressBoostEnabled = it))
        }
        ValueRow("长按倍速倍率", "${settings.longPressSpeed}x") {
            val speeds = listOf(1.5f, 2f, 2.5f, 3f, 4f)
            val next = speeds[(speeds.indexOf(settings.longPressSpeed) + 1).mod(speeds.size)]
            onSettingsChange(settings.copy(longPressSpeed = next))
        }
        ValueRow(
            "长按倍速区域",
            if (settings.boostZone == "sides") "两侧中间条" else "中央区域",
        ) {
            onSettingsChange(settings.copy(
                boostZone = if (settings.boostZone == "sides") "center" else "sides"))
        }
        ValueRow("区域宽度", "${(settings.boostZoneWidth * 100).toInt()}%") {
            val opts = listOf(0.2f, 0.26f, 0.34f, 0.42f, 0.5f, 0.6f)
            val idx = opts.indexOfFirst { kotlin.math.abs(it - settings.boostZoneWidth) < 0.01f }
            onSettingsChange(settings.copy(boostZoneWidth = opts[(idx + 1).mod(opts.size)]))
        }
        ValueRow("默认画面比例", when (settings.videoFit) {
            "stretch" -> "拉伸"; "crop" -> "裁切"; "fitWidth" -> "等宽"
            "fitHeight" -> "等高"; "original" -> "原始"; "4:3" -> "4:3"
            "16:9" -> "16:9"; else -> "自动"
        }) {
            val opts = listOf(
                "auto", "stretch", "crop", "fitWidth", "fitHeight",
                "original", "4:3", "16:9",
            )
            onSettingsChange(settings.copy(
                videoFit = opts[(opts.indexOf(settings.videoFit) + 1).mod(opts.size)]))
        }
        SectionTitle("弹幕与外观")
        SwitchRow("弹幕", "", settings.danmakuEnabled) {
            onSettingsChange(settings.copy(danmakuEnabled = it))
        }
        if (settings.danmakuEnabled) {
            ValueRow("弹幕设置", "字号、颜色、显示区域与屏蔽词") {
                showDanmakuSettings = !showDanmakuSettings
            }
            if (showDanmakuSettings) {
                DanmakuSettingsForm(settings.danmakuPrefs) { prefs ->
                    onSettingsChange(settings.copy(danmakuPrefs = prefs))
                }
            }
        }
        ValueRow("外观", settings.appearance) {
            val opts = listOf("跟随系统", "浅色", "深色")
            onSettingsChange(settings.copy(
                appearance = opts[(opts.indexOf(settings.appearance) + 1).mod(opts.size)]))
        }
        SwitchRow("纯黑背景", "深色下背景纯黑", settings.pureBlack) {
            onSettingsChange(settings.copy(pureBlack = it))
        }
        ValueRow("主题色", when (settings.themeColor) {
            "green" -> "绿"; "blue" -> "蓝"; "purple" -> "紫"; "pink" -> "粉"
            else -> "橙"
        }) {
            val opts = listOf("orange", "green", "blue", "purple", "pink")
            onSettingsChange(settings.copy(
                themeColor = opts[(opts.indexOf(settings.themeColor) + 1).mod(opts.size)]))
        }
        // 外观三件套 + 封面模糊（对照 iOS AppearanceSettingsView 文案/顺序）
        SwitchRow(
            "在主页底栏显示历史",
            "关闭后仍可在「我的」里打开观看记录",
            settings.historyTab,
        ) {
            onSettingsChange(settings.copy(historyTab = it))
        }
        SwitchRow(
            "打开应用时显示收藏页",
            "打开后进应用直接显示收藏页，关闭则显示首页",
            settings.launchOnFavorites,
        ) {
            onSettingsChange(settings.copy(launchOnFavorites = it))
        }
        SwitchRow(
            "在主页显示模糊封面按钮",
            "首页站源按钮左边显示眼睛按钮，点一下模糊封面，再点恢复",
            settings.blurCoversButton,
        ) {
            onSettingsChange(settings.copy(blurCoversButton = it))
        }
        SwitchRow(
            "模糊所有界面的封面",
            if (settings.blurCoversButton) {
                "关闭后只模糊首页的封面"
            } else {
                "需先打开在主页显示模糊封面按钮"
            },
            settings.blurCoversButton && settings.blurAllCovers,
        ) {
            if (settings.blurCoversButton) {
                onSettingsChange(settings.copy(blurAllCovers = it))
            }
        }
        ValueRow(
            "开屏自动模糊封面",
            when {
                !settings.blurCoversButton ->
                    "需先打开在主页显示模糊封面按钮"
                settings.blurCoversLaunch == "adult" -> "仅限制级"
                settings.blurCoversLaunch == "all" -> "全部"
                else -> "关闭"
            },
        ) {
            if (settings.blurCoversButton) {
                val opts = listOf("off", "adult", "all")
                onSettingsChange(settings.copy(
                    blurCoversLaunch = opts[
                        (opts.indexOf(settings.blurCoversLaunch) + 1)
                            .mod(opts.size)
                    ],
                ))
            }
        }
        SectionTitle("下载与存储")
        SwitchRow("仅 Wi-Fi 下载", "", settings.downloadWifiOnly) {
            onSettingsChange(settings.copy(downloadWifiOnly = it))
        }
        if (settings.storageText.isNotBlank()) ValueRow("存储占用", settings.storageText)
        ValueRow("备份数据", "") { onBackup() }
        ValueRow("恢复数据", "") { onRestore() }
        SectionTitle("代理")
        SwitchRow("启用代理", "", settings.proxyEnabled) {
            onSettingsChange(settings.copy(proxyEnabled = it))
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(proxyDraft, { proxyDraft = it }, Modifier.weight(1f),
                placeholder = { Text("http://127.0.0.1:7890") }, singleLine = true)
            Spacer(Modifier.width(8.dp))
            OutlinedButton(onClick = {
                onSettingsChange(settings.copy(proxyAddress = proxyDraft.trim()))
            }) { Text("保存") }
        }
        SectionTitle("其他")
        // 底栏历史页签关闭时从这里打开观看记录（对照 iOS MineView）
        if (!settings.historyTab) {
            ValueRow("观看记录", "底栏历史页签已关闭，从这里打开") {
                onOpenHistory()
            }
        }
        ValueRow("诊断", "") { onDiagnostics() }
        ValueRow("检查更新", settings.versionText) { onCheckUpdate() }
        if (settings.versionText.isNotBlank()) {
            Box(Modifier.fillMaxWidth().padding(20.dp), Alignment.Center) {
                Text("绿果视频 ${settings.versionText}", fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Spacer(Modifier.height(96.dp))
    }
}

/**
 * 资源页合并（7.16，对齐 iOS ResourcesView）：站源模块与文件源
 * 同页管理；「设为当前」决定首页跟随哪一类（homeFollowKind），
 * 每源首页展示方式分段切换；卸载/删除均先确认并说明保留数据。
 */
@Composable
fun ResourcesScreen(
    modules: List<UiModuleItem>,
    fileSources: List<FileSource> = emptyList(),
    currentFileSourceId: String = "",
    homeFollowKind: String = "module",
    moduleHomeModes: Map<String, String> = emptyMap(),
    fileHomeModes: Map<String, String> = emptyMap(),
    onBack: () -> Unit = {},
    onSetCurrent: (UiModuleItem) -> Unit = {},
    onToggleEnabled: (UiModuleItem, Boolean) -> Unit = { _, _ -> },
    onCycleHomeMode: (UiModuleItem) -> Unit = {},
    onSetModuleHomeMode: (UiModuleItem, String) -> Unit = { _, _ -> },
    onInstallFromUrl: (String) -> Unit = {},
    onInstallFromFile: () -> Unit = {},
    onRemove: (UiModuleItem) -> Unit = {},
    onModuleLogin: (UiModuleItem) -> Unit = {},
    onOpenFileSources: () -> Unit = {},
    onSetCurrentFileSource: (FileSource) -> Unit = {},
    onRemoveFileSource: (FileSource) -> Unit = {},
    onSetFileHomeMode: (FileSource, String) -> Unit = { _, _ -> },
    onOpenFileSource: (FileSource) -> Unit = {},
) {
    var installUrl by remember { mutableStateOf("") }
    var pendingRemoveModule by remember { mutableStateOf<UiModuleItem?>(null) }
    var pendingRemoveFile by remember { mutableStateOf<FileSource?>(null) }

    pendingRemoveModule?.let { m ->
        AlertDialog(
            onDismissRequest = { pendingRemoveModule = null },
            title = { Text("卸载「${m.name}」？") },
            text = {
                Text(
                    "追剧、观看记录和已下载视频会保留，重新安装前不显示；" +
                        "正在下载的集会暂停。"
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    pendingRemoveModule = null
                    onRemove(m)
                }) { Text("卸载", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { pendingRemoveModule = null }) {
                    Text("取消")
                }
            },
        )
    }
    pendingRemoveFile?.let { source ->
        AlertDialog(
            onDismissRequest = { pendingRemoveFile = null },
            title = { Text("删除文件源「${source.name}」？") },
            text = {
                Text("只删除这台设备上的连接信息，网盘/服务器上的文件不受影响。")
            },
            confirmButton = {
                TextButton(onClick = {
                    pendingRemoveFile = null
                    onRemoveFileSource(source)
                }) { Text("删除", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { pendingRemoveFile = null }) {
                    Text("取消")
                }
            },
        )
    }

    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().padding(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier.size(36.dp)
                    .glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                    .clickable { onBack() },
                contentAlignment = Alignment.Center,
            ) {
                LvIconView(
                    LvIcon.CHEVRON_LEFT, size = 18.dp,
                    tint = MaterialTheme.colorScheme.onSurface,
                )
            }
            Spacer(Modifier.width(10.dp))
            Text("资源", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(
                start = 12.dp, end = 12.dp, top = 8.dp, bottom = 96.dp,
            ),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            item {
                Text(
                    "站源 · 模块管理", fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(start = 4.dp, top = 4.dp),
                )
            }
            item {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    OutlinedTextField(
                        installUrl, { installUrl = it }, Modifier.weight(1f),
                        placeholder = { Text("模块包 URL（.zip）") },
                        singleLine = true,
                    )
                    Spacer(Modifier.width(8.dp))
                    Button(onClick = {
                        if (installUrl.isNotBlank()) {
                            onInstallFromUrl(installUrl.trim())
                            installUrl = ""
                        }
                    }) { Text("安装") }
                    TextButton(onClick = onInstallFromFile) { Text("选文件") }
                }
            }
            item {
                Text(
                    "已安装模块", fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(start = 4.dp, top = 8.dp),
                )
            }
            if (modules.isEmpty()) {
                item {
                    Text(
                        "还没有资源模块，粘贴模块包 URL 安装。",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(4.dp),
                    )
                }
            }
            items(modules, key = { "m-" + it.id }) { m ->
                val isUnifiedCurrent = m.isCurrent && m.enabled &&
                    homeFollowKind == "module"
                val mode = if (moduleHomeModes[m.id] == "grid") {
                    "grid"
                } else {
                    "feed"
                }
                GlassCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(14.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Row(
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                    horizontalArrangement =
                                        Arrangement.spacedBy(6.dp),
                                ) {
                                    Text(
                                        m.name, fontWeight = FontWeight.Bold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    if (isUnifiedCurrent) {
                                        CurrentBadge()
                                    }
                                }
                                Text(
                                    listOf(m.id, m.version, m.desc)
                                        .filter { it.isNotBlank() }
                                        .joinToString(" · "),
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            Switch(m.enabled, { onToggleEnabled(m, it) })
                        }
                        Spacer(Modifier.height(8.dp))
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            if (!isUnifiedCurrent) {
                                OutlinedButton(
                                    onClick = { onSetCurrent(m) },
                                    enabled = m.enabled,
                                ) { Text("设为当前") }
                            }
                            if (m.hasLogin) {
                                OutlinedButton(
                                    onClick = { onModuleLogin(m) },
                                ) {
                                    Text(m.loginStateText.ifBlank { "登录" })
                                }
                            }
                            TextButton(
                                onClick = { pendingRemoveModule = m },
                            ) {
                                Text(
                                    "卸载",
                                    color = MaterialTheme.colorScheme.error,
                                )
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                "首页展示", fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                            GlassChip("推荐流", selected = mode == "feed") {
                                onSetModuleHomeMode(m, "feed")
                            }
                            GlassChip("网格", selected = mode == "grid") {
                                onSetModuleHomeMode(m, "grid")
                            }
                        }
                    }
                }
            }
            item {
                Row(
                    Modifier.padding(start = 4.dp, top = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "文件源", fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    GlassChip("添加文件源") { onOpenFileSources() }
                }
            }
            if (fileSources.isEmpty()) {
                item {
                    Text(
                        "还没有文件源。点「添加文件源」添加云盘、WebDAV、" +
                            "FTP、HTTP 直链或本地目录。",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(4.dp),
                    )
                }
            }
            items(fileSources, key = { "f-" + it.id }) { source ->
                val isUnifiedCurrent = source.id == currentFileSourceId &&
                    homeFollowKind == "file"
                val mode = if (fileHomeModes[source.id] == "list") {
                    "list"
                } else {
                    "grid"
                }
                GlassCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(14.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            LvIconView(
                                if (source.nativeMode) {
                                    LvIcon.CLOUD
                                } else {
                                    LvIcon.DRIVE
                                },
                                size = 22.dp,
                                tint = MaterialTheme.colorScheme.primary,
                            )
                            Spacer(Modifier.width(12.dp))
                            Column(Modifier.weight(1f)) {
                                Row(
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                    horizontalArrangement =
                                        Arrangement.spacedBy(6.dp),
                                ) {
                                    Text(
                                        source.name,
                                        fontWeight = FontWeight.Bold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    if (isUnifiedCurrent) {
                                        CurrentBadge()
                                    }
                                }
                                Text(
                                    "${source.type.label} · ${source.host}",
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            OutlinedButton(
                                onClick = { onOpenFileSource(source) },
                            ) { Text("打开浏览") }
                            if (!isUnifiedCurrent) {
                                OutlinedButton(
                                    onClick = {
                                        onSetCurrentFileSource(source)
                                    },
                                ) { Text("设为当前") }
                            }
                            TextButton(
                                onClick = { pendingRemoveFile = source },
                            ) {
                                Text(
                                    "删除",
                                    color = MaterialTheme.colorScheme.error,
                                )
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                "首页展示", fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                            GlassChip("片库网格", selected = mode == "grid") {
                                onSetFileHomeMode(source, "grid")
                            }
                            GlassChip("文件列表", selected = mode == "list") {
                                onSetFileHomeMode(source, "list")
                            }
                        }
                    }
                }
            }
        }
    }
}

/** 统一当前徽标（同 iOS「当前」胶囊）。 */
@Composable
private fun CurrentBadge() {
    Box(
        Modifier.clip(RoundedCornerShape(50))
            .glassSurface(RoundedCornerShape(50), elevation = 1.dp)
            .padding(horizontal = 6.dp, vertical = 2.dp),
    ) {
        Text("当前", fontSize = 10.sp)
    }
}
