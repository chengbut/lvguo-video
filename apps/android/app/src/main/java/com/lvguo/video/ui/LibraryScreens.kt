package com.lvguo.video.ui

import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.focusGroup
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lvguo.video.data.CatalogModuleItem
import com.lvguo.video.data.CatalogModuleState
import com.lvguo.video.data.DiaryUploader
import com.lvguo.video.data.DownloadDirMode
import com.lvguo.video.data.DownloadDirSettings
import com.lvguo.video.data.StorageBreakdown
import com.lvguo.video.data.StorageKit
import com.lvguo.video.data.UpdateChecker
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/* 历史/收藏/下载/我的/资源模块占位模型，与 iOS Stores/Downloads/ModuleStore 对应。 */
data class UiHistoryItem(
    val drama: UiDrama,
    val chapterTitle: String = "",
    val chapterIndex: Int = 0,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val updatedAt: Long = 0L,
    // 收藏变更时刻（与观看 updatedAt 分开）：收藏页
    // 分组/排序取两者新者，刚收藏或刚续看都进今天
    val favoriteUpdatedAt: Long = 0L,
    val favorite: Boolean = false,
    val source: String = "",
    val sourceName: String = "",
    val episodeNumber: Int = 0,
    val totalEpisodes: Int = 0,
    val finished: Boolean = false,
)

enum class DownloadState { QUEUED, DOWNLOADING, CONVERTING, PAUSED, DONE, FAILED }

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
    val hasLogin: Boolean = false,
    val hasHistory: Boolean = false,
    val adult: Boolean = false, // 354 manifest adult 声明，资源页非18+/18+分组
    val loginStateText: String = "",     // 未登录/已登录/检测中…
    val accountName: String = "",
    val accountAvatarUrl: String = "",
    val accountLoggedIn: Boolean = false,
    val hasShortVideo: Boolean = false,
    val shortVideoMode: Boolean = false,
    /** 357 我的页顶部关注/粉丝数，-1 = 源没给。 */
    val followingCount: Long = -1,
    val followerCount: Long = -1,
    /** 单账号源（511 起一家一源，旧 triple 聚合已删）。 */
    val hasSingleAccount: Boolean = false,
    /** 440 单账号 VIP 标签（已认会员才非空）。 */
    val vipLabel: String = "",
    /** 375 continuousFeed=false 强制网格：收推荐流控件。 */
    val forcedGrid: Boolean = false,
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
    /** 旧 TV 首页布局键：行式已删、恒整体滚动网格，
     *  字段只留落盘/同步兼容，不再摆开关、不再消费。 */
    val tvHomeGrid: Boolean = true,
    val tvHomeLayout: String = "grid",
    /** TV 外观（我的设置里调整，遥控可达、即时生效）：
     *  主题 dark 深色 / light 浅色，默认深色。 */
    val tvThemeMode: String = "dark",
    /** TV 字号倍率：0.9 / 1.0 / 1.15 / 1.3，默认 1.0。 */
    val tvFontScale: Float = 1.0f,
    /** TV 网格密度：compact 紧凑 / standard 标准 / large 大卡。 */
    val tvGridDensity: String = "standard",
    /** TV 画质角标开关（播放器渲染由播放线接，此处只存设置）。 */
    val tvShowQualityBadge: Boolean = false,
    val diaryUploadRepo: String = "chengbut/lvguo-diary",
    val danmakuEnabled: Boolean = true,
    val danmakuPrefs: DanmakuPrefs = DanmakuPrefs(),
    val appearance: String = "跟随系统",
    val proxyEnabled: Boolean = false,
    val proxyAddress: String = "",
    // 代理（9.8，对齐 iOS resource-settings 键名）
    val proxyMode: String = "auto", // auto/direct/manual
    val proxyUrl: String = "",
    val sourceProxyModes: Map<String, String> = emptyMap(),
    val sourceProxyUrls: Map<String, String> = emptyMap(),
    val downloadWifiOnly: Boolean = false,
    // 下载设置（5.7/5.8/5.9，对齐 iOS 键名/默认）
    val downloadConcurrency: Int = 2,
    val downloadBySource: Boolean = false,
    val downloadQuality: Int = 0, // 0/1080/720/480
    val includeVip: Boolean = false,
    val pureBlack: Boolean = false,
    val themeColor: String = "orange",   // white/orange/rose/amber/teal/blue/violet（9.2 七色板同 iOS）
    val displayMode: String = "auto",    // auto/television/phone/pad（11.2/9.3 同 iOS）
    // 298 非播放界面方向：默认锁定竖屏，可改自动/锁定横屏；
    // 播放界面不受此控制（横版默认竖屏可切横屏、竖版锁
    // 竖屏，PlayerScreen 自管）
    val screenOrientation: String = "portrait",
    val followSystemColor: Boolean = false, // 系统取色（9.3，Android 12+）
    val hapticFeedback: Boolean = true, // 306 操作震动（默认开）
    val hapticIntensity: Float = 0.5f, // 310 震动强度无极
    // 外观（对齐 iOS AppearanceStore 键名/默认值）
    val historyTab: Boolean = true,
    val launchOnFavorites: Boolean = false,
    val blurCoversButton: Boolean = false,
    val blurCoversLaunch: String = "off", // off/adult/all
    val blurAllCovers: Boolean = true,
    val storageText: String = "",
    val versionText: String = "",
    // 496 跟进iOS设置：首页推荐/推送/定时/青少年护眼等
    // 首页形态不在 UiSettings：按当前源每模块存
    // moduleHomeModes[currentSourceId]（iOS 口径），
    // 经 MineScreen 参数传入、setModuleHomeMode 回写
    val homeRandom: Boolean = true,
    val homeCarousel: Boolean = true,
    val homeLongPressDislike: Boolean = true,
    val pullRefreshBatch: Boolean = true,
    val pushEnabled: Boolean = false,
    val sleepTimerMin: Int = 0,
    val youthMode: Boolean = false,
    val eyeCare: Boolean = false,
    val volumeBalance: Boolean = false,
    val privacyMode: Boolean = false,
    // 字幕设置已删：播放器字幕显示 305 起恒关、无字幕管线，
    // 不留假开关（旧存档 subtitleEnabled/subtitleSize 键忽略）
    val trafficWarn: Boolean = true,
    val downloadNotify: Boolean = true,
    val fontScaleChoice: String = "standard",
    val gridDensity: String = "standard",
    // showQualityBadge 旧键保留落盘兼容，手机无 UI 无消费点
    val showQualityBadge: Boolean = true,
    // 511 首选源/18+ 门走 AdultGate 独立落盘，不进设置整包
    /** 506 共用历史与收藏勾选源（默认网飞猫+大师兄）。 */
    val sharedHistorySources: Set<String> =
        setOf("ncat", "dsxys"),
    /** 527 合并源分组：当前分组 video/short，一键切换。 */
    val activeSourceGroup: String = "video",
    /** 分组一「绿果视频」成员（资源界面设置可改）。 */
    val groupVideoSources: List<String> =
        listOf("ncat", "dsxys", "omofun"),
    /** 分组二「绿果短剧」成员（资源界面设置可改）。 */
    val groupShortSources: List<String> =
        listOf("lvguo", "xifan"),
    /** 画质超分锐化开关（播放器画面增强，默认关）。 */
    val superResolutionSharpen: Boolean = false,
    /** 缓冲档位 auto/fast/balanced/deep（借 guoapp 思路）。 */
    val bufferTier: String = "auto",
    /** 原盘优先：同剧优先原盘/蓝光/4K 线路。 */
    val remuxPriority: Boolean = true,
    /** 杜比直通全景声：优先 AC3/EAC3/Atmos 音轨直通。 */
    val dolbyPassthrough: Boolean = true,
)

/** iOS 截图同款浅灰大卡底色（亮 #E9E9EE 量级、暗提一档保层次）。 */
/** 追剧跨源合并源标：新源本家名，旧 triple
 *  按 sourceId 平台段显平台名。 */
private fun followSourceLabel(
    entry: com.lvguo.video.data.FollowEntry,
): String {
    val platform = if (entry.source == "triple") {
        entry.sourceId.substringBefore(':', "")
    } else {
        entry.source
    }
    return when (platform) {
        "triple" -> "爱优腾"
        else -> platform
    }
}

@Composable
private fun iosCardColor(): Color =
    // 498 iOS SampleStyle 白卡：浅色白卡、深色 #1c1c1e
    if (glassDark()) Color(0xFF1C1C1E) else Color.White

/** 标题/分组/卡片字收口 colorScheme：TV 深色 onSurface
 *  为白、浅色为黑，随 tvThemeMode 自动翻，不再写死白字。 */
@Composable
private fun tvTitleColor(): Color =
    MaterialTheme.colorScheme.onSurface

@Composable
private fun tvSubColor(): Color =
    MaterialTheme.colorScheme.onSurfaceVariant

/**
 * 居中导航标题（对齐 iOS 截图：17 半粗居中，非大标题）；
 * 右侧动作（清空等）绝对定位，不挤偏标题。
 */
@Composable
private fun PageHeader(title: String, action: String? = null, onAction: () -> Unit = {}) {
    val isTv = LocalIsTv.current
    Box(
        Modifier.fillMaxWidth().height(if (isTv) 46.dp else 54.dp)
            .padding(horizontal = if (isTv) 32.dp else 16.dp),
    ) {
        Text(
            title, fontSize = if (isTv) 19.sp else 17.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
            color = tvTitleColor(),
            modifier = Modifier.align(Alignment.Center),
        )
        if (action != null) {
            TextButton(
                onClick = onAction,
                modifier = Modifier.align(Alignment.CenterEnd)
                    .offset(x = 12.dp)
                    .tvFocusHighlight(RoundedCornerShape(50)),
            ) {
                Text(
                    action, fontSize = 14.sp,
                    color = tvSubColor(),
                )
            }
        }
    }
}

/** 搜索胶囊（iOS 同款：全圆角浅灰底、放大镜 + 占位文案）。 */
@Composable
private fun SearchCapsule(query: String, onQueryChange: (String) -> Unit) {
    OutlinedTextField(
        query, onQueryChange,
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
        placeholder = {
            Text(
                "搜片名、来源", fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        },
        singleLine = true,
        shape = RoundedCornerShape(50),
        colors = OutlinedTextFieldDefaults.colors(
            unfocusedContainerColor = iosCardColor(),
            focusedContainerColor = iosCardColor(),
            unfocusedBorderColor = Color.Transparent,
            focusedBorderColor = Color.Transparent,
        ),
        leadingIcon = {
            LvIconView(
                LvIcon.SEARCH, size = 17.dp,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        },
        trailingIcon = if (query.isNotEmpty()) {
            {
                Box(
                    Modifier.size(28.dp).clip(CircleShape)
                        .background(
                            MaterialTheme.colorScheme.onSurfaceVariant
                                .copy(alpha = 0.35f),
                        )
                        .clickable { onQueryChange("") },
                    contentAlignment = Alignment.Center,
                ) {
                    LvIconView(
                        LvIcon.CLOSE, size = 11.dp, tint = Color.White,
                    )
                }
            }
        } else {
            null
        },
    )
}

/** 海报右下「继续播放」深色胶囊（iOS 截图同款）。 */
@Composable
private fun ContinueCapsule(onClick: () -> Unit) {
    Box(
        Modifier.tvFocusHighlight(RoundedCornerShape(50))
            .clip(RoundedCornerShape(50)).clickable { onClick() }
            .background(Color.Black.copy(alpha = 0.72f))
            .padding(horizontal = 9.dp, vertical = 4.dp),
    ) {
        Text(
            "继续播放", fontSize = 11.sp, color = Color.White,
            fontWeight = FontWeight.Medium, maxLines = 1,
        )
    }
}

/** 来源胶囊（标题下方浅灰小胶囊，如「绿果视频」）。 */
@Composable
private fun SourceCapsule(text: String) {
    Box(
        Modifier.clip(RoundedCornerShape(50))
            .background(iosCardColor())
            .padding(horizontal = 8.dp, vertical = 3.dp),
    ) {
        Text(
            text, fontSize = 11.sp, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** 海报角标圆钮（星标收藏 / 删除，半透明深底保海报上可读）。 */
@Composable
private fun PosterBadge(
    icon: LvIcon,
    tint: Color,
    modifier: Modifier = Modifier,
    clickable: Boolean = true,
    onClick: () -> Unit,
) {
    Box(
        modifier.size(28.dp).clip(CircleShape)
            .background(Color.Black.copy(alpha = 0.45f))
            .then(
                if (clickable) {
                    Modifier.tvFocusHighlight(CircleShape)
                        .clickable { onClick() }
                } else {
                    Modifier
                },
            ),
        contentAlignment = Alignment.Center,
    ) {
        LvIconView(icon, size = 15.dp, tint = tint)
    }
}

/**
 * 历史/收藏海报格（3 列网格一格）：海报圆角 16、右下继续播放
 * 深胶囊、左上星标（收藏金星 / 未藏白星，点按切换）、右上删除；
 * 下方标题单行省略、看到第 X 集灰字、来源胶囊。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PosterGridCell(
    title: String,
    coverUrl: String?,
    status: String,
    source: String,
    favorite: Boolean,
    progress: Float?,
    blurCovers: Boolean,
    onOpen: () -> Unit,
    onToggleFavorite: () -> Unit,
    onDelete: () -> Unit,
    // 282 继续播放胶囊直达播放器，格子点击仍进详情
    onContinue: () -> Unit = onOpen,
    requestInitialFocus: Boolean = false,
    initialFocusKey: Any? = Unit,
    // TV 焦点映射（首卡 requester）由历史页注入；
    // 获焦回调供一次性初始焦点消费清目标
    focusModifier: Modifier = Modifier,
    onFocusGained: () -> Unit = {},
    // 多选：遥控确认/点按勾选切换（onToggleSelect），
    // 长按进多选（onLongPress，TV 走格子菜单多选删除）
    selectionMode: Boolean = false,
    selected: Boolean = false,
    onToggleSelect: () -> Unit = {},
    onLongPress: () -> Unit = {},
    // TV 格子菜单弹窗显隐上报：弹窗期间页面丢焦是
    // 正常交接，历史页丢焦自愈必须等弹窗关了再拉回，
    // 否则自愈会把焦点从弹窗底下抢走
    onMenuVisibilityChanged: (Boolean) -> Unit = {},
) {
    val isTv = LocalIsTv.current
    // 整卡焦点 State 传给海报 tvCoverFocus 只绘制（同首页
    // DramaCard）：combinedClickable 在整卡、海报是子级，
    // 子级 onFocusChanged 的 hasFocus 不感知父级获焦，
    // 旧版海报挂 tvFocusHighlight 焦点框永不显示
    val tvFocusedState = remember { mutableStateOf(false) }
    // 466 历史/收藏卡点击按压缩放（原只有水波纹，同首页卡）
    val cellInteraction = remember { MutableInteractionSource() }
    var showTvMenu by remember { mutableStateOf(false) }
    LaunchedEffect(showTvMenu) {
        onMenuVisibilityChanged(showTvMenu)
    }
    DisposableEffect(Unit) {
        onDispose {
            if (showTvMenu) onMenuVisibilityChanged(false)
        }
    }
    if (showTvMenu && !selectionMode) {
        // TV 格子菜单：收藏/继续播放/删除收进弹窗，格子本身
        // 只打开详情，遥控焦点不钻 28dp 角标
        GlassAlertDialog(
            onDismissRequest = { showTvMenu = false },
            title = { Text(title) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    AccountCapsule(
                        if (favorite) "取消收藏" else "收藏",
                        dark = false,
                    ) {
                        showTvMenu = false
                        onToggleFavorite()
                    }
                    AccountCapsule("继续播放", dark = true) {
                        showTvMenu = false
                        onContinue()
                    }
                    AccountCapsule("多选删除", dark = false) {
                        showTvMenu = false
                        onLongPress()
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    showTvMenu = false
                    onDelete()
                }) {
                    Text(
                        "删除",
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { showTvMenu = false }) {
                    Text("取消")
                }
            },
        )
    }
    Column(
        Modifier.lvPressScale(cellInteraction).then(
            if (isTv) {
                // 焦点框只框海报（tvCoverFocus 只绘制），
                // 整卡在此感知焦点写 State 并回调获焦，
                // 标题/状态在框外下方完整显示
                Modifier.onFocusChanged {
                    tvFocusedState.value = it.hasFocus
                    if (it.hasFocus) {
                        onFocusGained()
                    }
                }
            } else {
                Modifier.tvFocusHighlight(RoundedCornerShape(16.dp))
            },
        )
            .then(
                if (requestInitialFocus) {
                    Modifier.tvInitialFocus(initialFocusKey)
                } else {
                    Modifier
                },
            )
            .then(if (isTv) focusModifier else Modifier)
            .onPreviewKeyEvent { event ->
                if (isTv && !selectionMode &&
                    event.type == KeyEventType.KeyDown &&
                    event.key == Key.Menu
                ) {
                    showTvMenu = true
                    true
                } else {
                    false
                }
            }
            .then(
                if (isTv) {
                    Modifier
                } else {
                    Modifier.clip(RoundedCornerShape(16.dp))
                        .padding(horizontal = 4.dp, vertical = 4.dp)
                },
            )
            .then(
                Modifier.combinedClickable(
                    interactionSource = cellInteraction,
                    indication = if (isTv) null
                    else LocalIndication.current,
                    onClick = {
                        if (selectionMode) {
                            onToggleSelect()
                        } else {
                            onOpen()
                        }
                    },
                    onLongClick = {
                        when {
                            selectionMode -> onToggleSelect()
                            isTv -> showTvMenu = true
                            else -> onLongPress()
                        }
                    },
                ),
            ),
        verticalArrangement = Arrangement.spacedBy(if (isTv) 3.dp else 5.dp),
    ) {
        Box(
            Modifier.fillMaxWidth().aspectRatio(2f / 3f)
                .then(
                    if (isTv) {
                        // 白框 + 光晕 + 放大只绘制不感知：
                        // 焦点状态来自整卡 State（同首页
                        // DramaCard），文字在框外下方
                        Modifier.tvCoverFocus(
                            RoundedCornerShape(16.dp),
                            tvFocusedState,
                        )
                    } else {
                        Modifier
                    },
                )
                .clip(RoundedCornerShape(16.dp))
                .background(MaterialTheme.colorScheme.surfaceVariant),
        ) {
            if (coverUrl != null) {
                CoverImage(
                    coverUrl, title, Modifier.fillMaxSize(),
                    blur = blurCovers,
                    // 历史/收藏小格海报 320 足够，
                    // 512 解码/上传全浪费（同 TV 首页卡档）
                    maxPixelSize = 320,
                )
            } else {
                Box(Modifier.fillMaxSize(), Alignment.Center) {
                    LvIconView(
                        LvIcon.FOLDER, size = 40.dp,
                        tint = MaterialTheme.colorScheme
                            .onSurfaceVariant.copy(alpha = 0.55f),
                    )
                }
            }
            if (selectionMode) {
                // 多选勾选角标见下方红圈（选中白勾/未选空圈）
            } else if (isTv) {
                // TV 只留收藏状态星标（不可聚焦），删除/收藏/
                // 继续播放走长按确认或菜单键弹窗
                if (favorite) {
                    PosterBadge(
                        LvIcon.STAR_FILL, Color(0xFFFFC02E),
                        Modifier.align(Alignment.TopStart)
                            .padding(start = 6.dp, top = 6.dp),
                        clickable = false,
                    ) {}
                }
            } else {
                PosterBadge(
                    if (favorite) LvIcon.STAR_FILL else LvIcon.STAR,
                    if (favorite) Color(0xFFFFC02E) else Color.White,
                    Modifier.align(Alignment.TopStart)
                        .padding(start = 6.dp, top = 6.dp),
                ) { onToggleFavorite() }
                PosterBadge(
                    LvIcon.CLOSE, Color.White,
                    Modifier.align(Alignment.TopEnd)
                        .padding(end = 6.dp, top = 6.dp),
                ) { onDelete() }
                Box(
                    Modifier.align(Alignment.BottomEnd)
                        .padding(end = 6.dp, bottom = 6.dp),
                ) { ContinueCapsule(onContinue) }
            }
            if (selectionMode) {
                Box(
                    Modifier.align(Alignment.TopEnd)
                        .padding(end = 6.dp, top = 6.dp)
                        .size(28.dp).clip(CircleShape)
                        .background(
                            if (selected) {
                                Color(0xFFE5484D)
                            } else {
                                Color.Black.copy(alpha = 0.45f)
                            },
                        )
                        .border(
                            2.dp, Color.White, CircleShape,
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    if (selected) {
                        LvIconView(
                            LvIcon.CHECK, size = 15.dp,
                            tint = Color.White,
                        )
                    }
                }
            }
            if (progress != null && progress > 0f) {
                LinearProgressIndicator(
                    progress = { progress.coerceIn(0f, 1f) },
                    modifier = Modifier.align(Alignment.BottomStart)
                        .fillMaxWidth().height(3.dp),
                    color = Color.White,
                    trackColor = Color.Black.copy(alpha = 0.35f),
                )
            }
        }
        Text(
            title, fontSize = if (isTv) 13.sp else 14.sp,
            lineHeight = if (isTv) 16.sp else 17.sp,
            fontWeight = FontWeight.Medium, color = tvTitleColor(),
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        if (status.isNotBlank()) {
            Text(
                status, fontSize = if (isTv) 11.sp else 12.sp, maxLines = 1,
                lineHeight = if (isTv) 14.sp else 15.sp,
                overflow = TextOverflow.Ellipsis,
                color = tvSubColor(),
            )
        }
        // TV 省来源胶囊一行，格子更矮、一屏多露一行
        if (!isTv) SourceCapsule(source.ifBlank { "绿果视频" })
    }
}

/**
 * 历史/收藏（6.2/6.3/6.4，对齐 iOS HistoryView）：只显示当前
 * 站源记录，按今天/昨天/更早分组，搜索「搜片名、来源」；
 * 收藏页复用同一屏只看收藏。
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun HistoryScreen(
    items: List<UiHistoryItem>,
    sourceName: String = "",
    blurCovers: Boolean = false,
    onOpen: (UiHistoryItem) -> Unit = {},
    onContinue: (UiHistoryItem) -> Unit = onOpen,
    onDelete: (UiHistoryItem) -> Unit = {},
    // 多选删除已勾选条目（逐条墓碑在 AppState）；
    // 历史/收藏不要一键清空/全选，只单个/多选勾选删；
    // 收藏页此回调=取消收藏（不删观看进度）
    onDeleteBatch: (List<UiHistoryItem>) -> Unit = {},
    onSyncHistory: (() -> Unit)? = null,
    favoritesOnly: Boolean = false,
    currentSourceId: String = "",
    /** 506 共用勾选集：与首页网格/收藏页同口径过滤。 */
    sharedSources: Set<String> = setOf("ncat", "dsxys"),
    onToggleFavorite: (UiHistoryItem) -> Unit = {},
) {
    var query by remember { mutableStateOf("") }
    // 423 多选删除：无一键清空/全选，逐条勾选逐条墓碑
    var selectionMode by remember { mutableStateOf(false) }
    var selectedKeys by remember {
        mutableStateOf<Set<String>>(emptySet())
    }
    var showBatchConfirm by remember { mutableStateOf(false) }
    val isTv = LocalIsTv.current
    // 删除/取消收藏后焦点交相邻格：记目标格 key + tick，
    // 数据更新后邻格以新 key 请求初始焦点，不归零；
    // 邻格获焦即消费清目标，懒网格回收重组不抢焦
    var focusTargetKey by remember { mutableStateOf<String?>(null) }
    var focusTick by remember { mutableStateOf(0) }
    // 首卡初始焦点只请求一次：获焦后消费，滚出滚回
    // （懒网格回收）不再把焦点从当前卡抢回首卡
    var firstFocusConsumed by remember { mutableStateOf(false) }
    // 同步/清空下键回首卡的显式映射（首卡未挂载时
    // 不映射，见标题行）；首行卡上键不再显式交清空，
    // 免截断内容区上键回本页 tab（tvContentExitUpToTab），
    // 清空/同步靠右侧卡上键空间搜索仍可达
    val firstCardFocusRequester = remember { FocusRequester() }
    // 空态入口（同步/清空/空态钮三选一挂载）与丢焦自愈：
    // 进页靠顶栏获焦切页时初始焦点被抢焦闸抑制、只等
    // 下键空间搜索猜落点，猜不中就整页无焦点控制不了；
    // 根节点 focusGroup enter 显式映射入口，下键必进。
    // 删除/清空/切源过滤让获焦节点卸载时焦点落空，
    // shown 变化后短窗内自愈回入口（见下方 effect）
    val emptyEntryFocusRequester = remember { FocusRequester() }
    // 根组 requester：丢焦自愈请求整组，走 enter 映射
    val rootFocusRequester = remember { FocusRequester() }
    // 首卡是否在组合内（滚远回收后不在）：enter 映射
    // 指向未挂载 requester 会落空，此时交 Default
    // 空间搜索落可见卡
    var firstCardMounted by remember { mutableStateOf(false) }
    var pageHasFocus by remember { mutableStateOf(false) }
    var pageEverHadFocus by remember { mutableStateOf(false) }
    var pageFocusLostAtMs by remember { mutableStateOf(0L) }
    // 上次焦点格（key+下标）：导航栏下移/丢焦自愈
    // 回上次位置而非跳顶首卡；格被删则按下标钳到
    // 最近邻格。10115 改普通持有者不走 snapshot：
    // 旧版每移一格写页面级状态，整页（网格全部
    // 可见格）重组，是 TV 焦点切换极卡主因之一；
    // enter/自愈都在运行时读持有者，不需重组通知。
    // 预取只认行号状态，跨行才触发一次
    val lastFocused = remember {
        object {
            var key: String? = null
            var index: Int = 0
        }
    }
    var lastFocusedRow by remember { mutableStateOf(0) }
    val mountedCellKeys = remember { mutableSetOf<String>() }
    val cellFocusRequesters =
        remember { mutableMapOf<String, FocusRequester>() }
    val historyGridState = rememberLazyGridState()
    var openMenuCount by remember { mutableStateOf(0) }
    var dialogClosedAtMs by remember { mutableStateOf(0L) }
    fun historyKeyOf(item: UiHistoryItem): String =
        item.source + "-" + item.drama.id + "-" +
            item.chapterIndex
    val title = if (favoritesOnly) "收藏" else "历史"
    // shown 前移：标题行同步/清空的初始焦点与下键映射
    // 要按空/非空决定，不能等网格段才算
    val keyword = query.trim().lowercase()
    // shown 记忆化：旧版每次重组（焦点进出/目标格
    // 变化都触发）全量 filter+sort+distinct，历史
    // 多时主线程掉帧、焦点移动发涩；输入不变不重算
    val shown = remember(
        items, currentSourceId, favoritesOnly, keyword,
        sharedSources,
    ) {
        items.filter { item ->
        // 506 隔离：未勾选共用的异源历史绝不串入；
        // 勾选源之间才合并可见（三处显示同口径）。
        // 当前源为空（模块未就绪/已卸载）时不整表
        // 隐藏，与 publishHistory 回退口径一致
        (currentSourceId.isEmpty() ||
            com.lvguo.video.data.SharedLibrary.isVisible(
                item.source, currentSourceId, sharedSources,
            )) &&
            (!favoritesOnly || item.favorite) &&
            (keyword.isEmpty() ||
                item.drama.title.lowercase().contains(keyword) ||
                item.sourceName.lowercase().contains(keyword) ||
                item.source.lowercase().contains(keyword))
    }.sortedByDescending {
            if (favoritesOnly) {
                maxOf(it.updatedAt, it.favoriteUpdatedAt)
            } else {
                it.updatedAt
            }
        }
        // 418 同源同剧同集去重留最新：同步汇合后重复条目
        // 会让懒网格key重复崩组合，收藏页全黑只剩底栏
            .distinctBy {
                it.source + "|" + it.drama.id + "|" +
                    it.chapterIndex
            }
    }
    // 分组同理记忆化（今天/更早），首卡 key 提前算
    // 一次，不在每格 items lambda 里重复拼
    val historyGroups = remember(shown, favoritesOnly) {
        val todayStart = startOfDayOffset(0)
        // 收藏页分组认最近活动（续看刷新 updatedAt、
        // 收藏刷新 favoriteUpdatedAt，取新者）；历史页
        // 只认观看时刻。旧版收藏页只认 updatedAt 且
        // 首集进入不落盘，续看后仍停「更早」
        fun activityAt(item: UiHistoryItem): Long =
            if (favoritesOnly) {
                maxOf(item.updatedAt, item.favoriteUpdatedAt)
            } else {
                item.updatedAt
            }
        listOf(
            "今天" to shown.filter {
                activityAt(it) >= todayStart
            },
            "更早" to shown.filter {
                activityAt(it) < todayStart
            },
        ).filter { it.second.isNotEmpty() }
    }
    val firstHistoryKey = shown.firstOrNull()
        ?.let { historyKeyOf(it) }
    // TV 历史/收藏列数降到 5~6 列：旧 7~9 列卡小字难读、
    // 海报解码多滚动卡；大卡密度档 5 列、其余 6 列。
    // 手机列数不变
    val historyColumns =
        if (isTv) gridColumns().coerceIn(5, 6)
        else gridColumns()
    // TV 下两行封面预取：焦点行往下两行先解码进缓存，
    // 下键滚动时封面不白闪。CoverLoader 自带去重/封顶，
    // 焦点每移一格重发也只补新行
    LaunchedEffect(isTv, lastFocusedRow, historyColumns, shown) {
        if (isTv && shown.isNotEmpty()) {
            val start = (lastFocusedRow + 1) * historyColumns
            CoverLoader.prefetch(
                shown.drop(start).take(historyColumns * 2)
                    .map { it.drama.coverUrl },
                maxPixelSize = 320, // 与网格格子解码档一致
            )
        }
    }
    // 空列表焦点落点：同步优先，其次清空，都没有才
    // 落空态可聚焦钮（清空后清空钮消失，同此口径交接）
    val emptyFocusOnSync = shown.isEmpty() && onSyncHistory != null
    // 丢焦自愈（焦点永不消失）：旧版只在 shown 变化
    // 且丢焦 1.5s 内才拉回根组 enter（跳顶首卡），
    // 长按菜单/批量删除确认弹窗停留超 1.5s、关弹窗
    // 后 shown 不变或丢焦已过期，焦点就此消失；同步
    // 刷新同 key、选择模式切换同样无触发。现触发面
    // 覆盖丢焦本身、shown 变化、弹窗关闭三路，落点
    // 按 删除邻格 > 上次格 > 下标钳位邻格 > 首卡，
    // 先滚入视野再请求焦点（目标格被懒网格回收时
    // tvInitialFocus 无组合可挂，必须先 scrollToItem）。
    // 守卫：焦点在导航栏（抢焦闸抑制）不拉、弹窗开
    // 着不拉、丢焦/关弹窗已超 2.5s（用户久坐导航栏
    // 时同步刷新）不抢
    val shownKeys = remember(shown) {
        shown.joinToString(",") { historyKeyOf(it) }
    }
    LaunchedEffect(
        isTv, pageHasFocus, shownKeys,
        openMenuCount, showBatchConfirm,
    ) {
        if (!isTv || pageHasFocus || !pageEverHadFocus ||
            openMenuCount > 0 || showBatchConfirm
        ) {
            return@LaunchedEffect
        }
        kotlinx.coroutines.delay(400)
        if (pageHasFocus || TvNavFocusGate.isSuppressed() ||
            openMenuCount > 0 || showBatchConfirm
        ) {
            return@LaunchedEffect
        }
        val nowMs = System.currentTimeMillis()
        if (nowMs - pageFocusLostAtMs > 2500L &&
            nowMs - dialogClosedAtMs > 2500L
        ) {
            return@LaunchedEffect
        }
        if (shown.isEmpty()) {
            var attempt = 0
            while (attempt < 5 && !pageHasFocus &&
                !TvNavFocusGate.isSuppressed()
            ) {
                runCatching {
                    rootFocusRequester.requestFocus()
                }
                attempt++
                if (!pageHasFocus && attempt < 5) {
                    kotlinx.coroutines.delay(120)
                }
            }
            return@LaunchedEffect
        }
        val targetItem = shown.firstOrNull {
            historyKeyOf(it) == focusTargetKey
        } ?: shown.firstOrNull {
            historyKeyOf(it) == lastFocused.key
        } ?: shown.getOrNull(
            lastFocused.index.coerceIn(0, shown.lastIndex),
        ) ?: shown.first()
        val targetKey = historyKeyOf(targetItem)
        // 网格下标含分组标题行（每组 1 行 span）
        var gridIndex = 0
        var foundIndex = -1
        for ((_, groupItems) in historyGroups) {
            gridIndex++
            val pos = groupItems.indexOfFirst {
                historyKeyOf(it) == targetKey
            }
            if (pos >= 0) {
                foundIndex = gridIndex + pos
                break
            }
            gridIndex += groupItems.size
        }
        if (foundIndex >= 0 &&
            targetKey !in mountedCellKeys
        ) {
            runCatching {
                historyGridState.scrollToItem(foundIndex)
            }
        }
        focusTargetKey = targetKey
        focusTick++
        // tvInitialFocus 重试窗外再直请一次 requester，
        // 双保险（格刚滚入组合时序不齐）
        kotlinx.coroutines.delay(300)
        if (!pageHasFocus && !TvNavFocusGate.isSuppressed() &&
            openMenuCount == 0 && !showBatchConfirm
        ) {
            runCatching {
                cellFocusRequesters[targetKey]?.requestFocus()
            }
        }
    }
    Column(
        Modifier.fillMaxSize().then(
            if (isTv) {
                Modifier.focusGroup()
                    .focusRequester(rootFocusRequester)
                    .focusProperties {
                        enter = {
                            // 导航栏下移必落点：上次格（仍
                            // 挂载）> 首卡 > 空态入口；都未
                            // 挂载才 Default 空间搜索落可见
                            // 格，不指向未挂载 requester
                            // （指向未挂载是死键、焦点消失）
                            val lastReq = lastFocused.key
                                ?.takeIf {
                                    it in mountedCellKeys
                                }
                                ?.let { cellFocusRequesters[it] }
                            when {
                                shown.isEmpty() ->
                                    emptyEntryFocusRequester
                                lastReq != null -> lastReq
                                firstCardMounted ->
                                    firstCardFocusRequester
                                else -> FocusRequester.Default
                            }
                        }
                    }
                    .onFocusChanged {
                        pageHasFocus = it.hasFocus
                        if (it.hasFocus) {
                            pageEverHadFocus = true
                        } else if (pageEverHadFocus) {
                            pageFocusLostAtMs =
                                System.currentTimeMillis()
                        }
                    }
            } else {
                Modifier
            },
        ),
    ) {
        if (isTv) {
            // TV 标题左对齐正常位置，当前源弱化并入标题行，
            // 同步/清空收右侧，不再单独一行突兀文字
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    title, fontSize = 24.sp,
                    fontWeight = FontWeight.Bold,
                    color = tvTitleColor(), maxLines = 1,
                )
                if (sourceName.isNotBlank()) {
                    Text(
                        "  ·  $sourceName", fontSize = 13.sp,
                        color = tvSubColor(),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Spacer(Modifier.weight(1f))
                if (onSyncHistory != null) {
                    TextButton(
                        onClick = onSyncHistory,
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50))
                            .then(
                                // 空列表（进页即空/清空后）
                                // 焦点交同步，不丢焦
                                if (emptyFocusOnSync) {
                                    Modifier
                                        .focusRequester(
                                            emptyEntryFocusRequester,
                                        )
                                        .tvInitialFocus(
                                            shown.isEmpty(),
                                        )
                                } else {
                                    Modifier
                                },
                            )
                            .then(
                                // 首卡滚出回收未挂载时不映射，
                                // 显式指向未挂载 requester 是
                                // 死键；不映射走空间搜索落
                                // 可见卡
                                if (shown.isNotEmpty() &&
                                    firstCardMounted
                                ) {
                                    Modifier.focusProperties {
                                        down =
                                            firstCardFocusRequester
                                    }
                                } else {
                                    Modifier
                                },
                            ),
                    ) {
                        Text(
                            "同步历史", fontSize = 13.sp,
                            color = tvSubColor(),
                        )
                    }
                }
                if (shown.isNotEmpty()) {
                    if (selectionMode) {
                        TextButton(
                            onClick = {
                                if (selectedKeys.isNotEmpty()) {
                                    showBatchConfirm = true
                                }
                            },
                            modifier = Modifier.tvFocusHighlight(
                                RoundedCornerShape(50),
                            ),
                        ) {
                            Text(
                                if (favoritesOnly) {
                                    "取消收藏已选" +
                                        "(${selectedKeys.size})"
                                } else {
                                    "删除已选(${selectedKeys.size})"
                                },
                                fontSize = 13.sp,
                                color = Color(0xFFFF8A8A),
                            )
                        }
                        TextButton(
                            onClick = {
                                selectionMode = false
                                selectedKeys = emptySet()
                            },
                            modifier = Modifier.tvFocusHighlight(
                                RoundedCornerShape(50),
                            ),
                        ) {
                            Text(
                                "取消多选", fontSize = 13.sp,
                                color = tvSubColor(),
                            )
                        }
                    } else {
                        TextButton(
                            onClick = { selectionMode = true },
                            modifier = Modifier.tvFocusHighlight(
                                RoundedCornerShape(50),
                            ),
                        ) {
                            Text(
                                "多选删除", fontSize = 13.sp,
                                color = tvSubColor(),
                            )
                        }
                    }
                }
            }
        } else {
            PageHeader(
                title,
                when {
                    shown.isEmpty() -> null
                    selectionMode -> if (favoritesOnly) {
                        "取消收藏已选(${selectedKeys.size})"
                    } else {
                        "删除已选(${selectedKeys.size})"
                    }
                    else -> "多选删除"
                },
            ) {
                if (selectionMode) {
                    if (selectedKeys.isNotEmpty()) {
                        showBatchConfirm = true
                    }
                } else {
                    selectionMode = true
                }
            }
            if (selectionMode) {
                TextButton(onClick = {
                    selectionMode = false
                    selectedKeys = emptySet()
                }) { Text("取消多选") }
            }
            SearchCapsule(query) { query = it }
        }
        if (selectionMode) {
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "已选 ${selectedKeys.size} 条",
                    fontSize = 13.sp, color = tvSubColor(),
                    modifier = Modifier.weight(1f),
                )
                TextButton(
                    onClick = { showBatchConfirm = true },
                    enabled = selectedKeys.isNotEmpty(),
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                ) {
                    Text(
                        if (favoritesOnly) {
                            "取消收藏所选"
                        } else {
                            "删除所选"
                        },
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            }
        }
        if (showBatchConfirm) {
            GlassAlertDialog(
                onDismissRequest = { showBatchConfirm = false },
                title = {
                    Text(
                        if (favoritesOnly) {
                            "取消收藏所选 ${selectedKeys.size} 条？"
                        } else {
                            "删除所选 ${selectedKeys.size} 条？"
                        },
                    )
                },
                confirmButton = {
                    TextButton(onClick = {
                        showBatchConfirm = false
                        dialogClosedAtMs =
                            System.currentTimeMillis()
                        // 按全量 items 取已选：搜索词/
                        // 切源把已选行过滤出 shown 时
                        // 旧版静默少删、计数与实删不符
                        val picked = items.filter {
                            (it.source + "|" + it.drama.id) in
                                selectedKeys
                        }
                        selectedKeys = emptySet()
                        selectionMode = false
                        onDeleteBatch(picked)
                    }) {
                        Text(
                            "删除",
                            color =
                                MaterialTheme.colorScheme.error,
                        )
                    }
                },
                dismissButton = {
                    TextButton(
                        onClick = {
                            showBatchConfirm = false
                            dialogClosedAtMs =
                                System.currentTimeMillis()
                        },
                    ) { Text("取消") }
                },
            )
        }
        if (!isTv && (sourceName.isNotBlank() || onSyncHistory != null)) {
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (sourceName.isNotBlank()) {
                    Text(
                        "当前分组：$sourceName", fontSize = 12.sp,
                        color = tvSubColor(),
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                } else {
                    Spacer(Modifier.weight(1f))
                }
                if (onSyncHistory != null) {
                    TextButton(
                        onClick = onSyncHistory,
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) {
                        Text(
                            "同步历史", fontSize = 13.sp,
                            color = tvTitleColor(),
                        )
                    }
                }
            }
        }
        if (shown.isEmpty()) {
            // TV 空态给可聚焦钮：有同步走同步；同步/清空
            // 都没有时钮作焦点锚点，清空后焦点有落点、
            // 方向键能继续走侧栏，不整页丢焦。手机不变
            val emptyActionLabel = when {
                !isTv -> null
                onSyncHistory != null -> "同步历史"
                // 当前源过滤为空（其他源有记录）也要
                // 焦点锚点，三家拆开后某平台无收藏常见
                else -> "暂无记录"
            }
            Box(Modifier.fillMaxSize()) {
                EmptyState(
                    when {
                        keyword.isNotEmpty() -> "没有匹配的观看记录"
                        favoritesOnly -> "暂无收藏"
                        else -> "「$sourceName」还没有观看记录"
                    },
                    actionLabel = emptyActionLabel,
                    onAction = if (emptyActionLabel == null) {
                        null
                    } else {
                        { onSyncHistory?.invoke() }
                    },
                    // 入口/初始焦点挂动作钮本体：旧版挂在
                    // 不可聚焦的 Box focusGroup 上，请求
                    // 落空、空历史整页无焦点
                    actionModifier = if (isTv &&
                        !emptyFocusOnSync &&
                        emptyActionLabel != null
                    ) {
                        Modifier
                            .focusRequester(
                                emptyEntryFocusRequester,
                            )
                            .tvInitialFocus(shown.isEmpty())
                    } else {
                        Modifier
                    },
                )
            }
            return@Column
        }
        val groups = historyGroups
        LazyVerticalGrid(
            columns = GridCells.Fixed(historyColumns),
            state = historyGridState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(
                // 外层已有 overscan 48，内层只留 16 对齐标题行
                start = if (isTv) 16.dp else 16.dp,
                end = if (isTv) 16.dp else 16.dp,
                top = if (isTv) 4.dp else 8.dp,
                bottom = if (isTv) 32.dp else 96.dp,
            ),
            horizontalArrangement =
                Arrangement.spacedBy(if (isTv) 10.dp else 12.dp),
            verticalArrangement =
                Arrangement.spacedBy(if (isTv) 12.dp else 18.dp),
        ) {
            groups.forEach { (groupTitle, groupItems) ->
                item(
                    key = "group-$groupTitle",
                    span = { GridItemSpan(maxLineSpan) },
                ) {
                    Text(
                        groupTitle, fontSize = if (isTv) 16.sp else 20.sp,
                        fontWeight = FontWeight.Bold,
                        color = tvTitleColor(),
                        modifier = Modifier.padding(top = 6.dp),
                    )
                }
                items(
                    groupItems,
                    key = {
                        it.source + "-" + it.drama.id +
                            "-" + it.chapterIndex
                    },
                ) { item ->
                    val baseStatus = when {
                        item.finished &&
                            (item.totalEpisodes <= 0 ||
                                item.episodeNumber >= item.totalEpisodes) ->
                            "已看完"
                        item.totalEpisodes > 0 && item.episodeNumber > 0 ->
                            "看到第${item.episodeNumber}集" +
                                "/共${item.totalEpisodes}集"
                        item.episodeNumber > 0 ->
                            "看到第${item.episodeNumber}集"
                        else -> item.chapterTitle
                    }
                    // 继续观看标来源：TV 无来源胶囊行（省高），
                    // 来源并入状态行「看到第X集 · 网飞猫」；
                    // 自有同步后历史跨端汇合，来源必须一眼
                    // 分清。手机已有来源胶囊，不重复标
                    val status = if (isTv &&
                        item.sourceName.isNotBlank()
                    ) {
                        listOf(baseStatus, item.sourceName)
                            .filter { it.isNotBlank() }
                            .joinToString(" · ")
                    } else {
                        baseStatus
                    }
                    val cellKey = historyKeyOf(item)
                    val firstKey = firstHistoryKey
                    fun focusNeighborAfterRemoval() {
                        val flat = shown
                        val idx = flat.indexOf(item)
                        val neighbor = flat.getOrNull(idx + 1)
                            ?: flat.getOrNull(idx - 1)
                        focusTargetKey = neighbor?.let {
                            historyKeyOf(it)
                        }
                        focusTick++
                    }
                    val cellFocusRequester =
                        remember(cellKey) { FocusRequester() }
                    if (isTv) {
                        DisposableEffect(cellKey) {
                            mountedCellKeys += cellKey
                            cellFocusRequesters[cellKey] =
                                cellFocusRequester
                            if (cellKey == firstKey) {
                                firstCardMounted = true
                            }
                            onDispose {
                                mountedCellKeys -= cellKey
                                if (cellFocusRequesters[cellKey] ==
                                    cellFocusRequester
                                ) {
                                    cellFocusRequesters
                                        .remove(cellKey)
                                }
                                if (cellKey == firstKey) {
                                    firstCardMounted = false
                                }
                            }
                        }
                    }
                    PosterGridCell(
                        // 一次性：邻格目标优先；无目标时首卡
                        // 只在未消费前请求，获焦即清（见
                        // onFocusGained），回收重组不抢焦
                        requestInitialFocus = when {
                            focusTargetKey != null ->
                                cellKey == focusTargetKey
                            !firstFocusConsumed ->
                                cellKey == firstKey
                            else -> false
                        },
                        initialFocusKey = focusTick,
                        // 只挂首卡 requester；首行上键不
                        // 显式交清空（旧映射截断上键回
                        // 本页 tab），走空间搜索/内容区
                        // exit 回 tab，右侧卡上键仍可
                        // 落同步/清空
                        // 每格常驻 requester：enter/自愈
                        // 直达上次格；首卡另挂 firstCard
                        // 供标题行下键映射（双 requester
                        // 同链各自委托子级 focusable）
                        focusModifier = if (cellKey == firstKey) {
                            Modifier
                                .focusRequester(
                                    cellFocusRequester,
                                )
                                .focusRequester(
                                    firstCardFocusRequester,
                                )
                        } else {
                            Modifier.focusRequester(
                                cellFocusRequester,
                            )
                        },
                        onFocusGained = {
                            // 只写持有者不触发整页重组；
                            // 跨行才更新行号触发预取
                            lastFocused.key = cellKey
                            lastFocused.index =
                                shown.indexOf(item)
                                    .coerceAtLeast(0)
                            val row = if (historyColumns > 0) {
                                lastFocused.index / historyColumns
                            } else {
                                0
                            }
                            if (row != lastFocusedRow) {
                                lastFocusedRow = row
                            }
                            if (cellKey == focusTargetKey) {
                                focusTargetKey = null
                            }
                            // 任一格获焦即消费初始焦点，
                            // 防首卡 tvInitialFocus 迟到抢焦
                            firstFocusConsumed = true
                        },
                        onMenuVisibilityChanged = { open ->
                            openMenuCount = if (open) {
                                openMenuCount + 1
                            } else {
                                (openMenuCount - 1)
                                    .coerceAtLeast(0)
                            }
                            if (!open) {
                                dialogClosedAtMs =
                                    System.currentTimeMillis()
                            }
                        },
                        title = item.drama.title,
                        coverUrl = item.drama.coverUrl,
                        status = status,
                        source = item.sourceName,
                        favorite = item.favorite,
                        progress = if (item.durationMs > 0) {
                            item.positionMs.toFloat() / item.durationMs
                        } else {
                            null
                        },
                        blurCovers = blurCovers,
                        selectionMode = selectionMode,
                        selected = (item.source + "|" +
                            item.drama.id) in selectedKeys,
                        onLongPress = {
                            selectionMode = true
                            selectedKeys = selectedKeys +
                                (item.source + "|" + item.drama.id)
                        },
                        onOpen = {
                            if (selectionMode) {
                                val k = item.source + "|" +
                                    item.drama.id
                                selectedKeys =
                                    if (k in selectedKeys) {
                                        selectedKeys - k
                                    } else {
                                        selectedKeys + k
                                    }
                            } else {
                                onOpen(item)
                            }
                        },
                        onContinue = {
                            if (!selectionMode) {
                                onContinue(item)
                            }
                        },
                        onToggleFavorite = {
                            if (favoritesOnly) {
                                focusNeighborAfterRemoval()
                            }
                            onToggleFavorite(item)
                        },
                        onDelete = {
                            focusNeighborAfterRemoval()
                            onDelete(item)
                        },
                        onToggleSelect = {
                            val key = item.source + "|" +
                                item.drama.id
                            selectedKeys = if (key in selectedKeys) {
                                selectedKeys - key
                            } else {
                                selectedKeys + key
                            }
                        },
                    )
                }
            }
        }
    }
}

private fun startOfDayOffset(days: Int): Long {
    val calendar = java.util.Calendar.getInstance()
    calendar.set(java.util.Calendar.HOUR_OF_DAY, 0)
    calendar.set(java.util.Calendar.MINUTE, 0)
    calendar.set(java.util.Calendar.SECOND, 0)
    calendar.set(java.util.Calendar.MILLISECOND, 0)
    calendar.add(java.util.Calendar.DAY_OF_YEAR, days)
    return calendar.timeInMillis
}

/** 386 液态玻璃分段条（收藏/历史共用，样式同下载分段）。 */
@Composable
private fun GlassSegmentBar(
    labels: List<String>,
    selected: Int,
    onSelect: (Int) -> Unit,
) {
    val isTv = LocalIsTv.current
    BoxWithConstraints(
        Modifier.fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 6.dp)
            .then(
                if (isTv) {
                    Modifier.clip(RoundedCornerShape(50))
                        .background(iosCardColor())
                } else {
                    Modifier.glassSurface(
                        RoundedCornerShape(50),
                        elevation = 2.dp, dense = true,
                    )
                },
            )
            .padding(4.dp),
    ) {
        val segWidth = maxWidth / labels.size
        val indicatorX by animateDpAsState(
            targetValue = segWidth * selected,
            animationSpec = tween(
                lvMotionDuration(LvMotion.MEDIUM),
                easing = LvMotion.easeOutBack,
            ),
            label = "glassSegmentX",
        )
        Box(
            Modifier.offset { IntOffset(indicatorX.roundToPx(), 0) }
                .width(segWidth).height(40.dp)
                .clip(RoundedCornerShape(50))
                .background(
                    if (glassDark()) {
                        Color.White.copy(alpha = 0.22f)
                    } else {
                        Color.White
                    },
                )
                .border(
                    1.dp,
                    MaterialTheme.colorScheme.onSurface
                        .copy(alpha = 0.06f),
                    RoundedCornerShape(50),
                ),
        )
        Row(Modifier.fillMaxWidth()) {
            labels.forEachIndexed { index, label ->
                Box(
                    Modifier.weight(1f).height(40.dp)
                        .clip(RoundedCornerShape(50))
                        .clickable { onSelect(index) },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        label, fontSize = 15.sp,
                        fontWeight = if (selected == index) {
                            FontWeight.SemiBold
                        } else {
                            FontWeight.Normal
                        },
                        color = if (selected == index) {
                            MaterialTheme.colorScheme.onSurface
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        },
                    )
                }
            }
        }
    }
}

/**
 * 386 历史与收藏合并页（手机底栏单入口）：进去默认
 * 收藏，分段可切换历史；清空/同步按当前分段走，
 * 功能不丢。showHistory=false 时只看收藏不摆分段
 * （外观「收藏页里显示历史切换」关），但已显式打开
 * 历史段时仍摆分段可切回。
 */
@Composable
fun LibraryScreen(
    items: List<UiHistoryItem>,
    sourceName: String = "",
    blurCovers: Boolean = false,
    favorites: Boolean = true,
    showHistory: Boolean = true,
    onSegmentChange: (Boolean) -> Unit = {},
    onOpen: (UiHistoryItem) -> Unit = {},
    onContinue: (UiHistoryItem) -> Unit = onOpen,
    onDelete: (UiHistoryItem) -> Unit = {},
    // 历史多选=删除，收藏多选=取消收藏，均逐条墓碑
    onDeleteHistoryBatch: (List<UiHistoryItem>) -> Unit = {},
    onUnfavoriteBatch: (List<UiHistoryItem>) -> Unit = {},
    onSyncHistory: (() -> Unit)? = null,
    currentSourceId: String = "",
    sharedSources: Set<String> = setOf("ncat", "dsxys"),
    onToggleFavorite: (UiHistoryItem) -> Unit = {},
) {
    Column(Modifier.fillMaxSize()) {
        if (showHistory || !favorites) {
            GlassSegmentBar(
                labels = listOf("收藏", "历史"),
                selected = if (favorites) 0 else 1,
                onSelect = { onSegmentChange(it == 0) },
            )
        }
        Box(Modifier.weight(1f)) {
            HistoryScreen(
                items = items,
                sourceName = sourceName,
                blurCovers = blurCovers,
                onOpen = onOpen,
                onContinue = onContinue,
                onDelete = onDelete,
                onDeleteBatch = if (favorites) {
                    onUnfavoriteBatch
                } else {
                    onDeleteHistoryBatch
                },
                onSyncHistory = if (favorites) null else onSyncHistory,
                favoritesOnly = favorites,
                currentSourceId = currentSourceId,
                sharedSources = sharedSources,
                onToggleFavorite = onToggleFavorite,
            )
        }
    }
}

/**
 * 追剧海报格（389 手机海报流）：海报 2:3 + 更新角标 +
 * 集数胶囊，标题/状态在海报下；右上取消追剧角标，
 * 点海报进详情。TV 仍走原文字行保焦点（见下）。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FollowPosterCell(
    entry: com.lvguo.video.data.FollowEntry,
    onUnfollow: () -> Unit,
    onOpen: () -> Unit,
    selectionMode: Boolean = false,
    selected: Boolean = false,
    onToggleSelect: () -> Unit = {},
    onLongPress: () -> Unit = {},
) {
    val hasUpdate = entry.latestEpisodes > entry.knownEpisodes
    Column(
        Modifier.clip(RoundedCornerShape(16.dp))
            .combinedClickable(
                onClick = {
                    if (selectionMode) {
                        onToggleSelect()
                    } else {
                        onOpen()
                    }
                },
                onLongClick = {
                    if (selectionMode) {
                        onToggleSelect()
                    } else {
                        onLongPress()
                    }
                },
            )
            .padding(horizontal = 4.dp, vertical = 4.dp),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Box(
            Modifier.fillMaxWidth().aspectRatio(2f / 3f)
                .clip(RoundedCornerShape(16.dp))
                .background(MaterialTheme.colorScheme.surfaceVariant),
        ) {
            if (entry.coverUrl.isNotBlank()) {
                CoverImage(
                    entry.coverUrl, entry.title,
                    Modifier.fillMaxSize(), maxPixelSize = 320,
                )
            } else {
                Box(Modifier.fillMaxSize(), Alignment.Center) {
                    LvIconView(
                        LvIcon.FOLDER, size = 40.dp,
                        tint = MaterialTheme.colorScheme
                            .onSurfaceVariant.copy(alpha = 0.55f),
                    )
                }
            }
            // 更新角标：红底白字「新集 +N」，一眼可见
            if (hasUpdate) {
                Box(
                    Modifier.align(Alignment.TopStart)
                        .padding(start = 6.dp, top = 6.dp)
                        .clip(RoundedCornerShape(50))
                        .background(Color(0xFFE5484D))
                        .padding(horizontal = 8.dp, vertical = 3.dp),
                ) {
                    Text(
                        "新集 +${entry.latestEpisodes - entry.knownEpisodes}",
                        fontSize = 11.sp, fontWeight = FontWeight.Bold,
                        color = Color.White, maxLines = 1,
                    )
                }
            }
            if (selectionMode) {
                Box(
                    Modifier.align(Alignment.TopEnd)
                        .padding(end = 6.dp, top = 6.dp)
                        .size(28.dp).clip(CircleShape)
                        .background(
                            if (selected) {
                                Color(0xFFE5484D)
                            } else {
                                Color.Black.copy(alpha = 0.45f)
                            },
                        )
                        .border(2.dp, Color.White, CircleShape),
                    contentAlignment = Alignment.Center,
                ) {
                    if (selected) {
                        LvIconView(
                            LvIcon.CHECK, size = 15.dp,
                            tint = Color.White,
                        )
                    }
                }
            } else {
                PosterBadge(
                    LvIcon.CLOSE, Color.White,
                    Modifier.align(Alignment.TopEnd)
                        .padding(end = 6.dp, top = 6.dp),
                ) { onUnfollow() }
            }
            // 集数胶囊右下（同收藏继续播放位）
            if (entry.latestEpisodes > 0) {
                Box(
                    Modifier.align(Alignment.BottomEnd)
                        .padding(end = 6.dp, bottom = 6.dp)
                        .clip(RoundedCornerShape(50))
                        .background(Color.Black.copy(alpha = 0.55f))
                        .padding(horizontal = 8.dp, vertical = 3.dp),
                ) {
                    Text(
                        "共${entry.latestEpisodes}集",
                        fontSize = 11.sp, color = Color.White,
                        maxLines = 1,
                    )
                }
            }
        }
        Text(
            entry.title.ifBlank { "未命名" },
            fontSize = 14.sp, lineHeight = 17.sp,
            fontWeight = FontWeight.Medium, color = tvTitleColor(),
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        Text(
            when {
                hasUpdate ->
                    "更新到 ${entry.latestEpisodes} 集"
                entry.finished -> "已完结"
                entry.latestEpisodes > 0 -> "暂无更新"
                else -> "等待检查更新"
            },
            fontSize = 12.sp, lineHeight = 15.sp, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            color = if (hasUpdate) {
                Color(0xFFE5484D)
            } else {
                tvSubColor()
            },
        )
    }
}

/** 追剧内容：手机海报流网格（389），TV 文字行保焦点。 */
@Composable
private fun FollowListContent(
    follows: List<com.lvguo.video.data.FollowEntry>,
    onCheckFollows: () -> Unit,
    onUnfollow: (String) -> Unit,
    onOpenFollow: (com.lvguo.video.data.FollowEntry) -> Unit,
    // 多选取消追剧逐条墓碑；缺省逐条走单删同口径
    onUnfollowBatch: (List<String>) -> Unit = { ids ->
        ids.forEach { onUnfollow(it) }
    },
) {
    val isTv = LocalIsTv.current
    // 423 追剧多选：长按/多选钮进，逐条勾选逐条墓碑
    var selectionMode by remember { mutableStateOf(false) }
    var selectedIds by remember {
        mutableStateOf<Set<String>>(emptySet())
    }
    var showBatchConfirm by remember { mutableStateOf(false) }
    if (follows.isNotEmpty()) {
        Row(
            Modifier.fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                if (selectionMode) {
                    "已选 ${selectedIds.size} 部"
                } else {
                    ""
                },
                fontSize = 13.sp, color = tvSubColor(),
                modifier = Modifier.weight(1f),
            )
            if (selectionMode) {
                TextButton(
                    onClick = { showBatchConfirm = true },
                    enabled = selectedIds.isNotEmpty(),
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                ) {
                    Text(
                        "取消追剧已选(${selectedIds.size})",
                        fontSize = 13.sp,
                        color = Color(0xFFFF8A8A),
                    )
                }
                TextButton(
                    onClick = {
                        selectionMode = false
                        selectedIds = emptySet()
                    },
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                ) {
                    Text(
                        "取消多选", fontSize = 13.sp,
                        color = tvSubColor(),
                    )
                }
            } else {
                TextButton(
                    onClick = { selectionMode = true },
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                ) {
                    Text(
                        "多选删除", fontSize = 13.sp,
                        color = tvSubColor(),
                    )
                }
            }
        }
    }
    if (showBatchConfirm) {
        GlassAlertDialog(
            onDismissRequest = { showBatchConfirm = false },
            title = {
                Text("取消追剧所选 ${selectedIds.size} 部？")
            },
            confirmButton = {
                TextButton(onClick = {
                    showBatchConfirm = false
                    val picked = selectedIds.toList()
                    selectedIds = emptySet()
                    selectionMode = false
                    onUnfollowBatch(picked)
                }) {
                    Text(
                        "取消追剧",
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { showBatchConfirm = false },
                ) { Text("取消") }
            },
        )
    }
    var followFocusTarget by remember { mutableStateOf<String?>(null) }
    var followFocusTick by remember { mutableStateOf(0) }
    fun toggleSelect(id: String) {
        selectedIds = if (id in selectedIds) {
            selectedIds - id
        } else {
            selectedIds + id
        }
    }
    if (!isTv) {
        // 手机海报流：列数按屏宽动态（Adaptive 按最小格宽
        // 自动算列，小屏 3 列、大屏/平板更多），不写死
        if (follows.isEmpty()) {
            ValueRow(
                "还没有追剧",
                "在详情页点「追剧」关注，有新集会在这里提醒",
                showChevron = false,
            ) {}
        } else {
            val widthDp = LocalConfiguration.current.screenWidthDp
            val minCell = when {
                widthDp < 340 -> 96.dp
                widthDp < 600 -> 108.dp
                else -> 124.dp
            }
            // 外层是 verticalScroll，懒网格须给确定高度：
            // 按列数/行数估算格高（海报2:3+标题状态行）
            val cols = maxOf(
                1,
                ((widthDp - 24 + 8) / (minCell.value.toInt() + 8)),
            )
            val rows = (follows.size + cols - 1) / cols
            val cellW = (widthDp - 24 - 8 * (cols - 1)) / cols
            val gridHeight = rows * (cellW * 3 / 2 + 52) +
                (rows - 1) * 14 + 12
            LazyVerticalGrid(
                columns = GridCells.Adaptive(minCell),
                modifier = Modifier.fillMaxWidth()
                    .height(gridHeight.dp),
                contentPadding = PaddingValues(
                    start = 12.dp, end = 12.dp,
                    top = 4.dp, bottom = 8.dp,
                ),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                items(follows, key = { it.dramaId }) { entry ->
                    FollowPosterCell(
                        entry = entry,
                        onUnfollow = { onUnfollow(entry.dramaId) },
                        onOpen = { onOpenFollow(entry) },
                        selectionMode = selectionMode,
                        selected = entry.dramaId in selectedIds,
                        onToggleSelect = {
                            toggleSelect(entry.dramaId)
                        },
                        onLongPress = {
                            selectionMode = true
                            selectedIds =
                                selectedIds + entry.dramaId
                        },
                    )
                }
            }
        }
        ValueRow(
            "检查追剧更新", "立即检查全部追剧有没有新集",
        ) { onCheckFollows() }
        return
    }
    if (follows.isEmpty()) {
        ValueRow(
            "还没有追剧",
            "在详情页点「追剧」关注，有新集会在这里提醒",
            showChevron = false,
        ) {}
    } else {
        follows.forEach { entry ->
            val hasUpdate = entry.latestEpisodes > entry.knownEpisodes
            ValueRow(
                (if (selectionMode) {
                    if (entry.dramaId in selectedIds) {
                        "☑ "
                    } else {
                        "☐ "
                    }
                } else if (hasUpdate) {
                    "● 新集 · "
                } else {
                    ""
                }) + entry.title.ifBlank { "未命名" },
                "【" + followSourceLabel(entry) + "】" +
                    when {
                        hasUpdate ->
                            "有更新：${entry.knownEpisodes} → ${entry.latestEpisodes} 集"
                        entry.latestEpisodes > 0 ->
                            "共 ${entry.latestEpisodes} 集，暂无更新"
                        else -> "等待检查更新"
                    },
                modifier = if (entry.dramaId == followFocusTarget) {
                    Modifier.onFocusChanged {
                        if (it.hasFocus) followFocusTarget = null
                    }.tvInitialFocus(followFocusTick)
                } else {
                    Modifier
                },
            ) {
                if (selectionMode) {
                    toggleSelect(entry.dramaId)
                } else {
                    onOpenFollow(entry)
                }
            }
            if (!selectionMode) ValueRow(
                "取消追剧「${entry.title}」", "",
            ) {
                val idx = follows.indexOf(entry)
                val neighbor = follows.getOrNull(idx + 1)
                    ?: follows.getOrNull(idx - 1)
                followFocusTarget = neighbor?.dramaId ?: "__check__"
                followFocusTick++
                onUnfollow(entry.dramaId)
            }
        }
    }
    ValueRow(
        "检查追剧更新", "立即检查全部追剧有没有新集",
        modifier = if (followFocusTarget == "__check__") {
            Modifier.onFocusChanged {
                if (it.hasFocus) followFocusTarget = null
            }.tvInitialFocus(followFocusTick)
        } else {
            Modifier
        },
    ) { onCheckFollows() }
}

/** 386 追剧页（手机底栏「追剧」替下载位）；389 海报流。 */
@Composable
fun FollowsScreen(
    follows: List<com.lvguo.video.data.FollowEntry>,
    onCheckFollows: () -> Unit = {},
    onUnfollow: (String) -> Unit = {},
    onOpenFollow: (com.lvguo.video.data.FollowEntry) -> Unit = {},
    onUnfollowBatch: (List<String>) -> Unit = { ids ->
        ids.forEach { onUnfollow(it) }
    },
) {
    val updated = follows.count { it.latestEpisodes > it.knownEpisodes }
    Column(Modifier.fillMaxSize()) {
        PageHeader("追剧")
        if (follows.isNotEmpty()) {
            Text(
                if (updated > 0) {
                    "$updated 部有新集更新"
                } else {
                    "共 ${follows.size} 部，暂无更新"
                },
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 2.dp),
            )
        }
        Column(
            Modifier.fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(top = 4.dp, bottom = 96.dp),
        ) {
            FollowListContent(
                follows, onCheckFollows, onUnfollow, onOpenFollow,
                onUnfollowBatch,
            )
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
    onPauseAll: () -> Unit = {},
    onResumeAll: () -> Unit = {},
    onExport: (UiDownloadItem) -> Unit = {},
) {
    var segment by remember { mutableStateOf(0) }
    val isTv = LocalIsTv.current
    var focusTargetId by remember { mutableStateOf<String?>(null) }
    var focusTick by remember { mutableStateOf(0) }
    // 焦点归还分段胶囊的 tick：删空/清已完成/全部暂停
    // （含全部继续）后原钮消失，当前分段以新 tick 请求
    var segmentFocusTick by remember { mutableStateOf(0) }
    var pendingDelete by remember { mutableStateOf<UiDownloadItem?>(null) }
    val activeCount = items.count { it.state != DownloadState.DONE }
    val doneCount = items.count { it.state == DownloadState.DONE }
    val shown = items.filter {
        if (segment == 0) it.state != DownloadState.DONE
        else it.state == DownloadState.DONE
    }
    pendingDelete?.let { item ->
        GlassAlertDialog(
            onDismissRequest = { pendingDelete = null },
            title = { Text("删除下载「${item.drama.title}」？") },
            confirmButton = {
                TextButton(onClick = {
                    pendingDelete = null
                    // 删除后焦点交相邻行：邻居按当前分段
                    // shown 算（全量 items 会交到另一分段
                    // 不在屏的行）；删空交分段胶囊
                    val idx = shown.indexOf(item)
                    val neighbor = shown.getOrNull(idx + 1)
                        ?: shown.getOrNull(idx - 1)
                    focusTargetId = neighbor?.id
                    if (neighbor == null) segmentFocusTick++
                    focusTick++
                    onDelete(item)
                }) { Text("删除", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { pendingDelete = null }) {
                    Text("取消")
                }
            },
        )
    }
    Column(Modifier.fillMaxSize()) {
        PageHeader(
            "下载",
            if (doneCount > 0) "清已完成" else null,
        ) {
            // 清完「清已完成」钮消失，焦点归还分段胶囊
            segmentFocusTick++
            onClearDone()
        }
        // 分段胶囊（iOS 截图同款：浅灰轨道、选中白胶囊滑动）
        BoxWithConstraints(
            // TV 分段条限宽居中：整宽半屏胶囊焦点放大
            // 横向溢出与邻段重叠，真机显丑
            Modifier.align(Alignment.CenterHorizontally)
                .widthIn(max = if (isTv) 560.dp else 10000.dp)
                .fillMaxWidth()
                .padding(
                    horizontal = if (isTv) 32.dp else 16.dp,
                    vertical = if (isTv) 4.dp else 6.dp,
                )
                .then(
                    if (isTv) {
                        Modifier.clip(RoundedCornerShape(50))
                            .background(iosCardColor())
                    } else {
                        Modifier.glassSurface(
                            RoundedCornerShape(50),
                            elevation = 2.dp, dense = true,
                        )
                    },
                )
                .padding(4.dp),
        ) {
            val segWidth = maxWidth / 2
            val indicatorX by animateDpAsState(
                targetValue = segWidth * segment,
                animationSpec = tween(
                    lvMotionDuration(LvMotion.MEDIUM),
                    easing = LvMotion.easeOutBack,
                ),
                label = "downloadSegmentX",
            )
            Box(
                // 动画值在布局相位读（offset lambda），
                // 指示胶囊滑动不逐帧重组整段分段栏
                Modifier.offset {
                    IntOffset(indicatorX.roundToPx(), 0)
                }
                    .width(segWidth).height(if (isTv) 44.dp else 40.dp)
                    .clip(RoundedCornerShape(50))
                    .background(
                        if (glassDark()) {
                            Color.White.copy(alpha = 0.22f)
                        } else {
                            Color.White
                        },
                    )
                    .border(
                        1.dp,
                        MaterialTheme.colorScheme.onSurface
                            .copy(alpha = 0.06f),
                        RoundedCornerShape(50),
                    ),
            )
            Row(Modifier.fillMaxWidth()) {
                listOf(
                    "下载中 $activeCount", "已下载 $doneCount",
                ).forEachIndexed { index, label ->
                    Box(
                        Modifier.weight(1f).height(if (isTv) 44.dp else 40.dp)
                            .tvFocusHighlight(
                                RoundedCornerShape(50),
                                // 选中段白底，白框看不见，
                                // 传黑框分开选中与焦点
                                focusedBorderColor =
                                    if (segment == index) {
                                        Color.Black.copy(alpha = 0.85f)
                                    } else {
                                        MaterialTheme.colorScheme
                                            .onSurface
                                            .copy(alpha = 0.95f)
                                    },
                                // 半条宽控件小放大防重叠邻段
                                focusedScale = if (isTv) 1.03f else 1.09f,
                            )
                            .then(
                                // 当前分段承接初始焦点与
                                // 删空/清已完成等归还焦点
                                if (index == segment) {
                                    Modifier.tvInitialFocus(
                                        segmentFocusTick,
                                    )
                                } else {
                                    Modifier
                                },
                            )
                            .clip(RoundedCornerShape(50))
                            .clickable { segment = index },
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            label, fontSize = if (isTv) 16.sp else 15.sp,
                            fontWeight = if (segment == index) {
                                FontWeight.SemiBold
                            } else {
                                FontWeight.Normal
                            },
                            color = if (segment == index) {
                                MaterialTheme.colorScheme.onSurface
                            } else {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            },
                        )
                    }
                }
            }
        }
        val canPauseAll = items.any {
            it.state == DownloadState.QUEUED ||
                it.state == DownloadState.DOWNLOADING
        }
        val canResumeAll = items.any {
            it.state == DownloadState.PAUSED ||
                it.state == DownloadState.FAILED
        }
        if (canPauseAll || canResumeAll) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.End,
            ) {
                if (canPauseAll) {
                    TextButton(
                        // 暂停后本钮消失（换全部继续），
                        // 焦点归还分段胶囊不丢
                        onClick = {
                            segmentFocusTick++
                            onPauseAll()
                        },
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) {
                        Text("全部暂停", fontSize = 14.sp)
                    }
                }
                if (canResumeAll) {
                    TextButton(
                        onClick = {
                            segmentFocusTick++
                            onResumeAll()
                        },
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) {
                        Text("全部继续", fontSize = 14.sp)
                    }
                }
            }
        }
        if (shown.isEmpty()) {
            Column(
                Modifier.fillMaxSize()
                    .padding(
                        start = 32.dp, end = 32.dp,
                        bottom = if (isTv) 24.dp else 96.dp,
                    ),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Box(
                    Modifier.size(84.dp).then(
                        if (isTv) {
                            Modifier.clip(CircleShape)
                                .background(iosCardColor())
                        } else {
                            Modifier.glassSurface(
                                CircleShape,
                                elevation = 2.dp, dense = true,
                            )
                        },
                    ),
                    contentAlignment = Alignment.Center,
                ) {
                    LvIconView(
                        LvIcon.DOWNLOAD, size = 42.dp,
                        tint = MaterialTheme.colorScheme
                            .onSurfaceVariant.copy(alpha = 0.65f),
                    )
                }
                Spacer(Modifier.height(18.dp))
                Text(
                    if (segment == 0) "暂无下载中的任务" else "暂无已下载",
                    fontSize = 20.sp, fontWeight = FontWeight.Bold,
                    textAlign = TextAlign.Center,
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    "在详情页选集标题行点下载图标选集数。",
                    fontSize = 14.sp, lineHeight = 20.sp,
                    textAlign = TextAlign.Center,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            return@Column
        }
        // TV 双列紧凑卡，不再单行拉满全屏宽
        LazyVerticalGrid(
            columns = GridCells.Fixed(if (isTv) 2 else 1),
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(
                start = if (isTv) 32.dp else 16.dp,
                end = if (isTv) 32.dp else 16.dp,
                top = if (isTv) 4.dp else 8.dp,
                bottom = if (isTv) 32.dp else 96.dp,
            ),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalArrangement =
                Arrangement.spacedBy(if (isTv) 10.dp else 12.dp),
        ) {
            items(shown, key = { it.id }) { item ->
                Box(
                    Modifier.fillMaxWidth()
                        // 邻行获焦即消费清目标，懒网格回收
                        // 重组不把焦点抢回该行
                        .onFocusChanged {
                            if (it.hasFocus &&
                                item.id == focusTargetId
                            ) {
                                focusTargetId = null
                            }
                        }
                        .tvFocusHighlight(RoundedCornerShape(28.dp))
                        .then(
                            if (item.id == focusTargetId) {
                                Modifier.focusGroup()
                                    .tvInitialFocus(focusTick)
                            } else {
                                Modifier
                            },
                        )
                        .then(
                            if (isTv) {
                                Modifier.clip(RoundedCornerShape(28.dp))
                                    .background(iosCardColor())
                            } else {
                                // 386 下载行液态玻璃
                                Modifier.glassSurface(
                                    RoundedCornerShape(28.dp),
                                    elevation = 3.dp, dense = true,
                                )
                            },
                        )
                        .then(
                            // TV 整行不可点，焦点只走行内按钮，
                            // 不与播放/删除嵌套抢焦
                            if (!isTv &&
                                item.state == DownloadState.DONE
                            ) {
                                Modifier.clickable { onPlay(item) }
                            } else {
                                Modifier
                            },
                        ),
                ) {
                    Row(
                        Modifier.padding(
                            horizontal = if (isTv) 12.dp else 16.dp,
                            vertical = if (isTv) 10.dp else 14.dp,
                        ),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CoverImage(
                            item.drama.coverUrl, item.drama.title,
                            Modifier.size(
                                width = if (isTv) 46.dp else 54.dp,
                                height = if (isTv) 69.dp else 81.dp,
                            ).clip(RoundedCornerShape(10.dp)),
                            blur = blurCovers,
                            // 下载行小封面 46-54dp 宽
                            maxPixelSize = 160,
                        )
                        Spacer(Modifier.width(14.dp))
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                item.drama.title,
                                fontSize = 16.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            val stateText = when (item.state) {
                                DownloadState.QUEUED -> "等待下载"
                                DownloadState.DOWNLOADING ->
                                    "正在下载 ${(item.progress * 100).toInt()}%"
                                DownloadState.CONVERTING -> "正在处理"
                                DownloadState.PAUSED ->
                                    "已暂停 ${(item.progress * 100).toInt()}%"
                                DownloadState.DONE -> "已下载"
                                DownloadState.FAILED -> "下载失败"
                            }
                            Text(
                                listOf(
                                    item.chapterTitle, stateText,
                                    item.sizeText,
                                ).filter { it.isNotBlank() }
                                    .joinToString(" · "),
                                fontSize = 12.sp,
                                color = if (
                                    item.state == DownloadState.FAILED
                                ) {
                                    MaterialTheme.colorScheme.error
                                } else {
                                    MaterialTheme.colorScheme
                                        .onSurfaceVariant
                                },
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (item.state == DownloadState.DOWNLOADING ||
                                item.state == DownloadState.QUEUED ||
                                item.state == DownloadState.PAUSED ||
                                item.state == DownloadState.CONVERTING
                            ) {
                                LinearProgressIndicator(
                                    progress = {
                                        if (item.state ==
                                            DownloadState.CONVERTING
                                        ) {
                                            1f
                                        } else {
                                            item.progress.coerceIn(0f, 1f)
                                        }
                                    },
                                    modifier = Modifier.fillMaxWidth()
                                        .padding(top = 4.dp),
                                )
                            }
                        }
                        Column(horizontalAlignment = Alignment.End) {
                            when (item.state) {
                                DownloadState.DONE -> {
                                    TextButton(
                                        onClick = { onPlay(item) },
                                        modifier = Modifier
                                            .tvFocusHighlight(
                                                RoundedCornerShape(50),
                                            ),
                                    ) {
                                        Text("播放")
                                    }
                                    // 导出走系统分享，TV 无目标隐藏
                                    if (!isTv) {
                                        TextButton(
                                            onClick = { onExport(item) },
                                            modifier = Modifier
                                                .tvFocusHighlight(
                                                    RoundedCornerShape(50),
                                                ),
                                        ) { Text("导出") }
                                    }
                                }
                                DownloadState.FAILED ->
                                    TextButton(
                                        onClick = { onRetry(item) },
                                        modifier = Modifier
                                            .tvFocusHighlight(
                                                RoundedCornerShape(50),
                                            ),
                                    ) {
                                        Text("重试")
                                    }
                                DownloadState.CONVERTING -> {}
                                else -> TextButton(
                                    onClick = { onPauseResume(item) },
                                    modifier = Modifier
                                        .tvFocusHighlight(
                                            RoundedCornerShape(50),
                                        ),
                                ) {
                                    Text(
                                        if (item.state ==
                                            DownloadState.PAUSED
                                        ) {
                                            "继续"
                                        } else {
                                            "暂停"
                                        },
                                    )
                                }
                            }
                            TextButton(
                                onClick = { pendingDelete = item },
                                modifier = Modifier
                                    .tvFocusHighlight(
                                        RoundedCornerShape(50),
                                    ),
                            ) { Text("删除") }
                        }
                    }
                }
            }
        }
    }
}

/** 我的页展开区内的行间分隔线（左缩进对齐标题）。 */
@Composable
private fun MineDivider() {
    Box(
        Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp)
            .height(1.dp)
            .background(
                MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f),
            ),
    )
}

@Composable
private fun SwitchRow(title: String, desc: String = "", checked: Boolean,
                      grouped: Boolean = false,
                      onChange: (Boolean) -> Unit) {
    val isTv = LocalIsTv.current
    Column {
        // 386 二级设置液态玻璃：手机行改玻璃卡（静态假
        // 玻璃不逐帧采样），TV 保持分隔线行保焦点
        if (isTv) MineDivider()
        Row(
            Modifier.fillMaxWidth().heightIn(min = if (isTv) 56.dp else 48.dp) // 387 二级行收紧
                .then(
                    if (isTv) {
                        Modifier
                    } else if (grouped) {
                        // 关于页分组卡内行：卡底由 AboutCard 给，
                        // 行本身不再自带白卡（iOS 同款分组）
                        Modifier
                    } else {
                        // 503 iOS 分组白卡：实心白/深灰，不半透玻璃发紫
                        Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .background(iosCardColor(), RoundedCornerShape(16.dp))
                            .border(
                                0.5.dp,
                                MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f),
                                RoundedCornerShape(16.dp),
                            )
                    },
                )
                // TV 整宽行只放大 1.02：1.09 横向溢出几十 dp
                // 被滚动视口/邻行裁掉半边框（真机丑缺）；
                // 外留白 14/7dp 容下光晕外扩完整显示
                .then(
                    if (isTv) {
                        Modifier.padding(horizontal = 14.dp, vertical = 7.dp)
                    } else {
                        Modifier
                    },
                )
                .tvFocusHighlight(
                    RoundedCornerShape(12.dp),
                    focusedScale = if (isTv) 1.02f else 1.09f,
                )
                .clickable { onChange(!checked) }
                .padding(horizontal = if (isTv) 20.dp else 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(
                Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(title, fontSize = 16.sp)
                if (desc.isNotBlank()) {
                    Text(
                        desc, fontSize = 12.sp, lineHeight = 16.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            Spacer(Modifier.width(12.dp))
            // 开关本身不抢焦：整行获焦、确认切换；触摸点
            // 开关仍由开关自己消费，不双触发
            if (isTv) {
                Switch(
                    checked, onChange,
                    modifier = Modifier.focusProperties {
                        canFocus = false
                    },
                )
            } else {
                // 493 Kyant玻璃开关:整行点按仍可切换,开关拖动跟手
                GlassSwitch(
                    checked, onChange,
                    modifier = Modifier.size(52.dp, 32.dp),
                    style = lvGlassStyle(),
                )
            }
        }
    }
}

@Composable
private fun ValueRow(
    title: String, value: String,
    showChevron: Boolean = true,
    // TV 焦点交接注入（取消追剧后邻行请求焦点/消费）
    modifier: Modifier = Modifier,
    grouped: Boolean = false,
    subtitle: String = "",
    picker: Boolean = false,
    onClick: () -> Unit = {},
) {
    // 长文案当副标题排（备份/删除等说明），短值右对齐（当前选择）
    val longValue = subtitle.isEmpty() && value.length > 14
    val isTv = LocalIsTv.current
    Column {
        if (isTv) MineDivider()
        Row(
            Modifier.fillMaxWidth().heightIn(min = if (isTv) 56.dp else 48.dp) // 387 二级行收紧
                .then(
                    if (isTv) {
                        Modifier
                    } else if (grouped) {
                        Modifier
                    } else {
                        // 503 iOS 分组白卡：实心白/深灰，不半透玻璃发紫
                        Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .background(iosCardColor(), RoundedCornerShape(16.dp))
                            .border(
                                0.5.dp,
                                MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f),
                                RoundedCornerShape(16.dp),
                            )
                    },
                )
                .then(
                    if (isTv && showChevron) {
                        Modifier.padding(horizontal = 14.dp, vertical = 7.dp)
                    } else {
                        Modifier
                    },
                )
                .then(modifier)
                .then(
                    // 纯展示行（无 chevron）不挂 clickable，
                    // 遥控不落死焦点站
                    if (showChevron) {
                        Modifier
                            .tvFocusHighlight(
                                RoundedCornerShape(12.dp),
                                focusedScale = if (isTv) 1.02f else 1.09f,
                            )
                            .clickable { onClick() }
                    } else {
                        Modifier
                    },
                )
                .padding(horizontal = if (isTv) 20.dp else 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(
                Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(title, fontSize = 16.sp)
                if (subtitle.isNotEmpty()) {
                    Text(
                        subtitle, fontSize = 13.sp, lineHeight = 17.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else if (longValue) {
                    Text(
                        value, fontSize = 12.sp, lineHeight = 16.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            if (!longValue && value.isNotBlank()) {
                Text(
                    value,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontSize = 15.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.width(6.dp))
            }
            if (picker) {
                // iOS picker 上下双箭头
                Text(
                    "⇅", fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                        .copy(alpha = 0.7f),
                )
            } else if (showChevron) {
                LvIconView(
                    LvIcon.CHEVRON_RIGHT, size = 13.dp,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                        .copy(alpha = 0.7f),
                )
            }
        }
    }
}

/** 263 调整项液态玻璃弹出选项：点行从底部弹玻璃选项卡，
 *  不再点一下轮换一个值；弹窗靠下不遮挡上方信息。 */
@Composable
private fun ChoiceRow(
    title: String,
    value: String,
    options: List<Pair<String, String>>,
    grouped: Boolean = false,
    subtitle: String = "",
    onPick: (String) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    val isTv = LocalIsTv.current
    ValueRow(
        title, value, grouped = grouped,
        subtitle = subtitle, picker = grouped,
    ) { open = true }
    if (open) {
        androidx.compose.ui.window.Dialog(
            onDismissRequest = { open = false },
            properties = androidx.compose.ui.window.DialogProperties(
                usePlatformDefaultWidth = false,
            ),
        ) {
            // 遮罩与内容拆兄弟：旧版遮罩 canFocus=false
            // 包住内容、内容又叠一层 canFocus=false，
            // canFocus=false 封整棵子树，选项行遥控
            // 焦点全死（初始焦点也请求不到）。外层只
            // 定位+haptic 观察，不挂焦点/点击
            Box(
                Modifier.fillMaxSize().hapticTouch(),
                contentAlignment = if (isTv) Alignment.Center else Alignment.BottomCenter,
            ) {
                // 遮罩兄弟层（在内容之下）：只收触摸
                // 关闭，不抢遥控焦点
                Box(
                    Modifier.fillMaxSize()
                        .focusProperties { canFocus = false }
                        .clickable { open = false },
                )
                Column(
                    Modifier.fillMaxWidth()
                        .widthIn(max = if (isTv) 640.dp else 560.dp)
                        .padding(
                            horizontal = if (isTv) 32.dp else 16.dp,
                            vertical = if (isTv) 32.dp else 24.dp,
                        )
                        // 只吃点按防穿透遮罩误关：手势
                        // 消费不建焦点节点（旧 clickable
                        // 容器本身可聚焦会抢/堵选项行）
                        .pointerInput(Unit) {
                            detectTapGestures {}
                        }
                        .then(
                            // TV 实体底零阴影零高光，弹窗不卡
                            if (isTv) Modifier else Modifier.glassSurface(
                                RoundedCornerShape(28.dp),
                                elevation = 10.dp, specular = true,
                                // 386 solid 玻璃实体，不再叠实底
                                // 盖住玻璃面（315 防透字靠 solid）
                                solid = true,
                            ),
                        )
                        .then(
                            if (isTv) {
                                Modifier.background(
                                    MaterialTheme.colorScheme.surface,
                                    RoundedCornerShape(28.dp),
                                )
                            } else {
                                Modifier
                            },
                        )
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        title, fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.padding(
                            horizontal = 8.dp, vertical = 4.dp,
                        ),
                    )
                    val initialLabel = if (
                        options.any { it.second == value }
                    ) {
                        value
                    } else {
                        options.firstOrNull()?.second
                    }
                    options.forEach { (key, label) ->
                        Row(
                            Modifier.fillMaxWidth()
                                .tvFocusHighlight(
                                    RoundedCornerShape(16.dp),
                                    focusedScale = if (isTv) 1.02f else 1.09f,
                                )
                                .then(
                                    if (label == initialLabel) {
                                        Modifier.tvInitialFocus()
                                    } else {
                                        Modifier
                                    },
                                )
                                .then(
                                    if (isTv || label != value) {
                                        Modifier.clip(
                                            RoundedCornerShape(16.dp),
                                        ).background(
                                            if (label == value) {
                                                MaterialTheme.colorScheme
                                                    .onSurface.copy(
                                                        alpha = 0.10f,
                                                    )
                                            } else {
                                                Color.Transparent
                                            },
                                        )
                                    } else {
                                        Modifier.glassSurface(
                                            RoundedCornerShape(16.dp),
                                            elevation = 1.dp,
                                            dense = true,
                                        )
                                    },
                                )
                                .clickable {
                                    onPick(key)
                                    open = false
                                }
                                .padding(
                                    horizontal = 14.dp,
                                    vertical = if (isTv) 10.dp else 13.dp,
                                ),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                label, fontSize = 15.sp,
                                modifier = Modifier.weight(1f),
                            )
                            if (label == value) {
                                LvIconView(
                                    LvIcon.CHECK, size = 15.dp,
                                    tint = MaterialTheme
                                        .colorScheme.primary,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(
        text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(
            start = 20.dp, top = 14.dp, bottom = 2.dp,
        ),
    )
}

/** 关于页 iOS 同款分组白卡（手机）：白底大圆角，行间
 *  内缩分隔线；TV 不套卡、保持原行式焦点。 */
@Composable
private fun AboutCard(
    modifier: Modifier = Modifier,
    horizontalPadding: androidx.compose.ui.unit.Dp = 16.dp,
    content: @Composable () -> Unit,
) {
    if (LocalIsTv.current) {
        content()
        return
    }
    Column(
        modifier.fillMaxWidth()
            .padding(horizontal = horizontalPadding, vertical = 6.dp)
            .clip(RoundedCornerShape(24.dp))
            .background(iosCardColor(), RoundedCornerShape(24.dp))
            .border(
                0.5.dp,
                MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f),
                RoundedCornerShape(24.dp),
            )
            .padding(vertical = 4.dp),
    ) { content() }
}

@Composable
private fun AboutDivider() {
    if (LocalIsTv.current) return
    Box(
        Modifier.fillMaxWidth()
            .padding(start = 16.dp)
            .height(0.5.dp)
            .background(
                MaterialTheme.colorScheme.onSurface
                    .copy(alpha = 0.10f),
            ),
    )
}

/** 我的页入口图标（Canvas 手绘 SF 风格线条图，圆底内居中）。 */
@Composable
private fun MineEntryIcon(kind: String, sizeDp: Float = 38f) {
    // 498 我的页照 iOS 截图定版：灰圆图标（primary 0.06 圆底+
    // secondary 图标），不再大块灰玻璃圆；TV 不变
    val tint = if (LocalIsTv.current) {
        MaterialTheme.colorScheme.onSurface
    } else {
        MaterialTheme.colorScheme.onSurfaceVariant
    }
    val isTv = LocalIsTv.current
    Box(
        Modifier.size(if (isTv) 38.dp else sizeDp.dp)
            .clip(CircleShape).background(
                MaterialTheme.colorScheme.onSurface.copy(
                    alpha = if (isTv) {
                        if (glassDark()) 0.14f else 0.07f
                    } else 0.06f,
                ),
            ),
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.size(if (isTv) 20.dp else (sizeDp * 0.53f).dp)) {
            val w = size.width
            val h = size.height
            fun x(f: Float) = w * f
            fun y(f: Float) = h * f
            val stroke = Stroke(width = w * 0.085f, cap = StrokeCap.Round)
            when (kind) {
                "resources" -> { // 文件夹
                    val path = Path().apply {
                        moveTo(x(0.08f), y(0.28f))
                        lineTo(x(0.38f), y(0.28f)); lineTo(x(0.48f), y(0.40f))
                        lineTo(x(0.92f), y(0.40f)); lineTo(x(0.92f), y(0.78f))
                        lineTo(x(0.08f), y(0.78f)); close()
                    }
                    drawPath(path, tint, style = stroke)
                }
                "appearance" -> { // 半明半暗圆
                    drawCircle(tint, x(0.40f), Offset(x(0.5f), y(0.5f)), style = stroke)
                    drawArc(
                        tint, -90f, 180f, true,
                        topLeft = Offset(x(0.10f), y(0.10f)),
                        size = Size(x(0.80f), y(0.80f)),
                    )
                }
                "playback" -> { // 播放三角
                    val path = Path().apply {
                        moveTo(x(0.32f), y(0.18f)); lineTo(x(0.84f), y(0.50f))
                        lineTo(x(0.32f), y(0.82f)); close()
                    }
                    drawPath(path, tint)
                }
                "danmaku" -> { // 气泡 + 横线
                    drawRoundRect(
                        tint, Offset(x(0.08f), y(0.14f)),
                        Size(x(0.84f), y(0.56f)),
                        CornerRadius(x(0.16f), y(0.16f)), style = stroke,
                    )
                    val tail = Path().apply {
                        moveTo(x(0.30f), y(0.70f)); lineTo(x(0.30f), y(0.90f))
                        lineTo(x(0.52f), y(0.70f))
                    }
                    drawPath(tail, tint, style = stroke)
                    drawLine(tint, Offset(x(0.24f), y(0.34f)), Offset(x(0.76f), y(0.34f)), w * 0.08f, StrokeCap.Round)
                    drawLine(tint, Offset(x(0.24f), y(0.52f)), Offset(x(0.60f), y(0.52f)), w * 0.08f, StrokeCap.Round)
                }
                "download" -> {
                    drawLine(tint, Offset(x(0.5f), y(0.10f)), Offset(x(0.5f), y(0.62f)), w * 0.10f, StrokeCap.Round)
                    val path = Path().apply {
                        moveTo(x(0.28f), y(0.44f)); lineTo(x(0.5f), y(0.68f))
                        lineTo(x(0.72f), y(0.44f))
                    }
                    drawPath(path, tint, style = stroke)
                    drawLine(tint, Offset(x(0.16f), y(0.86f)), Offset(x(0.84f), y(0.86f)), w * 0.10f, StrokeCap.Round)
                }
                "storage" -> { // 硬盘层叠
                    drawRoundRect(
                        tint, Offset(x(0.10f), y(0.18f)),
                        Size(x(0.80f), y(0.28f)),
                        CornerRadius(x(0.10f), y(0.10f)), style = stroke,
                    )
                    drawRoundRect(
                        tint, Offset(x(0.10f), y(0.56f)),
                        Size(x(0.80f), y(0.28f)),
                        CornerRadius(x(0.10f), y(0.10f)), style = stroke,
                    )
                    drawCircle(tint, x(0.045f), Offset(x(0.78f), y(0.32f)))
                    drawCircle(tint, x(0.045f), Offset(x(0.78f), y(0.70f)))
                }
                "proxy" -> { // 地球经纬
                    drawCircle(tint, x(0.42f), Offset(x(0.5f), y(0.5f)), style = stroke)
                    drawLine(tint, Offset(x(0.08f), y(0.5f)), Offset(x(0.92f), y(0.5f)), w * 0.07f, StrokeCap.Round)
                    drawArc(
                        tint, -90f, 360f, false,
                        topLeft = Offset(x(0.30f), y(0.08f)),
                        size = Size(x(0.40f), y(0.84f)), style = stroke,
                    )
                }
                "backup" -> { // 循环箭头
                    drawArc(
                        tint, -40f, 290f, false,
                        topLeft = Offset(x(0.14f), y(0.14f)),
                        size = Size(x(0.72f), y(0.72f)), style = stroke,
                    )
                    val path = Path().apply {
                        moveTo(x(0.90f), y(0.06f)); lineTo(x(0.90f), y(0.34f))
                        lineTo(x(0.62f), y(0.34f)); close()
                    }
                    drawPath(path, tint)
                }
                "sync" -> { // 双弧循环箭头（自有同步）
                    drawArc(
                        tint, -40f, 230f, false,
                        topLeft = Offset(x(0.14f), y(0.14f)),
                        size = Size(x(0.72f), y(0.72f)), style = stroke,
                    )
                    drawArc(
                        tint, 140f, 230f, false,
                        topLeft = Offset(x(0.14f), y(0.14f)),
                        size = Size(x(0.72f), y(0.72f)), style = stroke,
                    )
                    val head1 = Path().apply {
                        moveTo(x(0.86f), y(0.08f))
                        lineTo(x(0.88f), y(0.34f))
                        lineTo(x(0.62f), y(0.30f)); close()
                    }
                    drawPath(head1, tint)
                    val head2 = Path().apply {
                        moveTo(x(0.14f), y(0.92f))
                        lineTo(x(0.12f), y(0.66f))
                        lineTo(x(0.38f), y(0.70f)); close()
                    }
                    drawPath(head2, tint)
                }
                "follow" -> { // 星
                    val path = Path()
                    for (i in 0 until 10) {
                        val r = if (i % 2 == 0) 0.46f else 0.20f
                        val a = Math.toRadians(-90.0 + i * 36.0)
                        val px = 0.5f + r * kotlin.math.cos(a).toFloat()
                        val py = 0.52f + r * kotlin.math.sin(a).toFloat()
                        if (i == 0) path.moveTo(x(px), y(py))
                        else path.lineTo(x(px), y(py))
                    }
                    path.close()
                    drawPath(path, tint, style = stroke)
                }
                else -> { // 诊断脉冲线
                    val path = Path().apply {
                        moveTo(x(0.06f), y(0.52f)); lineTo(x(0.34f), y(0.52f))
                        lineTo(x(0.46f), y(0.22f)); lineTo(x(0.60f), y(0.80f))
                        lineTo(x(0.70f), y(0.52f)); lineTo(x(0.94f), y(0.52f))
                    }
                    drawPath(path, tint, style = stroke)
                }
            }
        }
    }
}

/**
 * 我的页大卡入口（iOS 截图同款：圆角 28 浅灰卡、左图标、
 * 粗标题 + 灰副标题、右 chevron）；点按展开原设置区，
 * 一次只展开一张（手风琴），设置项与键全部保留在卡内。
 */
@Composable
private fun MineEntryCard(
    modifier: Modifier = Modifier,
    kind: String,
    title: String,
    subtitle: String,
    expanded: Boolean,
    onToggle: () -> Unit,
    initialFocus: Boolean = false,
    avatarUrl: String = "",
    avatarBitmap: android.graphics.Bitmap? = null,
    // 386 卡内页脚入口（账号卡里的「下载」入口），
    // 摆在标题行下方、展开弹窗之外
    footer: (@Composable () -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    val isTv = LocalIsTv.current
    // 389 我的页卡片动态尺寸：按屏高/字体缩放调整，
    // 小屏或大字体收紧、大屏舒展，一屏看全不截断，
    // 不写死数值。scale 约 0.82~1.12
    // 498 我的页照 iOS 截图原比例：不再放大（大块空），
    // 卡间距 12、内边距 18/14、图标圆 46、标题 17/副 13.5
    val chevronRotation by animateFloatAsState(
        targetValue = if (expanded) 90f else 0f,
        animationSpec = tween(
            lvMotionDuration(LvMotion.MEDIUM), easing = LvMotion.standard,
        ),
        label = "mineChevron",
    )
    Column(
        modifier.fillMaxWidth()
            .padding(
                // TV 横 24/竖 7：焦点行放大+光晕外扩约
                // 19/11dp，留白够才不被滚动视口和邻卡裁边
                horizontal = if (isTv) 24.dp else 16.dp,
                vertical = if (isTv) 7.dp else 6.dp, // 卡间距 12
            )
            // TV 不 clip：clip 会把焦点放大行与光晕切成
            // 平边缺角（真机反馈）；背景/描边自带圆角形，
            // 不 clip 视觉不变。手机保持原样
            .then(
                if (isTv) {
                    Modifier.background(iosCardColor()).border(
                        1.dp,
                        MaterialTheme.colorScheme.onSurface
                            .copy(alpha = 0.05f),
                        RoundedCornerShape(20.dp),
                    )
                } else {
                    // 498 七项白卡（iOS 截图定版）：白/#1c1c1e 实体卡
                    // 圆角 18 + 0.5 描边，玻璃只留浮层控件
                    Modifier.clip(RoundedCornerShape(18.dp))
                        .background(iosCardColor())
                        .border(
                            0.5.dp,
                            MaterialTheme.colorScheme.onSurface.copy(
                                alpha = if (glassDark()) 0.08f else 0.05f,
                            ),
                            RoundedCornerShape(18.dp),
                        )
                },
            ),
    ) {
        Row(
            Modifier.fillMaxWidth().tvFocusHighlight(
                RoundedCornerShape(20.dp),
                // 整宽卡放大 1.09 横向溢出约 39dp 必被裁，
                // TV 1.02 仍看得清放大且框/光晕完整
                focusedScale = if (isTv) 1.02f else 1.09f,
            )
                .then(
                    if (initialFocus) {
                        Modifier.tvInitialFocus()
                    } else {
                        Modifier
                    },
                )
                .clickable { onToggle() }
                .padding(
                    horizontal = if (isTv) 16.dp else 18.dp,
                    vertical = if (isTv) 8.dp else 14.dp,
                ),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (avatarBitmap != null) {
                Image(
                    bitmap = avatarBitmap.asImageBitmap(),
                    contentDescription = title,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.size(46.dp)
                        .clip(CircleShape),
                )
            } else if (avatarUrl.isNotBlank()) {
                CoverImage(
                    avatarUrl, title,
                    Modifier.size(46.dp).clip(CircleShape),
                    maxPixelSize = 160,
                    placeholderIcon = LvIcon.PERSON,
                )
            } else {
                MineEntryIcon(kind, sizeDp = 46f)
            }
            Spacer(Modifier.width(14.dp))
            Column(
                Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(
                    if (isTv) 2.dp else 3.dp,
                ),
            ) {
                Text(
                    title,
                    fontSize = if (isTv) 15.sp else 17.sp,
                    fontWeight = if (isTv) FontWeight.SemiBold else FontWeight.Bold,
                )
                Text(
                    subtitle,
                    fontSize = if (isTv) 12.sp else 13.5.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Spacer(Modifier.width(10.dp))
            LvIconView(
                LvIcon.CHEVRON_RIGHT, size = 15.dp,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                // 动画值在绘制相位读（graphicsLayer），
                // chevron 转动不逐帧重组整张入口卡
                modifier = Modifier.graphicsLayer {
                    rotationZ = chevronRotation
                },
            )
        }
        footer?.invoke()
        // 263 二级菜单点进去换一个界面：展开即全屏二级页
        // （返回钮+标题+内容），不再手风琴挤在我的页里
        if (expanded) {
            androidx.compose.ui.window.Dialog(
                onDismissRequest = onToggle,
                properties = androidx.compose.ui.window.DialogProperties(
                    usePlatformDefaultWidth = false,
                ),
            ) {
                Column(
                    Modifier.fillMaxSize().hapticTouch()
                        // TV 关入场动画、内容限宽居中不拉满
                        .then(if (isTv) Modifier else Modifier.lvEntrance())
                        .then(
                            if (isTv) {
                                Modifier.background(
                                    MaterialTheme.colorScheme.background,
                                )
                            } else {
                                // 386 二级页玻璃衬底：灰白/深灰
                                // 纵向渐变，玻璃行卡压在上面有
                                // 层次（静态渐变不逐帧采样）
                                // 503 iOS 分组底：中性灰，白卡压上面
                                Modifier.background(
                                    MaterialTheme.colorScheme.background,
                                )
                            },
                        )
                        .verticalScroll(rememberScrollState())
                        .padding(
                            start = if (isTv) 120.dp else 0.dp,
                            end = if (isTv) 120.dp else 0.dp,
                            bottom = 32.dp,
                        ),
                ) {
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            Modifier
                                .tvFocusHighlight(RoundedCornerShape(50))
                                .tvInitialFocus()
                                .glassSurface(
                                    RoundedCornerShape(50),
                                    elevation = 2.dp,
                                ).clickable { onToggle() }
                                .padding(
                                    horizontal = 14.dp, vertical = 9.dp,
                                ),
                        ) { Text("返回", fontSize = 15.sp) }
                        Spacer(Modifier.width(12.dp))
                        Text(
                            title, fontSize = 19.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                    content()
                }
            }
        }
    }
}

/** 账号卡胶囊钮：浅色（同步历史）/ 深色（登录）/
 * 浅红（退出登录，同 iOS 账号块）。 */
@Composable
private fun AccountCapsule(
    text: String,
    dark: Boolean,
    danger: Boolean = false,
    // TV 焦点交接注入（取消关注后邻行请求焦点/消费）
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Box(
        modifier.tvFocusHighlight(
            RoundedCornerShape(50),
            // dark 档实心 onSurface 底传反色框（深色黑框/
            // 浅色白框）；其余档传 onSurface 框随深浅翻
            focusedBorderColor = when {
                dark && glassDark() ->
                    Color.Black.copy(alpha = 0.85f)
                dark -> Color.White.copy(alpha = 0.95f)
                else -> MaterialTheme.colorScheme.onSurface
                    .copy(alpha = 0.95f)
            },
        )
            .then(
                if (dark || LocalIsTv.current) {
                    Modifier.clip(RoundedCornerShape(50)).background(
                        when {
                            danger -> MaterialTheme.colorScheme.error
                                .copy(
                                    alpha = if (glassDark()) {
                                        0.22f
                                    } else {
                                        0.12f
                                    },
                                )
                            dark -> MaterialTheme.colorScheme.onSurface
                            else -> MaterialTheme.colorScheme.onSurface
                                .copy(
                                    alpha = if (glassDark()) {
                                        0.16f
                                    } else {
                                        0.08f
                                    },
                                )
                        },
                    )
                } else {
                    // 386 浅色/危险胶囊液态玻璃，危险档叠红
                    Modifier.glassSurface(
                        RoundedCornerShape(50),
                        elevation = 1.dp, dense = true,
                    ).background(
                        if (danger) {
                            MaterialTheme.colorScheme.error.copy(
                                alpha = if (glassDark()) 0.22f else 0.12f,
                            )
                        } else {
                            Color.Transparent
                        },
                    )
                },
            )
            .clickable { onClick() }
            .padding(horizontal = 16.dp, vertical = 9.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            color = when {
                danger -> MaterialTheme.colorScheme.error
                dark -> MaterialTheme.colorScheme.background
                else -> MaterialTheme.colorScheme.onSurface
            },
        )
    }
}

/**
 * 我的：模块登录区、资源模块管理入口、播放/外观/储存/我的系统（代理/备份/诊断）设置。
 * 设置变更经 onSettingsChange 回传整份 UiSettings，数据层负责落盘。
 */
@Composable
fun MineScreen(
    settings: UiSettings,
    modules: List<UiModuleItem>,
    onSettingsChange: (UiSettings) -> Unit = {},
    onOpenResources: () -> Unit = {},
    onModuleLogin: (UiModuleItem) -> Unit = {},
    /** 369 多账号槽位登录/退出（module, accountId, name）。 */
    onModuleAccountLogin: (UiModuleItem, String, String) -> Unit =
        { m, _, _ -> onModuleLogin(m) },
    onSyncHistory: (UiModuleItem) -> Unit = {},
    onLvguoSyncNow: () -> Unit = {},
    onRefreshAccount: () -> Unit = {},
    onRefreshSync: () -> Unit = {},
    onDiagnostics: () -> Unit = {},
    diaryUploadStatusText: String? = null,
    diaryBusy: Boolean = false,
    onDiaryManualUpload: () -> Unit = {},
    onOpenHistory: () -> Unit = {},
    storage: StorageBreakdown? = null,
    onRefreshStorage: () -> Unit = {},
    onClearCache: () -> Unit = {},
    onDeleteAllData: () -> Unit = {},
    // 357 我的页关注/粉丝列表与取消关注（源提供功能）
    onRelationAction: (
        UiModuleItem, String, String, (String) -> Unit,
    ) -> Unit = { _, _, _, cb -> cb("") },
    // 382 我的设备只认绿果账号登录设备（用户定规）
    devices: List<com.lvguo.video.data.DeviceInfo> = emptyList(),
    devicesLoading: Boolean = false,
    devicesError: String = "",
    lvguoAccount: String = "",
    onLoadDevices: () -> Unit = {},
    // 386 下载入口挪进第一张绿果账号卡（手机），
    // 点进下载列表；TV 底栏/顶栏下载位不变
    downloadsActiveCount: Int = 0,
    downloadsDoneCount: Int = 0,
    onOpenDownloads: () -> Unit = {},
    /** 每模块首页形态 moduleId->feed/grid（iOS「首页呈现」
     *  绑当前源值；无显式值时 ncat 默认网格、其余推荐流）。 */
    moduleHomeModes: Map<String, String> = emptyMap(),
    /** 首页形态变更走数据层 setModuleHomeMode（放冷门/
     *  取消 feed 任务/forcedGrid 守门），不经整包设置。 */
    onSetModuleHomeMode: (String, String) -> Unit = { _, _ -> },
) {
    val isTv = LocalIsTv.current
    // 真 TV 设备判定（不受界面模式手动档影响）：界面模式
    // 选项据此收 phone/pad，防选回手机档侧栏消失找不到路
    val isTvDevice = rememberIsTv()
    // 330 进「我的」补刷账号资料（头像/昵称缺失时重试）
    LaunchedEffect(Unit) { onRefreshAccount() }
    var showDeleteAll by remember { mutableStateOf(false) }
    var showTerms by remember { mutableStateOf(false) }
    var showFeedback by remember { mutableStateOf(false) }
    var feedbackDraft by remember { mutableStateOf("") }
    if (showFeedback) {
        GlassAlertDialog(
            onDismissRequest = { showFeedback = false },
            title = { Text("意见反馈") },
            text = {
                OutlinedTextField(
                    feedbackDraft, { feedbackDraft = it },
                    placeholder = { Text("写下你的意见，提交后随日记自动上传") },
                    shape = RoundedCornerShape(18.dp),
                    colors = glassFieldColors(),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    // 空内容点提交不关弹窗假装已提交
                    if (feedbackDraft.isBlank()) return@TextButton
                    if (feedbackDraft.isNotBlank()) {
                        com.lvguo.video.data.DiaryStore.add(
                            "意见反馈：" + feedbackDraft.trim(),
                        )
                        // 意见反馈真上报：写进日记后立即手动
                        // 上报一轮，不等自动上报开关/下次失败
                        onDiaryManualUpload()
                    }
                    feedbackDraft = ""
                    showFeedback = false
                }) { Text("提交") }
            },
            dismissButton = {
                TextButton(onClick = { showFeedback = false }) {
                    Text("取消")
                }
            },
        )
    }
    if (showTerms) {
        GlassAlertDialog(
            onDismissRequest = { showTerms = false },
            title = { Text("使用条款") },
            text = {
                Text(
                    "本项目是开源软件，仅供个人学习与技术研究，不收费，" +
                        "不提供任何付费服务。本项目与各站源的运营方无任何关联。" +
                        "应用本身不存储、不上传、不分发任何影视内容，所有内容" +
                        "均来自第三方站点。下载内容请于 24 小时内删除。" +
                        "观看记录和下载等数据只保存在本设备。",
                )
            },
            confirmButton = {
                TextButton(onClick = { showTerms = false }) { Text("知道了") }
            },
        )
    }
    var proxyEditTarget by remember { mutableStateOf<String?>(null) }
    var proxyDraft by remember { mutableStateOf("") }
    if (showDeleteAll) {
        GlassAlertDialog(
            onDismissRequest = { showDeleteAll = false },
            title = { Text("删除全部数据？") },
            text = {
                Text(
                    "将删除所有用户、观看记录、设置、已安装模块、" +
                        "缓存和已下载的视频，无法恢复。",
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteAll = false
                    onDeleteAllData()
                }) { Text("删除", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteAll = false }) {
                    Text("取消")
                }
            },
        )
    }
    proxyEditTarget?.let { target ->
        GlassAlertDialog(
            onDismissRequest = { proxyEditTarget = null },
            title = {
                Text(
                    if (target.isEmpty()) {
                        "代理地址"
                    } else {
                        val name = modules.firstOrNull { it.id == target }
                            ?.name ?: target
                        "$name · 代理地址"
                    },
                )
            },
            text = {
                Column {
                    OutlinedTextField(
                        proxyDraft, { proxyDraft = it },
                        placeholder = { Text("http://127.0.0.1:7890") },
                        singleLine = true,
                        shape = RoundedCornerShape(18.dp),
                        colors = glassFieldColors(),
                    )
                    val proxyInvalid = proxyDraft.isNotBlank() &&
                        com.lvguo.video.data.ProxySettings
                            .parseProxy(proxyDraft) == null
                    Text(
                        when {
                            proxyInvalid ->
                                "地址格式无效，改对后才能保存"
                            proxyDraft.isBlank() ->
                                "支持 HTTP、HTTPS、SOCKS5；留空保存将清除代理地址" +
                                    if (target.isEmpty()) {
                                        "，连接方式改为自动"
                                    } else {
                                        "，该站源改为跟随全局"
                                    }
                            else -> "支持 HTTP、HTTPS、SOCKS5"
                        },
                        fontSize = 13.sp,
                        color = if (proxyInvalid) {
                            MaterialTheme.colorScheme.error
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        },
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val url = proxyDraft.trim()
                    // 格式无效不保存不关窗（旧版存下无效地址
                    // 再在关于页报格式无效按直连，等于假设置）
                    if (url.isNotEmpty() &&
                        com.lvguo.video.data.ProxySettings
                            .parseProxy(url) == null
                    ) {
                        return@TextButton
                    }
                    // 留空保存=清除（同 iOS）：全局改自动、
                    // 站源改跟随全局；旧版留空点保存静默无事
                    onSettingsChange(
                        when {
                            url.isEmpty() && target.isEmpty() ->
                                settings.copy(
                                    proxyMode = "auto", proxyUrl = "",
                                    proxyEnabled = false,
                                    proxyAddress = "",
                                )
                            url.isEmpty() -> settings.copy(
                                sourceProxyModes =
                                    settings.sourceProxyModes - target,
                                sourceProxyUrls =
                                    settings.sourceProxyUrls - target,
                            )
                            target.isEmpty() -> settings.copy(
                                proxyMode = "manual", proxyUrl = url,
                                proxyEnabled = true,
                                proxyAddress = url,
                            )
                            else -> settings.copy(
                                sourceProxyModes =
                                    settings.sourceProxyModes +
                                        (target to "manual"),
                                sourceProxyUrls =
                                    settings.sourceProxyUrls +
                                        (target to url),
                            )
                        },
                    )
                    proxyEditTarget = null
                }) { Text("保存") }
            },
            dismissButton = {
                TextButton(onClick = { proxyEditTarget = null }) {
                    Text("取消")
                }
            },
        )
    }
    var showDanmakuSettings by remember { mutableStateOf(false) }
    // 357 我的页关注/粉丝列表（源 followingList/followerList）
    var relationKind by remember { mutableStateOf<String?>(null) }
    var relationItems by remember {
        mutableStateOf<List<org.json.JSONObject>>(emptyList())
    }
    var relationLoading by remember { mutableStateOf(false) }
    var relationError by remember { mutableStateOf("") }
    var relationCursor by remember {
        mutableStateOf<org.json.JSONObject?>(null)
    }
    var relationHasMore by remember { mutableStateOf(false) }
    // 取消关注移除行后焦点交邻行取消钮（无邻行交
    // 加载更多/关闭）；目标获焦即消费清，不回收抢焦
    var relationFocusTarget by remember {
        mutableStateOf<String?>(null)
    }
    var relationFocusTick by remember { mutableStateOf(0) }
    fun loadRelation(
        module: UiModuleItem, kind: String, more: Boolean,
    ) {
        if (relationLoading) return
        relationLoading = true
        if (!more) {
            relationItems = emptyList()
            relationError = ""
            relationCursor = null
            relationHasMore = false
        }
        val extra = org.json.JSONObject()
        if (more) relationCursor?.let { extra.put("cursor", it) }
        onRelationAction(
            module,
            if (kind == "following") "followingList"
            else "followerList",
            extra.toString(),
        ) { text ->
            relationLoading = false
            runCatching {
                val obj = org.json.JSONObject(text)
                val arr = obj.optJSONArray("items")
                    ?: obj.optJSONArray("users")
                val list = mutableListOf<org.json.JSONObject>()
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        arr.optJSONObject(i)?.let { list.add(it) }
                    }
                }
                relationItems = if (more) {
                    relationItems + list
                } else {
                    list
                }
                relationCursor = obj.optJSONObject("cursor")
                    ?: obj.optJSONObject("nextCursor")
                relationHasMore = obj.optBoolean("hasMore")
                if (relationItems.isEmpty()) {
                    relationError = obj.optString("message")
                        .ifEmpty {
                            if (kind == "following") "暂无关注"
                            else "暂无粉丝"
                        }
                }
            }.onFailure { relationError = "列表加载失败" }
        }
    }
    relationKind?.let { kind ->
        val module = modules.firstOrNull { it.isCurrent }
        GlassAlertDialog(
            onDismissRequest = { relationKind = null },
            title = {
                Text(if (kind == "following") "关注" else "粉丝")
            },
            text = {
                Column {
                    if (relationLoading && relationItems.isEmpty()) {
                        Box(
                            Modifier.fillMaxWidth().padding(24.dp),
                            Alignment.Center,
                        ) { CircularProgressIndicator() }
                    } else if (relationItems.isEmpty()) {
                        Text(
                            relationError.ifEmpty { "暂无数据" },
                            fontSize = 14.sp,
                        )
                    }
                    LazyColumn(
                        Modifier.heightIn(max = 420.dp),
                        verticalArrangement =
                            Arrangement.spacedBy(12.dp),
                    ) {
                        items(
                            relationItems.size,
                            key = { index ->
                                relationItems[index]
                                    .optString("id")
                                    .ifEmpty { index.toString() } +
                                    "-" + index
                            },
                        ) { index ->
                            val user = relationItems[index]
                            val following = user.optBoolean(
                                "followingAuthor",
                                user.optBoolean("following"),
                            )
                            // 行稳定 key：焦点交接目标匹配用
                            // （LazyColumn key 带 index 会漂移）
                            val keyOf: (org.json.JSONObject) -> String =
                                { u ->
                                    listOf(
                                        u.optString("id"),
                                        u.optString("authorSecUid"),
                                        u.optString("secUid"),
                                        u.optString("uid"),
                                    ).firstOrNull { it.isNotBlank() }
                                        ?: u.optString("nickname")
                                }
                            val userKey = keyOf(user)
                            Row(
                                verticalAlignment =
                                    Alignment.CenterVertically,
                                horizontalArrangement =
                                    Arrangement.spacedBy(10.dp),
                            ) {
                                Box(
                                    Modifier.size(42.dp)
                                        .clip(CircleShape),
                                ) {
                                    CoverImage(
                                        user.optString("avatar")
                                            .ifEmpty {
                                                user.optString(
                                                    "avatarUrl",
                                                )
                                            },
                                        user.optString("nickname"),
                                        Modifier.fillMaxSize(),
                                        // 42dp 关注/粉丝头像
                                        maxPixelSize = 128,
                                    )
                                }
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        user.optString("nickname")
                                            .ifEmpty {
                                                user.optString("name")
                                            }
                                            .ifEmpty { "抖音用户" },
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow =
                                            TextOverflow.Ellipsis,
                                    )
                                    val bio = user.optString("bio")
                                        .ifEmpty {
                                            user.optString("signature")
                                        }
                                    if (bio.isNotBlank()) {
                                        Text(
                                            bio, fontSize = 12.sp,
                                            maxLines = 1,
                                            overflow =
                                                TextOverflow.Ellipsis,
                                            color = MaterialTheme
                                                .colorScheme
                                                .onSurfaceVariant,
                                        )
                                    }
                                }
                                if (following && module != null) {
                                    AccountCapsule(
                                        "取消关注", dark = false,
                                        danger = true,
                                        modifier = if (
                                            userKey ==
                                            relationFocusTarget
                                        ) {
                                            Modifier.onFocusChanged {
                                                if (it.hasFocus) {
                                                    relationFocusTarget =
                                                        null
                                                }
                                            }.tvInitialFocus(
                                                relationFocusTick,
                                            )
                                        } else {
                                            Modifier
                                        },
                                    ) {
                                        val payload =
                                            org.json.JSONObject()
                                                .put(
                                                    "authorSecUid",
                                                    user.optString(
                                                        "authorSecUid",
                                                    ).ifEmpty {
                                                        user.optString(
                                                            "secUid",
                                                        )
                                                    },
                                                )
                                                .put(
                                                    "authorUid",
                                                    user.optString(
                                                        "authorUid",
                                                    ).ifEmpty {
                                                        user.optString(
                                                            "uid",
                                                        )
                                                    },
                                                )
                                                .put("follow", false)
                                        // 移除前先定邻行（跳过无
                                        // 取消钮的行）：下邻优先、
                                        // 上邻次之，都没有交加载
                                        // 更多/关闭，不丢焦
                                        fun hasCapsule(
                                            u: org.json.JSONObject,
                                        ): Boolean = u.optBoolean(
                                            "followingAuthor",
                                            u.optBoolean("following"),
                                        )
                                        val neighbor =
                                            relationItems
                                                .drop(index + 1)
                                                .firstOrNull {
                                                    hasCapsule(it)
                                                } ?: relationItems
                                                .take(index)
                                                .lastOrNull {
                                                    hasCapsule(it)
                                                }
                                        relationFocusTarget =
                                            neighbor?.let { keyOf(it) }
                                                ?: if (relationHasMore) {
                                                    "__loadMore__"
                                                } else {
                                                    "__close__"
                                                }
                                        relationFocusTick++
                                        // 乐观移除，源失败提示文案
                                        relationItems =
                                            relationItems - user
                                        onRelationAction(
                                            module, "unfollowAuthor",
                                            payload.toString(),
                                        ) {}
                                    }
                                }
                            }
                        }
                        if (relationHasMore && module != null) {
                            item {
                                TextButton(
                                    modifier = Modifier
                                        .tvFocusHighlight(
                                            RoundedCornerShape(50),
                                        )
                                        .then(
                                            if (relationFocusTarget ==
                                                "__loadMore__"
                                            ) {
                                                Modifier
                                                    .onFocusChanged {
                                                        if (it.hasFocus) {
                                                            relationFocusTarget =
                                                                null
                                                        }
                                                    }
                                                    .tvInitialFocus(
                                                        relationFocusTick,
                                                    )
                                            } else {
                                                Modifier
                                            },
                                        ),
                                    // TV 加载中不禁用被聚焦钮
                                    // （禁用即丢焦）；loadRelation
                                    // 自带 loading 守卫防重入。
                                    // 手机保持禁用口径
                                    enabled = !relationLoading || isTv,
                                    onClick = {
                                        loadRelation(
                                            module, kind, true,
                                        )
                                    },
                                ) {
                                    Text(
                                        if (relationLoading) {
                                            "加载中…"
                                        } else {
                                            "加载更多"
                                        },
                                    )
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = { relationKind = null },
                    modifier = if (
                        relationFocusTarget == "__close__"
                    ) {
                        Modifier.onFocusChanged {
                            if (it.hasFocus) {
                                relationFocusTarget = null
                            }
                        }.tvInitialFocus(relationFocusTick)
                    } else {
                        Modifier
                    },
                ) {
                    Text("关闭")
                }
            },
        )
    }
    // 我的页大卡手风琴：一次展开一张，null = 全部收起（截图态）
    var expandedSection by remember { mutableStateOf<String?>(null) }
    // 下载目录三档（5.12）+ 检查更新（9.10）自包含状态：
    // 经 DownloadDirSettings / UpdateChecker 直达数据层，
    // 不经 AppState 中转；结果文案就地展示
    val mineContext = LocalContext.current
    val mineScope = rememberCoroutineScope()
    var dirTick by remember { mutableStateOf(0) }
    var dirStatus by remember { mutableStateOf("") }
    var dirBusy by remember { mutableStateOf(false) }
    fun switchDir(mode: DownloadDirMode, uri: android.net.Uri? = null) {
        if (dirBusy) return
        dirBusy = true
        dirStatus = "正在迁移下载文件…"
        mineScope.launch {
            val message = withContext(Dispatchers.IO) {
                DownloadDirSettings.switchTo(mineContext, mode, uri)
            }
            dirBusy = false
            dirStatus = message
            dirTick++
            onRefreshStorage()
        }
    }
    val dirPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocumentTree(),
    ) { uri ->
        if (uri != null) switchDir(DownloadDirMode.CUSTOM, uri)
    }
    // 自动更新共享流程（检查→自动下载→立即安装），
    // 与启动/诊断共用 ui/UpdateFlow；手动检查忽略
    // ignoredVersion，点下即查、查到即下
    val updateFlow = rememberUpdateFlow()
    var autoUpdate by remember {
        mutableStateOf(UpdateChecker.checkEnabled(mineContext))
    }
    UpdateFlowDialog(updateFlow)
    // TV 设置双栏：左类别栏聚焦即选中，右栏展开对应卡
    // 并滚动定位；手机保持单栏原样。类别与卡片一一对应
    // （账号=绿果账号卡+源账号，诊断=我的系统卡，资源
    // 为动作项点按进资源页、聚焦不触发）
    val mineScrollState = rememberScrollState()
    var tvMineCategory by remember { mutableStateOf("账号") }
    val tvCardOffsets = remember { mutableMapOf<String, Int>() }
    var tvScrollJob by remember { mutableStateOf<Job?>(null) }
    fun selectTvCategory(category: String) {
        tvMineCategory = category
        expandedSection = when (category) {
            "账号" -> "绿果账号"
            "诊断" -> "我的系统"
            // 10120 共用：左栏聚焦只滚动定位右栏卡，
            // 不展开弹窗——穿越左栏去外观/播放时不被
            // 弹窗拦截（同资源项口径）；确认键才打开
            // 勾选页（见左栏 clickable 共用分支）
            "共用" -> null
            else -> category
        }
        val target = if (category == "账号") {
            0
        } else {
            tvCardOffsets[category] ?: return
        }
        tvScrollJob?.cancel()
        tvScrollJob = mineScope.launch {
            mineScrollState.animateScrollTo(target)
        }
    }
    fun tvCardOffsetModifier(category: String): Modifier =
        if (isTv) {
            Modifier.onGloballyPositioned {
                tvCardOffsets[category] =
                    it.positionInParent().y.toInt() +
                        mineScrollState.value
            }
        } else {
            Modifier
        }
    // TV 限宽居中不拉满；顶部视口留边，滚动行不贴顶栏被切
    Box(
        Modifier.fillMaxSize().then(
            // 498 我的页 iOS 分组底：浅色 systemGroupedBackground、
            // 深色纯黑，白卡才立得住；TV 背景不变
            if (isTv) Modifier else Modifier.background(
                if (glassDark()) Color.Black else Color(0xFFF2F2F7),
            ),
        ),
        contentAlignment = Alignment.TopCenter,
    ) {
    Row(Modifier.fillMaxSize()) {
    if (isTv) {
        Column(
            Modifier.width(196.dp).fillMaxHeight()
                .padding(start = 24.dp, top = 18.dp, end = 4.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                "设置", fontSize = 20.sp,
                fontWeight = FontWeight.Bold,
                color = tvTitleColor(),
                modifier = Modifier.padding(
                    start = 14.dp, bottom = 8.dp,
                ),
            )
            listOf(
                "账号", "资源", "共用", "外观", "播放",
                "存储", "诊断",
            ).forEach { category ->
                val selected = category == tvMineCategory
                Box(
                    Modifier.fillMaxWidth().height(52.dp)
                        .tvFocusHighlight(RoundedCornerShape(14.dp))
                        .background(
                            if (selected) {
                                MaterialTheme.colorScheme.onSurface
                                    .copy(alpha = 0.14f)
                            } else {
                                Color.Transparent
                            },
                            RoundedCornerShape(14.dp),
                        )
                        .onFocusChanged {
                            if (it.isFocused &&
                                category != "资源"
                            ) {
                                selectTvCategory(category)
                            }
                        }
                        .semantics {
                            role = Role.Button
                            contentDescription = category
                            this.selected = selected
                        }
                        .clickable {
                            if (category == "资源") {
                                onOpenResources()
                            } else if (category == "共用") {
                                // 10120 确认打开共用勾选页；
                                // 页内整行开关遥控确认切换
                                selectTvCategory(category)
                                expandedSection = "共用历史"
                            } else {
                                selectTvCategory(category)
                            }
                        }
                        .padding(horizontal = 14.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    Text(
                        category, fontSize = 16.sp,
                        fontWeight = if (selected) {
                            FontWeight.SemiBold
                        } else {
                            FontWeight.Normal
                        },
                        color = tvTitleColor(),
                    )
                }
            }
        }
    }
    Column(
        Modifier.weight(1f)
            .widthIn(max = if (isTv) 900.dp else 10000.dp)
            .fillMaxWidth()
            .padding(
                top = if (isTv) 14.dp else 0.dp,
                bottom = if (isTv) 8.dp else 0.dp,
            )
            .verticalScroll(mineScrollState),
    ) {
        // 360 顶部紧凑：不再留54dp标题行，账号卡直接顶上
        if (!isTv) {
            // iOS inline 标题「我的」17 半粗居中
            Box(Modifier.fillMaxWidth().height(44.dp), Alignment.Center) {
                Text("我的", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        Spacer(Modifier.height(if (isTv) 4.dp else 10.dp))
        // TV 我的页登录分区：绿果自有账号在上管三端
        // 同步（优先级最高），源账号在下只管当前源
        // 内登录/同步，最终汇入绿果账号。手机布局不变。
        run {
            Text(
                "绿果账号 · 管同步",
                fontSize = if (isTv) 13.sp else 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(
                    horizontal = 28.dp,
                    vertical = if (isTv) 2.dp else 5.dp,
                ),
            )
        }
        // 绿果自有同步（TV 先行骨架）：三端同账号同步
        // 所有源历史/收藏/进度，不走各源官方登录。
        // 契约由安卓线牵头，未定版前只摆入口与配对
        // 方式，如实报准备中，不假配对/假同步
        // 385 布局（用户截图定版）：第一张绿果账号卡用
        // 红果昵称和头像；源登录显示块挪进绿果账号详情
        // 展开区，我的页不再重复摆源账号大卡（TV 保持原
        // 布局单独迭代）。控件一个不少：源同步/登录/退出、
        // 关注粉丝、多账号槽位都在详情区源账号分区里。
        val currentModule = modules.firstOrNull { it.isCurrent }
        val sourceAccountCard: @Composable () -> Unit = {
        Column(
            Modifier.fillMaxWidth()
                .padding(
                    horizontal = if (isTv) 24.dp else 16.dp,
                    vertical = 2.dp,
                )
                .then(
                    if (isTv) {
                        Modifier.clip(RoundedCornerShape(28.dp))
                            .background(iosCardColor()).border(
                                1.dp,
                                MaterialTheme.colorScheme.onSurface
                                    .copy(alpha = 0.05f),
                                RoundedCornerShape(28.dp),
                            )
                    } else {
                        // 386 源账号块液态玻璃
                        Modifier.glassSurface(
                            RoundedCornerShape(28.dp),
                            elevation = 3.dp, dense = true,
                        )
                    },
                )
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // TV 账号卡头可聚焦：无登录能力的源（如网飞猫）
            // 卡内没有按钮，整卡不可聚焦时遥控焦点从资源
            // 往上直接跳过这张卡到导航栏，用户报「资源
            // 上方网飞猫焦点不到」。卡头整行做焦点目标
            // （放大+粗框+光晕），确认：未登录的账号源进
            // 登录，其余进资源页切源/管理。手机不挂
            // clickable/highlight，触摸表现不变。
            Row(
                Modifier.fillMaxWidth()
                    .then(
                        if (isTv) {
                            Modifier.tvFocusHighlight(
                                RoundedCornerShape(16.dp),
                                // 整宽行放大 1.02 防横向溢出被裁
                                focusedScale = 1.02f,
                            ).clickable {
                                val m = currentModule
                                if (m != null && m.hasLogin &&
                                    !m.accountLoggedIn
                                ) {
                                    onModuleLogin(m)
                                } else {
                                    onOpenResources()
                                }
                            }.padding(
                                horizontal = 8.dp, vertical = 6.dp,
                            )
                        } else {
                            Modifier
                        },
                    ),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                // 头像只显绿果自定义新头像，源头像一律
                // 不显（定规）；源账号卡只摆通用人像图标
                run {
                    Box(
                        Modifier.size(48.dp).then(
                            if (isTv) {
                                Modifier.clip(CircleShape).background(
                                    MaterialTheme.colorScheme
                                        .surfaceVariant,
                                )
                            } else {
                                Modifier.glassSurface(
                                    CircleShape,
                                    elevation = 1.dp, dense = true,
                                )
                            },
                        ),
                        contentAlignment = Alignment.Center,
                    ) {
                        LvIconView(
                            LvIcon.PERSON, size = 24.dp,
                            tint = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                }
                Spacer(Modifier.width(12.dp))
                Column(
                    Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        when {
                            currentModule == null -> "绿果视频"
                            currentModule.accountName.isNotBlank() ->
                                currentModule.accountName
                            currentModule.accountLoggedIn -> "已登录"
                            currentModule.hasLogin -> "未登录"
                            else -> currentModule.name
                        },
                        fontSize = 19.sp,
                        fontWeight = FontWeight.Bold, maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        when {
                            currentModule == null -> "尚未选择源"
                            !currentModule.hasLogin ->
                                "当前源 · ${currentModule.name}"
                            currentModule.loginStateText
                                .startsWith("状态查询失败") ->
                                "当前源 · ${currentModule.name} · " +
                                    currentModule.loginStateText
                            currentModule.loginStateText.isBlank() ->
                                "当前源 · ${currentModule.name} · 检测中…"
                            else ->
                                "当前源 · ${currentModule.name}"
                        },
                        fontSize = 13.sp, maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            // 357 我的页最上面关注/粉丝数量，可点进列表
            if (currentModule != null &&
                currentModule.hasShortVideo
            ) {
                LaunchedEffect(
                    currentModule.id,
                    currentModule.accountLoggedIn,
                ) {
                    // 363 同步 iOS133：已登录且任一数
                    // 缺失/为 0 才补拉（force/manual 在
                    // 数据层），已有真值不频繁打官方防互踢
                    if (currentModule.accountLoggedIn &&
                        (currentModule.followingCount <= 0 ||
                            currentModule.followerCount <= 0)
                    ) {
                        onRelationAction(
                            currentModule, "myProfile", "{}",
                        ) {}
                    }
                }
                fun fmtCount(n: Long): String = when {
                    n < 0 -> "—"
                    n >= 100_000_000 ->
                        String.format("%.1f亿", n / 100_000_000.0)
                    n >= 10_000 ->
                        String.format("%.1f万", n / 10_000.0)
                    else -> n.toString()
                }
                Row(
                    horizontalArrangement =
                        Arrangement.spacedBy(36.dp),
                ) {
                    Column(
                        Modifier
                            .tvFocusHighlight(RoundedCornerShape(12.dp))
                            .clickable {
                            relationKind = "following"
                            loadRelation(
                                currentModule, "following", false,
                            )
                        }.padding(vertical = 2.dp),
                    ) {
                        Text(
                            fmtCount(currentModule.followingCount),
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        Text(
                            "关注", fontSize = 12.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                    Column(
                        Modifier
                            .tvFocusHighlight(RoundedCornerShape(12.dp))
                            .clickable {
                            relationKind = "followers"
                            loadRelation(
                                currentModule, "followers", false,
                            )
                        }.padding(vertical = 2.dp),
                    ) {
                        Text(
                            fmtCount(currentModule.followerCount),
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        Text(
                            "粉丝", fontSize = 12.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                }
            }
            if (currentModule != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        currentModule.name,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    // 440 单账号行 VIP 标签（已认会员
                    // 才显，未知/非会员不猜不摆）
                    if (currentModule.vipLabel.isNotEmpty()) {
                        Text(
                            currentModule.vipLabel,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme
                                .primary,
                            maxLines = 1,
                        )
                        Spacer(Modifier.width(8.dp))
                    }
                    // 328 只有红果/抖音等账号源显示登录+同步，
                    // 其他源隐藏。
                    if (currentModule.hasLogin) {
                        AccountCapsule("刷新同步", dark = false) {
                            onRefreshSync()
                        }
                        Spacer(Modifier.width(8.dp))
                        AccountCapsule("同步历史", dark = false) {
                            onSyncHistory(currentModule)
                        }
                        Spacer(Modifier.width(8.dp))
                        // 账号块单钮：已登录只显示浅红
                        // 「退出登录」，未登录只显示黑色
                        // 「登录」，两者不同时出现。
                        if (currentModule.accountLoggedIn) {
                            AccountCapsule(
                                "退出源账号", dark = false,
                                danger = true,
                            ) {
                                onModuleLogin(currentModule)
                            }
                            Spacer(Modifier.width(8.dp))
                        }
                        if (!currentModule.accountLoggedIn) {
                            AccountCapsule("源登录", dark = true) {
                                onModuleLogin(currentModule)
                            }
                        }
                    }
                }
            }
        }
        }
        // 头像更换 tick 上提到卡外：外层卡头像与展开区
        // 头像共用，换图后两处一起刷新（旧版外层 remember
        // 只认账号名，换图后卡面仍是旧头像）
        var accountAvatarTick by remember { mutableStateOf(0) }
        MineEntryCard(
            kind = "sync",
            // 511 标题固定绿果账号，账号名进副标题
            title = "绿果账号",
            subtitle = if (lvguoAccount.isBlank()) {
                "未登录 · 本机记录"
            } else {
                "$lvguoAccount · 三端同步"
            },
            // 头像只显绿果自定义新头像，永不回落源头像
            avatarUrl = "",
            avatarBitmap = remember(lvguoAccount, accountAvatarTick) {
                com.lvguo.video.data.LvguoSyncClient(mineContext)
                    .avatarBitmap()
            },
            expanded = expandedSection == "绿果账号",
            onToggle = {
                expandedSection =
                    if (expandedSection == "绿果账号") {
                        null
                    } else {
                        "绿果账号"
                    }
            },
            initialFocus = isTv,
            footer = if (isTv) null else {
                {
                    // 386 下载入口在账号登录框里：点进
                    // 下载列表，不塞进账号详情
                    // 387 改分隔行，不再嵌套一张卡
                    // 双层边框（用户截图反馈奇怪）
                    Box(
                        Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp)
                            .height(1.dp)
                            .background(
                                MaterialTheme.colorScheme.onSurface
                                    .copy(
                                        alpha = if (glassDark()) {
                                            0.14f
                                        } else {
                                            0.09f
                                        },
                                    ),
                            ),
                    )
                    Row(
                        Modifier.fillMaxWidth()
                            .clickable { onOpenDownloads() }
                            .padding(
                                horizontal = 18.dp, vertical = 11.dp,
                            ),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        LvIconView(
                            LvIcon.DOWNLOAD, size = 20.dp,
                            tint = MaterialTheme.colorScheme.onSurface,
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            "我的下载", fontSize = 15.5.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            when {
                                downloadsActiveCount > 0 ->
                                    "下载中 $downloadsActiveCount" +
                                        " · 已下载 $downloadsDoneCount"
                                downloadsDoneCount > 0 ->
                                    "已下载 $downloadsDoneCount"
                                else -> "暂无下载"
                            },
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier.weight(1f),
                        )
                        LvIconView(
                            LvIcon.CHEVRON_RIGHT, size = 15.dp,
                            tint = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                }
            },
        ) {
            val syncClient = remember(mineContext) {
                com.lvguo.video.data.LvguoSyncClient(mineContext)
            }
            var syncTick by remember { mutableStateOf(0) }
            var syncNotice by remember { mutableStateOf<String?>(null) }
            val avatarPicker = rememberLauncherForActivityResult(
                ActivityResultContracts.GetContent(),
            ) { uri ->
                if (uri != null) {
                    val ok = syncClient.setAvatarFromUri(uri)
                    syncNotice = if (ok) {
                        accountAvatarTick++; "头像已更换"
                    } else {
                        "头像保存失败，请换一张图片"
                    }
                }
            }
            var syncBusy by remember { mutableStateOf(false) }
            // 「同步中…」是瞬时提示，无完成回调时 3 秒
            // 后自动收起，不永久挂在账号卡底部像卡死
            LaunchedEffect(syncNotice) {
                if (syncNotice == "同步中…") {
                    kotlinx.coroutines.delay(3_000)
                    if (syncNotice == "同步中…") {
                        syncNotice = null
                    }
                }
            }
            var pairCode by remember { mutableStateOf("") }
            var userDraft by remember { mutableStateOf("") }
            var passDraft by remember { mutableStateOf("") }
            var inviteDraft by remember { mutableStateOf("") }
            var phoneDraft by remember { mutableStateOf("") }
            var confirmUnbind by remember { mutableStateOf(false) }
            val loggedIn = remember(syncTick) { syncClient.isLoggedIn }
            val accountName = remember(syncTick) { syncClient.username }
            fun afterAuth(result: Result<*>, okText: String) {
                syncBusy = false
                syncNotice = result.fold(
                    { okText },
                    { it.message ?: "操作失败，稍后重试" },
                )
                if (result.isSuccess) {
                    // 登录/注册/对齐成功即清密码与邀请码
                    // 草稿，不留在输入框里；头像 tick 同步
                    //  bump，换号/同号重登外层卡不显旧头像
                    passDraft = ""
                    inviteDraft = ""
                    accountAvatarTick++
                    syncTick++
                    onLvguoSyncNow()
                }
            }
            // 511 账号区照 iOS 一张白卡五段：头卡/密钥
            // 对齐（未对齐才显）/跨设备同步/手机号/我的
            // 设备/退出，行 grouped+分隔线，不再各自成卡
            var confirmLogout by remember { mutableStateOf(false) }
            // 手机号预填已绑号码，换绑改号即可
            LaunchedEffect(syncTick) {
                phoneDraft = syncClient.phone
            }
            AboutCard {
                if (!isTv) {
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        val customAvatar = remember(
                            syncTick, accountAvatarTick,
                        ) { syncClient.avatarBitmap() }
                        if (customAvatar != null) {
                            Image(
                                bitmap = customAvatar.asImageBitmap(),
                                contentDescription = "绿果账号头像",
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.size(52.dp)
                                    .clip(CircleShape),
                            )
                        } else {
                            MineEntryIcon("sync", sizeDp = 52f)
                        }
                        Spacer(Modifier.width(14.dp))
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement =
                                Arrangement.spacedBy(3.dp),
                        ) {
                            Text(
                                if (loggedIn) {
                                    accountName
                                } else {
                                    "绿果账号"
                                },
                                fontSize = 18.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                if (loggedIn) {
                                    val phonePart =
                                        if (syncClient.phone
                                                .length >= 7
                                        ) {
                                            syncClient.phone.take(3) +
                                                "****" +
                                                syncClient.phone
                                                    .takeLast(4) +
                                                " · "
                                        } else {
                                            ""
                                        }
                                    val last = syncClient.lastSyncAt
                                    phonePart + if (last > 0) {
                                        "上次同步 " +
                                            java.text.SimpleDateFormat(
                                                "yyyy-MM-dd HH:mm",
                                                java.util.Locale.CHINA,
                                            ).format(
                                                java.util.Date(last),
                                            )
                                    } else {
                                        "尚未同步"
                                    }
                                } else {
                                    "未登录 · 本机记录"
                                },
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                        if (loggedIn) {
                            TextButton(onClick = {
                                avatarPicker.launch("image/*")
                            }) {
                                Text(
                                    "更换头像",
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                )
                            }
                        }
                    }
                }
                if (!loggedIn) {
                    AboutDivider()
                    ValueRow(
                        "配对登录（推荐）",
                        if (pairCode.isEmpty()) {
                            "电视出配对码，手机绿果登录后输入确认"
                        } else {
                            "配对码 $pairCode，5 分钟内在手机绿果输入"
                        },
                        grouped = true,
                    ) {
                        if (!syncBusy) {
                            syncBusy = true
                            syncNotice = "正在生成配对码…"
                            mineScope.launch {
                                val r = syncClient
                                    .requestPairingCode()
                                // 轮询确认期间保持 busy：旧版
                                // 生成码即放行，可重复点配对/
                                // 并发账密登录，两条轮询竞态
                                // 重复 afterAuth
                                r.fold(
                                    { code ->
                                        pairCode = code
                                        syncNotice =
                                            "配对码 $code，等待手机确认…"
                                        repeat(60) {
                                            kotlinx.coroutines
                                                .delay(5_000)
                                            val poll = syncClient
                                                .pollPairing(code)
                                            if (poll.getOrNull()
                                                == true
                                            ) {
                                                pairCode = ""
                                                afterAuth(
                                                    poll,
                                                    "配对登录成功",
                                                )
                                                return@launch
                                            }
                                        }
                                        syncNotice =
                                            "配对码已过期，请重新生成"
                                        pairCode = ""
                                        syncBusy = false
                                    },
                                    {
                                        syncNotice = it.message
                                            ?: "配对暂不可用"
                                        syncBusy = false
                                    },
                                )
                            }
                        }
                    }
                    AboutDivider()
                    OutlinedTextField(
                        userDraft, { userDraft = it },
                        label = { Text("账号（或手机号）") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                            .padding(
                                horizontal = 16.dp, vertical = 4.dp,
                            ),
                        shape = RoundedCornerShape(18.dp),
                        colors = glassFieldColors(),
                    )
                    OutlinedTextField(
                        passDraft, { passDraft = it },
                        label = { Text("密码") },
                        singleLine = true,
                        visualTransformation =
                            androidx.compose.ui.text.input
                                .PasswordVisualTransformation(),
                        modifier = Modifier.fillMaxWidth()
                            .padding(
                                horizontal = 16.dp, vertical = 4.dp,
                            ),
                        shape = RoundedCornerShape(18.dp),
                        colors = glassFieldColors(),
                    )
                    OutlinedTextField(
                        inviteDraft, { inviteDraft = it },
                        label = { Text("邀请码（注册时填）") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                            .padding(
                                horizontal = 16.dp, vertical = 4.dp,
                            ),
                        shape = RoundedCornerShape(18.dp),
                        colors = glassFieldColors(),
                    )
                    ValueRow(
                        "登录", "已有绿果账号直接登录",
                        grouped = true,
                    ) {
                        when {
                            syncBusy -> Unit
                            userDraft.isBlank() ->
                                syncNotice = "请输入账号（或手机号）"
                            passDraft.isEmpty() ->
                                syncNotice = "请输入密码"
                            else -> {
                                syncBusy = true
                                mineScope.launch {
                                    afterAuth(
                                        syncClient.login(
                                            userDraft, passDraft,
                                        ),
                                        "登录成功，正在同步",
                                    )
                                }
                            }
                        }
                    }
                    AboutDivider()
                    ValueRow(
                        "注册", "新账号需邀请码",
                        grouped = true,
                    ) {
                        when {
                            syncBusy -> Unit
                            userDraft.isBlank() ->
                                syncNotice = "请输入账号（或手机号）"
                            passDraft.isEmpty() ->
                                syncNotice = "请输入密码"
                            inviteDraft.isBlank() ->
                                syncNotice = "注册需要邀请码"
                            else -> {
                                syncBusy = true
                                mineScope.launch {
                                    afterAuth(
                                        syncClient.register(
                                            userDraft, passDraft,
                                            inviteDraft,
                                        ),
                                        "注册成功，正在同步",
                                    )
                                }
                            }
                        }
                    }
                } else {
                    // 密钥对齐只在未对齐时显示（配对登录
                    // 无密码不触信封时才需要，齐了不摆）
                    val keyAligned = remember(syncTick) {
                        syncClient.sessionKeyAligned
                    }
                    if (!keyAligned) {
                        AboutDivider()
                        Text(
                            "密钥对齐",
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier.padding(
                                start = 16.dp, top = 10.dp,
                                bottom = 2.dp,
                            ),
                        )
                        OutlinedTextField(
                            passDraft, { passDraft = it },
                            label = {
                                Text("绿果账号密码（对齐同步密钥）")
                            },
                            singleLine = true,
                            visualTransformation =
                                androidx.compose.ui.text.input
                                    .PasswordVisualTransformation(),
                            modifier = Modifier.fillMaxWidth()
                                .padding(
                                    horizontal = 16.dp,
                                    vertical = 4.dp,
                                ),
                            shape = RoundedCornerShape(18.dp),
                            colors = glassFieldColors(),
                        )
                        ValueRow(
                            "对齐账号同步密钥",
                            "爱优腾等三平台未同步时输入密码点此对齐",
                            grouped = true,
                        ) {
                            if (!syncBusy && passDraft.isEmpty()) {
                                syncNotice = "请输入绿果账号密码"
                            } else if (!syncBusy &&
                                accountName.isNotBlank()
                            ) {
                                syncBusy = true
                                mineScope.launch {
                                    afterAuth(
                                        syncClient.login(
                                            accountName, passDraft,
                                        ),
                                        "密钥已对齐，正在同步免登",
                                    )
                                    passDraft = ""
                                }
                            }
                        }
                    }
                    AboutDivider()
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(
                                horizontal = 16.dp, vertical = 10.dp,
                            ),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text("跨设备同步", fontSize = 16.sp)
                            Text(
                                "本机全部源的历史、收藏、进度与云端合并（新者胜），删除也会同步",
                                fontSize = 12.sp, lineHeight = 16.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                        Spacer(Modifier.width(12.dp))
                        AccountCapsule("立即同步", dark = true) {
                            onLvguoSyncNow()
                            syncNotice = "同步中…"
                        }
                    }
                    AboutDivider()
                    Text(
                        "手机号",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                        modifier = Modifier.padding(
                            start = 16.dp, top = 10.dp,
                            bottom = 2.dp,
                        ),
                    )
                    OutlinedTextField(
                        phoneDraft, { phoneDraft = it },
                        label = {
                            Text(
                                if (syncClient.phone.isEmpty()) {
                                    "手机号（绑定后可用手机号登录）"
                                } else {
                                    "已绑定 " +
                                        syncClient.phone.take(3) +
                                        "****" +
                                        syncClient.phone
                                            .takeLast(4) +
                                        "，改号后点换绑"
                                },
                            )
                        },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                            .padding(
                                horizontal = 16.dp, vertical = 4.dp,
                            ),
                        shape = RoundedCornerShape(18.dp),
                        colors = glassFieldColors(),
                    )
                    Text(
                        "登记式绑定，不发短信；换绑后旧号立即失效",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                        modifier = Modifier.padding(
                            horizontal = 16.dp, vertical = 2.dp,
                        ),
                    )
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(
                                horizontal = 16.dp, vertical = 8.dp,
                            ),
                        horizontalArrangement =
                            Arrangement.spacedBy(10.dp),
                    ) {
                        AccountCapsule(
                            if (syncClient.phone.isEmpty()) {
                                "绑定手机号"
                            } else {
                                "换绑手机号"
                            },
                            dark = true,
                            modifier = Modifier.weight(1f),
                        ) {
                            if (!syncBusy) {
                                when {
                                    phoneDraft.isBlank() ->
                                        syncNotice = "请输入手机号"
                                    phoneDraft.trim() ==
                                        syncClient.phone ->
                                        syncNotice = "手机号未变化"
                                    else -> {
                                        syncBusy = true
                                        mineScope.launch {
                                            val r = syncClient
                                                .bindPhone(phoneDraft)
                                            syncBusy = false
                                            syncNotice = r.fold(
                                                { "手机号已绑定" },
                                                {
                                                    it.message
                                                        ?: "绑定失败，稍后重试"
                                                },
                                            )
                                            if (r.isSuccess) {
                                                syncTick++
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        if (syncClient.phone.isNotEmpty()) {
                            AccountCapsule(
                                "解绑手机号",
                                dark = false,
                                danger = true,
                                modifier = Modifier.weight(1f),
                            ) {
                                if (!syncBusy) {
                                    confirmUnbind = true
                                }
                            }
                        }
                    }
                    if (confirmUnbind) {
                        GlassAlertDialog(
                            onDismissRequest = {
                                confirmUnbind = false
                            },
                            title = { Text("解绑手机号？") },
                            text = {
                                Text(
                                    "解绑后不能再用该手机号登录，用户名登录不受影响。",
                                )
                            },
                            confirmButton = {
                                TextButton(onClick = {
                                    confirmUnbind = false
                                    syncBusy = true
                                    mineScope.launch {
                                        val r = syncClient
                                            .bindPhone("")
                                        syncBusy = false
                                        syncNotice = r.fold(
                                            { "已解绑手机号" },
                                            {
                                                it.message
                                                    ?: "解绑失败，稍后重试"
                                            },
                                        )
                                        if (r.isSuccess) syncTick++
                                    }
                                }) {
                                    Text(
                                        "解绑",
                                        color = MaterialTheme
                                            .colorScheme.error,
                                    )
                                }
                            },
                            dismissButton = {
                                TextButton(
                                    onClick = {
                                        confirmUnbind = false
                                    },
                                ) { Text("取消") }
                            },
                        )
                    }
                    if (!isTv) {
                        AboutDivider()
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(
                                    horizontal = 16.dp,
                                    vertical = 6.dp,
                                ),
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            Text(
                                "我的设备",
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                                modifier = Modifier.weight(1f),
                            )
                            AccountCapsule(
                                "刷新", dark = false,
                            ) { onLoadDevices() }
                        }
                        LaunchedEffect(Unit) { onLoadDevices() }
                        when {
                            devicesLoading -> ValueRow(
                                "正在拉取设备列表…", "",
                                showChevron = false,
                                grouped = true,
                            ) {}
                            devicesError.isNotEmpty() -> ValueRow(
                                "拉取失败", devicesError,
                                grouped = true,
                            ) { onLoadDevices() }
                            devices.isEmpty() -> ValueRow(
                                "还没有本账号的设备记录",
                                "本机登录后会自动登记，稍后点刷新；其他设备登录同一绿果账号后出现",
                                showChevron = false,
                                grouped = true,
                            ) {}
                            else -> devices.forEach { device ->
                                val formLabel = when (device.form) {
                                    "tv" -> "电视"
                                    "pad" -> "平板"
                                    "ios" -> "iPhone/iPad"
                                    else -> "手机"
                                }
                                ValueRow(
                                    (device.alias
                                        .ifBlank { device.model }) +
                                        if (device.isSelf) {
                                            "（本机）"
                                        } else {
                                            ""
                                        },
                                    "$formLabel · ${device.os} · 绿果 " +
                                        "${device.versionName}" +
                                        "(${device.versionCode})",
                                    showChevron = false,
                                    grouped = true,
                                ) {}
                            }
                        }
                    }
                    AboutDivider()
                    Row(
                        Modifier.fillMaxWidth()
                            .tvFocusHighlight(
                                RoundedCornerShape(12.dp),
                                focusedScale = if (isTv) {
                                    1.02f
                                } else {
                                    1.09f
                                },
                            )
                            .clickable { confirmLogout = true }
                            .padding(vertical = 14.dp),
                        horizontalArrangement = Arrangement.Center,
                    ) {
                        Text(
                            "退出绿果账号",
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.error,
                            textAlign = TextAlign.Center,
                        )
                    }
                    if (confirmLogout) {
                        GlassAlertDialog(
                            onDismissRequest = {
                                confirmLogout = false
                            },
                            title = { Text("退出绿果账号？") },
                            text = {
                                Text(
                                    "本机历史保留，不再同步；重新登录后恢复同步。",
                                )
                            },
                            confirmButton = {
                                TextButton(onClick = {
                                    confirmLogout = false
                                    syncClient.logout()
                                    accountAvatarTick++
                                    syncTick++
                                    syncNotice = "已退出登录"
                                    onLvguoSyncNow()
                                }) {
                                    Text(
                                        "退出",
                                        color = MaterialTheme
                                            .colorScheme.error,
                                    )
                                }
                            },
                            dismissButton = {
                                TextButton(
                                    onClick = {
                                        confirmLogout = false
                                    },
                                ) { Text("取消") }
                            },
                        )
                    }
                }
                syncNotice?.let { notice ->
                    AboutDivider()
                    ValueRow(
                        "提示", notice,
                        showChevron = false, grouped = true,
                    ) {}
                }
            }
            if (!isTv) {
                Text(
                    "源账号 · 管源内",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme
                        .onSurfaceVariant,
                    modifier = Modifier.padding(
                        horizontal = 28.dp, vertical = 2.dp,
                    ),
                )
                Text(
                    "当前源登录与源内同步，与绿果账号分开，" +
                        "最终汇入绿果账号",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme
                        .onSurfaceVariant,
                    modifier = Modifier.padding(
                        horizontal = 28.dp, vertical = 0.dp,
                    ),
                )
                sourceAccountCard()
            }
        }
        if (isTv) {
            Text(
                "源账号 · 管源内",
                fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(
                    horizontal = 28.dp, vertical = 2.dp,
                ),
            )
            Text(
                "只管当前源的登录与源内同步，最终汇入绿果账号",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(
                    horizontal = 28.dp, vertical = 0.dp,
                ),
            )
        }
        // 312 账号卡只显示当前源一个：切换源就用该源登录，
        // 不再把多个源的登录行堆叠在一张卡里（太丑）。
        // 当前源无登录能力时只摆当前源名+无需登录，无按钮。
        // 326 我的页头像昵称对齐 iOS：第一行头像+昵称+
        // 当前源，第二行源名+同步历史+登录/退出。
        if (isTv) sourceAccountCard()
        // 拆三源后 TV 我的页三家同显：当前源在上卡，
        // 另两家各一行头像昵称/VIP/登录退出，不用
        // 切源才看得到登录态（一端登录三端共用）
        if (isTv) {
            modules.filter {
                it.id in emptySet<String>() &&
                    it.id != currentModule?.id
            }.forEach { m ->
                androidx.compose.runtime.key(m.id) {
                    ValueRow(
                        m.name + when {
                            m.accountName.isNotBlank() ->
                                " · " + m.accountName
                            m.accountLoggedIn -> " · 已登录"
                            else -> " · 未登录"
                        } + if (m.vipLabel.isNotEmpty()) {
                            " · " + m.vipLabel
                        } else {
                            ""
                        },
                        if (m.accountLoggedIn) {
                            "已登录（一端登录三端共用），点按退出"
                        } else {
                            "未登录，点按扫码登录"
                        },
                    ) { onModuleLogin(m) }
                }
            }
        }
        // 378 多账号行并入上方账号卡（见卡内紧凑单行），
        // 不再单独摆一张卡占半屏
        // 386 顺序：1我的设备 2我的资源（用户定）
        // 382 我的设备只认绿果账号登录设备（用户定规：
        // 不允许拉全表，只允许从账号登录设备拉）：未登录
        // 不显示任何设备只提示先登录，已登录只显示同
        // 账号、计数只数同账号。TV 不显示入口（用户要求）；
        // 后台登记未登录也报，供空间后台显示未登录设备。
        // 325 资源删中间层：点卡直接进资源页（已安装 +
        // 模块仓库一页到底），不再先展开「站源模块与商店」
        // 一行再点进去。
        if (isTv) MineEntryCard(
            kind = "resources",
            title = if (isTv) "资源" else "站源",
            subtitle = "站源模块管理",
            expanded = false,
            onToggle = onOpenResources,
            initialFocus = !isTv,
        ) {}

        // 496 首页推荐设置（iOS顺序第一卡，手机）；首页形态
        // 绑当前源每模块值（iOS「首页呈现」口径），副标题
        // 带当前源名；强制网格/短视频模式禁用并说明
        if (!isTv) MineEntryCard(
            kind = "appearance", title = "首页推荐设置",
            subtitle = "当前源：" +
                (modules.firstOrNull { it.isCurrent }?.name
                    ?.ifBlank { null } ?: "未选择") +
                " · 推荐流/网格、真随机、轮播与不感兴趣",
            expanded = expandedSection == "首页推荐",
            onToggle = {
                expandedSection =
                    if (expandedSection == "首页推荐") null else "首页推荐"
            },
        ) {
            SectionTitle("推荐")
            val homeModule = modules.firstOrNull { it.isCurrent }
            when {
                homeModule == null -> ValueRow(
                    "首页形态", "尚未选择源，选源后可设置",
                    showChevron = false,
                ) {}
                homeModule.forcedGrid -> ValueRow(
                    "首页形态",
                    "网格 · 当前源「${homeModule.name}」强制网格，无法切换",
                    showChevron = false,
                ) {}
                homeModule.shortVideoMode -> ValueRow(
                    "首页形态",
                    "推荐流 · 当前源「${homeModule.name}」短视频模式固定推荐流，关闭短视频模式后可切换",
                    showChevron = false,
                ) {}
                else -> ChoiceRow(
                    "首页形态（${homeModule.name}）",
                    if ((moduleHomeModes[homeModule.id]
                            ?: if (homeModule.id == "ncat") {
                                "grid"
                            } else {
                                "feed"
                            }) == "grid"
                    ) {
                        "网格"
                    } else {
                        "推荐流"
                    },
                    listOf("feed" to "推荐流", "grid" to "网格"),
                ) { onSetModuleHomeMode(homeModule.id, it) }
            }
            SwitchRow("真随机推荐", "每次打开顺序随机；关闭后按源给的顺序显示（抖音官方推荐始终保序）", settings.homeRandom) {
                onSettingsChange(settings.copy(homeRandom = it))
            }
            SwitchRow("大海报轮播", "网格顶部横版16:9轮播", settings.homeCarousel) {
                onSettingsChange(settings.copy(homeCarousel = it))
            }
            // 自动轮播同 iOS：默认关，关时轮播只手滑；
            // 自包含落盘（HomeHeroAutoplay），不经整包设置
            var heroAutoplay by remember {
                mutableStateOf(HomeHeroAutoplay.enabled(mineContext))
            }
            SwitchRow(
                "自动轮播",
                if (settings.homeCarousel) {
                    "轮播大卡每 4 秒自动进下一张"
                } else {
                    "需先打开大海报轮播"
                },
                heroAutoplay,
            ) {
                heroAutoplay = it
                HomeHeroAutoplay.setEnabled(mineContext, it)
            }
            SwitchRow("长按不感兴趣", "长按卡片可标记不感兴趣，标记后首页不再显示（已标记的关开关也不恢复）", settings.homeLongPressDislike) {
                onSettingsChange(settings.copy(homeLongPressDislike = it))
            }
            SwitchRow("下拉换一批", "下拉刷新换一批推荐；关闭后下拉只重拉当前批、不换批不洗牌", settings.pullRefreshBatch) {
                onSettingsChange(settings.copy(pullRefreshBatch = it))
            }
        }
        // 506 共用历史与收藏：勾选源之间合并历史/收藏/
        // 进度（同剧规范化标题合并），未勾选严格隔离；
        // 取消勾选只拆分显示不删记录，重新勾选恢复。
        MineEntryCard(
            modifier = tvCardOffsetModifier("共用"),
            kind = "appearance", title = "合并源分组（共用历史与收藏）",
            subtitle = if (settings.sharedHistorySources.isEmpty()) {
                "未勾选，各源历史与收藏严格隔离"
            } else {
                "已勾选 " + settings.sharedHistorySources.size +
                    " 个源，勾选源之间共用"
            },
            expanded = expandedSection == "共用历史",
            onToggle = {
                expandedSection =
                    if (expandedSection == "共用历史") null else "共用历史"
            },
        ) {
            SectionTitle("勾选共用的源（可多选）")
            Text(
                "分组设置在「资源」页；此处勾选为旧共用口径，历史/收藏现按当前分组合并显示；" +
                    "未勾选的源严格隔离。取消勾选不会删除记录。",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(
                    horizontal = 20.dp, vertical = 4.dp,
                ),
            )
            if (modules.isEmpty()) {
                Text(
                    "暂无已安装站源，默认勾选网飞猫与大师兄影视，装好后生效。",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme
                        .onSurfaceVariant,
                    modifier = Modifier.padding(
                        horizontal = 20.dp, vertical = 4.dp,
                    ),
                )
            }
            // 18+ 源不进共用列表，保持 18+ 隔离红线
            modules.filter { !it.adult }.forEach { module ->
                SwitchRow(
                    module.name.ifEmpty { module.id },
                    if (module.id in settings.sharedHistorySources) {
                        "已共用：与其它勾选源合并显示"
                    } else {
                        "未共用：历史与收藏只在本源显示"
                    },
                    module.id in settings.sharedHistorySources,
                ) { checked ->
                    onSettingsChange(
                        settings.copy(
                            sharedHistorySources = if (checked) {
                                settings.sharedHistorySources +
                                    module.id
                            } else {
                                settings.sharedHistorySources -
                                    module.id
                            },
                        ),
                    )
                }
            }
        }
        MineEntryCard(
            modifier = tvCardOffsetModifier("播放"),
            kind = "playback", title = if (isTv) "播放" else "播放设置",
            subtitle = if (isTv) "播放设置、弹幕、倍速与手势" else "倍速、弹幕、手势与显示",
            expanded = expandedSection == "播放",
            onToggle = {
                expandedSection =
                    if (expandedSection == "播放") null else "播放"
            },
        ) {
            SwitchRow(
                "原盘优先",
                "同剧优先原盘/蓝光/4K 线路，原盘大缓存保流畅",
                settings.remuxPriority,
            ) {
                onSettingsChange(settings.copy(remuxPriority = it))
            }
            SwitchRow(
                "杜比直通全景声",
                "优先杜比 AC3/EAC3/Atmos 音轨直通输出（设备支持时）",
                settings.dolbyPassthrough,
            ) {
                onSettingsChange(
                    settings.copy(dolbyPassthrough = it),
                )
            }
            SwitchRow(
                "画质超分锐化",
                "开启后播放画面做锐化增强（低清源更清晰，耗电略增）",
                settings.superResolutionSharpen,
            ) {
                onSettingsChange(
                    settings.copy(superResolutionSharpen = it),
                )
            }
            SectionTitle("缓冲档位")
            listOf(
                "auto" to "自动（按设备）",
                "fast" to "快速起播（垫子薄）",
                "balanced" to "均衡",
                "deep" to "深缓冲防卡（垫子厚）",
            ).forEach { (tier, label) ->
                SwitchRow(
                    label, "",
                    settings.bufferTier == tier,
                ) {
                    if (it) onSettingsChange(
                        settings.copy(bufferTier = tier),
                    )
                }
            }
            // 播放内核按流自动分工、不可选（255 起）：带密钥
            // MP4 走 libmpv 解密，其余走系统内核。旧内核偏好/
            // 记忆/失败换核已删，这里只摆说明不摆假开关
            // 496 内核记忆/播放内核行已删
            SectionTitle("播放")
            ChoiceRow(
                "默认倍速", "${settings.defaultSpeed}x",
                listOf(0.5f, 0.75f, 1f, 1.1f, 1.25f, 1.5f, 2f, 3f)
                    .map { it.toString() to "${it}x" },
                subtitle = "播放页与首页推荐流的原速",
            ) {
                onSettingsChange(
                    settings.copy(defaultSpeed = it.toFloat()),
                )
            }
            SwitchRow("默认静音播放", "进播放页先静音，点音量按钮恢复声音；首页推荐流恒有声不套此项（同 iOS）", settings.startMuted) {
                onSettingsChange(settings.copy(startMuted = it))
            }
            ChoiceRow(
                "跳过片头",
                if (settings.skipIntroSec == 0) "关闭"
                else "${settings.skipIntroSec} 秒",
                listOf(0, 5, 10, 15, 30).map {
                    it.toString() to if (it == 0) "关闭" else "$it 秒"
                },
                subtitle = "播放页与首页推荐流（短视频不跳）",
            ) {
                onSettingsChange(
                    settings.copy(skipIntroSec = it.toInt()),
                )
            }
            ChoiceRow(
                "跳过片尾",
                if (settings.skipOutroSec == 0) "关闭"
                else "${settings.skipOutroSec} 秒",
                listOf(0, 10, 30, 60, 90).map {
                    it.toString() to if (it == 0) "关闭" else "$it 秒"
                },
            ) {
                onSettingsChange(
                    settings.copy(skipOutroSec = it.toInt()),
                )
            }
            // 常亮/时钟/网速 TV 是假开关（播放器 TV 恒常亮、
            // 暂停恒清常亮，时钟网速只在手机渲染）已删；
            // 手机真生效保留
            if (!isTv) SwitchRow("播放时保持屏幕常亮", "播放中恒常亮；关闭后暂停时允许息屏", settings.keepScreenAwake) {
                onSettingsChange(settings.copy(keepScreenAwake = it))
            }
            SwitchRow("记录观看历史", "", settings.recordHistory) {
                onSettingsChange(settings.copy(recordHistory = it))
            }
            if (!isTv) SwitchRow("后台播放", "退到后台继续出声", settings.backgroundPlay) {
                onSettingsChange(settings.copy(backgroundPlay = it))
            }
            // 无画中画能力的机型不摆假开关
            if (!isTv && com.lvguo.video.playback.LiveCompat
                    .supportsPip(mineContext)
            ) SwitchRow("自动画中画", "仅后台播放开启时生效", settings.autoPip) {
                onSettingsChange(settings.copy(autoPip = it))
            }
            // 灵动岛/实时活动分层说明：能力驱动无开关；
            // 不支持的系统整行隐藏，未允许提升时指路系统设置
            if (!isTv) when (com.lvguo.video.playback.LiveCompat
                .capsuleState(mineContext)
            ) {
                com.lvguo.video.playback.LiveCompat
                    .CapsuleState.AVAILABLE -> Text(
                    "后台播放时状态栏显示实时活动胶囊（剧名、集数与播控）。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 2.dp),
                )
                com.lvguo.video.playback.LiveCompat
                    .CapsuleState.NOT_ALLOWED -> Text(
                    "实时活动胶囊未开启：去系统设置允许本应用的通知与提升通知后，" +
                        "后台播放会在状态栏显示胶囊；未开启时用媒体通知播控。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 2.dp),
                )
                com.lvguo.video.playback.LiveCompat
                    .CapsuleState.UNSUPPORTED_SDK -> Unit
            }
            SwitchRow("自动播放下一集", "播放页播完自动下一集；首页推荐流播完进播放页续播", settings.autoAdvance) {
                onSettingsChange(settings.copy(autoAdvance = it))
            }
            SwitchRow("音量均衡", "减小集与集之间音量忽大忽小", settings.volumeBalance) {
                onSettingsChange(settings.copy(volumeBalance = it))
            }
            if (!isTv) SwitchRow("流量播放提醒", "蜂窝网络下首次点播进播放页前提醒确认；首页推荐流自动播放不提醒（同 iOS）", settings.trafficWarn) {
                onSettingsChange(settings.copy(trafficWarn = it))
            }
            // 字幕设置已删：播放器字幕显示已删、无字幕管线，
            // 不留假开关（见 UiSettings 注）
            // 日记自动上报只在「关于」一处（去重复入口，
            // TV 关于卡显自动上报状态行）
            SectionTitle(if (isTv) "显示" else "手势与显示")
            if (!isTv) SwitchRow("双击快进 / 快退", "双击画面外侧快进或快退 10 秒", settings.doubleTapSeek) {
                onSettingsChange(settings.copy(doubleTapSeek = it))
            }
            if (!isTv) SwitchRow("滑动调节亮度 / 音量", "左半屏上下滑调亮度，右半屏调音量", settings.swipeLevels) {
                onSettingsChange(settings.copy(swipeLevels = it))
            }
            if (!isTv) SwitchRow("滑动切换集数", "上下滑动切换上一集 / 下一集", settings.swipeEpisodes) {
                onSettingsChange(settings.copy(swipeEpisodes = it))
            }
            if (!isTv) SwitchRow("显示时钟", "", settings.showClock) {
                onSettingsChange(settings.copy(showClock = it))
            }
            if (!isTv) SwitchRow("显示网速", "", settings.showSpeedMeter) {
                onSettingsChange(settings.copy(showSpeedMeter = it))
            }
            if (!isTv) SwitchRow("长按倍速", "", settings.longPressBoostEnabled) {
                onSettingsChange(settings.copy(longPressBoostEnabled = it))
            }
            if (!isTv) if (!isTv) ChoiceRow(
                "长按倍速倍率", "${settings.longPressSpeed}x",
                listOf(1.5f, 2f, 2.5f, 3f, 4f)
                    .map { it.toString() to "${it}x" },
            ) {
                onSettingsChange(
                    settings.copy(longPressSpeed = it.toFloat()),
                )
            }
            if (!isTv) if (!isTv) ChoiceRow(
                "长按倍速区域",
                if (settings.boostZone == "sides") "两侧中间条" else "中央区域",
                listOf("center" to "中央区域", "sides" to "两侧中间条"),
            ) { onSettingsChange(settings.copy(boostZone = it)) }
            if (!isTv) if (!isTv) ChoiceRow(
                "区域宽度",
                "${(settings.boostZoneWidth * 100).toInt()}%",
                listOf(0.2f, 0.26f, 0.34f, 0.42f, 0.5f, 0.6f)
                    .map { it.toString() to "${(it * 100).toInt()}%" },
            ) {
                onSettingsChange(
                    settings.copy(boostZoneWidth = it.toFloat()),
                )
            }
            ChoiceRow(
                "默认画面比例",
                when (settings.videoFit) {
                    "stretch" -> "拉伸"; "crop" -> "裁切"
                    "fitWidth" -> "等宽"; "fitHeight" -> "等高"
                    "original" -> "原始"; "4:3" -> "4:3"
                    "16:9" -> "16:9"; else -> "自动"
                },
                listOf(
                    "auto" to "自动", "stretch" to "拉伸",
                    "crop" to "裁切", "fitWidth" to "等宽",
                    "fitHeight" to "等高", "original" to "原始",
                    "4:3" to "4:3", "16:9" to "16:9",
                ),
            ) { onSettingsChange(settings.copy(videoFit = it)) }
            // 386 弹幕挪进播放二级页
            SectionTitle("弹幕")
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
        }
        // TV 外观入口：主题/字号/密度/画质角标在此调整
        MineEntryCard(
            modifier = tvCardOffsetModifier("外观"),
            kind = "appearance", title = if (isTv) "外观" else "外观设置",
            subtitle = if (isTv) {
                (if (settings.tvThemeMode == "light") "浅色" else "深色") +
                    " · 字号" + when {
                        settings.tvFontScale < 0.95f -> "小"
                        settings.tvFontScale < 1.075f -> "标准"
                        settings.tvFontScale < 1.225f -> "大"
                        else -> "特大"
                    } + " · " + when (settings.tvGridDensity) {
                        "compact" -> "紧凑"
                        "large" -> "大卡"
                        else -> "标准"
                    } + if (settings.tvShowQualityBadge) {
                        " · 画质角标"
                    } else {
                        ""
                    }
            } else settings.appearance + " · " + when (settings.themeColor) {
                "white" -> "白色"; "rose" -> "玫红"; "amber" -> "琥珀"
                "teal" -> "青绿"; "blue" -> "海蓝"; "violet" -> "蓝紫"
                else -> "暖橙"
            } + " · " + when (settings.displayMode) {
                "foldable", "television" -> "折叠手机"; "phone" -> "手机"
                "pad" -> "平板"; else -> "自动"
            },
            expanded = expandedSection == "外观",
            onToggle = {
                expandedSection =
                    if (expandedSection == "外观") null else "外观"
            },
        ) {
            SectionTitle("外观")
            if (!isTv) ChoiceRow(
                "外观", settings.appearance,
                listOf("跟随系统", "浅色", "深色").map { it to it },
            ) { onSettingsChange(settings.copy(appearance = it)) }
            if (!isTv) SwitchRow("纯黑背景", "深色下背景纯黑", settings.pureBlack) {
                onSettingsChange(settings.copy(pureBlack = it))
            }
            if (!isTv) ChoiceRow(
                "字体大小",
                when (settings.fontScaleChoice) {
                    "small" -> "小"; "large" -> "大"; "xlarge" -> "特大"
                    else -> "标准"
                },
                listOf("small" to "小", "standard" to "标准", "large" to "大", "xlarge" to "特大"),
            ) { onSettingsChange(settings.copy(fontScaleChoice = it)) }
            if (!isTv) ChoiceRow(
                "网格密度",
                when (settings.gridDensity) {
                    "compact" -> "紧凑"; "large" -> "大卡"; else -> "标准"
                },
                listOf("compact" to "紧凑", "standard" to "标准", "large" to "大卡"),
            ) { onSettingsChange(settings.copy(gridDensity = it)) }
            // 手机画质角标已删：卡片数据无画质字段，
            // 开关无消费点属假开关（TV 播放器角标保留）
            if (!isTv) SwitchRow("青少年模式", "封面全部模糊；开启期间不能把成人源设为当前源", settings.youthMode) {
                onSettingsChange(settings.copy(youthMode = it))
            }
            if (!isTv) SwitchRow("护眼模式", "暖纸色底（深色下暖棕底），减少蓝光感", settings.eyeCare) {
                onSettingsChange(settings.copy(eyeCare = it))
            }
            if (!isTv) SwitchRow("隐私模式", "开启后不记录观看历史（记录观看历史同时关闭）", settings.privacyMode) {
                onSettingsChange(settings.copy(privacyMode = it, recordHistory = !it))
            }
            if (!isTv) ChoiceRow("主题色", when (settings.themeColor) {
                "white" -> "白色"; "rose" -> "玫红"; "amber" -> "琥珀"
                "teal" -> "青绿"; "blue" -> "海蓝"; "violet" -> "蓝紫"
                else -> "暖橙"
            }, listOf(
                "white" to "白色", "orange" to "暖橙", "rose" to "玫红",
                "amber" to "琥珀", "teal" to "青绿", "blue" to "海蓝",
                "violet" to "蓝紫",
            )) { onSettingsChange(settings.copy(themeColor = it)) }
            if (!isTv) SwitchRow("跟随系统取色", "Android 12+ 跟随壁纸取色", settings.followSystemColor) {
                onSettingsChange(settings.copy(followSystemColor = it))
            }
            // 首页布局行式已删：TV 恒整体滚动网格，
            // 旧开关改了无任何变化属假开关
            if (isTv) ChoiceRow(
                "主题",
                if (settings.tvThemeMode == "light") "浅色" else "深色",
                listOf("dark" to "深色", "light" to "浅色"),
            ) {
                onSettingsChange(settings.copy(tvThemeMode = it))
            }
            if (isTv) ChoiceRow(
                "字号", when {
                    settings.tvFontScale < 0.95f -> "小"
                    settings.tvFontScale < 1.075f -> "标准"
                    settings.tvFontScale < 1.225f -> "大"
                    else -> "特大"
                },
                listOf(
                    "0.9" to "小", "1.0" to "标准",
                    "1.15" to "大", "1.3" to "特大",
                ),
            ) {
                onSettingsChange(
                    settings.copy(
                        tvFontScale = it.toFloatOrNull() ?: 1.0f,
                    ),
                )
            }
            if (isTv) ChoiceRow(
                "网格密度", when (settings.tvGridDensity) {
                    "compact" -> "紧凑"
                    "large" -> "大卡"
                    else -> "标准"
                },
                listOf(
                    "compact" to "紧凑", "standard" to "标准",
                    "large" to "大卡",
                ),
            ) {
                onSettingsChange(settings.copy(tvGridDensity = it))
            }
            if (isTv) SwitchRow(
                "画质角标", "开启后播放器显示当前画质标记",
                settings.tvShowQualityBadge,
            ) {
                onSettingsChange(
                    settings.copy(tvShowQualityBadge = it),
                )
            }
            // 界面模式在真 TV 设备只有自动/电视两档且结果
            // 相同属假开关已删；手机手动切电视时保留此行
            // 作切回手机的出口
            if (!isTvDevice) ChoiceRow("界面模式", when (settings.displayMode) {
                "foldable", "television" -> "折叠手机"
                "phone" -> "手机"; "pad" -> "平板"
                else -> "自动识别设备"
            }, listOf(
                "auto" to "自动识别设备", "phone" to "手机",
                "pad" to "平板", "foldable" to "折叠手机",
            )) { onSettingsChange(settings.copy(displayMode = it)) }
            // 298 界面方向：只管非播放界面；播放界面横版默认
            // 竖屏可切横屏、竖版锁竖屏，不受这里控制。
            // TV 恒横屏，此项隐藏
            if (!isTv) ChoiceRow("界面方向", when (settings.screenOrientation) {
                "portrait" -> "锁定竖屏"; "landscape" -> "锁定横屏"
                else -> "自动"
            }, listOf(
                "auto" to "自动", "portrait" to "锁定竖屏",
                "landscape" to "锁定横屏",
            )) { onSettingsChange(settings.copy(screenOrientation = it)) }
            if (!isTv) Text(
                "只控制非播放界面；播放时横版视频默认竖屏、可切横屏，竖版视频锁定竖屏。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 2.dp),
            )
            // 309/310 操作震动：除滑动外都震，开关默认开；
            // 强度无极滑杆，拖动时实时预览震感
            if (!isTv) SwitchRow(
                "操作震动",
                "点按、按键等操作震动一下（滑动不震）",
                settings.hapticFeedback,
            ) {
                onSettingsChange(settings.copy(hapticFeedback = it))
                if (it) {
                    // 317 打开开关立即震一下确认生效
                    com.lvguo.video.data.LvHaptics.enabled = true
                    com.lvguo.video.data.LvHaptics.tick()
                }
            }
            if (!isTv && settings.hapticFeedback) {
                Column(
                    Modifier.padding(
                        horizontal = 16.dp, vertical = 4.dp,
                    ).glassSurface(
                        RoundedCornerShape(18.dp),
                        elevation = 2.dp, dense = true,
                    ).padding(horizontal = 16.dp, vertical = 8.dp),
                ) {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment =
                            androidx.compose.ui.Alignment
                                .CenterVertically,
                    ) {
                        Text(
                            "震动强度",
                            fontSize = 15.sp,
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            "${(settings.hapticIntensity * 100)
                                .toInt()}%",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                    // 493 Kyant玻璃滑杆(此块本就 !isTv)
                    GlassSlider(
                        value = settings.hapticIntensity,
                        onValueChange = { value ->
                            onSettingsChange(
                                settings.copy(
                                    hapticIntensity = value,
                                ),
                            )
                            // 拖动预览：按新强度立即震一下
                            com.lvguo.video.data.LvHaptics
                                .intensity = value
                            com.lvguo.video.data.LvHaptics.tick()
                        },
                        valueRange = 0f..1f,
                        modifier = Modifier.fillMaxWidth().height(40.dp),
                        style = lvGlassStyle(),
                    )
                }
            }
            // 外观三件套 + 封面模糊（对照 iOS AppearanceSettingsView 文案/顺序）
            // 「收藏页里显示历史切换」已删：收藏页恒只显收藏、
            // 历史走底栏独立页签，historyTab 开关改了无任何
            // 可见变化属假开关（字段保留落盘/同步兼容，不摆 UI）
            if (!isTv) SwitchRow(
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
                    "打开后连带显示主页模糊封面按钮"
                },
                settings.blurCoversButton && settings.blurAllCovers,
            ) {
                // 按钮未开时点此开关连带打开按钮，不摆点不动的假开关
                onSettingsChange(
                    settings.copy(
                        blurCoversButton = true,
                        blurAllCovers = it,
                    ),
                )
            }
            ChoiceRow(
                "开屏自动模糊封面",
                when (settings.blurCoversLaunch) {
                    "adult" -> "仅限制级"
                    "all" -> "全部"
                    else -> "关闭"
                },
                listOf(
                    "off" to "关闭", "adult" to "仅限制级",
                    "all" to "全部",
                ),
                subtitle = if (settings.blurCoversButton) {
                    ""
                } else {
                    "需先打开主页模糊封面按钮才生效"
                },
            ) { onSettingsChange(settings.copy(blurCoversLaunch = it)) }
        }
        MineEntryCard(
            modifier = tvCardOffsetModifier("存储"),
            kind = "storage",
            title = if (isTv) "存储" else "缓存设置",
            subtitle = if (isTv) "储存空间、清理缓存" else "下载、储存空间、清理缓存",
            expanded = expandedSection == "存储",
            onToggle = {
                expandedSection =
                    if (expandedSection == "存储") null else "存储"
            },
        ) {
            // TV 下载完全删除：入口与设置逻辑全删（手机保留）
            if (!isTv) {
            // 386 下载挪进我的储存二级页
            SectionTitle("下载")
            ChoiceRow(
                "默认画质",
                when (settings.downloadQuality) {
                    1080 -> "1080P"; 720 -> "720P"; 480 -> "480P"
                    else -> "自动（优先高清）"
                },
                listOf(
                    "0" to "自动（优先高清）", "1080" to "1080P",
                    "720" to "720P", "480" to "480P",
                ),
            ) {
                onSettingsChange(
                    settings.copy(downloadQuality = it.toInt()),
                )
            }
            SwitchRow(
                "默认包含 VIP 集",
                "VIP 集可能仅提供试看内容，下载前仍可调整选择",
                settings.includeVip,
            ) {
                onSettingsChange(settings.copy(includeVip = it))
            }
            ChoiceRow(
                "同时下载数量", "${settings.downloadConcurrency}",
                (1..6).map { it.toString() to it.toString() },
            ) {
                onSettingsChange(
                    settings.copy(downloadConcurrency = it.toInt()),
                )
            }
            SwitchRow(
                "按站源分类保存",
                "新任务放入各站源的子目录，已有下载继续使用原位置",
                settings.downloadBySource,
            ) {
                onSettingsChange(settings.copy(downloadBySource = it))
            }
            Text(
                "加密流（如部分 VIP 内容）不可下载，会如实提示。",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 2.dp),
            )
            SwitchRow(
                "仅 Wi-Fi 下载",
                "蜂窝网络下不启动新下载，单个请求也不走蜂窝",
                settings.downloadWifiOnly,
            ) {
                onSettingsChange(settings.copy(downloadWifiOnly = it))
            }
            }
            if (storage != null) {
                ValueRow(
                    "已使用 ${StorageKit.sizeText(storage.usedBytes)}",
                    "剩余 ${StorageKit.sizeText(storage.freeBytes)}" +
                        " · ${storage.downloadFileCount} 个下载文件",
                ) { onRefreshStorage() }
                if (!isTv) ValueRow("下载", StorageKit.sizeText(storage.downloadsBytes), showChevron = false)
                ValueRow("模块", StorageKit.sizeText(storage.modulesBytes), showChevron = false)
                ValueRow("缓存", StorageKit.sizeText(storage.cacheBytes), showChevron = false)
                ValueRow("其他数据", StorageKit.sizeText(storage.otherBytes), showChevron = false)
                if (!isTv) ValueRow(
                    "当前下载目录",
                    storage.downloadDirMode.ifEmpty { "应用可见目录" },
                    showChevron = false,
                )
                if (!isTv) Text(
                    storage.downloadDirPath,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp),
                )
                ValueRow("刷新用量", "") { onRefreshStorage() }
            } else if (settings.storageText.isNotBlank()) {
                ValueRow("存储占用", settings.storageText) {
                    onRefreshStorage()
                }
            }
            // 下载目录三档（5.12/9.7）：切换即迁移已有文件；
            // 自定义走 SAF 选文件夹（仅内部存储真实路径，
            // 授权失效自动回落应用可见目录）
            val currentDirMode = remember(dirTick) {
                DownloadDirSettings.mode(mineContext)
            }
            if (!isTv) ChoiceRow(
                "下载目录",
                when (currentDirMode) {
                    DownloadDirMode.INTERNAL -> "内部存储"
                    DownloadDirMode.CUSTOM -> "自定义文件夹"
                    else -> "应用可见目录"
                },
                listOf(
                    "internal" to "内部存储",
                    "external" to "应用可见目录",
                    "custom" to "自定义文件夹",
                ),
            ) { pick ->
                when (pick) {
                    "internal" -> switchDir(DownloadDirMode.INTERNAL)
                    "custom" -> if (!dirBusy) dirPicker.launch(null)
                    else -> switchDir(DownloadDirMode.EXTERNAL)
                }
            }
            if (!isTv) Text(
                "内部存储卸载时一并删除；应用可见目录文件管理器可见、" +
                    "卸载时删除；自定义文件夹卸载保留",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 20.dp),
            )
            if (dirStatus.isNotEmpty()) {
                Text(
                    dirStatus,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp),
                )
            }
            ValueRow(
                "清理缓存",
                "海报、目录和榜单会重新加载",
            ) { onClearCache() }
            ValueRow(
                "删除全部数据",
                if (isTv) "删除用户、记录、设置、站源模块和缓存" else "删除用户、记录、设置、站源模块、缓存和已下载的视频",
            ) { showDeleteAll = true }
        }

        // 496 推送设置 / 定时关闭（iOS顺序，手机）
        if (!isTv) MineEntryCard(
            kind = "sync", title = "推送设置",
            subtitle = "本地通知权限与系统通知 · " +
                if (settings.pushEnabled) "已开启" else "已关闭",
            expanded = expandedSection == "推送",
            onToggle = {
                expandedSection =
                    if (expandedSection == "推送") null else "推送"
            },
        ) {
            SectionTitle("通知")
            // 系统通知权限状态如实显（同 iOS）：开关开着但
            // 权限被拒时通知发不出，摆出去系统设置入口，
            // 不让开关假装生效。回前台重组即重读权限
            val notifyGranted = android.os.Build.VERSION.SDK_INT < 33 ||
                mineContext.checkSelfPermission(
                    android.Manifest.permission.POST_NOTIFICATIONS,
                ) == android.content.pm.PackageManager.PERMISSION_GRANTED
            SwitchRow(
                "推送通知",
                when {
                    settings.pushEnabled && !notifyGranted ->
                        "系统通知权限未允许，通知发不出；去系统设置允许后才生效"
                    settings.pushEnabled ->
                        "系统通知权限已允许，下载完成通知可投递"
                    else ->
                        "开启后请求系统通知权限，下载完成通知才发得出；关闭后不再请求权限、不发通知"
                },
                settings.pushEnabled,
            ) {
                onSettingsChange(settings.copy(pushEnabled = it))
            }
            if (!notifyGranted) ValueRow(
                "去系统设置打开通知",
                "在系统设置里允许绿果视频发送通知后，回来打开上方开关",
            ) {
                runCatching {
                    mineContext.startActivity(
                        android.content.Intent(
                            android.provider.Settings
                                .ACTION_APP_NOTIFICATION_SETTINGS,
                        ).putExtra(
                            android.provider.Settings
                                .EXTRA_APP_PACKAGE,
                            mineContext.packageName,
                        ),
                    )
                }
            }
            SwitchRow("下载完成通知", "下载完成时通知（需先开启上方推送通知）", settings.downloadNotify) {
                onSettingsChange(settings.copy(downloadNotify = it))
            }
        }
        if (!isTv) MineEntryCard(
            kind = "storage", title = "定时关闭",
            subtitle = "进播放页后计时，到时退出应用 · " +
                if (settings.sleepTimerMin == 0) "关闭" else "${settings.sleepTimerMin} 分钟后关闭",
            expanded = expandedSection == "定时",
            onToggle = {
                expandedSection =
                    if (expandedSection == "定时") null else "定时"
            },
        ) {
            ChoiceRow(
                "定时关闭",
                if (settings.sleepTimerMin == 0) "关闭" else "${settings.sleepTimerMin} 分钟",
                listOf("0" to "关闭", "15" to "15 分钟", "30" to "30 分钟", "60" to "60 分钟", "90" to "90 分钟"),
            ) { onSettingsChange(settings.copy(sleepTimerMin = it.toInt())) }
        }
        // 386 诊断改名我的系统，代理和备份挪进来，
        // 排第五我的储存之后（第六），我的页不单独摆
        MineEntryCard(
            modifier = tvCardOffsetModifier("诊断"),
            kind = "diagnostics",
            title = if (isTv) "诊断" else "关于绿果视频",
            subtitle = if (isTv) "检查更新、代理、日记与反馈" else settings.versionText.ifBlank { "检查更新、代理、日记与反馈" },
            expanded = expandedSection == "我的系统",
            onToggle = {
                expandedSection =
                    if (expandedSection == "我的系统") null else "我的系统"
            },
        ) {
            // 关于页照抄 iOS 两张截图（手机）：顶部图标+版本
            // 卡（检查更新/更新日志并入）、模块状态、连接
            // 方式+各站源跟随全局、日记上报、意见反馈；
            // 使用条款并入意见反馈卡（514 删「更多」整合）。
            // 每项真接现有逻辑：更新走 updateFlow、连接方式
            // 走 ProxySettings 代理、日记开关控自动上报、
            // 手动上报/意见反馈真触发 manualDiaryUpload
            if (!isTv) {
                AboutCard {
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        // iOS 图标：绿圆角方块+白播放框+绿三角
                        Box(
                            Modifier.size(64.dp)
                                .clip(RoundedCornerShape(15.dp))
                                .background(Color(0xFF34C759)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Box(
                                Modifier.size(38.dp, 28.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(Color.White),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    "▶", fontSize = 15.sp,
                                    color = Color(0xFF34C759),
                                )
                            }
                        }
                        Spacer(Modifier.width(14.dp))
                        Column(
                            verticalArrangement =
                                Arrangement.spacedBy(3.dp),
                        ) {
                            Text(
                                "绿果视频", fontSize = 20.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            Text(
                                "绿果视频安卓版 " +
                                    settings.versionText,
                                fontSize = 15.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                    }
                    AboutDivider()
                    ValueRow(
                        "检查更新",
                        updateFlow.statusText,
                        grouped = true,
                    ) {
                        updateFlow.startCheck(
                            manual = true, autoDownload = true,
                        )
                    }
                    AboutDivider()
                    ValueRow(
                        "更新日志", "",
                        grouped = true,
                        subtitle = "点按查看更新日志（联网拉取最新版说明）",
                    ) {
                        updateFlow.startCheck(
                            manual = true, autoDownload = false,
                        )
                    }
                    AboutDivider()
                    SwitchRow(
                        "自动检查更新",
                        "启动时自动检查并下载新版本，下载完提示安装；" +
                            "关掉即不再自动更新",
                        autoUpdate,
                        grouped = true,
                    ) {
                        autoUpdate = it
                        UpdateChecker.setCheckEnabled(mineContext, it)
                    }
                }
                AboutCard {
                    ValueRow(
                        "模块状态",
                        "已安装 ${modules.size} 个 · 当前：" +
                            (modules.firstOrNull { it.isCurrent }
                                ?.name?.ifBlank { null } ?: "无"),
                        grouped = true,
                    ) { onOpenResources() }
                }
            }
            if (isTv) SectionTitle("代理")
            if (settings.proxyMode == "manual" &&
                com.lvguo.video.data.ProxySettings
                    .parseProxy(settings.proxyUrl) == null
            ) {
                Text(
                    "代理地址格式无效，当前按直连处理",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(horizontal = 20.dp),
                )
            }
            AboutCard {
            ChoiceRow(
                "连接方式",
                when (settings.proxyMode) {
                    "direct" -> "直连"
                    "manual" -> "手动代理"
                    else -> "自动"
                },
                // TV 没填过地址时不给「手动代理」选项：
                // 旧版点了无反应是死路；地址已同步/填过
                // 时仍可选用
                if (isTv && settings.proxyUrl.isBlank()) {
                    listOf(
                        "auto" to "自动", "direct" to "直连",
                    )
                } else {
                    listOf(
                        "auto" to "自动", "direct" to "直连",
                        "manual" to "手动代理",
                    )
                },
                grouped = !isTv,
                subtitle = if (isTv) {
                    ""
                } else when (settings.proxyMode) {
                    "direct" -> "不使用代理，直接连接"
                    "manual" -> "使用手动填写的代理地址"
                    else -> "使用系统静态代理；未配置时直连"
                },
            ) { pick ->
                if (isTv && pick == "manual" &&
                    settings.proxyUrl.isBlank()
                ) {
                    // TV 输不了代理地址：不切手动、不弹输入框，
                    // 地址行有「在手机上设置」提示
                } else if (pick == "manual" && settings.proxyUrl.isBlank()) {
                    // 没填过地址先弹输入, 保存后才切手动代理
                    proxyDraft = settings.proxyUrl
                    proxyEditTarget = ""
                } else {
                    onSettingsChange(settings.copy(proxyMode = pick))
                }
            }
            if (isTv && settings.proxyUrl.isBlank()) {
                Text(
                    "电视上不填代理地址；如需手动代理，先在手机上设置并同步，之后电视可直接选用。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp),
                )
            }
            if (settings.proxyMode == "auto") {
                Text(
                    com.lvguo.video.data.ProxySettings.systemProxyText(),
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp),
                )
            }
            if (settings.proxyMode == "manual") {
                if (isTv) {
                    ValueRow(
                        "代理地址",
                        if (settings.proxyUrl.isBlank()) {
                            "未设置 · 在手机上设置"
                        } else {
                            "已设置 · 在手机上修改"
                        },
                        showChevron = false,
                    )
                } else {
                    AboutDivider()
                    ValueRow(
                        "代理地址",
                        if (settings.proxyUrl.isBlank()) "未设置" else "已设置",
                        grouped = true,
                    ) {
                        proxyDraft = settings.proxyUrl
                        proxyEditTarget = ""
                    }
                }
            }
            }
            val proxyModules = modules
            if (proxyModules.isNotEmpty()) {
                Text(
                    "站源单独设置后，该站源的请求、播放与下载优先使用这里的方式",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 4.dp),
                )
                AboutCard {
                proxyModules.forEachIndexed { index, module ->
                    if (index > 0) AboutDivider()
                    val mode = settings.sourceProxyModes[module.id] ?: "follow"
                    ChoiceRow(
                        module.name,
                        when (mode) {
                            "auto" -> "自动"
                            "direct" -> "直连"
                            "manual" -> "手动代理"
                            else -> "跟随全局"
                        },
                        if (isTv && settings.sourceProxyUrls[module.id]
                                .isNullOrBlank()
                        ) {
                            listOf(
                                "follow" to "跟随全局",
                                "auto" to "自动",
                                "direct" to "直连",
                            )
                        } else {
                            listOf(
                                "follow" to "跟随全局",
                                "auto" to "自动",
                                "direct" to "直连",
                                "manual" to "手动代理",
                            )
                        },
                        grouped = !isTv,
                    ) { pick ->
                        when {
                            pick == "follow" -> onSettingsChange(
                                settings.copy(
                                    sourceProxyModes =
                                        settings.sourceProxyModes -
                                            module.id,
                                ),
                            )
                            pick == "manual" && isTv &&
                                settings.sourceProxyUrls[module.id]
                                    .isNullOrBlank() -> {
                                // TV 输不了地址，不切手动
                            }
                            pick == "manual" &&
                                settings.sourceProxyUrls[module.id]
                                    .isNullOrBlank() -> {
                                proxyDraft =
                                    settings.sourceProxyUrls[module.id]
                                        ?: ""
                                proxyEditTarget = module.id
                            }
                            else -> onSettingsChange(settings.copy(
                                sourceProxyModes =
                                    settings.sourceProxyModes +
                                        (module.id to pick),
                            ))
                        }
                    }
                    if (mode == "manual") {
                        if (isTv) {
                            ValueRow(
                                "${module.name} · 代理地址",
                                "已设置 · 在手机上修改",
                                showChevron = false,
                            )
                        } else {
                            AboutDivider()
                            ValueRow(
                                "${module.name} · 代理地址", "已设置",
                                grouped = true,
                            ) {
                                proxyDraft =
                                    settings.sourceProxyUrls[module.id] ?: ""
                                proxyEditTarget = module.id
                            }
                        }
                    }
                }
                }
            }
            // 日记上报 + 意见反馈（iOS 截图同款卡）：
            // 开关真控自动上报（AppState settingsProvider），
            // 手动上报真触发，意见反馈写日记后立即上报。
            // TV 内置令牌强制自动上报，只显状态行不摆假开关
            if (isTv) {
                ValueRow(
                    "日记自动上报",
                    "已开启 · 播放失败后自动上报（已脱敏）",
                    showChevron = false,
                )
            }
            if (!isTv) {
                AboutCard {
                    SwitchRow(
                        "日记自动上报",
                        "播放失败时自动上报（已脱敏）",
                        settings.diaryUploadEnabled,
                        grouped = true,
                    ) {
                        onSettingsChange(
                            settings.copy(diaryUploadEnabled = it),
                        )
                    }
                    AboutDivider()
                    ValueRow(
                        "手动上报",
                        if (diaryBusy) {
                            "上报中…"
                        } else {
                            "立即上报全部日记"
                        },
                        grouped = true,
                    ) { if (!diaryBusy) onDiaryManualUpload() }
                    if (diaryUploadStatusText != null) {
                        Text(
                            diaryUploadStatusText,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier.padding(
                                horizontal = 16.dp, vertical = 4.dp,
                            ),
                        )
                    }
                    AboutDivider()
                    ValueRow(
                        "诊断", "",
                        grouped = true,
                        subtitle = "查看本机运行与源状态诊断",
                    ) { onDiagnostics() }
                }
                AboutCard {
                    ValueRow(
                        "意见反馈", "",
                        grouped = true,
                        subtitle = "写下问题或建议，随日记一起上报",
                    ) { showFeedback = true }
                    AboutDivider()
                    ValueRow("使用条款", "", grouped = true) {
                        showTerms = true
                    }
                }
            }
            // 496 本地备份导出/恢复已删（云端账号同步保留）
            // 514 底部「更多」整块已删整合：诊断并入日记
            // 卡、使用条款并入意见反馈卡、自动检查更新
            // 并入关于顶部卡、老板键移播放页更多（我的页
            // 点它无播放可藏属无用入口）；TV 无上述卡，
            // 必要项留在诊断卡内、不再重复子标题。
            if (isTv) AboutCard {
            ValueRow("诊断", "") { onDiagnostics() }
            AboutDivider()
            ValueRow("使用条款", "") { showTerms = true }
            AboutDivider()
            ValueRow(
                "检查更新",
                when {
                    updateFlow.statusText.isNotEmpty() ->
                        updateFlow.statusText
                    else -> settings.versionText
                },
            ) {
                updateFlow.startCheck(
                    manual = true, autoDownload = true,
                )
            }
            AboutDivider()
            SwitchRow(
                "自动检查更新",
                "启动时自动检查并下载新版本，下载完提示安装；" +
                    "关掉即不再自动更新",
                autoUpdate,
            ) {
                autoUpdate = it
                UpdateChecker.setCheckEnabled(mineContext, it)
            }
            }
        }
        // TV 追剧卡已去（与手机一致无追剧入口，
        // 追剧数据/同步保留不动）
        if (settings.versionText.isNotBlank()) {
            Box(Modifier.fillMaxWidth()
                .padding(start = 16.dp, end = 16.dp, top = 18.dp, bottom = 16.dp),
                Alignment.Center) {
                Text("绿果视频 ${settings.versionText}", fontSize = 13.5.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Spacer(Modifier.height(if (isTv) 24.dp else 110.dp)) // iOS 底净空 110
    }
    }
    }
}


/* ---------------- 模块源商店（287，289 接强通道） ----------------
 * 商店数据/安装一律走数据层 ModuleCatalog + AppState
 * .installCatalogModule（索引镜像竞速、包 size+sha256
 * 校验、落盘前核 manifest id/版本）；UI 只渲染
 * CatalogModuleItem 行状态，不再自拉索引、不再经
 * 手动 URL 安装通道装商店包（手动 URL 安装保留独立）。 */

/** 成人标（商店卡/已安装卡共用）。 */
@Composable
private fun AdultBadge() {
    Box(
        Modifier.then(
            if (LocalIsTv.current) {
                Modifier.clip(RoundedCornerShape(50)).background(
                    MaterialTheme.colorScheme.error
                        .copy(alpha = 0.14f),
                )
            } else {
                Modifier.glassSurface(
                    RoundedCornerShape(50),
                    elevation = 1.dp, dense = true,
                ).background(
                    MaterialTheme.colorScheme.error
                        .copy(alpha = 0.14f),
                )
            },
        )
            .padding(horizontal = 6.dp, vertical = 2.dp),
    ) {
        Text(
            "成人 18+", fontSize = 11.sp, fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.error,
        )
    }
}

/**
 * 315 模块行小胶囊（参考 iOS ResourcesView capsuleLabel）：
 * 高 32、横垫 11、13sp 半粗单行不截断；普通浅灰底、
 * prominent 深底浅字、destructive 红浅底。资源页模块
 * 动作一律小胶囊，不再 Material 大按钮撑行。
 */
@Composable
private fun ModuleCapsuleButton(
    text: String,
    prominent: Boolean = false,
    destructive: Boolean = false,
    // iOS 设为当前/当前使用中浅绿胶囊：绿字 + 绿 0.16 底，
    // 禁用时同色变淡（不藏起来，同 iOS compactCapsule）
    green: Boolean = false,
    busy: Boolean = false,
    enabled: Boolean = true,
    // TV 焦点交接注入（同卡按钮请求焦点/消费）
    modifier: Modifier = Modifier,
    // TV 禁用态仍可聚焦（已安装等终态钮）：焦点不因
    // 按钮变禁用而丢，点按无动作；手机保持禁用口径
    keepFocusable: Boolean = false,
    onClick: () -> Unit,
) {
    val isTvBtn = LocalIsTv.current
    // 前景/底收口 onSurface：TV 深色白字浅底、浅色黑字
    // 浅灰底，随 tvThemeMode 翻，不再写死白
    val fg = when {
        green -> (if (glassDark()) {
            Color(0xFF30D158)
        } else {
            Color(0xFF0D8C40)
        }).copy(alpha = if (enabled) 1f else 0.45f)
        !enabled -> if (isTvBtn) {
            MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f)
        } else {
            MaterialTheme.colorScheme.onSurfaceVariant
        }
        prominent -> MaterialTheme.colorScheme.background
        destructive -> MaterialTheme.colorScheme.error
        else -> MaterialTheme.colorScheme.onSurface
    }
    val bg = when {
        green -> Color(0xFF34C759)
            .copy(alpha = if (enabled) 0.16f else 0.10f)
        prominent && enabled -> MaterialTheme.colorScheme.onSurface
        destructive -> MaterialTheme.colorScheme.error.copy(alpha = 0.10f)
        isTvBtn -> MaterialTheme.colorScheme.onSurface
            .copy(alpha = 0.16f)
        else -> MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f)
    }
    Row(
        modifier.height(if (isTvBtn) 46.dp else 32.dp)
            .tvFocusHighlight(
                RoundedCornerShape(50),
                // prominent 实心底传反色框分开选中与焦点，
                // 其余传 onSurface 框随深浅翻
                focusedBorderColor = when {
                    prominent && enabled && glassDark() ->
                        Color.Black.copy(alpha = 0.85f)
                    prominent && enabled ->
                        Color.White.copy(alpha = 0.95f)
                    else -> MaterialTheme.colorScheme.onSurface
                        .copy(alpha = 0.95f)
                },
            )
            .then(
                if (isTvBtn || (prominent && enabled)) {
                    Modifier.clip(RoundedCornerShape(50))
                        .background(bg)
                } else {
                    // 386 模块小胶囊液态玻璃，危险档叠红
                    Modifier.glassSurface(
                        RoundedCornerShape(50),
                        elevation = 1.dp, dense = true,
                    ).background(
                        if (destructive || green) {
                            bg
                        } else {
                            Color.Transparent
                        },
                    )
                },
            )
            // TV busy/终态不禁用被聚焦钮：clickable 保持
            // 可聚焦、点按守卫忽略，焦点不丢；手机不变
            .clickable(
                enabled = enabled ||
                    (isTvBtn && (busy || keepFocusable)),
            ) {
                if (enabled && !busy) onClick()
            }
            .padding(horizontal = if (isTvBtn) 16.dp else 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (busy) {
            CircularProgressIndicator(
                Modifier.size(14.dp), strokeWidth = 2.dp, color = fg,
            )
        }
        Text(
            text, fontSize = if (isTvBtn) 14.sp else 13.sp,
            fontWeight = FontWeight.SemiBold,
            color = fg, maxLines = 1, softWrap = false,
        )
    }
}

/** 商店模块行（319 对齐 iOS 截图）：名 v版本 成人标 /
 * 简介一行 / 大小并版本行，右侧安装·更新·已安装胶囊。 */
@Composable
private fun StoreModuleCard(
    item: CatalogModuleItem,
    installed: UiModuleItem?,
    onInstall: () -> Unit,
    onSetCurrent: (UiModuleItem) -> Unit,
) {
    val module = item.module
    val installing = item.installing
    val isTvCard = LocalIsTv.current
    // 焦点交接：点安装/更新/设为当前先武装（仅 TV），完成（状态
    // 落定）后交同卡按钮——安装完交设为当前（无则已
    // 安装钮），设为当前钮消失交主钮；目标获焦即消费
    var armedAction by remember { mutableStateOf<String?>(null) }
    var returnTarget by remember { mutableStateOf<String?>(null) }
    var returnTick by remember { mutableStateOf(0) }
    LaunchedEffect(installing, item.state, installed?.isCurrent) {
        if (armedAction == "install" && !installing &&
            item.state == CatalogModuleState.INSTALLED
        ) {
            returnTarget = if (installed != null &&
                !installed.isCurrent
            ) {
                "setCurrent"
            } else {
                "main"
            }
            returnTick++
            armedAction = null
        }
        if (armedAction == "current" &&
            installed?.isCurrent == true
        ) {
            returnTarget = "main"
            returnTick++
            armedAction = null
        }
    }
    fun returnModifier(target: String): Modifier =
        if (returnTarget == target) {
            Modifier.onFocusChanged {
                if (it.hasFocus) returnTarget = null
            }.tvInitialFocus(returnTick)
        } else {
            Modifier
        }
    GlassCard(Modifier.fillMaxWidth()) {
        Row(
            Modifier.padding(
                horizontal = if (LocalIsTv.current) 18.dp else 14.dp,
                vertical = if (LocalIsTv.current) 14.dp else 10.dp,
            ),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        module.name,
                        fontSize = if (LocalIsTv.current) 17.sp else 16.sp,
                        color = tvTitleColor(),
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    if (module.version.isNotEmpty()) {
                        Text(
                            "v${module.version}" + if (module.sizeBytes > 0) " · ${(module.sizeBytes + 1023) / 1024} KB" else "", fontSize = 12.sp,
                            color = tvSubColor(),
                        )
                    }
                    if (module.adult) AdultBadge()
                    if (installed?.isCurrent == true) CurrentBadge()
                }
                if (module.description.isNotEmpty()) {
                    Spacer(Modifier.height(3.dp))
                    Text(
                        module.description, fontSize = 12.sp,
                        color = tvSubColor(),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                if (false && module.sizeBytes > 0) {
                    Spacer(Modifier.height(2.dp))
                    Text(
                        "${(module.sizeBytes + 1023) / 1024} KB",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                    )
                }
                if (item.error.isNotEmpty() && !installing) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        item.error, fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.error,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            Spacer(Modifier.width(8.dp))
            Column(
                horizontalAlignment = Alignment.End,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                // 主钮单调用点：安装→安装中→已安装只换
                // 文案/状态不换组合槽，busy 不禁用（TV
                // 保焦）、已安装终态 TV 仍可聚焦，焦点
                // 不因分支切换/禁用而丢
                ModuleCapsuleButton(
                    text = when {
                        installing -> if (item.state ==
                            CatalogModuleState.UPDATE_AVAILABLE
                        ) {
                            "更新中…"
                        } else {
                            "安装中…"
                        }
                        item.state ==
                            CatalogModuleState.UPDATE_AVAILABLE ->
                            "更新"
                        item.state ==
                            CatalogModuleState.NOT_INSTALLED ->
                            if (item.error.isNotEmpty()) {
                                "重试"
                            } else {
                                "安装"
                            }
                        else -> "已安装"
                    },
                    prominent = installing ||
                        item.state != CatalogModuleState.INSTALLED,
                    busy = installing,
                    enabled = !installing &&
                        item.state != CatalogModuleState.INSTALLED,
                    keepFocusable =
                        item.state == CatalogModuleState.INSTALLED,
                    modifier = returnModifier("main"),
                    onClick = {
                        if (isTvCard) armedAction = "install"
                        onInstall()
                    },
                )
                if (installed != null && !installed.isCurrent) {
                    ModuleCapsuleButton(
                        text = "设为当前",
                        enabled = installed.enabled && !installing,
                        // 安装中本钮被禁用时 TV 仍保焦，
                        // 不因别钮 busy 连带丢焦
                        keepFocusable = installing,
                        modifier = returnModifier("setCurrent"),
                        onClick = {
                            if (isTvCard) armedAction = "current"
                            onSetCurrent(installed)
                        },
                    )
                }
            }
        }
    }
}

/** 已安装卡首页展示初值：显式设置优先，网飞猫
 *  ncat 没选过默认网格，其余默认推荐流。 */
/** 354 分组标题（非18+ / 18+，资源页与模块仓库共用）。 */
@Composable
private fun ModuleGroupTitle(text: String) {
    Text(
        text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
        color = tvSubColor(),
        modifier = Modifier.padding(start = 4.dp, top = 4.dp),
    )
}

/**
 * 354 大胶囊行（照 iOS 图）：「添加模块」「选择本地文件」
 * 「下载并安装」整行大胶囊；prominent 深底浅字，
 * 普通浅灰底。文字单行不截断。
 */
@Composable
private fun BigCapsuleRow(
    text: String,
    showPlus: Boolean = false,
    prominent: Boolean = false,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val fg = when {
        !enabled -> MaterialTheme.colorScheme.onSurfaceVariant
        prominent -> MaterialTheme.colorScheme.background
        else -> MaterialTheme.colorScheme.onSurface
    }
    val bg = when {
        prominent && enabled -> MaterialTheme.colorScheme.onSurface
        prominent -> MaterialTheme.colorScheme.onSurface
            .copy(alpha = 0.25f)
        LocalIsTv.current -> MaterialTheme.colorScheme.onSurface
            .copy(alpha = 0.16f)
        else -> iosCardColor()
    }
    Row(
        modifier.then(
            if (LocalIsTv.current) {
                Modifier.widthIn(min = 260.dp, max = 360.dp)
            } else {
                Modifier.fillMaxWidth()
            },
        ).height(if (LocalIsTv.current) 48.dp else 52.dp)
            .tvFocusHighlight(
                RoundedCornerShape(50),
                // prominent 实心底传反色框（同小胶囊口径），
                // 其余传 onSurface 框随深浅翻
                focusedBorderColor = when {
                    prominent && enabled && glassDark() ->
                        Color.Black.copy(alpha = 0.85f)
                    prominent && enabled ->
                        Color.White.copy(alpha = 0.95f)
                    else -> MaterialTheme.colorScheme.onSurface
                        .copy(alpha = 0.95f)
                },
            )
            .then(
                if (LocalIsTv.current || prominent) {
                    Modifier.clip(RoundedCornerShape(50))
                        .background(bg).border(
                            1.dp,
                            MaterialTheme.colorScheme.onSurface
                                .copy(alpha = 0.06f),
                            RoundedCornerShape(50),
                        )
                } else {
                    // 386 大胶囊行液态玻璃
                    Modifier.glassSurface(
                        RoundedCornerShape(50),
                        elevation = 2.dp, dense = true,
                    )
                },
            )
            .clickable(enabled = enabled) { onClick() }
            .padding(horizontal = 18.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
    ) {
        if (showPlus) {
            Canvas(Modifier.size(16.dp)) {
                val stroke = 2.dp.toPx()
                drawLine(
                    fg,
                    Offset(size.width / 2, 0f),
                    Offset(size.width / 2, size.height),
                    stroke, StrokeCap.Round,
                )
                drawLine(
                    fg,
                    Offset(0f, size.height / 2),
                    Offset(size.width, size.height / 2),
                    stroke, StrokeCap.Round,
                )
            }
            Spacer(Modifier.width(8.dp))
        }
        Text(
            text, fontSize = 16.sp,
            fontWeight = FontWeight.SemiBold,
            color = fg, maxLines = 1, softWrap = false,
        )
    }
}

/**
 * 资源页已安装模块卡（对齐 iOS ResourcesView 定版）：
 * 当前源整宽大卡、其余半宽紧凑块。块内只留名称/版本、
 * 启用开关、设为当前浅绿胶囊、右上角「…」菜单（卸载
 * 走既有二次确认弹窗）；模块登录/退出/同步历史与账号页
 * 重复，已从块内删掉（账号页当前源区已有，含多账号槽，
 * 非当前源先设为当前再去账号页，同 iOS 口径）。
 * 推荐流/网格只在「首页推荐设置」一处（对齐 iOS），
 * 资源页不摆首页展示分段；短视频模式紧凑一行小开关。
 * 更新胶囊保留（有新版时）。TV 无触摸菜单：卸载保留
 * 显式胶囊、启停保留胶囊钮保遥控焦点。
 */
@Composable
private fun InstalledModuleCard(
    module: UiModuleItem,
    adult: Boolean,
    storeUpdate: CatalogModuleItem?,
    isCurrentCard: Boolean = false,
    // 521 当前源在共用勾选集时挂「共用」徽标（手机）
    sharedBadge: Boolean = false,
    onSetCurrent: (UiModuleItem) -> Unit,
    onToggleEnabled: (UiModuleItem, Boolean) -> Unit,
    onRemoveRequest: (UiModuleItem) -> Unit,
    onUpdateRequest: (CatalogModuleItem) -> Unit,
    onSetShortVideoMode: (UiModuleItem, Boolean) -> Unit = { _, _ -> },
) {
    val m = module
    val isCurrentSource = m.isCurrent && m.enabled
    val isTvCard = LocalIsTv.current
    // 焦点交接：点设为当前/更新先武装（仅 TV），完成
    // 后原钮消失，交同卡停用/启用钮；目标获焦即消费。
    // 更新中 busy 不禁用被聚焦钮（ModuleCapsuleButton）
    var armedAction by remember { mutableStateOf<String?>(null) }
    var returnTick by remember { mutableStateOf(0) }
    var returnArmed by remember { mutableStateOf(false) }
    var menuExpanded by remember { mutableStateOf(false) }
    LaunchedEffect(isCurrentSource, storeUpdate == null) {
        if (armedAction == "current" && isCurrentSource) {
            returnArmed = true
            returnTick++
            armedAction = null
        }
        if (armedAction == "update" && storeUpdate == null) {
            returnArmed = true
            returnTick++
            armedAction = null
        }
    }
    // 同排等高填满（同 iOS 网格块 maxHeight 填满），
    // 内容顶对齐，短块不留参差底边
    GlassCard(
        Modifier.fillMaxWidth().fillMaxHeight(),
        radius = if (isCurrentCard) 20.dp else 14.dp,
    ) {
        Column(
            Modifier.padding(
                horizontal = when {
                    isTvCard -> 18.dp
                    isCurrentCard -> 16.dp
                    else -> 10.dp
                },
                vertical = when {
                    isTvCard -> 14.dp
                    isCurrentCard -> 14.dp
                    else -> 10.dp
                },
            ),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            // 名称行：名字独占权重，不再与大开关挤同一行
            // 截断（旧版「大师兄影…」「douyin · v1…」）；
            // 右上角只留「…」菜单（卸载二次确认）
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    m.name,
                    fontSize = when {
                        isTvCard -> 17.sp
                        isCurrentCard -> 17.sp
                        else -> 15.sp
                    },
                    color = tvTitleColor(),
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (isCurrentSource) CurrentBadge()
                if (sharedBadge) SharedBadge()
                if (adult) AdultBadge()
                if (!isTvCard) {
                    Box {
                        val dotColor = MaterialTheme.colorScheme
                            .onSurfaceVariant
                        Box(
                            Modifier.size(32.dp)
                                .clip(CircleShape)
                                .border(
                                    1.dp,
                                    MaterialTheme.colorScheme
                                        .onSurface
                                        .copy(alpha = 0.14f),
                                    CircleShape,
                                )
                                .clickable { menuExpanded = true }
                                .semantics {
                                    contentDescription = "更多操作"
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Canvas(Modifier.size(16.dp)) {
                                val r = 1.6.dp.toPx()
                                val cy = size.height / 2
                                listOf(0.22f, 0.5f, 0.78f)
                                    .forEach { fx ->
                                        drawCircle(
                                            color = dotColor,
                                            radius = r,
                                            center = Offset(
                                                size.width * fx, cy,
                                            ),
                                        )
                                    }
                            }
                        }
                        DropdownMenu(
                            expanded = menuExpanded,
                            onDismissRequest = {
                                menuExpanded = false
                            },
                        ) {
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        "卸载",
                                        color = MaterialTheme
                                            .colorScheme.error,
                                    )
                                },
                                onClick = {
                                    menuExpanded = false
                                    onRemoveRequest(m)
                                },
                            )
                        }
                    }
                }
            }
            // 版本 + 启用行（同 iOS 紧凑块第二行）：开关
            // 缩小档，不再 52dp 大开关占半块宽
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    listOf(
                        m.id,
                        m.version.takeIf { it.isNotBlank() }
                            ?.let { "v$it" } ?: "",
                    ).filter { it.isNotBlank() }
                        .joinToString(" · "),
                    fontSize = 12.sp,
                    color = tvSubColor(),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (isTvCard) {
                    ModuleCapsuleButton(
                        text = if (m.enabled) "停用" else "启用",
                        modifier = if (returnArmed) {
                            Modifier.onFocusChanged {
                                if (it.hasFocus) {
                                    returnArmed = false
                                }
                            }.tvInitialFocus(returnTick)
                        } else {
                            Modifier
                        },
                        onClick = {
                            onToggleEnabled(m, !m.enabled)
                        },
                    )
                } else {
                    // 紧凑块不摆「启用」标签：id · 版本 +
                    // 标签 + 开关半宽放不下会截断版本，
                    // 开关语义走无障碍名（当前大卡空间足，
                    // 保留标签同 iOS）
                    if (isCurrentCard) {
                        Text(
                            "启用", fontSize = 12.sp,
                            color = tvSubColor(),
                        )
                    }
                    GlassSwitch(
                        m.enabled, { onToggleEnabled(m, it) },
                        modifier = Modifier.size(
                            if (isCurrentCard) 46.dp else 42.dp,
                            if (isCurrentCard) 27.dp else 25.dp,
                        ).semantics {
                            contentDescription = "${m.name}启用开关"
                        },
                        style = lvGlassStyle(),
                    )
                }
            }
            // 动作行：只留设为当前浅绿胶囊（当前源显
            // 「当前使用中」状态胶囊）+ 更新（有新版时）；
            // TV 另加显式卸载胶囊保遥控可达
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (isCurrentSource) {
                    ModuleCapsuleButton(
                        text = "✓ 当前使用中",
                        green = true,
                        enabled = false,
                        keepFocusable = isTvCard,
                        onClick = {},
                    )
                } else {
                    ModuleCapsuleButton(
                        text = "设为当前",
                        green = true,
                        enabled = m.enabled,
                        onClick = {
                            if (isTvCard) armedAction = "current"
                            onSetCurrent(m)
                        },
                    )
                }
                if (storeUpdate != null) {
                    ModuleCapsuleButton(
                        text = if (storeUpdate.installing) {
                            "更新中…"
                        } else {
                            "更新 v" + storeUpdate.module.version
                        },
                        prominent = true,
                        busy = storeUpdate.installing,
                        enabled = !storeUpdate.installing,
                        onClick = {
                            if (isTvCard) armedAction = "update"
                            onUpdateRequest(storeUpdate)
                        },
                    )
                }
                if (isTvCard) {
                    Spacer(Modifier.weight(1f))
                    ModuleCapsuleButton(
                        text = "卸载", destructive = true,
                        onClick = { onRemoveRequest(m) },
                    )
                }
            }
            // 本地对齐 iOS（未发版）：推荐流/网格只在
            // 「首页推荐设置」一处切换，资源页删首页展示
            // 分段（含强制网格静态行），不重复不冲突。
            // 短视频模式（源声明开关）：紧凑一行小开关，
            // 只标签+开关，不摆说明撑高（同 iOS）
            // TV 短视频已删：资源页不再摆短视频模式开关
            if (m.hasShortVideo && !m.forcedGrid && !isTvCard) {
                Row(
                    Modifier
                        .tvFocusHighlight(RoundedCornerShape(12.dp))
                        .clickable {
                            onSetShortVideoMode(m, !m.shortVideoMode)
                        }
                        .padding(horizontal = 4.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement =
                        Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        "短视频模式", fontSize = 12.sp,
                        color = tvSubColor(),
                        modifier = Modifier.weight(1f),
                    )
                    if (isTvCard) {
                        Switch(
                            checked = m.shortVideoMode,
                            onCheckedChange = {
                                onSetShortVideoMode(m, it)
                            },
                            modifier = Modifier.focusProperties {
                                canFocus = false
                            },
                        )
                    } else {
                        GlassSwitch(
                            m.shortVideoMode,
                            { onSetShortVideoMode(m, it) },
                            modifier = Modifier.size(42.dp, 25.dp),
                            style = lvGlassStyle(),
                        )
                    }
                }
            }
        }
    }
}

/** 511 系统面容/指纹验证（API 28+ BiometricPrompt）：
 *  成功回调解锁，失败/不支持/取消回退密码输入。 */
private fun launchAdultBiometric(
    context: android.content.Context,
    // 自动弹出时不可用静默回退密码（不吓用户），
    // 手动点按时才说明设备没设面容/指纹
    silentUnavailable: Boolean = false,
    onSuccess: () -> Unit,
    onFallback: (String) -> Unit,
): android.os.CancellationSignal? {
    if (android.os.Build.VERSION.SDK_INT < 28) {
        onFallback(
            if (silentUnavailable) {
                ""
            } else {
                "设备不支持面容/指纹，只用密码"
            },
        )
        return null
    }
    // 没录面容/指纹的设备旧版直接弹系统验证必报错
    // 「系统验证未通过」，像输错了一样；先查可用性，
    // 不可用直接回退密码输入
    if (android.os.Build.VERSION.SDK_INT >= 29) {
        val can = runCatching {
            context.getSystemService(
                android.hardware.biometrics
                    .BiometricManager::class.java,
            )?.canAuthenticate()
        }.getOrNull()
        if (can != null && can !=
            android.hardware.biometrics.BiometricManager
                .BIOMETRIC_SUCCESS
        ) {
            onFallback(
                if (silentUnavailable) {
                    ""
                } else {
                    "设备未设置面容/指纹，请输入密码"
                },
            )
            return null
        }
    }
    val executor = androidx.core.content.ContextCompat
        .getMainExecutor(context)
    val prompt = android.hardware.biometrics
        .BiometricPrompt.Builder(context)
        .setTitle("解锁 18+ 站源")
        .setSubtitle("面容 / 指纹解锁")
        .setNegativeButton("使用密码", executor) { _, _ ->
            onFallback("")
        }
        .build()
    // 返回取消信号：弹窗关闭时调用方取消，防弹窗
    // 已关系统验证框才冒出来、成功回调解锁已取消
    // 的操作
    val signal = android.os.CancellationSignal()
    prompt.authenticate(
        signal,
        executor,
        object : android.hardware.biometrics
            .BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(
                result: android.hardware.biometrics
                    .BiometricPrompt.AuthenticationResult?,
            ) {
                onSuccess()
            }

            override fun onAuthenticationError(
                errorCode: Int,
                errString: CharSequence?,
            ) {
                // 用户点「使用密码」/主动取消不报错文案
                onFallback(
                    if (errorCode ==
                        13 || // BIOMETRIC_ERROR_NEGATIVE_BUTTON:框架BiometricPrompt无此常量,错误码13
                        errorCode ==
                        android.hardware.biometrics
                            .BiometricPrompt
                            .BIOMETRIC_ERROR_USER_CANCELED ||
                        errorCode ==
                        android.hardware.biometrics
                            .BiometricPrompt
                            .BIOMETRIC_ERROR_CANCELED
                    ) {
                        ""
                    } else {
                        errString?.toString()
                            ?.takeIf { it.isNotEmpty() }
                            ?.let {
                                "系统验证未通过（$it），请输入密码"
                            } ?: ""
                    },
                )
            }
        },
    )
    return signal
}

/**
 * 511 18+ 密码弹窗：mode=set 首次设置（取消开关保持
 * 关闭）/ verify 输入解锁（先走系统验证，失败回退
 * 密码；错三次回调 onFailThree）/ change 改密码
 * （先验旧密码）。密码只以加盐哈希存本机（AdultGate）。
 */
@Composable
private fun AdultPasswordDialog(
    mode: String,
    onDismiss: () -> Unit,
    onSuccess: () -> Unit,
    onFailThree: (() -> Unit)? = null,
    onSwitchPreferred: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val gate = remember {
        com.lvguo.video.data.AdultGate(context)
    }
    var draft by remember { mutableStateOf("") }
    var newDraft by remember { mutableStateOf("") }
    // TV 无系统键盘：遥控数字键盘输入（密码建议纯数字；
    // change 模式点哪个框数字就进哪个框）
    val isTv = LocalIsTv.current
    var editNew by remember { mutableStateOf(false) }
    // 输错次数读落盘值：关弹窗/杀进程重开不清零
    var fails by remember {
        mutableStateOf(gate.failedAttempts)
    }
    var notice by remember { mutableStateOf("") }
    // 没设密码绝不走指纹：开应用门在未设密码时旧版
    // 靠默认开的指纹直接解锁，绕过「首次开启必须
    // 先设密码」
    val biometricUsable = mode == "verify" &&
        gate.hasPassword && gate.biometricEnabled
    var biometricSignal by remember {
        mutableStateOf<android.os.CancellationSignal?>(null)
    }
    DisposableEffect(Unit) {
        onDispose { biometricSignal?.cancel() }
    }
    fun tryBiometric(silent: Boolean) {
        biometricSignal = launchAdultBiometric(
            context,
            silentUnavailable = silent,
            onSuccess = {
                gate.unlockByBiometric()
                Toast.makeText(
                    context,
                    "已解锁，7 天内显示 18+ 站源",
                    Toast.LENGTH_SHORT,
                ).show()
                onSuccess()
            },
            onFallback = { notice = it },
        )
    }
    // 自动走一次系统验证（组合期不写状态，旧版在
    // 组合中改 biometricTried 触发重组、效应被移出
    // 组合取消，靠回调侥幸工作）
    LaunchedEffect(Unit) {
        if (biometricUsable) tryBiometric(silent = true)
    }
    fun confirm() {
        when (mode) {
            "set" -> {
                when {
                    draft.isBlank() ->
                        notice = "请输入密码（至少 4 位）"
                    draft.length < 4 ->
                        notice = "密码至少 4 位"
                    gate.setPassword(draft) -> {
                        Toast.makeText(
                            context,
                            "已设置密码并解锁，7 天内显示 18+ 站源",
                            Toast.LENGTH_SHORT,
                        ).show()
                        onSuccess()
                    }
                    else -> notice = "设置失败，稍后重试"
                }
            }
            "change" -> {
                when {
                    draft.isEmpty() ->
                        notice = "请输入当前密码"
                    // 只验不解锁：新密码不合规/取消时
                    // 会话不能已解锁（旧版验对即解锁，
                    // 关弹窗重进资源页 18+ 已显示）
                    !gate.verify(
                        draft, unlockSession = false,
                    ) -> {
                        fails = gate.recordFailure()
                        notice = "当前密码错误（$fails/3）"
                        draft = ""
                        if (fails >= 3) onDismiss()
                    }
                    newDraft.length < 4 || newDraft.isBlank() ->
                        notice = "新密码至少 4 位"
                    // 521 改密码不续期：unlockSession=false
                    // 只换密码，unlockUntil 原样不动
                    gate.setPassword(
                        newDraft, unlockSession = false,
                    ) -> {
                        Toast.makeText(
                            context, "密码已修改，解锁期限不变",
                            Toast.LENGTH_SHORT,
                        ).show()
                        onSuccess()
                    }
                    else -> notice = "修改失败，稍后重试"
                }
            }
            else -> {
                when {
                    !gate.hasPassword ->
                        notice = "还没设置 18+ 密码，" +
                            "请切换到首选源后在资源页设置"
                    draft.isEmpty() ->
                        notice = "请输入密码"
                    gate.verify(draft) -> {
                        Toast.makeText(
                            context,
                            "已解锁，7 天内显示 18+ 站源",
                            Toast.LENGTH_SHORT,
                        ).show()
                        onSuccess()
                    }
                    else -> {
                        fails = gate.recordFailure()
                        notice = "密码错误（$fails/3）"
                        draft = ""
                        if (fails >= 3) {
                            onFailThree?.invoke()
                                ?: onDismiss()
                        }
                    }
                }
            }
        }
    }
    GlassAlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text(
                when (mode) {
                    "set" -> "设置 18+ 密码"
                    "change" -> "修改 18+ 密码"
                    else -> "输入 18+ 密码"
                },
            )
        },
        text = {
            Column(
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (mode == "set") {
                    Text(
                        "首次开启必须先设置密码，取消设置开关保持关闭。设置后解锁 7 天，7 天内显示 18+ 站源，过期重新隐藏。密码只以加盐哈希存在本机，不存明文。",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                    )
                }
                if (mode == "verify" && !gate.hasPassword) {
                    Text(
                        "还没设置 18+ 密码，不能解锁 18+ 源。请切换到首选源，再到资源页「显示 18+ 站源」设置密码。",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                    )
                }
                OutlinedTextField(
                    draft, { draft = it },
                    modifier = Modifier.onFocusChanged {
                        if (it.isFocused) editNew = false
                    },
                    placeholder = {
                        Text(
                            if (mode == "change") {
                                "当前密码"
                            } else {
                                "密码（至少 4 位）"
                            },
                        )
                    },
                    singleLine = true,
                    shape = RoundedCornerShape(18.dp),
                    colors = glassFieldColors(),
                    visualTransformation =
                        androidx.compose.ui.text.input
                            .PasswordVisualTransformation(),
                    keyboardOptions =
                        androidx.compose.foundation.text
                            .KeyboardOptions(
                                keyboardType =
                                    androidx.compose.ui.text
                                        .input.KeyboardType
                                        .Password,
                                imeAction =
                                    androidx.compose.ui.text
                                        .input.ImeAction.Done,
                            ),
                    keyboardActions =
                        androidx.compose.foundation.text
                            .KeyboardActions(
                                onDone = { confirm() },
                            ),
                )
                if (mode == "change") {
                    OutlinedTextField(
                        newDraft, { newDraft = it },
                        modifier = Modifier.onFocusChanged {
                            if (it.isFocused) editNew = true
                        },
                        placeholder = { Text("新密码（至少 4 位）") },
                        singleLine = true,
                        shape = RoundedCornerShape(18.dp),
                        colors = glassFieldColors(),
                        visualTransformation =
                            androidx.compose.ui.text.input
                                .PasswordVisualTransformation(),
                    )
                }
                if (isTv) {
                    Text(
                        "电视上用遥控数字键输入，密码建议设纯数字。",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                    )
                    TvNumericKeyboard(
                        onDigit = { digit ->
                            if (editNew && mode == "change") {
                                newDraft += digit
                            } else {
                                draft += digit
                            }
                        },
                        onDelete = {
                            if (editNew && mode == "change") {
                                newDraft = newDraft.dropLast(1)
                            } else {
                                draft = draft.dropLast(1)
                            }
                        },
                        onClear = {
                            if (editNew && mode == "change") {
                                newDraft = ""
                            } else {
                                draft = ""
                            }
                        },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                if (notice.isNotEmpty()) {
                    Text(
                        notice, fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
                if (biometricUsable && !isTv) {
                    TextButton(onClick = {
                        tryBiometric(silent = false)
                    }) { Text("面容 / 指纹解锁") }
                }
                if (onSwitchPreferred != null) {
                    TextButton(onClick = onSwitchPreferred) {
                        Text("忘记密码，切换到首选源")
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { confirm() }) {
                Text("确定")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("取消") }
        },
    )
}

/** 511 开应用 18+ 密码页：当前源为 18+ 时先解锁，
 *  输错三次或忘记密码切首选源（默认绿果视频）。 */
@Composable
fun AdultLaunchGateDialog(
    onUnlocked: () -> Unit,
    onSwitchPreferred: () -> Unit,
) {
    AdultPasswordDialog(
        mode = "verify",
        // 开应用门不许点空白绕过，只能解锁或切首选源
        onDismiss = {},
        onSuccess = onUnlocked,
        onFailThree = onSwitchPreferred,
        onSwitchPreferred = onSwitchPreferred,
    )
}

/**
 * 资源页（354 照 iOS 图分组）：本体顶部「添加模块」大
 * 胶囊行，点它才打开仓库界面（模块仓库非18+/18+分组、
 * 选择本地文件大胶囊、输入下载地址+下载并安装）；
 * 本体只放已安装模块，按非18+/18+分组标题。成人判定
 * 先认 UiModuleItem.adult（manifest 声明），仓库索引
 * 已拉到时再以索引 adult 兜底（本地装的模块不在索引
 * 里时靠前者）。卸载先确认并说明保留数据。
 * 登录/同步历史入口在账号页当前源区，资源块内不再重复
 * 摆（对齐 iOS）；推荐流/网格只在首页推荐设置一处。
 */
@Composable
fun ResourcesScreen(
    modules: List<UiModuleItem>,
    onBack: () -> Unit = {},
    onSetCurrent: (UiModuleItem) -> Unit = {},
    onToggleEnabled: (UiModuleItem, Boolean) -> Unit = { _, _ -> },
    onInstallFromUrl: (String) -> Unit = {},
    onInstallFromFile: () -> Unit = {},
    catalogItems: List<CatalogModuleItem> = emptyList(),
    catalogLoading: Boolean = false,
    catalogError: String = "",
    onRefreshCatalog: () -> Unit = {},
    onInstallCatalogModule: (CatalogModuleItem) -> Unit = {},
    onRemove: (UiModuleItem) -> Unit = {},
    onSetShortVideoMode: (UiModuleItem, Boolean) -> Unit = { _, _ -> },
    // 521 共用历史与收藏勾选集（手机单独成块用）。
    // ResourcesScreen 现有入参拿不到设置对象，默认值
    // 与 UiSettings 默认勾选（网飞猫+大师兄）一致；
    // MainActivity 需传
    // sharedHistorySources = appState.settings.sharedHistorySources
    // 才能跟随用户在设置里的改勾选。
    sharedHistorySources: Set<String> = setOf("ncat", "dsxys"),
    /** 527 合并源分组设置（资源界面设置）。 */
    activeSourceGroup: String = "video",
    groupVideoSources: List<String> =
        listOf("ncat", "dsxys", "omofun"),
    groupShortSources: List<String> = listOf("lvguo", "xifan"),
    onSwitchGroup: (String) -> Unit = {},
    onToggleGroupMember: (String, String, Boolean) -> Unit =
        { _, _, _ -> },
) {
    val isTv = LocalIsTv.current
    var showStore by remember { mutableStateOf(false) }
    var installUrl by remember { mutableStateOf("") }
    var pendingRemoveModule by remember {
        mutableStateOf<UiModuleItem?>(null)
    }
    // 511 18+ 站源门（照 iOS 资源页底卡）：显示开关+
    // 密码/指纹/首选源/改密码，默认隐藏，521 解锁 7 天
    val adultContext = LocalContext.current
    val adultGate = remember {
        com.lvguo.video.data.AdultGate(adultContext)
    }
    var adultDialogMode by remember {
        mutableStateOf<String?>(null)
    }
    var adultTick by remember { mutableStateOf(0) }
    // 521 判定改读实例落盘期限（refreshSession 顺带
    // 同步 companion 镜像给 AppState）：弹窗开关/
    // 本地开关动作靠 adultDialogMode+adultTick 触发
    // 重读，不再直读静态量（重启后静态量靠构造同步，
    // 过期后静态量可能仍 true，实例期限才是真值）
    val adultUnlocked = remember(adultTick, adultDialogMode) {
        adultGate.refreshSession()
    }
    adultDialogMode?.let { mode ->
        AdultPasswordDialog(
            mode = mode,
            onDismiss = { adultDialogMode = null },
            onSuccess = {
                adultDialogMode = null
                // 解锁三路已在 AdultGate 内写 7 天期限
                // 并同步镜像，这里只刷新判定重读
                adultGate.refreshSession()
                adultTick++
            },
            onFailThree = {
                adultDialogMode = null
                // 当前源就是 18+ 且错三次：回首选源
                val current = modules.firstOrNull {
                    it.isCurrent && it.enabled
                }
                if (current != null &&
                    (current.adult || catalogItems.any {
                        it.module.id == current.id &&
                            it.module.adult
                    })
                ) {
                    // 成人判定含仓库索引兜底：manifest
                    // 没声明但索引标 18+ 的源不能当首选
                    // 回退落点（旧版只看 it.adult）
                    fun isAdultPref(m: UiModuleItem) =
                        m.adult || catalogItems.any {
                            it.module.id == m.id &&
                                it.module.adult
                        }
                    val pref = modules.firstOrNull {
                        it.id == adultGate.preferredSourceId &&
                            it.enabled && !isAdultPref(it)
                    } ?: modules.firstOrNull {
                        it.id ==
                            com.lvguo.video.data.AdultGate
                                .DEFAULT_PREFERRED &&
                            it.enabled && !isAdultPref(it)
                    } ?: modules.firstOrNull {
                        it.enabled && !isAdultPref(it)
                    }
                    pref?.let { onSetCurrent(it) }
                }
            },
        )
    }
    // 模块商店（289）：行状态/安装中/失败全在 AppState
    // 强通道发布，UI 只留成人确认；打开资源页刷新一次
    // 索引（动态目录，模块更新自动出现；已安装分组的
    // 成人判定也靠它兜底）
    var pendingAdultInstall by remember {
        mutableStateOf<CatalogModuleItem?>(null)
    }
    LaunchedEffect(Unit) { onRefreshCatalog() }
    // 354 仓库界面里按系统返回先回资源页本体，不直接关页
    BackHandler(enabled = showStore) { showStore = false }
    fun startStoreInstall(item: CatalogModuleItem) {
        onInstallCatalogModule(item)
    }
    fun requestStoreInstall(item: CatalogModuleItem) {
        if (item.module.adult) {
            pendingAdultInstall = item
        } else {
            startStoreInstall(item)
        }
    }
    pendingAdultInstall?.let { item ->
        GlassAlertDialog(
            onDismissRequest = { pendingAdultInstall = null },
            title = { Text("安装成人模块「${item.module.name}」？") },
            text = {
                Text(
                    "该模块含成人内容（18+）。确认你已成年，" +
                        "且只从可信来源安装模块。",
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    pendingAdultInstall = null
                    startStoreInstall(item)
                }) { Text("确认安装") }
            },
            dismissButton = {
                TextButton(onClick = { pendingAdultInstall = null }) {
                    Text("取消")
                }
            },
        )
    }

    pendingRemoveModule?.let { m ->
        GlassAlertDialog(
            onDismissRequest = { pendingRemoveModule = null },
            title = { Text("卸载「${m.name}」？") },
            text = {
                Text(
                    "观看记录和已下载视频会保留，重新安装前不显示；" +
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

    val catalogAdultIds = catalogItems
        .filter { it.module.adult }
        .map { it.module.id }
        .toSet()
    fun isAdultModule(m: UiModuleItem): Boolean =
        m.adult || m.id in catalogAdultIds

    if (showStore) {
        // 354 仓库界面：模块仓库非18+/18+分组，随后选择
        // 本地文件大胶囊、输入下载地址+下载并安装
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        Column(
            Modifier.widthIn(max = if (isTv) 1280.dp else 10000.dp)
                .fillMaxSize()
                .then(if (isTv) Modifier else Modifier.lvEntrance()),
        ) {
            Box(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            ) {
                Box(Modifier.align(Alignment.CenterStart)) {
                    GlassChip(
                        "返回",
                        modifier = Modifier.tvInitialFocus(),
                    ) { showStore = false }
                }
                Text(
                    "添加模块",
                    fontSize = if (isTv) 24.sp else 19.sp,
                    fontWeight = FontWeight.Bold,
                    color = tvTitleColor(),
                    modifier = Modifier.align(
                        if (isTv) Alignment.CenterStart
                        else Alignment.Center,
                    ).then(
                        if (isTv) Modifier.padding(start = 96.dp)
                        else Modifier,
                    ),
                )
                Box(Modifier.align(Alignment.CenterEnd)) {
                    GlassChip("完成") { onBack() }
                }
            }
            LazyVerticalGrid(
                columns = GridCells.Fixed(if (isTv) 2 else 1),
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(
                    start = if (isTv) 32.dp else 16.dp,
                    end = if (isTv) 32.dp else 16.dp,
                    top = 8.dp, bottom = if (isTv) 32.dp else 96.dp,
                ),
                horizontalArrangement = Arrangement.spacedBy(
                    if (isTv) 14.dp else 10.dp,
                ),
                verticalArrangement = Arrangement.spacedBy(
                    if (isTv) 14.dp else 10.dp,
                ),
            ) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Row(
                        Modifier.padding(start = 4.dp, top = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "模块仓库", fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = tvSubColor(),
                            modifier = Modifier.weight(1f),
                        )
                        GlassChip("刷新") { onRefreshCatalog() }
                    }
                }
                if (catalogLoading && catalogItems.isEmpty()) {
                    item(span = { GridItemSpan(maxLineSpan) }) {
                        Row(
                            Modifier.padding(4.dp),
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            CircularProgressIndicator(
                                Modifier.size(18.dp),
                                strokeWidth = 2.dp,
                            )
                            Spacer(Modifier.width(10.dp))
                            Text(
                                "正在拉取模块索引…", fontSize = 14.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                    }
                } else if (catalogError.isNotEmpty() &&
                    catalogItems.isEmpty()
                ) {
                    item(span = { GridItemSpan(maxLineSpan) }) {
                        GlassCard(Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(16.dp)) {
                                Text(
                                    "模块索引拉取失败",
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                Spacer(Modifier.height(4.dp))
                                Text(
                                    catalogError, fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                    maxLines = 3,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Spacer(Modifier.height(10.dp))
                                Button(
                                    onClick = onRefreshCatalog,
                                    modifier = Modifier
                                        .tvFocusHighlight(
                                            RoundedCornerShape(50),
                                        ),
                                ) {
                                    Text("重试")
                                }
                            }
                        }
                    }
                } else if (catalogItems.isEmpty()) {
                    item(span = { GridItemSpan(maxLineSpan) }) {
                        Text(
                            "商店暂无模块。", fontSize = 14.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier.padding(4.dp),
                        )
                    }
                }
                if (catalogError.isNotEmpty() &&
                    catalogItems.isNotEmpty()
                ) {
                    item(span = { GridItemSpan(maxLineSpan) }) {
                        Text(
                            "索引刷新失败，显示上次列表：$catalogError",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.error,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(4.dp),
                        )
                    }
                }
                val normalCatalog = catalogItems
                    .filter { !it.module.adult }
                val adultCatalog = catalogItems
                    .filter { it.module.adult }
                if (normalCatalog.isNotEmpty()) {
                    item(span = { GridItemSpan(maxLineSpan) }) { ModuleGroupTitle("非18+") }
                    items(
                        normalCatalog,
                        key = { "s-" + it.module.id },
                    ) { item ->
                        StoreModuleCard(
                            item = item,
                            installed = modules.firstOrNull {
                                it.id == item.module.id
                            },
                            onInstall = { requestStoreInstall(item) },
                            onSetCurrent = onSetCurrent,
                        )
                    }
                }
                // 18+ 默认隐藏含仓库：未解锁不露 18+
                // 模块名/安装/设为当前（旧版已安装隐藏
                // 了、仓库却全露，定规只做了一半）；
                // 开启「显示 18+ 站源」输密码后才显示
                if (adultCatalog.isNotEmpty() && adultUnlocked) {
                    item(span = { GridItemSpan(maxLineSpan) }) { ModuleGroupTitle("18+") }
                    items(
                        adultCatalog,
                        key = { "s-" + it.module.id },
                    ) { item ->
                        StoreModuleCard(
                            item = item,
                            installed = modules.firstOrNull {
                                it.id == item.module.id
                            },
                            onInstall = { requestStoreInstall(item) },
                            onSetCurrent = onSetCurrent,
                        )
                    }
                } else if (adultCatalog.isNotEmpty()) {
                    item(span = { GridItemSpan(maxLineSpan) }) {
                        Text(
                            "18+ 模块已按默认隐藏。回资源页开启" +
                                "「显示 18+ 站源」并输入密码后显示。",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier.padding(4.dp),
                        )
                    }
                }
                if (!isTv) {
                    item(span = { GridItemSpan(maxLineSpan) }) {
                        BigCapsuleRow("选择本地文件") {
                            onInstallFromFile()
                        }
                    }
                    item(span = { GridItemSpan(maxLineSpan) }) { ModuleGroupTitle("输入下载地址") }
                }
                if (!isTv) item(span = { GridItemSpan(maxLineSpan) }) {
                    // 352 URL 框独占一行，不再被按钮挤成窄高框
                    Column(
                        verticalArrangement =
                            Arrangement.spacedBy(8.dp),
                    ) {
                        OutlinedTextField(
                            installUrl, { installUrl = it },
                            Modifier.fillMaxWidth(),
                            placeholder = {
                                Text("模块包 URL（.zip）")
                            },
                            singleLine = true,
                            shape = RoundedCornerShape(18.dp),
                            colors = glassFieldColors(),
                        )
                        BigCapsuleRow(
                            "下载并安装",
                            prominent = true,
                            enabled = installUrl.isNotBlank(),
                        ) {
                            onInstallFromUrl(installUrl.trim())
                            installUrl = ""
                        }
                    }
                }
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Text(
                        "模块来自 GitHub 仓库，更新后这里会出现「更新」。",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 4.dp),
                    )
                }
            }
        }
        }
        return
    }

    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
    Column(
        Modifier.widthIn(max = if (isTv) 1280.dp else 10000.dp)
            .fillMaxSize()
            .then(if (isTv) Modifier else Modifier.lvEntrance()),
    ) {
        // 319 对齐 iOS 截图：标题居中，右上「完成」胶囊
        Box(
            Modifier.fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            Text(
                if (isTv) "资源" else "我的资源",
                fontSize = if (isTv) 24.sp else 19.sp,
                fontWeight = FontWeight.Bold,
                color = tvTitleColor(),
                modifier = Modifier.align(
                    if (isTv) Alignment.CenterStart
                    else Alignment.Center,
                ),
            )
            Box(Modifier.align(Alignment.CenterEnd)) {
                GlassChip("完成") { onBack() }
            }
        }
        LazyVerticalGrid(
            columns = GridCells.Fixed(2),
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(
                start = if (isTv) 32.dp else 16.dp,
                end = if (isTv) 32.dp else 16.dp,
                top = 8.dp, bottom = if (isTv) 32.dp else 96.dp,
            ),
            horizontalArrangement = Arrangement.spacedBy(
                if (isTv) 14.dp else 10.dp,
            ),
            verticalArrangement = Arrangement.spacedBy(
                if (isTv) 14.dp else 10.dp,
            ),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                // 354 顶部「添加模块」大胶囊行，点它才打开
                // 仓库界面（进页顺带刷新一次索引）；TV 改正常
                // 胶囊钮居左，不再整条拉满
                Box(
                    Modifier.fillMaxWidth(),
                    contentAlignment = if (isTv) {
                        Alignment.CenterStart
                    } else {
                        Alignment.Center
                    },
                ) {
                    BigCapsuleRow(
                        "添加模块", showPlus = true,
                        modifier = Modifier.tvInitialFocus(),
                    ) {
                        showStore = true
                        onRefreshCatalog()
                    }
                }
            }
            // 527 分组设置：两组一键切换+成员勾选，
            // 源后台全自动（缺失默认源自动安装）
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column {
                    ModuleGroupTitle("合并源分组")
                    listOf(
                        Triple(
                            "video", "绿果视频", groupVideoSources,
                        ),
                        Triple(
                            "short", "绿果短剧", groupShortSources,
                        ),
                    ).forEach { (gid, gname, members) ->
                        SwitchRow(
                            gname,
                            if (activeSourceGroup == gid) {
                                "当前分组 · 成员 " +
                                    members.size + " 个源"
                            } else {
                                "点按切换到此分组"
                            },
                            activeSourceGroup == gid,
                        ) { if (it) onSwitchGroup(gid) }
                        modules.filter {
                            !isAdultModule(it)
                        }.forEach { m ->
                            SwitchRow(
                                "　" + m.name.ifEmpty { m.id },
                                if (m.id in members) {
                                    "已加入$gname"
                                } else {
                                    "未加入$gname"
                                },
                                m.id in members,
                            ) { checked ->
                                onToggleGroupMember(
                                    gid, m.id, checked,
                                )
                            }
                        }
                        members.filter { id ->
                            modules.none { it.id == id }
                        }.forEach { id ->
                            Text(
                                "　" + when (id) {
                                    "ncat" -> "网飞猫"
                                    "dsxys" -> "大师兄"
                                    "omofun" -> "动漫共和国"
                                    "lvguo" -> "绿果视频"
                                    "xifan" -> "西饭短剧"
                                    else -> id
                                } + "（未安装，将自动安装）",
                                fontSize = 13.sp,
                                color = MaterialTheme
                                    .colorScheme.onSurfaceVariant,
                                modifier = Modifier
                                    .padding(horizontal = 20.dp),
                            )
                        }
                    }
                }
            }
            if (modules.isEmpty()) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Text(
                        if (isTv) {
                            "还没有安装站源模块。点「添加模块」从模块仓库安装。"
                        } else {
                            "还没有安装站源模块。点「添加模块」，选择本地文件或输入下载地址安装。"
                        },
                        fontSize = 15.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                        modifier = Modifier.padding(4.dp),
                    )
                }
            }
            // 当前源整宽大卡置顶、其余紧凑两列（对齐
            // iOS 定版）；18+ 默认隐藏，当前源为未解锁
            // 18+ 时只给占位说明、连名字都不露（同 iOS
            // currentSourceSection），还没有当前源也给
            // 一行说明。当前徽标口径 isCurrent + enabled
            val currentModule = modules.firstOrNull {
                it.isCurrent && it.enabled
            }
            val currentHiddenAdult = currentModule != null &&
                isAdultModule(currentModule) && !adultUnlocked
            val visibleCurrent = currentModule?.takeIf {
                !currentHiddenAdult
            }
            val normalModules = modules.filter {
                !isAdultModule(it) && it.id != visibleCurrent?.id
            }
            val adultModules = modules.filter {
                isAdultModule(it) && it.id != visibleCurrent?.id
            }
            // 521 共用源单独块（仅手机，TV 分支原样）：
            // 已装非 18+ 且在勾选集的源进「共用历史与
            // 收藏」块并从普通组摘出；当前源已在置顶
            // 大卡（共用时挂徽标），不重复进块。默认
            // 勾选但未装的给说明行，装好自动进块。
            val sharedModules = if (isTv) {
                emptyList()
            } else {
                normalModules.filter {
                    it.id in sharedHistorySources
                }
            }
            val otherNormalModules = if (isTv) {
                normalModules
            } else {
                normalModules.filter {
                    it.id !in sharedHistorySources
                }
            }
            val missingSharedIds = if (isTv) {
                emptyList()
            } else {
                sharedHistorySources.filter { id ->
                    modules.none { it.id == id }
                }
            }
            if (currentHiddenAdult) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Text(
                        "当前源为 18+ 源，已按默认隐藏。开启下方" +
                            "「显示 18+ 站源」并输入密码后显示。",
                        fontSize = 14.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                        modifier = Modifier.padding(4.dp),
                    )
                }
            } else if (visibleCurrent == null &&
                modules.isNotEmpty()
            ) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Text(
                        "还没有当前源，从下方选择一个源设为当前。",
                        fontSize = 14.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                        modifier = Modifier.padding(4.dp),
                    )
                }
            }
            visibleCurrent?.let { current ->
                item(
                    span = { GridItemSpan(maxLineSpan) },
                    key = "current-" + current.id,
                ) {
                    InstalledModuleCard(
                        module = current,
                        adult = isAdultModule(current),
                        storeUpdate = catalogItems
                            .firstOrNull { it.module.id == current.id }
                            ?.takeIf {
                                it.state == CatalogModuleState
                                    .UPDATE_AVAILABLE
                            },
                        isCurrentCard = true,
                        sharedBadge = !isTv &&
                            current.id in sharedHistorySources &&
                            !isAdultModule(current),
                        onSetCurrent = onSetCurrent,
                        onToggleEnabled = onToggleEnabled,
                        onSetShortVideoMode = onSetShortVideoMode,
                        onRemoveRequest = {
                            pendingRemoveModule = it
                        },
                        onUpdateRequest = { requestStoreInstall(it) },
                    )
                }
            }
            if (!isTv && (sharedModules.isNotEmpty() ||
                    missingSharedIds.isNotEmpty())
            ) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    ModuleGroupTitle("共用历史与收藏")
                }
                items(
                    sharedModules,
                    key = { "shared-" + it.id },
                ) { m ->
                    InstalledModuleCard(
                        module = m,
                        adult = false,
                        storeUpdate = catalogItems
                            .firstOrNull { it.module.id == m.id }
                            ?.takeIf {
                                it.state == CatalogModuleState
                                    .UPDATE_AVAILABLE
                            },
                        onSetCurrent = onSetCurrent,
                        onToggleEnabled = onToggleEnabled,
                        onSetShortVideoMode = onSetShortVideoMode,
                        onRemoveRequest = {
                            pendingRemoveModule = it
                        },
                        onUpdateRequest = { requestStoreInstall(it) },
                    )
                }
                if (missingSharedIds.isNotEmpty()) {
                    item(span = { GridItemSpan(maxLineSpan) }) {
                        Text(
                            "默认勾选共用的" +
                                missingSharedIds.joinToString("、") { id ->
                                    when (id) {
                                        "ncat" -> "网飞猫"
                                        "dsxys" -> "大师兄"
                                        else -> id
                                    }
                                } +
                                "尚未安装，安装后自动进入共用块，" +
                                "历史与收藏与共用源互通。",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier.padding(4.dp),
                        )
                    }
                }
            }
            if (otherNormalModules.isNotEmpty()) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    ModuleGroupTitle(
                        if (isTv) {
                            "已安装模块 · 非 18+"
                        } else {
                            "其他已安装"
                        },
                    )
                }
                items(
                    otherNormalModules,
                    key = { "m-" + it.id },
                ) { m ->
                    InstalledModuleCard(
                        module = m,
                        adult = false,
                        storeUpdate = catalogItems
                            .firstOrNull { it.module.id == m.id }
                            ?.takeIf {
                                it.state == CatalogModuleState
                                    .UPDATE_AVAILABLE
                            },
                        onSetCurrent = onSetCurrent,
                        onToggleEnabled = onToggleEnabled,
                        onSetShortVideoMode = onSetShortVideoMode,
                        onRemoveRequest = {
                            pendingRemoveModule = it
                        },
                        onUpdateRequest = { requestStoreInstall(it) },
                    )
                }
            }
            if (adultModules.isNotEmpty() && adultUnlocked) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    ModuleGroupTitle("已安装模块 · 18+")
                }
                items(
                    adultModules,
                    key = { "m-" + it.id },
                ) { m ->
                    InstalledModuleCard(
                        module = m,
                        adult = true,
                        storeUpdate = catalogItems
                            .firstOrNull { it.module.id == m.id }
                            ?.takeIf {
                                it.state == CatalogModuleState
                                    .UPDATE_AVAILABLE
                            },
                        onSetCurrent = onSetCurrent,
                        onToggleEnabled = onToggleEnabled,
                        onSetShortVideoMode = onSetShortVideoMode,
                        onRemoveRequest = {
                            pendingRemoveModule = it
                        },
                        onUpdateRequest = { requestStoreInstall(it) },
                    )
                }
            }
            // 18+ 密码隔离两端同口径：TV 也默认隐藏、
            // 输密码才显示（旧版 TV 整卡隐藏且 18+ 全露）
            run {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Column {
                        Text(
                            "18+ 站源",
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier.padding(
                                start = 4.dp, top = 14.dp,
                                bottom = 6.dp,
                            ),
                        )
                        AboutCard(horizontalPadding = 0.dp) {
                            SwitchRow(
                                "显示 18+ 站源",
                                if (adultUnlocked) {
                                    "已解锁 7 天，关闭立即隐藏，" +
                                        "过期后重新隐藏"
                                } else {
                                    "开启需输入密码，默认隐藏，" +
                                        "解锁后显示 7 天"
                                },
                                checked = adultUnlocked,
                                grouped = true,
                            ) { on ->
                                if (on) {
                                    adultDialogMode =
                                        if (adultGate.hasPassword) {
                                            "verify"
                                        } else {
                                            "set"
                                        }
                                } else {
                                    // 521 关开关立即隐藏并
                                    // 清零 7 天期限
                                    adultGate.lock()
                                    Toast.makeText(
                                        adultContext,
                                        "已关闭，18+ 站源立即隐藏",
                                        Toast.LENGTH_SHORT,
                                    ).show()
                                    adultTick++
                                }
                            }
                            if (!isTv) AboutDivider()
                            if (!isTv) SwitchRow(
                                "面容 / 指纹解锁",
                                "开启后先走系统验证，失败回退密码；设备不支持时自动只用密码",
                                checked = remember(adultTick) {
                                    adultGate.biometricEnabled
                                },
                                grouped = true,
                            ) { on ->
                                adultGate.biometricEnabled = on
                                adultTick++
                            }
                            AboutDivider()
                            val prefOptions = remember(
                                modules, adultTick, catalogItems,
                            ) {
                                // 只给启用且非 18+ 的源（含
                                // 索引成人判定）：选了停用/
                                // 成人源实际回退别处，界面
                                // 却显已选，误导
                                val opts = modules
                                    .filter {
                                        it.enabled &&
                                            !isAdultModule(it)
                                    }
                                    .map { it.id to it.name }
                                if (opts.none {
                                        it.first ==
                                            com.lvguo.video.data
                                                .AdultGate
                                                .DEFAULT_PREFERRED
                                    }
                                ) {
                                    listOf(
                                        com.lvguo.video.data
                                            .AdultGate
                                            .DEFAULT_PREFERRED to
                                            "绿果视频",
                                    ) + opts
                                } else {
                                    opts
                                }
                            }
                            ChoiceRow(
                                "首选源",
                                prefOptions.firstOrNull {
                                    it.first ==
                                        adultGate
                                            .preferredSourceId
                                }?.second ?: "绿果视频",
                                prefOptions,
                                grouped = true,
                                subtitle =
                                    "当前源为 18+ 时开应用输错三次密码，自动切换到首选源",
                            ) { key ->
                                adultGate.preferredSourceId = key
                                adultTick++
                            }
                            AboutDivider()
                            ValueRow(
                                "修改 18+ 密码",
                                if (adultGate.hasPassword) {
                                    "先验当前密码，再设新密码"
                                } else {
                                    "还没设密码，点此设置"
                                },
                                grouped = true,
                            ) {
                                adultDialogMode =
                                    if (adultGate.hasPassword) {
                                        "change"
                                    } else {
                                        "set"
                                    }
                            }
                        }
                        Text(
                            "18+ 源默认不显示；没设密码不许开启，首次开启必须先设置密码，取消设置开关保持关闭。密码只以加盐哈希存在本机，不存明文。指纹、输对密码或首次设密码后解锁 7 天，7 天内重启应用也显示，过期后重新隐藏需再次解锁；关闭开关立即隐藏并清零期限，改密码不延长解锁期限。忘记密码时，可在开应用的密码页切换到首选源。",
                            fontSize = 12.sp, lineHeight = 17.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier.padding(
                                horizontal = 4.dp, vertical = 6.dp,
                            ),
                        )
                    }
                }
            }
        }
    }
    }
}

/** 521 共用徽标：当前源在共用勾选集时挂（浅蓝胶囊）。 */
@Composable
private fun SharedBadge() {
    Box(
        Modifier.clip(RoundedCornerShape(50))
            .background(Color(0xFF0A84FF).copy(alpha = 0.16f))
            .padding(horizontal = 6.dp, vertical = 2.dp),
    ) {
        Text(
            "共用", fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (glassDark()) {
                Color(0xFF64D2FF)
            } else {
                Color(0xFF0066CC)
            },
        )
    }
}

/** 当前源徽标（同 iOS「当前」浅绿胶囊）。 */
@Composable
private fun CurrentBadge() {
    Box(
        Modifier.clip(RoundedCornerShape(50))
            .background(Color(0xFF34C759).copy(alpha = 0.16f))
            .padding(horizontal = 6.dp, vertical = 2.dp),
    ) {
        Text(
            "当前", fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (glassDark()) {
                Color(0xFF30D158)
            } else {
                Color(0xFF0D8C40)
            },
        )
    }
}
