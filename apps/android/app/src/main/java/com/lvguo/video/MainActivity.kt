package com.lvguo.video

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import android.app.Activity
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.view.KeyEvent
import android.view.MotionEvent
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Snackbar
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.zIndex
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.contentDescription
import androidx.core.content.FileProvider
import com.lvguo.video.data.AppState
import com.lvguo.video.ui.DetailScreen
import com.lvguo.video.ui.DiagnosticsScreen
import com.lvguo.video.ui.DownloadsScreen
import com.lvguo.video.ui.lvGlassStyle
import com.lvguo.video.ui.LvReflection
import com.lvguo.video.ui.GlassButton
import com.lvguo.video.ui.KyantBottomTabs
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.lvguo.video.ui.glassSurface
import com.lvguo.video.ui.LvMotion
import com.lvguo.video.ui.lvMotionDuration
import com.lvguo.video.ui.HistoryScreen
import com.lvguo.video.ui.LibraryScreen
import com.lvguo.video.ui.FollowsScreen
import com.lvguo.video.ui.UiChapter
import com.lvguo.video.ui.UiHistoryItem
import com.lvguo.video.ui.HomeMode
import com.lvguo.video.ui.HomeScreen
import com.lvguo.video.ui.LocalIsPad
import com.lvguo.video.ui.LocalIsTv
import com.lvguo.video.ui.LocalGridDensity
import com.lvguo.video.ui.LocalTvGridDensity
import com.lvguo.video.ui.LoginWebViewScreen
import com.lvguo.video.ui.TvImmersiveBackground
import com.lvguo.video.ui.WebPlaybackScreen
import com.lvguo.video.ui.SmsLoginDialog
import com.lvguo.video.ui.MineScreen
import com.lvguo.video.ui.PipController
import com.lvguo.video.ui.PlayRequest
import com.lvguo.video.ui.PlayerScreen
import com.lvguo.video.ui.ResourcesScreen
import com.lvguo.video.ui.AdultLaunchGateDialog
import com.lvguo.video.ui.UiDrama
import com.lvguo.video.ui.rememberDisplayMode
import com.lvguo.video.ui.tvBlockFocus
import com.lvguo.video.ui.tvContentExitUpToTab
import com.lvguo.video.ui.tvGradientBackground
import com.lvguo.video.ui.TvNavFocusGate
import com.lvguo.video.ui.TvBringIntoViewSpec
import com.lvguo.video.ui.tvFocusHighlight
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File

enum class Tab(val label: String, val icon: com.lvguo.video.ui.LvIcon) {
    HOME("首页", com.lvguo.video.ui.LvIcon.HOUSE),
    HISTORY("历史", com.lvguo.video.ui.LvIcon.HISTORY),
    FAVORITES("收藏", com.lvguo.video.ui.LvIcon.STAR_FILL),
    FOLLOWS("追剧", com.lvguo.video.ui.LvIcon.HEART_FILL), // 460 对 iOS heart.fill，原与收藏同星形
    DOWNLOADS("下载", com.lvguo.video.ui.LvIcon.DOWNLOAD),
    MINE("我的", com.lvguo.video.ui.LvIcon.PERSON),
}

class MainActivity : ComponentActivity() {
    private val appState by lazy { AppState(this) }
    private var resumeNonce by mutableStateOf(0)
    // 286 PiP 出口信号：点窗回 App（restore）与点 X 关闭
    // 在回调当帧分不清，延迟判定后分别递增，LvguoApp
    // 据此转详情+小窗续播或清播放页停播
    private var pipRestoreNonce by mutableStateOf(0)
    private var pipClosedNonce by mutableStateOf(0)

    private val installFileLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null) appState.installFromUri(uri)
        }

    private val restoreFileLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null) appState.restoreFromUri(uri)
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 边到边（修顶白条/底条）：此前主题只写了状态栏/导航栏
        // 透明，却没关 decorFitsSystemWindows，内容被系统栏挤在
        // 中间、栏区露出 windowBackground 白条，feed 视频也铺不
        // 到栏下。双栏全透明（导航栏不用默认 scrim，否则视频上
        // 压一条半透明白/黑带）、关系统对比度强制衬底；栏图标
        // 明暗按当前屏在 LvguoApp 里动态切（feed/播放器深底用
        // 浅图标，内容页随主题）。
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.auto(
                android.graphics.Color.TRANSPARENT,
                android.graphics.Color.TRANSPARENT,
            ),
            navigationBarStyle = SystemBarStyle.auto(
                android.graphics.Color.TRANSPARENT,
                android.graphics.Color.TRANSPARENT,
            ),
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }
        com.lvguo.video.data.LvHaptics.init(this)
        appState.load()
        com.lvguo.video.data.LvHaptics.enabled =
            appState.settings.hapticFeedback
        // libmpv 后台预热进池（256）：首播免引擎 init 等待
        com.lvguo.video.playback.MpvEngine.prewarm(this)
        handleDeepLink(intent)
        // 通知权限（API 33+）只在推送设置开启时请求：
        // 推送关着不弹权限框（下载前台服务照常跑，通知
        // 不展示）；设置里打开推送时 LvguoApp 再请求
        if (appState.settings.pushEnabled &&
            android.os.Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(
                android.Manifest.permission.POST_NOTIFICATIONS,
            ) != android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(
                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7,
            )
        }
        setContent {
            LvguoApp(
                appState = appState,
                onInstallFromFile = { installFileLauncher.launch(arrayOf("*/*")) },
                onRestoreFromFile = {
                    restoreFileLauncher.launch(arrayOf("application/json", "*/*"))
                },
                onShare = { drama -> shareDrama(drama) },
                onShareFile = { path -> shareFile(path) },
                resumeNonce = resumeNonce,
                pipRestoreNonce = pipRestoreNonce,
                pipClosedNonce = pipClosedNonce,
            )
        }
    }

    // 309 滑动不震：只认点按（按下后位移不超触摸阈值、
    // 抬起时震），滑动/拖拽/多指手势全程不震
    private var hapticDownX = 0f
    private var hapticDownY = 0f
    private var hapticTapCandidate = false

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        val slop = android.view.ViewConfiguration.get(this)
            .scaledTouchSlop.toFloat()
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                hapticDownX = ev.x
                hapticDownY = ev.y
                hapticTapCandidate = true
            }
            MotionEvent.ACTION_POINTER_DOWN ->
                hapticTapCandidate = false
            MotionEvent.ACTION_MOVE -> {
                if (kotlin.math.abs(ev.x - hapticDownX) > slop ||
                    kotlin.math.abs(ev.y - hapticDownY) > slop
                ) {
                    hapticTapCandidate = false
                }
            }
            MotionEvent.ACTION_UP -> {
                if (hapticTapCandidate) {
                    com.lvguo.video.data.LvHaptics.tick()
                }
                hapticTapCandidate = false
            }
            MotionEvent.ACTION_CANCEL ->
                hapticTapCandidate = false
        }
        return super.dispatchTouchEvent(ev)
    }

    /** 306 遥控/键盘按键（方向/确认/返回等）同样震一下。 */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN &&
            event.repeatCount == 0
        ) {
            com.lvguo.video.data.LvHaptics.tick()
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleDeepLink(intent)
    }

    private fun handleDeepLink(intent: Intent?) {
        val uri = intent?.data ?: return
        if (uri.scheme == "lvguo" && uri.host == "now-playing") {
            resumeNonce++
        }
    }

    /** 回前台：日记待发标记立即补发（对齐 iOS scenePhase 回 active）。 */
    override fun onResume() {
        super.onResume()
        appState.onForeground()
    }

    /** 退后台：播放页登记了自动小窗动作时进 PiP。 */
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // 296 只有播放界面退出才自动小窗，首页/详情/设置退出不进
        // 无画中画能力的机型（部分 OEM/低端机）直接跳过：
        // enterPictureInPictureMode 在这类机型必失败，
        // 后台播放靠 MediaSession 通知续播兜底，不崩
        if (PipController.playerActive &&
            com.lvguo.video.playback.LiveCompat.supportsPip(this)
        ) {
            runCatching { PipController.enterPip?.invoke() }
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        PipController.isInPip.value = isInPictureInPictureMode
        if (!isInPictureInPictureMode) {
            // 点窗回 App（restore）与点 X 关闭当帧分不清：
            // 关闭则 Activity 随即 stop 到 CREATED，restore
            // 则回 STARTED/RESUMED，延迟一拍判定（286）。
            // restore 不再落回全屏播放页——发信号让
            // LvguoApp 转该剧详情+应用内小窗，同一
            // PlaybackHolder 继续播；关闭才释放并清页，
            // 免回 App 还挂着已释放播放器的黑播放页。
            window.decorView.postDelayed({
                if (isFinishing) return@postDelayed
                // 286 验线：300ms 内又进了 PiP（快速点窗/
                // 自动小窗）则本次退出判定作废，免误发
                // restore 把正 PiP 的播放页转详情。须读 Activity
                // 当前状态：裸名会被同名参数遮蔽（本分支参数恒
                // false，守卫永不生效）
                if (this@MainActivity.isInPictureInPictureMode) {
                    return@postDelayed
                }
                if (lifecycle.currentState ==
                    androidx.lifecycle.Lifecycle.State.CREATED
                ) {
                    com.lvguo.video.playback.PlaybackHolder.release(this)
                    pipClosedNonce++
                } else if (lifecycle.currentState.isAtLeast(
                        androidx.lifecycle.Lifecycle.State.STARTED,
                    )
                ) {
                    pipRestoreNonce++
                }
            }, 300)
        }
    }

    /** 286 小窗在播时退后台：后台播放关则暂停（全屏页
     * 有自己的 ON_STOP 暂停，小窗时播放页已退场、无人
     * 暂停会后台一直出声）；后台播放开则继续出声。
     * PiP 中 onStop 不走这里的暂停（isInPictureInPictureMode）。 */
    override fun onStop() {
        super.onStop()
        if (!isInPictureInPictureMode) {
            appState.onBackground()
        }
        if (!isInPictureInPictureMode &&
            appState.miniPlayer != null &&
            !appState.settings.backgroundPlay
        ) {
            com.lvguo.video.playback.PlaybackHolder.peek()?.pause()
            appState.miniPlayer?.let { mini ->
                appState.noteNowPlaying(
                    mini.drama.id, mini.chapterIndex,
                    playing = false,
                )
            }
        }
    }

    override fun onDestroy() {
        appState.close()
        super.onDestroy()
    }

    private fun shareDrama(drama: UiDrama) {
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, drama.title)
            putExtra(Intent.EXTRA_TEXT, drama.title)
        }
        startActivity(Intent.createChooser(intent, "分享"))
    }

    private fun shareFile(path: String) {
        val file = File(path)
        if (!file.isFile) return
        val uri = FileProvider.getUriForFile(
            this, "com.lvguo.video.fileprovider", file,
        )
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = when {
                path.endsWith(".zip") -> "application/zip"
                path.endsWith(".mp4") -> "video/mp4"
                path.endsWith(".mkv") -> "video/x-matroska"
                path.endsWith(".ts") -> "video/mp2t"
                path.endsWith(".ipa") -> "application/octet-stream"
                else -> "application/json"
            }
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(intent, "分享文件"))
    }
}

/**
 * 主题种子色（设置 themeColor 生效点，9.2）：与 iOS
 * ThemeColorOption / Flutter ThemeColor 七档逐项一致——
 * white 白色 / orange 暖橙 / rose 玫红 / amber 琥珀 /
 * teal 青绿 / blue 海蓝 / violet 蓝紫（默认 orange，同 iOS）。
 * green/purple/pink 为旧版 Android 设置值，映射到对应新档不丢选择。
 * white 档种子为纯白，不能直接作 primary（浅色下不可见），
 * 由调用处走中性次级色逻辑。
 */
private fun seedColor(name: String): Color = when (name) {
    "white" -> Color(0xFFFFFFFF)
    "rose", "pink" -> Color(0xFFC25485)
    "amber" -> Color(0xFFB37000)
    "teal", "green" -> Color(0xFF009C84)
    "blue" -> Color(0xFF0089D0)
    "violet", "purple" -> Color(0xFF7970D5)
    else -> Color(0xFFFF664F)
}

/** TV 无水波纹 Indication（LocalIndication 不接受 null）。 */
private object TvNoIndication :
    androidx.compose.foundation.IndicationNodeFactory {
    override fun create(
        interactionSource: androidx.compose.foundation
            .interaction.InteractionSource,
    ): androidx.compose.ui.Modifier.Node =
        object : androidx.compose.ui.Modifier.Node(),
            androidx.compose.ui.node.DrawModifierNode {
            override fun androidx.compose.ui.graphics.drawscope
                .ContentDrawScope.draw() {
                drawContent()
            }
        }

    override fun equals(other: Any?): Boolean =
        other === this

    override fun hashCode(): Int = 0
}

/**
 * 285 界面切换统一液态玻璃弹簧转场（tab/详情/播放器共用一
 * 套口径，与 Glass 的 LvMotion.springSoft 同参：阻尼 .82/
 * MediumLow 入场、.9/Medium 退出，不另起炉灶改 Glass）：
 * 淡入 + 上浮 + 微缩放的 fade-through——旧页弹簧淡出下沉，
 * 新页随即淡入上浮，中间透出同色背景，像玻璃层浮起落下，
 * 不再死板硬跳。只动 graphicsLayer（alpha/translation/
 * scale），不重组内容、不重建 Surface、不触发布局，首页
 * feed 上下滑与播放器画面不受转场拖累；弹簧 overshoot 让
 * scale/位移带一点回弹（alpha 钳 0..1）。减动效（系统关
 * 动画，lvMotionDuration 归零）时直接到位、退出立即完成。
 * transitionKey 变化（切 tab/换季）重跑入场；exiting 置真
 * 跑退出，跑完回调 onExitFinished 才真关页。
 */
@Composable
private fun LvPageTransition(
    transitionKey: Any?,
    exiting: Boolean = false,
    onExitFinished: () -> Unit = {},
    riseDp: Float = 28f,
    scaleFrom: Float = 0.97f,
    content: @Composable () -> Unit,
) {
    // TV 界面切换要流畅动画，但低端盒子整页弹簧（时长不定、
    // overshoot 回弹）逐帧重绘全屏易掉帧：TV 改短时定长
    // tween（入场 190ms/退出 150ms，LvMotion 强调曲线），
    // 只动 graphicsLayer 的 alpha/位移/微缩放，合成器变换
    // 不重组、不重排、不重绘内容；位移封顶 14dp、缩放
    // 不低于 .99，幅度小一档。系统关动画才直达（手机不变）
    val isTv = LocalIsTv.current
    val reduced = lvMotionDuration(LvMotion.MEDIUM) == 0
    // 按 key 记 Animatable：切页新页首帧即 0，不等 effect
    // snap 闪一帧全不透明；退出时 key 不变不重置
    val progress = remember(transitionKey) {
        Animatable(
            when {
                reduced -> 1f
                // 10115 TV 切页直达：旧版 90ms 整页
                // graphicsLayer 上浮，切页挂载重页面
                // 同帧再压一层全屏合成，导航切换极卡；
                // 焦点框瞬时+页面直达最跟手，手机不变
                isTv -> 1f
                else -> 0.35f // 289防白屏:新页不从全透明起
            },
        )
    }
    val risePx = with(LocalDensity.current) {
        (if (isTv) minOf(riseDp, 4f) else riseDp).dp.toPx()
    }
    val scaleStart = if (isTv) 1f else scaleFrom // TV 不缩放整页
    LaunchedEffect(transitionKey, exiting, reduced, isTv) {
        when {
            reduced -> {
                progress.snapTo(1f)
                if (exiting) onExitFinished()
            }
            exiting -> {
                if (isTv) {
                    // TV 退出即时关页：不等整页动画，返回跟手，
                    // 焦点归还与下层页同帧，不拖 120ms
                    progress.snapTo(1f)
                } else {
                    // 301 退出弹簧卡住会白屏久等:500ms超时强制收尾
                    kotlinx.coroutines.withTimeoutOrNull(500L) {
                        progress.animateTo(
                            0f,
                            spring(
                                dampingRatio = 0.9f,
                                stiffness = Spring.StiffnessMedium,
                            ),
                        )
                    }
                }
                onExitFinished()
            }
            else -> {
                // 不 snap：新 key 首帧已 0；退出中途取消则
                // 从当前值动画回 1，不跳变
                if (isTv) {
                    progress.animateTo(
                        1f,
                        tween(90, easing = LvMotion.enter),
                    )
                } else {
                    progress.animateTo(
                        1f,
                        spring(
                            dampingRatio = 0.82f,
                            stiffness = Spring.StiffnessMediumLow,
                        ),
                    )
                }
            }
        }
    }
    // 进度到 1 摘 graphicsLayer：旧版全屏 layer 常驻，
    // TV 整页一层离屏合成压在网格/焦点动画上。derived
    // 布尔只在 1 翻转时通知，动画中不逐帧重组；退出
    // 动画进度离 1 时 layer 自动挂回
    val layerActive by remember {
        derivedStateOf { progress.value != 1f }
    }
    Box(
        Modifier.fillMaxSize().then(
            if (layerActive) {
                Modifier.graphicsLayer {
                    val p = progress.value
                    alpha = if (isTv) 1f else p.coerceIn(0f, 1f)
                    translationY = (1f - p) * risePx
                    val scale = scaleStart + (1f - scaleStart) * p
                    scaleX = scale
                    scaleY = scale
                }
            } else {
                Modifier
            },
        ),
    ) { content() }
}

/**
 * TV 子页（资源/诊断/登录）入场动画：复用 LvPageTransition
 * 的 TV 轻量 tween 口径；手机保持原样直达，不新增转场。
 * 只做入场（退出仍即时关页，焦点归还时序不变）。
 */
@Composable
private fun TvPageEnter(
    transitionKey: Any?,
    content: @Composable () -> Unit,
) {
    if (LocalIsTv.current) {
        LvPageTransition(transitionKey = transitionKey) { content() }
    } else {
        content()
    }
}

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
fun LvguoApp(
    appState: AppState,
    onInstallFromFile: () -> Unit = {},
    onRestoreFromFile: () -> Unit = {},
    onShare: (UiDrama) -> Unit = {},
    onShareFile: (String) -> Unit = {},
    resumeNonce: Int = 0,
    pipRestoreNonce: Int = 0,
    pipClosedNonce: Int = 0,
) {
    // 初始页签：打开应用时显示收藏页开则进收藏（启动读一次，同 iOS）
    var tab by remember {
        mutableStateOf(
            if (appState.settings.launchOnFavorites) Tab.FAVORITES
            else Tab.HOME
        )
    }
    var detailDrama by remember { mutableStateOf<UiDrama?>(null) }
    var libraryFavorites by remember { mutableStateOf(true) }
    // 474 底栏下滑收圆钮（主人定，照 iOS 液态玻璃收起态）：
    // 内容下滑（手指上推）四项胶囊收成左圆钮（当前页图标）+
    // 右搜索圆钮，半透玻璃不变。475 纠正：收起后保持两圆钮，
    // 停滑、上滑都不自动恢复，只有点击左圆钮才恢复四项。
    // 原394整栏藏起口径废止。
    var navCollapsed by remember { mutableStateOf(false) }
    val navScrollConn = remember {
        object : NestedScrollConnection {
            var acc = 0f
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                // TV 不显示底栏，收起态无视觉影响，不必守卫 isTv
                // （isTv 在下方 rememberDisplayMode 才定义）
                if (source == NestedScrollSource.Drag ||
                    source == NestedScrollSource.Fling
                ) {
                    acc += available.y
                    if (acc < -70f) {
                        if (!navCollapsed) navCollapsed = true
                        acc = 0f
                    } else if (acc > 50f) {
                        // 498 对齐 iOS tabBarMinimizeBehavior
                        // .onScrollDown：下滑收起、上滑弹回
                        if (navCollapsed) navCollapsed = false
                        acc = 0f
                    }
                }
                return Offset.Zero
            }
        }
    }
    var playRequest by remember { mutableStateOf<PlayRequest?>(null) }
    // 截流切原生播放器：主流验过后开 PlayerScreen
    // （系统核优先/内置兜底，控件全可用）
    LaunchedEffect(appState.capturedStreamNonce) {
        if (appState.capturedStreamNonce > 0) {
            val d = appState.webPlayDrama
            if (d != null) {
                playRequest = PlayRequest(
                    drama = d,
                    chapters = appState.webPlayEpisodes(),
                    chapterIndex = appState.webPlayChapter
                        .coerceAtLeast(0),
                    variants = appState.playVariants,
                    variantsChapterIndex =
                        appState.playVariantsChapter,
                    startPositionMs =
                        appState.capturedStartPositionMs,
                )
            }
        }
    }
    var showResources by remember { mutableStateOf(false) }
    var showDiagnostics by remember { mutableStateOf(false) }
    // 首页是否正处 feed 真全屏（HomeScreen 内部 searching/榜单/
    // 空列表都会退出全屏，主界面无从得知，由它回调上报）；初值
    // 按持久化模式猜，避免冷启动先垫一帧再撤
    var homeFeedOverlay by remember {
        mutableStateOf(
            appState.homeMode == HomeMode.FEED
        )
    }
    var lastSharedBackup by remember { mutableStateOf("") }
    // 358 短视频评论/个人页打开时下方导航栏消失
    var shortSheetOpen by remember { mutableStateOf(false) }
    // 462 底栏圆形搜索钮（iOS role:.search）：触发首页搜索页，
    // 记住来路页签，关搜索回原页（同 iOS 搜索 Tab 返回口径）
    var searchRequest by remember { mutableIntStateOf(0) }
    var searchCloseRequest by remember { mutableIntStateOf(0) }
    var searchActive by remember { mutableStateOf(false) }
    var tabBeforeSearch by remember { mutableStateOf(Tab.HOME) }
    var searchViaBottomBar by remember { mutableStateOf(false) }
    // TV 顶栏焦点：常驻 FocusRequester 只挂当前选中 tab
    // （顶栏随子页进出组合，requester 本体记在根组合不
    // 随顶栏销毁）。冷启动请求成功获焦才置 done，不再
    // 600ms 计时假装完成（请求失败/600ms 内进子页都会
    // 把 done 烧掉、回来焦点落空）；子页（详情/资源/
    // 诊断/登录/播放/网页）全关返回时递增 nonce 归还
    // 选中 tab，迷你窗关闭同走 nonce。请求 effect 见
    // tvTopBarVisible 处，只在顶栏可见时发，不与子页
    // 初始焦点竞态（子页还开着时顶栏不可见、不请求）
    val tvTabFocusRequester = remember { FocusRequester() }
    // 选中 tab 真获焦闩锁：requestFocus 不抛异常≠已
    // 获焦（静默落空），冷启动请求以实测获焦为准重试
    var tvTabGranted by remember { mutableStateOf(false) }
    var tvTabFocusNonce by remember { mutableStateOf(0) }
    // 已处理到的 nonce（初值 -1 让冷启动 nonce=0 也
    // 处理一次）；顶栏显隐翻转（短视频全屏进出）重跑
    // effect 时靠它挡住重复抢焦
    var tvTabFocusHandledNonce by remember { mutableStateOf(-1) }
    var tvSubPageWasOpen by remember { mutableStateOf(false) }
    // TV 顶栏获焦即切页（用户要求：焦点移到哪切到哪，
    // 不用按确认）：获焦后 100ms 防抖再切，连按左右快速
    // 扫过中间 tab 时只切最后停住的那个，不逐页挂载重
    // 页面卡帧；停住约一帧多即切，跟手不迟滞。holder 是
    // 普通字段非 snapshot 状态，焦点移动不触发根重组。
    // 切页同时关 TvNavFocusGate，防新页 tvInitialFocus 把
    // 焦点抢进内容区、导航栏没法继续左右移
    val tvNavScope = rememberCoroutineScope()
    val tvNavFocusHolder = remember {
        object {
            var focusedTab: Tab? = null
            var switchJob: Job? = null
        }
    }
    // TV 原生播放器选集（爱优腾等网页源）：新集流只能经
    // 网页截流，每选一集就跳网页重截。防抖合并：350ms 内
    // 连选/同集双回调（onChapterChange+onNeedVariants）
    // 只对最后停住的一集发一次 resolve，不逐集跳网页
    val tvWebResolveHolder = remember {
        object {
            var job: Job? = null
            var key: String = ""
        }
    }
    // 285 详情/播放器退出转场：记正退出的页 key，弹簧淡出
    // 下沉完才真关页（fade-through，底层随即淡入上浮）
    var exitingKey by remember { mutableStateOf<Any?>(null) }
    // 286 小窗保播标记：点「迷你窗」/PiP 点窗回 App 转
    // 详情+小窗时置真，播放页退出动画完跳过
    // PlaybackHolder.release（旧版无条件释放，小窗登记
    // 完即被杀、只剩死卡片）；普通返回/新起播为假，
    // 照常释放/接管。退出被安全网取消时一并清掉。
    var keepPlaybackOnPlayerExit by remember { mutableStateOf(false) }
    // 285 tab 覆盖层退出保留内容：退回首页时 tab 已变 HOME，
    // 若按 tab 渲染内容当帧变空、只剩背景层淡出（内容硬
    // 消失）。记最后一个非首页 tab，退出动画期间仍渲染它
    var lastOverlayTab by remember { mutableStateOf(tab) }
    SideEffect { if (tab != Tab.HOME) lastOverlayTab = tab }
    // 安全网：退出 key 与当前页对不上（中途开了新页/起播
    // 换了分支）立即清掉，防残留 key 把新页误退掉
    LaunchedEffect(
        detailDrama?.id, playRequest?.drama?.id,
        showResources, showDiagnostics,
    ) {
        val k = exitingKey ?: return@LaunchedEffect
        // 466 资源/诊断（我的页子页）退出转场 key 同样合法，
        // 页已直关（切 tab 等）时才清残留
        if (k != detailDrama?.id?.let { "detail:$it" } &&
            k != playRequest?.drama?.id?.let { "player:$it" } &&
            !(k == "resources" && showResources) &&
            !(k == "diagnostics" && showDiagnostics)
        ) {
            exitingKey = null
            keepPlaybackOnPlayerExit = false
        }
    }

    val context = LocalContext.current
    // 369 外部播放（爱优腾官方 App）：app 深链优先、
    // 包名定点次之、网页兜底；拉起后关播放页回详情，
    // 画质/会员权益由官方 App 决定，宿主不抽流
    LaunchedEffect(appState.externalPlayRequest) {
        val ext = appState.externalPlayRequest
            ?: return@LaunchedEffect
        appState.externalPlayRequest = null
        playRequest = null
        exitingKey = null
        fun open(url: String, pkg: String = ""): Boolean {
            if (url.isBlank() && pkg.isBlank()) return false
            return runCatching {
                val intent = if (url.isNotBlank()) {
                    Intent(
                        Intent.ACTION_VIEW,
                        android.net.Uri.parse(url),
                    )
                } else {
                    context.packageManager
                        .getLaunchIntentForPackage(pkg)
                        ?: return@runCatching false
                }
                if (pkg.isNotBlank() && url.isNotBlank()) {
                    intent.setPackage(pkg)
                }
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
                true
            }.getOrDefault(false)
        }
        // 爱优腾：官方页链接定点官方包打开（App 内播
        // 最高画质），不行再无包名打开（浏览器兜底）
        // 376 逐包试（爱奇艺 phone/pad），再无包名兜底
        val pkgs = ext.externalPackages.ifEmpty {
            listOf(ext.externalPackage).filter { it.isNotEmpty() }
        }
        var opened = false
        for (pkg in pkgs) {
            // appUrl 空时先定点 webUrl，pkg-only 拉首页
            // 只作最后兜底（旧顺序第一跳就开 App 首页丢集）
            if ((ext.externalAppUrl.isNotEmpty() &&
                    open(ext.externalAppUrl, pkg)) ||
                open(ext.externalWebUrl, pkg)
            ) {
                opened = true
                break
            }
        }
        if (!opened) {
            opened = open(ext.externalAppUrl) ||
                open(ext.externalWebUrl)
        }
        val platform = ext.externalPlatform.ifEmpty { "官方" }
        appState.showMessage(
            if (opened) {
                "已打开$platform" +
                    ext.externalQualityLabel.takeIf {
                        it.isNotEmpty()
                    }?.let { "（$it）" }.orEmpty()
            } else {
                "未能打开$platform，请确认已安装官方 App"
            },
        )
    }
    val settings = appState.settings
    // 界面模式手动覆盖（9.3/11.2）：television/phone/pad 直接定型，
    // auto 才走设备判定（TV 特性/最小宽）
    val (isTv, isPad) = rememberDisplayMode(settings.displayMode)
    // TV 主题读 tvThemeMode（默认深色，可切浅色）；
    // 手机仍读外观档/系统。TV 不跟手机外观档走
    val dark = if (isTv) {
        settings.tvThemeMode != "light"
    } else when (settings.appearance) {
        "深色" -> true; "浅色" -> false
        else -> LocalConfiguration.current.uiMode and
            Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    }
    // TV 忽略手机外观设置（外观档/主题色/动态取色/纯黑），
    // 配色固定中性，深浅只由 tvThemeMode 定
    val seed = if (isTv) Color.White
        else seedColor(settings.themeColor)
    val isWhiteTheme = isTv || settings.themeColor == "white"
    // 系统取色（9.3）：Android 12+ 且 followSystemColor 开时 primary
    // 一族取系统动态色；背景/面仍守 iOS 系统色（下方 copy 覆盖），
    // 预设色板在开关关时照常生效。iOS 无此 API（开关禁用），
    // Android 独有能力，默认关不改变现有外观
    val dynamicScheme = if (!isTv && settings.followSystemColor &&
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
    ) {
        if (dark) dynamicDarkColorScheme(context)
        else dynamicLightColorScheme(context)
    } else {
        null
    }
    val baseScheme = dynamicScheme
        ?: if (dark) darkColorScheme() else lightColorScheme()
    // 白色档：种子纯白作 tint 在浅色下不可见，走中性次级色——
    // 深色白 primary/黑字，浅色近黑 primary/白字（同 iOS 白色档
    // 选中勾为黑、Flutter 白色种子生成中性配色的效果）
    val primary = when {
        dynamicScheme != null -> dynamicScheme.primary
        isWhiteTheme -> if (dark) Color.White else Color(0xFF1C1C1E)
        else -> seed
    }
    // 对照 iOS 系统色：浅色分组底 #F2F2F7/白面，深色黑底/#1C1C1E 面
    val scheme = remember(
        baseScheme, primary, dynamicScheme, isWhiteTheme, dark,
        seed, settings.pureBlack, isTv, settings.eyeCare,
    ) { baseScheme.copy(
        primary = primary,
        onPrimary = when {
            dynamicScheme != null -> dynamicScheme.onPrimary
            isWhiteTheme && dark -> Color.Black
            else -> Color.White
        },
        primaryContainer = when {
            dynamicScheme != null -> dynamicScheme.primaryContainer
            isWhiteTheme -> if (dark) Color(0xFF2C2C2E) else Color(0xFFE5E5EA)
            else -> seed.copy(alpha = if (dark) 0.35f else 0.18f)
        },
        onPrimaryContainer = when {
            dynamicScheme != null -> dynamicScheme.onPrimaryContainer
            isWhiteTheme -> if (dark) Color.White else Color(0xFF1C1C1E)
            dark -> Color.White
            else -> seed
        },
        background = when {
            // TV 背景随 tvThemeMode：深色深蓝灰、浅色浅灰
            // （glassDark 按此亮度翻，玻璃/焦点框自动跟随）
            isTv && dark -> Color(0xFF111827)
            isTv -> Color(0xFFF2F2F7)
            dark && settings.pureBlack -> Color.Black
            dark && settings.eyeCare -> Color(0xFF171208) // 护眼深色暖棕底
            dark -> Color(0xFF0B0B0F) // 261: 纯黑开关旧版两分支同色无效
            settings.eyeCare -> Color(0xFFF5ECD7) // 496 护眼暖纸底
            else -> Color(0xFFF2F2F2) // 503 中性灰底去蓝紫
        },
        surface = if (dark && settings.eyeCare) {
            Color(0xFF241B10)
        } else if (dark) {
            Color(0xFF1C1C1E)
        } else if (settings.eyeCare) {
            Color(0xFFFBF3DE)
        } else {
            Color.White
        },
        onSurface = if (dark) Color.White else Color.Black,
        onSurfaceVariant = if (dark) Color(0xFF98989F) else Color(0xFF6C6C70),
        surfaceVariant = if (dark) Color(0xFF2C2C2E) else Color(0xFFE5E5EA),
        // 503 Material 默认配色带紫调，只覆盖几项时
        // surfaceContainer/secondary/tertiary 等仍发紫（老板真机
        // 块颜色奇怪）。全族改 iOS 中性灰，白卡灰底。
        secondary = if (dark) Color(0xFF98989F) else Color(0xFF6C6C70),
        onSecondary = if (dark) Color.Black else Color.White,
        secondaryContainer = if (dark) Color(0xFF2C2C2E) else Color(0xFFE5E5EA),
        onSecondaryContainer = if (dark) Color.White else Color(0xFF1C1C1E),
        tertiary = if (dark) Color(0xFF98989F) else Color(0xFF6C6C70),
        onTertiary = if (dark) Color.Black else Color.White,
        tertiaryContainer = if (dark) Color(0xFF2C2C2E) else Color(0xFFE5E5EA),
        onTertiaryContainer = if (dark) Color.White else Color(0xFF1C1C1E),
        surfaceDim = if (dark) Color(0xFF0B0B0F) else Color(0xFFE8E8E8),
        surfaceBright = if (dark) Color(0xFF2C2C2E) else Color.White,
        surfaceContainerLowest = if (dark) Color.Black else Color.White,
        surfaceContainerLow = if (dark) Color(0xFF1C1C1E) else Color.White,
        surfaceContainer = if (dark) Color(0xFF1C1C1E) else Color.White,
        surfaceContainerHigh = if (dark) Color(0xFF2C2C2E) else Color(0xFFF2F2F2),
        surfaceContainerHighest = if (dark) Color(0xFF2C2C2E) else Color(0xFFE5E5EA),
        outline = if (dark) Color(0xFF48484A) else Color(0xFFC6C6C8),
        outlineVariant = if (dark) Color(0xFF38383A) else Color(0xFFD1D1D6),
        inverseSurface = if (dark) Color.White else Color(0xFF1C1C1E),
        inverseOnSurface = if (dark) Color.Black else Color.White,
        inversePrimary = if (dark) Color.Black else Color.White,
        scrim = Color.Black,
    ) }
    // 298 界面方向：非播放界面按自定义锁定横/竖/自动；
    // 进播放页后交给 PlayerScreen 自管（横版默认竖屏可切
    // 横屏、竖版锁竖屏），这里不抢。退播放页 playRequest
    // 变空即恢复自定义方向。TV 恒横屏不参与
    LaunchedEffect(playRequest == null, settings.screenOrientation, isTv) {
        if (isTv) {
            // TV 恒横屏（含播放页，竖版剧 pillarbox 不切竖屏）；
            // 与 tv 清单 screenOrientation=landscape 双保险，
            // 运行时不再 UNSPECIFIED 靠盒子自觉
            (context as? Activity)?.requestedOrientation =
                ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            return@LaunchedEffect
        }
        if (playRequest != null) return@LaunchedEffect
        (context as? Activity)?.requestedOrientation = when (
            settings.screenOrientation
        ) {
            "portrait" -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
            "landscape" -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            else -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }
    val visibleTabs = remember(settings.historyTab, isTv) {
        // 498 手机底栏序对齐 iOS build251：首页/收藏/历史/我的
        // + 独立搜索正圆；TV 顶栏序不变（仅编译不改 TV）
        if (isTv) {
            // TV 减负无导航栏：只剩首页，设置走右上角齿轮
            listOf(Tab.HOME)
        } else {
            listOf(Tab.HOME, Tab.FAVORITES, Tab.HISTORY, Tab.MINE)
        }
    }
    // historyTab 只管收藏页历史/收藏切换（LibraryScreen
    // showHistory）；底栏历史页签恒在，关开关不把人从
    // 历史页弹回首页（旧版弹回=历史页签点了没反应）
    // TV 存量/启动收藏页/历史页一律回首页（减负删页）
    LaunchedEffect(isTv, tab) {
        if (isTv && tab != Tab.HOME && tab != Tab.MINE) {
            tab = Tab.HOME
        }
    }
    BackHandler(
        enabled = isTv && tab != Tab.HOME &&
            detailDrama == null && playRequest == null &&
            login == null && !showResources && !showDiagnostics,
    ) { tab = Tab.HOME }
    val message = appState.message
    LaunchedEffect(message) {
        if (message != null) {
            delay(3500)
            appState.clearMessage()
        }
    }
    // 备份导出完成后自动弹分享
    val backupPath = appState.backupFilePath
    LaunchedEffect(backupPath) {
        if (backupPath.isNotEmpty() && backupPath != lastSharedBackup) {
            lastSharedBackup = backupPath
            onShareFile(backupPath)
        }
    }

    // TV 字号倍率经 LocalDensity 注入（仅 TV）：系统
    // fontScale 再乘 tvFontScale，dp 密度不动只放大字；
    // 手机原样透传系统密度
    val baseDensity = LocalDensity.current
    val effectiveDensity = if (isTv) {
        Density(
            baseDensity.density,
            baseDensity.fontScale * settings.tvFontScale,
        )
    } else {
        // 496 外观字体档位真生效（手机字号倍率）
        Density(
            baseDensity.density,
            baseDensity.fontScale * when (settings.fontScaleChoice) {
                "small" -> 0.9f; "large" -> 1.15f; "xlarge" -> 1.3f
                else -> 1.0f
            },
        )
    }
    // 推送设置打开即请求通知权限（关着不请求，见启动处）
    LaunchedEffect(settings.pushEnabled) {
        if (settings.pushEnabled &&
            android.os.Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(
                android.Manifest.permission.POST_NOTIFICATIONS,
            ) != android.content.pm.PackageManager
                .PERMISSION_GRANTED
        ) {
            (context as? Activity)?.requestPermissions(
                arrayOf(
                    android.Manifest.permission.POST_NOTIFICATIONS,
                ),
                7,
            )
        }
    }
    // 定时关闭：播放中计时（进播放页起算，退播放页清零
    // 重计），到时退出应用；不在播放时不倒计时误杀
    LaunchedEffect(settings.sleepTimerMin, playRequest != null) {
        if (settings.sleepTimerMin > 0 && playRequest != null) {
            delay(settings.sleepTimerMin * 60_000L)
            (context as? Activity)?.finish()
        }
    }
    // 流量播放提醒确认（AppState.beginPlay 蜂窝首播拦截）
    appState.trafficWarnTitle?.let { title ->
        AlertDialog(
            onDismissRequest = { appState.cancelTrafficPlay() },
            title = { Text("流量播放提醒") },
            text = {
                Text(
                    "当前是蜂窝网络，播放《$title》会消耗流量，" +
                        "继续播放吗？本次打开应用只提醒这一次。",
                )
            },
            confirmButton = {
                TextButton(
                    onClick = { appState.confirmTrafficPlay() },
                ) { Text("继续播放") }
            },
            dismissButton = {
                TextButton(
                    onClick = { appState.cancelTrafficPlay() },
                ) { Text("取消") }
            },
        )
    }
    MaterialTheme(colorScheme = scheme, typography = androidx.compose.material3.Typography(
        bodyLarge = androidx.compose.ui.text.TextStyle(fontSize = 17.sp, lineHeight = 22.sp),
        bodyMedium = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, lineHeight = 20.sp),
        bodySmall = androidx.compose.ui.text.TextStyle(fontSize = 13.sp, lineHeight = 18.sp),
        titleLarge = androidx.compose.ui.text.TextStyle(fontSize = 22.sp, lineHeight = 28.sp, fontWeight = FontWeight.Bold),
        titleMedium = androidx.compose.ui.text.TextStyle(fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold),
        titleSmall = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold),
        labelLarge = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium),
        labelMedium = androidx.compose.ui.text.TextStyle(fontSize = 12.sp, lineHeight = 16.sp),
        labelSmall = androidx.compose.ui.text.TextStyle(fontSize = 11.sp, lineHeight = 13.sp),
    )) {
      CompositionLocalProvider(
        LocalIsTv provides isTv, LocalIsPad provides isPad,
        LocalDensity provides effectiveDensity,
        LocalTvGridDensity provides settings.tvGridDensity,
        LocalGridDensity provides settings.gridDensity,
        // TV 全局关水波纹：遥控确认键 90 余处 clickable
        // 仍跑 ripple 动画抢帧，焦点框已够反馈
        androidx.compose.foundation.LocalIndication provides
            if (isTv) TvNoIndication
            else androidx.compose.foundation.LocalIndication.current,
        // TV 焦点滚动入视 180ms 定长 tween（默认 spring
        // 长尾连按跟不上）；手机透传默认不变
        androidx.compose.foundation.gestures
            .LocalBringIntoViewSpec provides
            if (isTv) TvBringIntoViewSpec
            else androidx.compose.foundation.gestures
                .LocalBringIntoViewSpec.current,
      ) {
        // 511 开应用当前源为 18+ 未解锁：先过密码门
        // （错三次/忘记密码切首选源绿果），首页挂起
        if (appState.adultGatePending) {
            AdultLaunchGateDialog(
                onUnlocked = { appState.unlockAdultGate() },
                onSwitchPreferred = {
                    appState.switchToPreferredSource()
                },
            )
        }
        fun clearSubPages() {
            showResources = false
            showDiagnostics = false
        }
        fun openDrama(d: UiDrama) {
            exitingKey = null
            detailDrama = d
            appState.markFollowSeen(d.id)
            appState.openDrama(d)
        }
        // 286 小窗自由切换中枢：登记小窗 + 自动回该剧
        // 详情 + 退全屏页保播。本地下载无模块详情页
        // （openDetail=false），只登记小窗回原页；其余
        // 一律落详情，小窗浮在详情上继续播，详情选集/
        // 点小窗再回全屏。调用方随后触发 onBack 退出
        // 动画，onExitFinished 见保播标记不释放 holder。
        fun returnToDetailWithMini(
            state: com.lvguo.video.data.MiniPlayerState,
            openDetail: Boolean,
        ) {
            keepPlaybackOnPlayerExit = true
            if (openDetail) {
                clearSubPages()
                detailDrama = state.drama
                appState.returnToDetailWithMiniPlayer(state)
            } else {
                appState.showMiniPlayer(state)
            }
        }
        fun resolveEpisodeTvAware(d: UiDrama, index: Int) {
            if (!isTv || !appState.isExternalOrWebSource(d)) {
                appState.resolveForPlayer(d, index)
                return
            }
            val key = d.id + "#" + index
            if (tvWebResolveHolder.key == key &&
                tvWebResolveHolder.job?.isActive == true
            ) {
                return // 同集双回调合并，不重复跳网页截流
            }
            tvWebResolveHolder.key = key
            tvWebResolveHolder.job?.cancel()
            tvWebResolveHolder.job = tvNavScope.launch {
                delay(350)
                // 防抖期内已退播放页/换剧：迟到 resolve 不许
                // 把网页播放页在别的页面上弹出来
                if (playRequest?.drama?.id == d.id &&
                    exitingKey == null
                ) {
                    appState.resolveForPlayer(d, index)
                }
            }
        }
        fun play(d: UiDrama, chapters: List<com.lvguo.video.ui.UiChapter>,
                 index: Int, pos: Long = 0L) {
            if (chapters.isEmpty() || index !in chapters.indices) {
                com.lvguo.video.data.DiaryStore.add(
                    "详情继续播放拦截：选集为空或集号越界 index=$index 集数=${chapters.size}",
                )
                // 286 拦截也落详情（旧版只开数据层、界面
                // 还停在原页）；小窗不关，播放不丢
                clearSubPages()
                detailDrama = d
                appState.openDrama(d)
                return
            }
            exitingKey = null
            keepPlaybackOnPlayerExit = false
            // 286 全屏接管：同 holder 继续/切集，小窗卡
            // 撤下防双份状态；拦截分支上面不关小窗
            appState.dismissMiniPlayer()
            appState.noteNowPlaying(
                d.id, index, positionMs = pos,
            )
            // 376 爱优腾拦截：网页/外部源不开内置播放器
            // （旧版先进播放页转圈、resolve 失败报取播放
            // 地址失败）；留在详情 resolve，好了直接开
            // 官方网页/App
            if (appState.isExternalOrWebSource(d)) {
                appState.beginPlay(d, index)
                // 411 直接进画面，不弹打开网页提示
                return
            }
            appState.beginPlay(d, index)
            playRequest = PlayRequest(
                drama = d, chapters = chapters, chapterIndex = index,
                variants = appState.playVariants,
                variantsChapterIndex = appState.playVariantsChapter,
                startPositionMs = pos,
            )
        }
        // 286 直达播放入口（feed 直接赋值
        // playRequest）同样接管小窗，防旧剧小窗浮在新
        // 全屏之上/退页后死卡复活；小窗登记发生在
        // playRequest 未变的退出动画期，不被误关
        LaunchedEffect(playRequest) {
            val current = playRequest
            // exitingKey 非空 = 正退页转小窗，迟到 effect
            // 不许把刚登记的小窗/保播标记清掉
            if (current != null && exitingKey == null) {
                keepPlaybackOnPlayerExit = false
                appState.dismissMiniPlayer()
                appState.noteNowPlaying(
                    current.drama.id, current.chapterIndex,
                    positionMs = current.startPositionMs,
                    chapterTitle = current.chapters
                        .getOrNull(current.chapterIndex)?.title,
                )
            }
        }
        // 282 历史/收藏点「继续播放」直达播放界面：选集
        // 已缓存直接用，未缓存按总集数合成占位选集立即进
        // 播放页，取流在播放页内完成，不先跳详情等加载。
        fun playHistory(item: UiHistoryItem) {
            // 507 共用源起播选优：健康明显更优的勾选
            // 共用源同剧条目顶替起播，集号/进度不变
            val drama = appState.preferredSharedDrama(
                item.drama, item.chapterIndex,
            )
            val cached = appState.chaptersFor(drama.id)
            // 283 占位选集封顶，脏数据大集数防 OOM 闪退
            val count = maxOf(
                cached.size, item.totalEpisodes,
                drama.totalEpisodes,
                item.chapterIndex.coerceAtMost(1999) + 1, 1,
            ).coerceAtMost(2000)
            val chapters = cached.ifEmpty {
                (0 until count).map { i ->
                    UiChapter(title = "第${i + 1}集")
                }
            }
            val index = item.chapterIndex
                .coerceIn(0, chapters.lastIndex)
            play(
                drama, chapters, index,
                if (item.finished) 0L else item.positionMs,
            )
        }
        // 深链 lvguo://now-playing（12.2）：回播放页续播最近一条
        LaunchedEffect(resumeNonce) {
            if (resumeNonce > 0 && playRequest == null) {
                val mini = appState.miniPlayer
                val last = appState.historyItems.firstOrNull()
                when {
                    // 286 选集兜底+实时进度，play 成功才
                    // 关小窗（旧版空选集拦截后小窗已丢）
                    mini != null -> play(
                        mini.drama,
                        appState.chaptersForPlayback(
                            mini.drama, mini.chapterIndex,
                        ),
                        mini.chapterIndex,
                        com.lvguo.video.playback.PlaybackHolder
                            .peek()?.currentPosition
                            ?.coerceAtLeast(0) ?: mini.positionMs,
                    )
                    last != null -> play(
                        last.drama,
                        appState.chaptersForPlayback(
                            last.drama, last.chapterIndex,
                        ),
                        last.chapterIndex, last.positionMs,
                    )
                }
            }
        }
        // 286 PiP 点窗回 App：不落全屏，转该剧详情+
        // 应用内小窗，同一 holder 不释放继续播。当前集
        // 读 nowPlaying 同步源（PiP 内上下集已同步），
        // 进度/播态读 holder 实时值。libmpv 内核 holder
        // 无媒体项（引擎随页生死）、本地下载无详情
        // 页，这两类保持全屏不转换，免停播/串源。
        LaunchedEffect(pipRestoreNonce) {
            if (pipRestoreNonce <= 0) return@LaunchedEffect
            val req = playRequest ?: return@LaunchedEffect
            if (exitingKey != null) return@LaunchedEffect
            if (req.chapterVariants.isNotEmpty()) {
                return@LaunchedEffect
            }
            val holder = com.lvguo.video.playback
                .PlaybackHolder.peek() ?: return@LaunchedEffect
            if (holder.currentMediaItem == null) {
                return@LaunchedEffect
            }
            val chapter = if (
                appState.nowPlayingDramaId == req.drama.id &&
                appState.nowPlayingChapterIndex in req.chapters.indices
            ) {
                appState.nowPlayingChapterIndex
            } else {
                req.chapterIndex
            }
            returnToDetailWithMini(
                com.lvguo.video.data.MiniPlayerState(
                    drama = req.drama,
                    chapterIndex = chapter,
                    chapterTitle = req.chapters
                        .getOrNull(chapter)?.title ?: "",
                    positionMs = holder.currentPosition
                        .coerceAtLeast(0),
                    durationMs = holder.duration
                        .takeIf { it > 0 } ?: 0L,
                    playing = holder.isPlaying,
                ),
                openDetail = true,
            )
            exitingKey = "player:${req.drama.id}"
        }
        // 286 PiP 点 X 关闭：holder 已在 Activity 延迟
        // 判定里释放，这里清播放页/小窗/同步源，落该剧
        // 详情（本地下载落原页），回 App 不见黑页
        LaunchedEffect(pipClosedNonce) {
            if (pipClosedNonce <= 0) return@LaunchedEffect
            val req = playRequest
            appState.dismissMiniPlayer()
            appState.clearNowPlaying()
            keepPlaybackOnPlayerExit = false
            exitingKey = null
            playRequest = null
            if (req != null && req.chapterVariants.isEmpty()) {
                clearSubPages()
                detailDrama = req.drama
                appState.openDrama(req.drama)
            }
        }
        // 启动自动更新（用户定：自动下载）：开关开且有新版
        // 且未忽略时自动下载，进度弹窗可转后台下载，下完
        // 弹「立即安装」；检查失败/已最新不打扰（silent）。
        // 控制器记在根组合，切页不中断下载。
        val updateFlow = com.lvguo.video.ui.rememberUpdateFlow()
        LaunchedEffect(Unit) {
            // 300 查更新延后8s,不与冷启动首播抢带宽(日记#245竞速中查更新)
            delay(8_000L)
            updateFlow.startCheck(
                manual = false, autoDownload = true, silent = true,
            )
        }
        // 回前台复查更新（455，手机/TV 同路）：电视常开、
        // 手机 App 常驻后台时冷启动那一次查不到后来的
        // 新版。ON_START 才算真回前台（弹窗/PiP 的
        // ON_RESUME 不算），控制器内 1 小时节流+忙时不查，
        // 静默检查有新版才自动下载弹窗
        val updateLifecycleOwner =
            androidx.lifecycle.compose.LocalLifecycleOwner.current
        androidx.compose.runtime.DisposableEffect(
            updateLifecycleOwner, updateFlow,
        ) {
            val observer =
                androidx.lifecycle.LifecycleEventObserver { _, event ->
                    if (event ==
                        androidx.lifecycle.Lifecycle.Event.ON_START
                    ) {
                        updateFlow.autoCheckIfDue()
                    }
                }
            updateLifecycleOwner.lifecycle.addObserver(observer)
            onDispose {
                updateLifecycleOwner.lifecycle.removeObserver(observer)
            }
        }
        // 312 登录期间不弹更新安装（日记 #259 更新安装器
        // 在登录页打开时拉起、把登录冲掉）；下载照常后台跑，
        // 登录结束弹窗再出现
        if (appState.loginRequest == null &&
            appState.smsLoginRequest == null
        ) {
            com.lvguo.video.ui.UpdateFlowDialog(updateFlow)
        }
        val login = appState.loginRequest
        // 登录防踢守卫补强：源已登录回 alreadyLoggedIn+
        // skipLoginPage，AppState 只认 alreadyLoggedIn。
        // 渲染层再兜一层：该源已知已登录时根本不开
        // 登录页，清请求并提示（换号先退出，不误伤）
        val loginSlotLoggedIn = login?.let { req ->
            appState.modules
                .firstOrNull { it.id == req.moduleId }
                ?.accountLoggedIn == true
        } ?: false
        LaunchedEffect(login, loginSlotLoggedIn) {
            if (login != null && loginSlotLoggedIn) {
                appState.dismissLoginRequest(
                    "「${login.moduleName}」已登录，换号请先退出登录",
                )
            }
        }
        // 312 原生短信登录弹窗（当前源一个入口）
        appState.smsLoginRequest?.let { sms ->
            SmsLoginDialog(
                moduleName = sms.module.name,
                busy = appState.smsLoginBusy,
                error = appState.smsLoginError,
                notice = appState.smsLoginNotice,
                resendAtMs = appState.smsResendAtMs,
                onSendCode = { appState.sendSmsLoginCode(it) },
                onLogin = { phone, code ->
                    appState.submitSmsLogin(phone, code)
                },
                onUseWebPage = { appState.smsLoginUseWebPage() },
                onDismiss = { appState.dismissSmsLogin() },
            )
        }
        // 334 登录页返回键只走 ExtraScreens 的 cookie
        // 导出关页，此处不再双注册空 cookie 关页
        BackHandler(
            enabled = login == null && (playRequest != null ||
                detailDrama != null || showResources ||
                showDiagnostics)
        ) {
            when {
                playRequest != null -> {
                    // 285 先弹簧退出，淡出完在 onExitFinished
                    // 才释放+关页，画面不硬切黑；退出中再按
                    // 返回忽略，免动画被打断
                    if (exitingKey == null) {
                        exitingKey = "player:${playRequest?.drama?.id}"
                    }
                }
                // 466 我的页子页返回先弹簧退出再关页（同详情）
                showDiagnostics -> if (exitingKey == null) {
                    exitingKey = "diagnostics"
                }
                showResources -> if (exitingKey == null) {
                    exitingKey = "resources"
                }
                else -> if (exitingKey == null) {
                    exitingKey = "detail:${detailDrama?.id}"
                }
            }
        }
        // 285 tab 覆盖层显隐弹簧是否减动效（系统关动画）
        val pageMotionReduced =
            lvMotionDuration(LvMotion.MEDIUM) == 0
        // 边到边 insets 分工（只垫一次，勿叠加）：feed/播放器
        // 沉浸全屏不垫，视频铺到状态栏/导航栏下，悬浮控件各自
        // 避 insets（feed 顶行/信息胶囊在 HomeScreen、播放器
        // 控件自带 systemBars）；详情页底胶囊自带
        // navigationBarsPadding，只垫顶部状态栏；其余内容页
        // 顶部垫状态栏、底部垫导航栏与键盘的并集（取大不叠加，
        // 列表原有 96 底栏避让在此之上照常成立）。TV 走 48/27
        // 过扫描边距，不垫。横屏挖孔走 displayCutout 横向垫。
        val noSubPage = detailDrama == null && !showResources &&
            !showDiagnostics
        // 498 Kyant 底栏/搜索真折射：页面内容录入 layerBackdrop，
        // 底栏胶囊与搜索圆钮 drawBackdrop 取样（模糊+透镜+高光）。
        // TV 不录（无底栏，静态玻璃保跟手）
        val pageBackdrop = rememberLayerBackdrop()
        val immersive = !isTv && login == null &&
            (playRequest != null ||
                appState.webPlayRequest != null ||
                (tab == Tab.HOME && noSubPage)) // 263 首页恒边到边，顶栏下透内容；418 网页播放同原生播放沉浸，不垫insets
        val showingDetail = !isTv && login == null &&
            playRequest == null && detailDrama != null &&
            !showResources && !showDiagnostics
        // 栏图标明暗：feed/播放器深底恒浅图标；内容页随主题
        // （浅色深图标、深色浅图标），切 tab/进出子页即时跟随
        val view = LocalView.current
        val lightBarIcons = immersive || dark
        SideEffect {
            (context as? android.app.Activity)?.window?.let { w ->
                val controller = androidx.core.view.WindowCompat
                    .getInsetsController(w, view)
                controller.isAppearanceLightStatusBars = !lightBarIcons
                controller.isAppearanceLightNavigationBars = !lightBarIcons
            }
        }
        // TV 短视频全屏（HomeScreen 经 onFeedOverlayChange 上报）：
        // 藏侧栏、不垫 overscan，竖视频 pillarbox 铺满屏高
        val tvShortFullscreen = isTv && homeFeedOverlay &&
            appState.shortVideoMode && tab == Tab.HOME &&
            detailDrama == null && playRequest == null && login == null
        // TV 顶栏可见口径抽一份：渲染与焦点归还共用，
        // 防两处条件漂移（顶栏藏着还请求 tab 焦点，
        // 或顶栏回来了却不归还）
        // TV 减负删顶部导航栏（收藏页删、历史进首页、
        // 设置右上角齿轮）：顶栏恒不显，焦点落首页内容
        val tvTopBarVisible = false
        // 子页全关才算「返回」：登录盖在资源页上、网页
        // 盖在详情上、播放退回详情时下层子页还在，
        // tvSubPageOpen 不翻假，不抢下层子页的焦点；
        // 详情/播放退出动画期间 detailDrama/playRequest
        // 仍非空，动画完真关页才翻假请求，顶栏同帧
        // 已回组合，无竞态
        val tvSubPageOpen = detailDrama != null ||
            showResources || showDiagnostics ||
            login != null || playRequest != null ||
            appState.webPlayRequest != null
        LaunchedEffect(isTv, tvSubPageOpen) {
            if (!isTv) {
                // 界面模式切回手机再切 TV 时重新请一次
                // 冷启动焦点，不被旧 handled 挡住
                tvTabFocusHandledNonce = -1
                return@LaunchedEffect
            }
            if (tvSubPageOpen) {
                tvSubPageWasOpen = true
            } else if (tvSubPageWasOpen) {
                tvSubPageWasOpen = false
                // 单路仲裁：先关抢焦闸再递 nonce，下层页
                // tvInitialFocus 同帧重挂也不许与顶栏归还
                // 双路抢焦；闸在归还 effect 收尾时按需解除
                TvNavFocusGate.suppress()
                tvTabFocusNonce++
            }
        }
        // 冷启动（nonce=0 且未 done）与返回/关迷你窗
        // （nonce 递增）共用一条请求：顶栏可见才发，
        // requestFocus 查返回值，false 延帧重试 3 次；
        // 成功才置 done。切 tab 不改 nonce/done，不抢焦。
        // 返回短视频全屏时顶栏不可见、effect 不发，
        // 焦点归 feed 自管，不与之竞态
        LaunchedEffect(isTv, tvTopBarVisible, tvTabFocusNonce) {
            if (!isTv || !tvTopBarVisible) {
                return@LaunchedEffect
            }
            if (tvTabFocusNonce == tvTabFocusHandledNonce) {
                return@LaunchedEffect
            }
            // 先认领再请求：顶栏显隐翻转/关迷你窗同刻
            // 递增不重开第二路重试循环，归还只走这一路
            tvTabFocusHandledNonce = tvTabFocusNonce
            TvNavFocusGate.suppress()
            // 冷启动唯一落点：没真获焦就重试到实测
            // 获焦，不以 isSuccess 假判；顶栏与下层页
            // 同帧回组合，6 次约 0.4s 足够，旧版 11 次
            // 1.1s 与内容初始焦点对抢太久
            tvTabGranted = false
            var attempt = 0
            try {
                while (attempt <= 5 && !tvTabGranted) {
                    runCatching {
                        tvTabFocusRequester.requestFocus()
                    }
                    attempt++
                    if (!tvTabGranted && attempt <= 5) delay(80)
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                // 中途顶栏隐藏被取消：撤销认领+解闸，
                // 顶栏回来续请，不把这次归还烧掉
                tvTabFocusHandledNonce = -1
                if (tvNavFocusHolder.focusedTab == null) {
                    TvNavFocusGate.clear()
                }
                throw e
            }
            // 焦点没落导航栏才解闸（落了则由失焦回调解，
            // 同获焦切页口径）；耗尽不无限抢，下次子页
            // 返回 nonce 递增再请
            if (tvNavFocusHolder.focusedTab == null) {
                TvNavFocusGate.clear()
            }
        }
        Box(Modifier.fillMaxSize().then(if (isTv) Modifier.tvGradientBackground(dark) else Modifier.background(scheme.background))) {
          // TV 沉浸式背景：焦点海报全屏衬底（浏览页才显，
          // 子页/播放/短视频全屏淡出）；静态玻璃顶栏浮其上
          if (isTv) {
              TvImmersiveBackground(
                  // 原 TV 首页（网格/行式）不挂全屏沉浸
                  // 背景：省一层全屏合成与换图，焦点更跟手
                  enabled = false,
                  dark = dark,
              )
          }
          Column(
            Modifier.fillMaxSize().padding(
                // overscan 覆盖登录页（完成钮不贴边被裁），
                // 播放页与 TV 短视频全屏不垫
                if (isTv && playRequest == null &&
                    appState.webPlayRequest == null &&
                    !tvShortFullscreen) {
                    // overscan 安全边距：左右 48/上下 32，
                    // 导航胶囊与内容都不贴屏边（真机反馈贴边）
                    PaddingValues(horizontal = 48.dp, vertical = 32.dp)
                } else {
                    PaddingValues(0.dp)
                }
            )
          ) {
            // TV 顶部导航：与手机端同款悬浮胶囊液态玻璃
            // （整条胶囊容器 glassSurface dense 实体面 +
            // 悬浮阴影，顶部居中），选中项实心胶囊随深浅翻；
            // 焦点另走对比色框（选中胶囊上反色框、未选中
            // onSurface 框）+ 放大，与选中态一眼分开。冷启动初始
            // 焦点落选中项。子页（详情/资源/诊断/网页播放）
            // 藏顶部导航，焦点只在子页内，BACK 退子页。
            // 导航占布局高度（不悬浮压内容），overscan
            // 边距由外层 Column 统一给（48/32）
            if (tvTopBarVisible) {
                Row(
                    Modifier.fillMaxWidth().zIndex(2f)
                        .padding(top = 2.dp, bottom = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // 左侧源名：与导航栏平齐同排，液态玻璃
                    // 胶囊（仅首页显示，其余页占位保导航居中）
                    Box(Modifier.weight(1f)) {
                        if (tab == Tab.HOME &&
                            appState.currentSourceName.isNotBlank()
                        ) {
                            Box(
                                Modifier
                                    // TV 无大阴影：16dp 软阴影在
                                    // 焦点缩放/内容滚动时整条
                                    // 重绘，低端盒子掉帧；实体
                                    // 玻璃面+描边定边足够
                                    .glassSurface(
                                        RoundedCornerShape(50),
                                        dense = true,
                                    )
                                    .padding(
                                        horizontal = 22.dp,
                                        vertical = 16.dp,
                                    ),
                            ) {
                                Text(
                                    appState.currentSourceName,
                                    fontSize = 16.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    color = scheme.onSurface,
                                )
                            }
                        }
                    }
                    Row(
                        Modifier
                            // 同上：导航胶囊去 16dp 阴影
                            .glassSurface(
                                RoundedCornerShape(50), dense = true,
                            )
                            .padding(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement =
                            Arrangement.spacedBy(2.dp),
                    ) {
                        visibleTabs.forEach { t ->
                            val selected = tab == t
                            // TV 顶栏颜色硬切（定版 0ms）：旧版
                            // 180ms animateColorAsState 在大作用
                            // 域逐帧重组，获焦切页与焦点缩放/
                            // 网格滚动同帧抢预算。选中胶囊随
                            // 深浅翻：深色白胶囊黑字、浅色黑
                            // 胶囊白字（onSurface/background）
                            val pillColor = if (selected) {
                                scheme.onSurface.copy(alpha = 0.92f)
                            } else {
                                Color.Transparent
                            }
                            val tabContentColor = if (selected) {
                                scheme.background
                            } else {
                                scheme.onSurface
                            }
                            Row(
                                Modifier
                                    // 带形 background 代替 clip：
                                    // clip 在焦点缩放 layer 外会
                                    // 把放大后的胶囊裁回原框
                                    .background(
                                        pillColor,
                                        RoundedCornerShape(50),
                                    )
                                    // 焦点环必须在 background
                                    // 之后、clickable 之前：
                                    // 在白底之前画会被选中
                                    // 白胶囊盖住看不见（黑框
                                    // 传了也白传）；在 clickable
                                    // 之前靠 hasFocus 感知子级
                                    .tvFocusHighlight(
                                        RoundedCornerShape(50),
                                        focusedBorderColor = if (selected) {
                                            scheme.background
                                        } else {
                                            scheme.onSurface
                                        },
                                        // 冷启动落点强可见：
                                        // 4dp 粗框+放大 1.12，
                                        // 与选中白胶囊一眼分开
                                        focusedScale = 1.15f,
                                        focusedBorderWidth = 5.dp,
                                    )
                                    .onFocusChanged {
                                        if (it.hasFocus) {
                                            if (selected) {
                                                tvTabGranted = true
                                            }
                                            // 获焦即切页：抢焦闸
                                            // 带 700ms 认领，扫描
                                            // 中不抢、停住后内容
                                            // 首项认领焦点（历史
                                            // 首卡白框）；160ms
                                            // 防抖后焦点还停在
                                            // 这个 tab 且无子页
                                            // 才真切，快速扫过只
                                            // 切最后停住的，不逐
                                            // 页挂载重页面卡帧
                                            tvNavFocusHolder
                                                .focusedTab = t
                                            TvNavFocusGate
                                                .suppress(
                                                    claimDelayMs = 700L,
                                                )
                                            tvNavFocusHolder
                                                .switchJob?.cancel()
                                            if (t != tab) {
                                                tvNavFocusHolder
                                                    .switchJob =
                                                    tvNavScope.launch {
                                                        // 10115 防抖 80->160ms：
                                                        // 遥控连按间隔常在
                                                        // 100ms 级，80ms 每
                                                        // 个中间 tab 都挂载
                                                        // 重页面（历史网格/
                                                        // 我的整页）极卡；
                                                        // 焦点框即时移动不
                                                        // 受影响，停住 160ms
                                                        // 切页仍跟手
                                                        delay(160)
                                                        if (tvNavFocusHolder
                                                                .focusedTab == t &&
                                                            tab != t &&
                                                            detailDrama == null &&
                                                            playRequest == null &&
                                                            login == null &&
                                                            !showResources &&
                                                            !showDiagnostics &&
                                                            appState
                                                                .webPlayRequest == null
                                                        ) {
                                                            tab = t
                                                            detailDrama = null
                                                            showResources = false
                                                            showDiagnostics = false
                                                        }
                                                    }
                                            }
                                        } else if (tvNavFocusHolder
                                                .focusedTab == t
                                        ) {
                                            // 焦点离开导航栏
                                            // （按下键进内容）：
                                            // 取消未触发的防抖
                                            // 切页（防脚下页面
                                            // 被换掉丢焦），解除
                                            // 抢焦闸，后续子页/
                                            // 弹窗初始焦点照常。
                                            // tab 间互移时旧 tab
                                            // 失焦事件若后到，
                                            // focusedTab 已是新
                                            // tab，不误清
                                            tvNavFocusHolder
                                                .focusedTab = null
                                            tvNavFocusHolder
                                                .switchJob?.cancel()
                                            TvNavFocusGate.clear()
                                        }
                                    }
                                    // 常驻 requester 只挂选中
                                    // tab：冷启动/子页返回/
                                    // 关迷你窗的归还请求都落
                                    // 这里（见 tvTopBarVisible
                                    // 处 effect）
                                    .then(
                                        if (selected) {
                                            Modifier.focusRequester(
                                                tvTabFocusRequester,
                                            )
                                        } else {
                                            Modifier
                                        },
                                    )
                                    .clickable {
                                        // 按确认=明确进页：取消
                                        // 防抖、解除抢焦闸，新页
                                        // 初始焦点照常落内容区
                                        // （获焦切页后已在该页时
                                        // 按确认不重挂载，焦点留
                                        // 导航栏，按下键进内容）
                                        tvNavFocusHolder
                                            .switchJob?.cancel()
                                        TvNavFocusGate.clear()
                                        tab = t
                                        detailDrama = null
                                        showResources = false
                                        showDiagnostics = false
                                    }
                                    .padding(
                                        horizontal = 22.dp,
                                        vertical = 10.dp,
                                    ),
                                verticalAlignment =
                                    Alignment.CenterVertically,
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp),
                            ) {
                                com.lvguo.video.ui.LvIconView(
                                    t.icon, size = 20.dp,
                                    tint = tabContentColor,
                                )
                                Text(
                                    t.label, fontSize = 16.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = tabContentColor,
                                )
                            }
                        }
                    }
                    Spacer(Modifier.weight(1f))
                }
            }
            Box(
                Modifier.weight(1f).fillMaxWidth()
                    // TV 内容区上键回本页导航 tab：顶栏
                    // 可见才挂（子页/播放/短视频全屏顶栏
                    // 藏着不挂，上键语义不变）；requester
                    // 只挂选中 tab，上键必落本页位置，
                    // 不按几何最近落到别的 tab
                    .then(
                        if (tvTopBarVisible) {
                            Modifier.tvContentExitUpToTab(
                                tvTabFocusRequester,
                            )
                        } else {
                            Modifier
                        },
                    )
                    // 301 播放进出转场底衬黑:淡出不再露近白底白屏
                    .then(
                        if (playRequest != null ||
                            (exitingKey != null && !isTv)
                        ) {
                            // TV 详情退出不垫黑：黑矩形缩在
                            // overscan 内会露一圈渐变蓝边
                            Modifier.background(Color.Black)
                        } else {
                            Modifier
                        },
                    )
                    .then(
                        when {
                            immersive || isTv -> Modifier
                            showingDetail -> Modifier
                                .windowInsetsPadding(
                                    WindowInsets.statusBars
                                        .only(WindowInsetsSides.Top)
                                )
                                .windowInsetsPadding(
                                    WindowInsets.displayCutout
                                        .only(WindowInsetsSides.Horizontal)
                                )
                            else -> Modifier
                                .windowInsetsPadding(
                                    WindowInsets.statusBars
                                        .only(WindowInsetsSides.Top)
                                )
                                .windowInsetsPadding(
                                    (if (login != null)
                                        WindowInsets.navigationBars
                                    else WindowInsets.navigationBars
                                        .union(WindowInsets.ime))
                                        .only(WindowInsetsSides.Bottom)
                                )
                                // 261: 横屏三键导航在侧边，补水平 inset
                                .windowInsetsPadding(
                                    WindowInsets.navigationBars
                                        .only(WindowInsetsSides.Horizontal)
                                )
                                .windowInsetsPadding(
                                    WindowInsets.displayCutout
                                        .only(WindowInsetsSides.Horizontal)
                                )
                        }
                    )
                    // 503 去整页 backdrop 录制：每帧录全屏供底栏
                    // 取样是网格刷新卡顿主因，且取样坐标与底栏
                    // 不齐透镜错位盖图标。底栏改 iOS 静态材质。
                    .then(Modifier)
                    .nestedScroll(navScrollConn)
            ) {
                val req = playRequest
                val detail = detailDrama
                when {
                    // 已登录守卫命中时不开页（见上
                    // loginSlotLoggedIn），落回下层页面
                    login != null && !loginSlotLoggedIn -> Box(
                        // TV 不在 overscan 内重绘渐变：外层整屏
                        // 渐变透出，免内层渐变重启在安全边距
                        // 边界形成蓝边色阶；手机保持原样
                        Modifier.fillMaxSize(),
                    ) {
                        TvPageEnter(
                            transitionKey = "login:" +
                                login.moduleName + ":" +
                                login.accountName,
                        ) {
                        LoginWebViewScreen(
                        // 多账号槽位（爱优腾）标题/扫码卡显示
                        // 平台名，同核验文案口径
                        moduleName = login.accountName
                            .ifEmpty { login.moduleName },
                        url = login.url,
                        userAgent = login.userAgent,
                        cookieHosts = login.cookieHosts,
                        qrHints = login.qrHints,
                        onClose = { cookie, ua, profile ->
                            appState.onLoginClosed(
                                cookie, ua, profile,
                            )
                        },
                        // TV 取消：直接关请求不核验、不标记
                        // 登录（成功只认 onLoginClosed 核验）
                        onCancel = {
                            appState.dismissLoginRequest(
                                "已取消「${login.accountName.ifEmpty { login.moduleName }}」登录",
                            )
                        },
                        )
                        }
                    }
                    appState.webPlayRequest != null -> Box(
                        Modifier.fillMaxSize()
                            .background(androidx.compose.ui.graphics.Color.Black),
                    ) {
                        val web = appState.webPlayRequest!!
                        // 426 切集重建网页屏，旧集画面/广告
                        // 状态不残留，当前集铺满重新取源
                        androidx.compose.runtime.key(
                            web.webPlayUrl,
                            appState.webPlayChapter,
                            appState.webPlayReloadNonce,
                        ) {
                        WebPlaybackScreen(
                            title = appState.webPlayTitle,
                            moduleId = appState
                                .webPlayModuleIdPublic,
                            platform = web.webPlatform
                                .ifEmpty { "官方" },
                            url = web.webPlayUrl,
                            hints = web.webNativeHints,
                            fallbackUrl = web.webFallbackUrl,
                            route = web.webRoute,
                            borderless = web.webBorderless,
                            onClose = {
                                appState.closeWebPlay()
                            },
                            onOpenOfficialApp = {
                                appState.closeWebPlay()
                                appState.externalPlayRequest = web
                            },
                            onSessionRefreshed = {
                                appState.onWebPlaybackSessionRefreshed()
                            },
                            currentEpisode =
                                appState.webPlayChapter,
                            episodes =
                                appState.webPlayEpisodes(),
                            resumeSec =
                                appState.webResumeSec(),
                            referer = web.webReferer,
                            userAgent = web.webUserAgent,
                            viewportWidth =
                                web.webViewportWidth,
                            onSelectEpisode = { idx ->
                                appState.selectWebEpisode(idx)
                            },
                            onStreamCaptured = { u, h, pos, dur, pl ->
                                appState.onWebStreamCaptured(
                                    u, h, pos, dur, pl,
                                )
                            },
                        )
                        }
                    }
                    req != null -> {
                        val effective = if (
                            appState.playDramaId == req.drama.id &&
                            req.chapterVariants.isEmpty()
                        ) {
                            req.copy(
                                variants = appState.playVariants,
                                variantsChapterIndex = appState.playVariantsChapter,
                                chapters = req.chapters.ifEmpty {
                                    appState.webPlayEpisodes()
                                        .ifEmpty {
                                            appState.chaptersFor(
                                                req.drama.id,
                                            )
                                        }
                                },
                            )
                        } else {
                            req
                        }
                        // 285 播放器进出统一弹簧转场：幅度比
                        // 内容页小（上浮 14dp/缩放 .99），只动
                        // layer 不重建 Surface，画面不黑不重绑
                        LvPageTransition(
                            transitionKey = "player:${req.drama.id}",
                            exiting = exitingKey ==
                                "player:${req.drama.id}",
                            onExitFinished = {
                                // 286 小窗保播退出不释放同一
                                // holder（详情上小窗继续播）；
                                // 普通返回才释放并清同步源，
                                // 同剧残留小窗一并撤
                                if (!keepPlaybackOnPlayerExit) {
                                    com.lvguo.video.playback
                                        .PlaybackHolder.release(context)
                                    if (appState.miniPlayer
                                            ?.drama?.id == req.drama.id
                                    ) {
                                        appState.dismissMiniPlayer()
                                    }
                                    appState.clearNowPlaying()
                                }
                                keepPlaybackOnPlayerExit = false
                                playRequest = null
                                exitingKey = null
                            },
                            riseDp = 14f,
                            scaleFrom = 0.99f,
                        ) {
                        PlayerScreen(
                            request = effective,
                            defaultSpeed = settings.defaultSpeed,
                            longPressSpeed = settings.longPressSpeed,
                            skipIntroSec = settings.skipIntroSec,
                            skipOutroSec = settings.skipOutroSec,
                            backgroundPlay = settings.backgroundPlay,
                            autoPip = settings.autoPip,
                            showClock = settings.showClock,
                            showSpeedMeter = settings.showSpeedMeter,
                            swipeLevels = settings.swipeLevels,
                            startMuted = settings.startMuted,
                            keepScreenAwake = settings.keepScreenAwake,
                            recordHistory = settings.recordHistory,
                            doubleTapSeek = settings.doubleTapSeek,
                            swipeEpisodes = settings.swipeEpisodes,
                            longPressBoostEnabled = settings.longPressBoostEnabled,
                            boostZone = settings.boostZone,
                            boostZoneWidth = settings.boostZoneWidth,
                            videoFit = settings.videoFit,
                            autoAdvance = settings.autoAdvance,
                            danmakuEnabled = settings.danmakuEnabled,
                            danmakuPrefs = settings.danmakuPrefs,
                            onPeekVariants = {
                                if (req.chapterVariants.isEmpty()) {
                                    appState.peekVariants(req.drama, it)
                                } else {
                                    emptyList()
                                }
                            },
                            onLoadDanmaku = { chapterIndex, callback ->
                                appState.loadDanmaku(
                                    req.drama, chapterIndex, callback,
                                )
                            },
                            onError = { reason ->
                                appState.notePlaybackFailure(reason)
                            },
                            isFavorite = appState.isFavorite(req.drama),
                            onBack = {
                                if (exitingKey == null) {
                                    exitingKey =
                                        "player:${req.drama.id}"
                                }
                            },
                            // 286 点「迷你窗」自动回该剧详情，
                            // 小窗浮详情继续播（随后 onBack
                            // 退页保播不释放）；本地下载
                            // 无详情页，只登记小窗回原页
                            onMiniPlayer = {
                                returnToDetailWithMini(
                                    it,
                                    openDetail =
                                        req.chapterVariants.isEmpty(),
                                )
                            },
                            onChapterChange = {
                                // 286 切集同步：集号先行写入
                                // 同步源，PiP 回详情/详情高亮
                                // 不拿初始集猜（进度随后补）
                                appState.noteNowPlaying(
                                    req.drama.id, it,
                                    chapterTitle = req.chapters
                                        .getOrNull(it)?.title,
                                )
                                if (req.chapterVariants.isEmpty()) {
                                    resolveEpisodeTvAware(req.drama, it)
                                }
                            },
                            onNeedVariants = {
                                resolveEpisodeTvAware(req.drama, it)
                            },
                            onRecoverResolve = { idx, siteId, lineName ->
                                appState.resolveForRecovery(
                                    req.drama, idx, siteId, lineName,
                                )
                            },
                            onPrefetchNeighbors = {
                                appState.prefetchNeighbors(
                                    req.drama, it, req.chapters.size,
                                )
                            },
                            onSpeedChange = { speed ->
                                appState.updateSettings(
                                    settings.copy(defaultSpeed = speed)
                                )
                            },
                            onProgress = { idx, pos, dur ->
                                // 286 进度同步源（PiP/小窗/详情
                                // 共用；集号另由 onChapterChange
                                // 无条件同步，不靠进度回调）
                                appState.noteNowPlaying(
                                    req.drama.id, idx,
                                    positionMs = pos,
                                    durationMs = dur,
                                    playing = com.lvguo.video.playback
                                        .PlaybackHolder.peek()
                                        ?.isPlaying,
                                    chapterTitle = req.chapters
                                        .getOrNull(idx)?.title,
                                )
                                if (req.chapterVariants.isEmpty()) {
                                    appState.recordProgress(
                                        req.drama, idx, pos, dur,
                                        explicitChapter = true,
                                    )
                                }
                            },
                            onToggleFavorite = { appState.toggleFavorite(req.drama) },
                            onDownloadChapter = { idx ->
                                if (req.chapterVariants.isNotEmpty()) {
                                    appState.showMessage(
                                        "本地文件无需下载"
                                    )
                                } else {
                                    appState.downloadChapter(
                                        req.drama, idx,
                                    )
                                }
                            },
                        )
                        }
                    }
                    showDiagnostics -> Box(
                        // TV 不在 overscan 内重绘渐变：外层整屏
                        // 渐变透出，免内层渐变重启在安全边距
                        // 边界形成蓝边色阶；手机保持原样
                        Modifier.fillMaxSize(),
                    ) {
                        // 466 手机补进出转场（原 TvPageEnter 手机
                        // 直达硬切）；TV 仍 LvPageTransition 轻量档
                        LvPageTransition(
                            transitionKey = "diagnostics",
                            exiting = exitingKey == "diagnostics",
                            onExitFinished = {
                                showDiagnostics = false
                                exitingKey = null
                            },
                        ) {
                        DiagnosticsScreen(
                        text = appState.diagnosticsText,
                        onBack = {
                            if (exitingKey == null) {
                                exitingKey = "diagnostics"
                            }
                        },
                        onRefresh = { appState.refreshDiagnostics() },
                        onClearCache = { appState.clearCache() },
                        )
                        }
                    }
                    showResources -> Box(
                        // TV 不在 overscan 内重绘渐变：外层整屏
                        // 渐变透出，免内层渐变重启在安全边距
                        // 边界形成蓝边色阶；手机保持原样
                        Modifier.fillMaxSize(),
                    ) {
                        LvPageTransition(
                            transitionKey = "resources",
                            exiting = exitingKey == "resources",
                            onExitFinished = {
                                showResources = false
                                exitingKey = null
                            },
                        ) {
                        ResourcesScreen(
                        modules = appState.modules,
                        onBack = {
                            if (exitingKey == null) {
                                exitingKey = "resources"
                            }
                        },
                        onSetCurrent = { appState.setCurrentModule(it) },
                        onToggleEnabled = { m, on -> appState.setModuleEnabled(m, on) },
                        onInstallFromUrl = { appState.installFromUrl(it) },
                        onInstallFromFile = onInstallFromFile,
                        catalogItems = appState.moduleCatalog,
                        catalogLoading = appState.moduleCatalogLoading,
                        catalogError = appState.moduleCatalogError,
                        onRefreshCatalog = {
                            appState.refreshModuleCatalog()
                        },
                        onInstallCatalogModule = {
                            appState.installCatalogModule(it)
                        },
                        onRemove = { appState.removeModule(it) },
                        onSetShortVideoMode = { m, on ->
                            appState.setShortVideoMode(m.id, on)
                        },
                        )
                        }
                    }
                    detail != null -> Box(
                        // TV 不在 overscan 内重绘渐变：外层整屏
                        // 渐变透出，免内层渐变重启在安全边距
                        // 边界形成蓝边色阶；手机保持原样
                        Modifier.fillMaxSize(),
                    ) {
                        val last = appState.historyItemFor(detail)
                        // 286 小窗正播本剧时详情同步以小窗
                        // 实时集号/进度为准（历史 5 秒一记
                        // 且小窗期不记，必 stale）；高亮、
                        // 继续播放定位、选同集续播都跟小窗
                        val miniHere = appState.miniPlayer
                            ?.takeIf { it.drama.id == detail.id }
                        val chapters = if (appState.detailDrama?.id == detail.id) {
                            appState.detailChapters
                        } else {
                            emptyList()
                        }
                        // 261: key(detail.id) 防详情状态跨剧残留
                        key(detail.id) {
                        // 285 详情进出统一弹簧转场（淡入上浮
                        // 缩放/退出下沉淡出，换季 key 变重跑）
                        LvPageTransition(
                            transitionKey = "detail:${detail.id}",
                            exiting = exitingKey ==
                                "detail:${detail.id}",
                            onExitFinished = {
                                detailDrama = null
                                exitingKey = null
                            },
                        ) {
                        DetailScreen(
                            drama = if (appState.detailDrama?.id == detail.id) {
                                appState.detailDrama ?: detail
                            } else {
                                detail
                            },
                            chapters = chapters,
                            loading = appState.detailLoading,
                            isFavorite = appState.isFavorite(detail),
                            lastChapterIndex = miniHere?.chapterIndex
                                ?: last?.chapterIndex ?: -1,
                            lastPositionMs = miniHere?.positionMs
                                ?: last?.positionMs ?: 0L,
                            lastDurationMs = miniHere?.durationMs
                                ?: last?.durationMs ?: 0L,
                            // chapterTitle 形如「第 3 集」，抽集号给续播匹配；
                            // 小窗集以选集 episodeLabel 优先对号
                            lastEpisodeLabel = miniHere?.let { mini ->
                                chapters.getOrNull(mini.chapterIndex)
                                    ?.episodeLabel
                                    ?.filter { it.isDigit() }
                                    ?.ifEmpty { null }
                                    ?: mini.chapterTitle
                                        .filter { it.isDigit() }
                            } ?: last?.chapterTitle
                                ?.filter { it.isDigit() } ?: "",
                            // 详情失败时错误进页内错误卡（摘要/分类/重试，3.9）
                            errorText = if (!appState.detailLoading &&
                                chapters.isEmpty()
                            ) {
                                appState.message
                            } else {
                                null
                            },
                            onBack = {
                                if (exitingKey == null) {
                                    exitingKey =
                                        "detail:${detail.id}"
                                }
                            },
                            // 286 详情选集切集同步：选小窗正播
                            // 同一集用 holder 实时位置回全屏
                            // 不倒带；选别集按详情口径起播，
                            // play() 撤小窗、全屏同 holder 切集，
                            // 再点迷你窗回详情集号已同步
                            onPlayAt = { index, pos ->
                                // 286 验线：pos=0 含「同集已看完
                                // 从头播」，此时不许拿 holder
                                // 片尾位置覆盖，免点继续播放
                                // 又落回片尾立即结束
                                val livePos = if (
                                    miniHere != null && pos > 0 &&
                                    index == miniHere.chapterIndex
                                ) {
                                    com.lvguo.video.playback
                                        .PlaybackHolder.peek()
                                        ?.currentPosition
                                        ?.coerceAtLeast(0)
                                        ?: miniHere.positionMs
                                } else {
                                    pos
                                }
                                play(detail, chapters, index, livePos)
                            },
                            onSwitchSeason = { openDrama(it) },
                            onLookupSeasons = { appState.lookupSeasons(it) },
                            blurCover = appState.blursCover(explore = false),
                            // 入口预热（3.7）：prefetchNeighbors 预解析 index±1，
                            // 传 resume-1 即预热续播集本身（缓存新鲜度去重、
                            // 失败静默都在 AppState 内）
                            onWarmStart = { index ->
                                appState.prefetchNeighbors(detail, index - 1, chapters.size)
                            },
                            onRetryDetail = { appState.openDrama(detail) },
                            // 续播校验（6.7）：所属模块未装/停用明示不播；
                            // 点开条目的源内 id 给详情对号，返回对不上取消续播
                            sourceInstalled = detail.source.isEmpty() ||
                                appState.modules.any {
                                    it.id == detail.source && it.enabled
                                },
                            sourceName = appState.modules
                                .firstOrNull { it.id == detail.source }
                                ?.name ?: detail.source,
                            requestedSourceId = detail.sourceId.ifEmpty {
                                detail.id.substringAfter(':', detail.id)
                            },
                            requestedDramaId = detail.id,
                            onToggleFavorite = { appState.toggleFavorite(detail) },
                            isFollowing = appState.isFollowing(detail.id),
                            onToggleFollow = { appState.toggleFollow(detail) },
                            onDownloadAll = { appState.downloadAll(detail) },
                            onDownloadChapter = { idx ->
                                appState.downloadChapter(detail, idx)
                            },
                            onShare = { onShare(detail) },
                        )
                        }
                        }
                    }
                    else -> Box(Modifier.fillMaxSize()) {
                        // 279 首页保活：常驻组合不销毁（feedActive
                        // =false 已暂停），回首页不重建 Pager/播放
                        // 器/封面，免卡顿。285 不再切 alpha 藏首页：
                        // Surface 容器 alpha 翻转易闪黑，且覆盖层
                        // 淡入淡出时正需首页画面在底下透出做交叉
                        // 淡化；非首页时覆盖层不透明背景整面盖住，
                        // 指针屏障+清语义照旧，首页不做任何变换，
                        // 上下滑手感与 Surface 均不受转场影响
                        Box(
                            Modifier.fillMaxSize()
                                .zIndex(if (tab == Tab.HOME) 1f else 0f)
                                // 非 HOME 时封堵保活首页焦点：
                                // 指针屏障只挡触摸，D-pad 仍能
                                // 聚焦看不见的卡片误触发
                                .tvBlockFocus(isTv && tab != Tab.HOME)
                                // TV 非首页时保活首页不绘制
                                // （组合/状态保留，draw 阶段读
                                // tab 只失效绘制不重组）
                                .then(
                                    if (isTv) {
                                        Modifier.drawWithContent {
                                            if (tab == Tab.HOME) {
                                                drawContent()
                                            }
                                        }
                                    } else {
                                        Modifier
                                    },
                                )
                                .then(
                                    if (tab == Tab.HOME) Modifier
                                    else Modifier.clearAndSetSemantics { },
                                ),
                        ) {
                        HomeScreen(
                            sourceName = appState.currentSourceName,
                            sourceId = appState.currentSourceId,
                            categories = appState.categories,
                            selectedCategoryId = appState.selectedCategoryId,
                            items = appState.homeItems,
                            loading = appState.homeLoading,
                            hasMore = appState.homeHasMore,
                            warning = appState.homeWarning,
                            initialMode = appState.homeMode,
                            shortVideoMode = appState.shortVideoMode,
                            tvHomeGrid = settings.tvHomeGrid,
                            tvHomeLayout = settings.tvHomeLayout,
                            // CatTV 继续观看：现有历史当前源
                            // 隔离、未看完有进度才进，最多 20；
                            // 无历史空表首页不占位
                            continueItems = remember(
                                appState.historyItems,
                                appState.currentSourceId, isTv,
                            ) {
                                if (!isTv) {
                                    emptyList()
                                } else {
                                    appState.historyItems
                                        .filter {
                                            com.lvguo.video.data
                                                .SharedLibrary
                                                .isVisible(
                                                    it.source,
                                                    appState
                                                        .currentSourceId,
                                                    appState.settings
                                                        .sharedHistorySources,
                                                ) &&
                                                !it.finished &&
                                                (it.positionMs > 0 ||
                                                    it.chapterIndex > 0)
                                        }
                                        .distinctBy { it.drama.id }
                                        .take(20)
                                }
                            },
                            onContinueDrama = { item ->
                                playHistory(item)
                            },
                            // TV tvOS 行式墙：继续观看/收藏行
                            // TV 切源隔离：只显示当前源的历史/收藏，
                            // 无源标记旧数据不混入（与历史页口径一致）
                            favoriteDramas = remember(
                                appState.historyItems,
                                appState.currentSourceId, isTv,
                                appState.settings
                                    .sharedHistorySources,
                            ) {
                                // 506 修串源 bug：旧版手机
                                // (!isTv) 不按源过滤，全源
                                // 收藏串进首页网格/行式；
                                // 现与历史/收藏页同口径——
                                // 同源或同在勾选集才可见
                                // (historyItems 已合并过滤，
                                // 此处再守一层防回归)
                                appState.historyItems
                                    .filter {
                                        it.favorite &&
                                            com.lvguo.video.data
                                                .SharedLibrary
                                                .isVisible(
                                                    it.source,
                                                    appState
                                                        .currentSourceId,
                                                    appState.settings
                                                        .sharedHistorySources,
                                                )
                                    }
                                    .map { it.drama }
                                    .distinctBy { it.id }
                            },
                            onShortVideoAction = { drama, action, extra, cb ->
                                appState.shortVideoActionJson(
                                    drama, action, extra, cb,
                                )
                            },
                            searchResults = appState.searchResults,
                            searchHistory = appState.searchHistory,
                            feedVariants = appState.feedVariants,
                            feedErrors = appState.feedErrors,
                            feedLoadingIds = appState.feedLoadingIds,
                            blurCovers = appState.blursCover(explore = true),
                            showBlurButton = settings.blurCoversButton,
                            coverBlurred = appState.coverBlurMode != "off",
                            onToggleBlur = { appState.toggleCoverBlur() },
                            hasModule = appState.modules.any { it.isCurrent },
                            onOpenResources = { showResources = true },
                            onOpenSettings = { tab = Tab.MINE },
                            // 推荐流暂停仲裁：首页 tab 且无子页覆盖才播
                            // 286 小窗在播时 feed 不许抢播双声：
                            // 回首页浏览小窗继续，关小窗才恢复
                            feedActive = tab == Tab.HOME &&
                                appState.miniPlayer == null &&
                                detailDrama == null && playRequest == null &&
                                !showResources &&
                                !showDiagnostics && login == null,
                            initialFeedIndex = appState.feedPageIndex,
                            initialFeedItemId = appState.feedPageItemId,
                            searchQuery = appState.searchQuery,
                            searchLoading = appState.searchLoading,
                            searchLoadingMore = appState.searchLoadingMore,
                            searchHasMore = appState.searchHasMore,
                            searchError = appState.searchError,
                            onLoadMoreSearch = { appState.loadMoreSearch() },
                            onRetrySearch = { appState.retrySearch() },
                            onClearSearchHistory = {
                                appState.clearSearchHistory()
                            },
                            onResetSearch = { appState.resetSearch() },
                            onCategory = { appState.selectCategory(it) },
                            onSearch = { appState.search(it) },
                            onOpenDrama = { openDrama(it) },
                            onPlayFeed = { drama, pos ->
                                // 376 网页/外部源不进播放器
                                if (appState
                                        .isExternalOrWebSource(drama)
                                ) {
                                    appState.beginPlay(drama, 0)
                                } else {
                                    playRequest = appState
                                        .feedPlayRequest(drama, pos)
                                }
                            },
                            // 362 用户显式刷新（下拉/刷新钮/重试）：
                            // 抖音官方推荐传 refresh+seen 换批
                            onRefresh = {
                                appState.refreshHome(userRefresh = true)
                            },
                            onLoadMore = { appState.loadMoreHome() },
                            onModeChange = { appState.updateHomeMode(it) },
                            onFeedOverlayChange = { homeFeedOverlay = it },
                            onShortSheetChange = { shortSheetOpen = it },
                            searchRequest = searchRequest,
                            searchCloseRequest = searchCloseRequest,
                            onSearchActiveChange = { searchActive = it },
                            onSearchClosed = {
                                if (searchViaBottomBar &&
                                    tabBeforeSearch != Tab.HOME
                                ) {
                                    tab = tabBeforeSearch
                                }
                                searchViaBottomBar = false
                            },
                            // 推荐流设置真接线（旧版未传全走
                            // 默认值：长按倍速/后台/弹幕开关
                            // 在推荐流里改了没反应）
                            longPressSpeed = settings.longPressSpeed,
                            longPressBoostEnabled =
                                settings.longPressBoostEnabled,
                            backgroundPlay = settings.backgroundPlay,
                            // 首页播放学 iOS：默认倍速/跳片头进推荐流
                            defaultSpeed = settings.defaultSpeed,
                            skipIntroSec = settings.skipIntroSec,
                            homeCarousel = settings.homeCarousel,
                            danmakuEnabled = settings.danmakuEnabled,
                            danmakuPrefs = settings.danmakuPrefs,
                            onLoadFeedDanmaku = { drama, cb ->
                                appState.loadDanmaku(drama, 0, cb)
                            },
                            onFeedPageChanged = { appState.onFeedPageChanged(it) },
                            onFeedRetry = { appState.retryFeed(it) },
                            onFeedFirstFrame = {
                                appState.notifyFeedFirstFrame(it)
                            },
                            feedSessionKey = appState.feedSessionKey,
                            onFeedProgress = { drama, pos, dur ->
                                appState.recordProgress(drama, 0, pos, dur)
                            },
                            rankingBoards = appState.rankingBoards,
                            selectedRankingBoardId =
                                appState.selectedRankingBoardId,
                            rankingItems = appState.rankingItems,
                            rankingLoading = appState.rankingLoading,
                            rankingHasMore = appState.rankingHasMore,
                            rankingError = appState.rankingError,
                            onSelectRankingBoard = {
                                appState.selectRankingBoard(it)
                            },
                            onLoadMoreRankings = {
                                appState.loadMoreRankings()
                            },
                            searchSuggestions = appState.searchSuggestions,
                            onQueryChange = {
                                appState.requestSearchSuggestions(it)
                            },
                        )
                        // 280 不可见首页上盖指针屏障，防穿透误触
                        if (tab != Tab.HOME) {
                            Box(
                                Modifier.fillMaxSize().pointerInput(Unit) {
                                    awaitPointerEventScope {
                                        while (true) {
                                            awaitPointerEvent().changes
                                                .forEach { it.consume() }
                                        }
                                    }
                                },
                            )
                        }
                        }
                        // 285 tab 切换统一弹簧转场：覆盖层入场只
                        // 淡入（上浮缩放由内层 LvPageTransition
                        // 按 tab key 重跑，tab 间互切也生效），
                        // 退回首页整层淡出+下沉+微缩，底下首页
                        // 画面透出交叉淡化，不硬跳不黑屏；减动
                        // 效全部归零直达
                        androidx.compose.animation.AnimatedVisibility(
                            visible = tab != Tab.HOME,
                            modifier = Modifier.fillMaxSize()
                                .zIndex(1f),
                            enter = fadeIn(
                                if (pageMotionReduced || isTv) {
                                    tween<Float>(0)
                                } else {
                                    spring<Float>(
                                        dampingRatio = 0.82f,
                                        stiffness = Spring
                                            .StiffnessMediumLow,
                                    )
                                },
                            ),
                            // TV 退回首页：150ms 定长淡出+小幅
                            // 下沉+微缩（入场由内层转场负责，
                            // 外层入场保持即时防双层淡入叠加）
                            exit = fadeOut(
                                when {
                                    pageMotionReduced ->
                                        tween<Float>(0)
                                    isTv -> tween<Float>(0)
                                    else -> spring<Float>(
                                        dampingRatio = 0.9f,
                                        stiffness = Spring
                                            .StiffnessMedium,
                                    )
                                },
                            ) + slideOutVertically(
                                when {
                                    pageMotionReduced ->
                                        tween<IntOffset>(0)
                                    isTv -> tween<IntOffset>(0)
                                    else -> spring<IntOffset>(
                                        dampingRatio = 0.9f,
                                        stiffness = Spring
                                            .StiffnessMedium,
                                    )
                                },
                            ) {
                                if (isTv) it / 48 else it / 24
                            } + scaleOut(
                                when {
                                    pageMotionReduced ->
                                        tween<Float>(0)
                                    isTv -> tween<Float>(0)
                                    else -> spring<Float>(
                                        dampingRatio = 0.9f,
                                        stiffness = Spring
                                            .StiffnessMedium,
                                    )
                                },
                                targetScale =
                                    if (isTv) 0.99f else 0.97f,
                            ),
                        ) {
                        Box(
                            Modifier.fillMaxSize()
                                .then(if (isTv) Modifier else Modifier.background(scheme.background)),
                        ) {
                        LvPageTransition(
                            transitionKey =
                                if (tab != Tab.HOME) tab
                                else lastOverlayTab,
                        ) {
                        when (
                            if (tab != Tab.HOME) tab
                            else lastOverlayTab
                        ) {
                        Tab.HOME -> Unit
                        Tab.HISTORY -> HistoryScreen(
                            items = appState.historyItems,
                            sourceName = appState.currentSourceName,
                            blurCovers = appState.blursCover(explore = false),
                            onOpen = { openDrama(it.drama) },
                            onContinue = { playHistory(it) },
                            onDelete = { appState.deleteHistory(it) },
                            onDeleteBatch = {
                                appState.deleteHistoryBatch(it)
                            },
                            onSyncHistory = appState.modules
                                .firstOrNull {
                                    it.isCurrent && it.hasLogin
                                }?.let { m ->
                                    { appState.syncHistory(m) }
                                },
                            currentSourceId = appState.modules
                                .firstOrNull { it.isCurrent }?.id ?: "",
                            sharedSources = appState.settings
                                .sharedHistorySources,
                            onToggleFavorite = {
                                appState.toggleHistoryFavorite(it)
                            },
                        )
                        Tab.FAVORITES -> if (true) { // 496 收藏只显示收藏（历史独立底栏）
                            HistoryScreen(
                                items = appState.historyItems,
                                sourceName = appState.currentSourceName,
                                blurCovers = appState.blursCover(explore = false),
                                onOpen = { openDrama(it.drama) },
                                onContinue = { playHistory(it) },
                                onDelete = { appState.deleteHistory(it) },
                                // 收藏多选=取消收藏，逐条墓碑
                                onDeleteBatch = {
                                    appState.unfavoriteBatch(it)
                                },
                                favoritesOnly = true,
                                currentSourceId = appState.modules
                                    .firstOrNull { it.isCurrent }?.id ?: "",
                                sharedSources = appState.settings
                                    .sharedHistorySources,
                                onToggleFavorite = {
                                    appState.toggleHistoryFavorite(it)
                                },
                            )
                        } else {
                            // 386 历史/收藏合并，默认收藏
                            LibraryScreen(
                                items = appState.historyItems,
                                sourceName = appState.currentSourceName,
                                blurCovers = appState.blursCover(explore = false),
                                favorites = libraryFavorites,
                                showHistory = settings.historyTab,
                                onSegmentChange = {
                                    libraryFavorites = it
                                },
                                onOpen = { openDrama(it.drama) },
                                onContinue = { playHistory(it) },
                                onDelete = { appState.deleteHistory(it) },
                                onDeleteHistoryBatch = {
                                    appState.deleteHistoryBatch(it)
                                },
                                onUnfavoriteBatch = {
                                    appState.unfavoriteBatch(it)
                                },
                                onSyncHistory = appState.modules
                                    .firstOrNull {
                                        it.isCurrent && it.hasLogin
                                    }?.let { m ->
                                        { appState.syncHistory(m) }
                                    },
                                currentSourceId = appState.modules
                                    .firstOrNull { it.isCurrent }?.id ?: "",
                                sharedSources = appState.settings
                                    .sharedHistorySources,
                                onToggleFavorite = {
                                    appState.toggleHistoryFavorite(it)
                                },
                            )
                        }
                        Tab.FOLLOWS -> FollowsScreen(
                            follows = appState.follows,
                            onCheckFollows = {
                                appState.checkFollowUpdates(force = true)
                            },
                            onUnfollow = { appState.unfollow(it) },
                            onUnfollowBatch = {
                                appState.unfollowBatch(it)
                            },
                            onOpenFollow = { entry ->
                                openDrama(
                                    UiDrama(
                                        id = entry.dramaId,
                                        source = entry.source,
                                        sourceId = entry.sourceId,
                                        title = entry.title,
                                        coverUrl = entry.coverUrl,
                                        totalEpisodes =
                                            entry.latestEpisodes,
                                    ),
                                )
                            },
                        )
                        Tab.DOWNLOADS -> DownloadsScreen(
                            // TV 切源隔离：下载只显示当前源
                            items = if (isTv) appState.downloads.filter {
                                it.drama.source ==
                                    appState.currentSourceId
                            } else appState.downloads,
                            blurCovers = appState.blursCover(explore = false),
                            onPlay = { d ->
                                appState.localPlayRequest(d)?.let {
                                    playRequest = it
                                }
                            },
                            onPauseResume = { appState.pauseResumeDownload(it) },
                            onRetry = { appState.retryDownload(it) },
                            onDelete = { appState.deleteDownload(it) },
                            onClearDone = { appState.clearDoneDownloads() },
                            onPauseAll = { appState.pauseAllDownloads() },
                            onResumeAll = {
                                appState.resumeAllDownloads()
                            },
                            onExport = { item ->
                                if (item.localPath.isNotEmpty()) {
                                    onShareFile(item.localPath)
                                }
                            },
                        )
                        Tab.MINE -> MineScreen(
                            // TV 外观恒深色：传深色副本让设置页
                            // 显示/直读都按深色，回写时还原原
                            // 外观字段，不把强制值落盘
                            settings = if (isTv) {
                                settings.copy(appearance = "深色")
                            } else {
                                settings
                            },
                            modules = appState.modules,
                            onSettingsChange = {
                                appState.updateSettings(
                                    if (isTv) {
                                        it.copy(
                                            appearance =
                                                settings.appearance,
                                            themeColor =
                                                settings.themeColor,
                                        )
                                    } else {
                                        it
                                    },
                                )
                            },
                            onOpenResources = { showResources = true },
                            onModuleLogin = { appState.moduleAccountAction(it) },
                            onModuleAccountLogin = { m, accountId, name ->
                                appState.moduleAccountAction(
                                    m, accountId = accountId,
                                    accountName = name,
                                )
                            },
                            onSyncHistory = { appState.syncHistory(it) },
                            onLvguoSyncNow = { appState.syncLvguoNow() },
                            onRefreshAccount = {
                                appState.refreshAccountStatusesOnMine()
                            },
                            onRefreshSync = {
                                appState.refreshAccountAndSession()
                            },
                            onDiagnostics = {
                                appState.refreshDiagnostics()
                                showDiagnostics = true
                            },
                            diaryUploadStatusText =
                                appState.diaryUploadStatusText,
                            diaryBusy = appState.diaryBusy,
                            onDiaryManualUpload = {
                                appState.manualDiaryUpload()
                            },
                            onOpenHistory = { tab = if (isTv) Tab.HOME else Tab.HISTORY },
                            moduleHomeModes = appState.moduleHomeModes,
                            onSetModuleHomeMode = { id, mode ->
                                appState.setModuleHomeMode(id, mode)
                            },
                            storage = appState.storageBreakdown,
                            onRefreshStorage = {
                                appState.refreshStorage()
                            },
                            onClearCache = { appState.clearCache() },
                            onDeleteAllData = {
                                appState.deleteAllData()
                            },
                            onRelationAction = { m, action, extra, cb ->
                                appState.moduleAccountActionJson(
                                    m.id, action, extra, cb,
                                )
                            },
                            devices = appState.devices,
                            devicesLoading = appState.devicesLoading,
                            devicesError = appState.devicesError,
                            lvguoAccount = appState.lvguoAccountName,
                            onLoadDevices = { appState.loadDevices() },
                            // 464 我的页下载行真接线（审计发现此前
                            // 未传参恒显暂无下载、点了没反应）
                            downloadsActiveCount = appState.downloads.count {
                                it.state.name == "QUEUED" ||
                                    it.state.name == "DOWNLOADING" ||
                                    it.state.name == "CONVERTING"
                            },
                            downloadsDoneCount = appState.downloads.count {
                                it.state.name == "DONE"
                            },
                            onOpenDownloads = { if (!isTv) tab = Tab.DOWNLOADS },
                        )
                        }
                        }
                        }
                        }
                    }
                }
                // 应用内迷你播放器（4.29/286）：右下角小窗
                // 浮详情/任意页继续播，点按回全屏同 holder
                // 续播；轮询把实时进度/时长/播态同步回
                // 小窗与 nowPlaying，详情高亮跟随。holder
                // 已被释放（关 PiP 等）则自清死卡不残留。
                val mini = appState.miniPlayer
                // TV 登录/网页播放时迷你窗隐藏：浮在登录/
                // 官方网页上既遮挡又能被 D-pad 聚焦误触
                // （暂停/关闭）；状态保留，关页后回来续显
                // 续轮询。手机保持原样不回归
                // TV 删小窗/后台：迷你窗恒不显（手机保留）
                if (!isTv && mini != null && playRequest == null &&
                    !(isTv && (login != null ||
                        appState.webPlayRequest != null))
                ) {
                    LaunchedEffect(mini.drama.id) {
                        var miniTicks = 0
                        while (true) {
                            delay(1000)
                            val p = com.lvguo.video.playback
                                .PlaybackHolder.peek()
                            if (p == null) {
                                appState.dismissMiniPlayer()
                                appState.clearNowPlaying()
                                break
                            }
                            val current = appState.miniPlayer
                                ?: break
                            if (current.drama.id != mini.drama.id) {
                                break
                            }
                            // 小窗进度落盘：旧版只同步 UI
                            // 不记历史，小窗看多久都丢；
                            // 每 5 秒记一轮带真集号
                            if (++miniTicks % 5 == 0 &&
                                p.currentPosition > 0
                            ) {
                                appState.recordProgress(
                                    current.drama,
                                    current.chapterIndex,
                                    p.currentPosition
                                        .coerceAtLeast(0),
                                    p.duration.takeIf { it > 0 }
                                        ?: current.durationMs,
                                    explicitChapter = true,
                                )
                            }
                            appState.noteNowPlaying(
                                current.drama.id,
                                current.chapterIndex,
                                positionMs = p.currentPosition
                                    .coerceAtLeast(0),
                                durationMs = p.duration
                                    .takeIf { it > 0 }
                                    ?: current.durationMs,
                                playing = p.isPlaying,
                                chapterTitle = appState
                                    .chaptersFor(current.drama.id)
                                    .getOrNull(current.chapterIndex)
                                    ?.title?.ifBlank { null },
                            )
                        }
                    }
                    Row(
                        Modifier.align(Alignment.BottomEnd)
                            // 沉浸/详情底未垫 insets 时自避导航栏，
                            // 免得压住悬浮底栏（内容页已垫，不重复）
                            .then(
                                if (immersive || showingDetail) {
                                    Modifier.navigationBarsPadding()
                                } else {
                                    Modifier
                                }
                            )
                            .padding(end = 16.dp, bottom = 96.dp)
                            .width(260.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .background(scheme.surface.copy(alpha = 0.84f)) // 307 微信胶囊半透
                            .glassSurface(RoundedCornerShape(16.dp), specular = true)
                            // TV 整行焦点环（background
                            // 之后、clickable 之前，同顶栏
                            // 口径）；手机边框 0 不回归
                            .tvFocusHighlight(RoundedCornerShape(16.dp))
                            .clickable {
                                // 286 点小窗回全屏：选集兜底
                                // + holder 实时位置，play 成功
                                // 才撤小窗（旧版空选集被拦截
                                // 后小窗先关、播放丢失）
                                play(
                                    mini.drama,
                                    appState.chaptersForPlayback(
                                        mini.drama, mini.chapterIndex,
                                    ),
                                    mini.chapterIndex,
                                    com.lvguo.video.playback
                                        .PlaybackHolder.peek()
                                        ?.currentPosition
                                        ?.coerceAtLeast(0)
                                        ?: mini.positionMs,
                                )
                            }
                            .padding(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        com.lvguo.video.ui.CoverImage(
                            mini.drama.coverUrl, mini.drama.title,
                            Modifier.size(width = 44.dp, height = 62.dp)
                                .clip(RoundedCornerShape(8.dp)),
                        )
                        Column(
                            Modifier.weight(1f).padding(horizontal = 10.dp),
                        ) {
                            Text(
                                mini.drama.title.ifBlank { "短剧" },
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                            )
                            Text(
                                mini.chapterTitle.ifBlank {
                                    "第 ${mini.chapterIndex + 1} 集"
                                } + if (mini.playing) " · 播放中" else " · 已暂停",
                                fontSize = 12.sp,
                                color = scheme.onSurfaceVariant,
                                maxLines = 1,
                            )
                        }
                        TextButton(
                            onClick = {
                                val p = com.lvguo.video.playback
                                    .PlaybackHolder.peek()
                                if (p != null) {
                                    if (p.isPlaying) {
                                        appState.recordProgress(
                                            mini.drama,
                                            mini.chapterIndex,
                                            p.currentPosition
                                                .coerceAtLeast(0),
                                            p.duration
                                                .takeIf { it > 0 }
                                                ?: mini.durationMs,
                                            explicitChapter = true,
                                        )
                                        p.pause()
                                    } else p.play()
                                    appState.updateMiniPlayer(
                                        positionMs =
                                            p.currentPosition.coerceAtLeast(0),
                                        playing = p.isPlaying,
                                    )
                                }
                            },
                            // TV 按钮焦点环；手机边框 0
                            modifier = Modifier.tvFocusHighlight(
                                RoundedCornerShape(50),
                            ),
                        ) { Text(if (mini.playing) "暂停" else "播放") }
                        TextButton(
                            onClick = {
                                // 关小窗先记进度再释放，
                                // 防 release 后位置归零
                                com.lvguo.video.playback
                                    .PlaybackHolder.peek()?.let { p ->
                                        appState.recordProgress(
                                            mini.drama,
                                            mini.chapterIndex,
                                            p.currentPosition
                                                .coerceAtLeast(0),
                                            p.duration
                                                .takeIf { it > 0 }
                                                ?: mini.durationMs,
                                            explicitChapter = true,
                                        )
                                    }
                                // 286 关小窗 = 显式停播：撤卡+
                                // 释放 holder+清同步源，详情保留
                                appState.dismissMiniPlayer()
                                appState.clearNowPlaying()
                                com.lvguo.video.playback.PlaybackHolder
                                    .release(context)
                                // TV 焦点正落在「关闭」上，
                                // 撤卡后归还选中 tab（顶栏
                                // 可见时；详情上关则等详情
                                // 返回统一归还，不抢详情）
                                if (tvTopBarVisible) {
                                    tvTabFocusNonce++
                                }
                            },
                            modifier = Modifier.tvFocusHighlight(
                                RoundedCornerShape(50),
                            ),
                        ) { Text("关闭") }
                    }
                }
                if (message != null) {
                    Snackbar(containerColor = MaterialTheme.colorScheme.surface.copy(alpha = 0.96f), contentColor = MaterialTheme.colorScheme.onSurface, shape = RoundedCornerShape(20.dp),
                        modifier = Modifier.align(Alignment.BottomCenter)
                            // TV 纯提示不可聚焦：整棵封堵，
                            // D-pad 不许落进提示条误触/丢焦
                            .tvBlockFocus(isTv)
                            .then(
                                if (immersive || showingDetail) {
                                    Modifier.navigationBarsPadding()
                                } else {
                                    Modifier
                                }
                            )
                            .widthIn(max = 520.dp).padding(start = 16.dp, end = 16.dp, bottom = 92.dp),
                        // TV 不给「知道了」按钮（3.5s 自动
                        // 消失，见 message effect）；手机保留
                        action = if (isTv) {
                            null
                        } else {
                            {
                                TextButton(
                                    onClick = { appState.clearMessage() },
                                    modifier = Modifier.tvFocusHighlight(
                                        RoundedCornerShape(50),
                                    ),
                                ) {
                                    Text("知道了")
                                }
                            }
                        },
                    ) { Text(message) }
                }
            }
          }
          // 悬浮玻璃胶囊底栏：内容延伸到其下透出。显隐动画恢复
          // Flutter app_shell：进子页下滑 1.6 倍高 + 淡出、回来滑入
          // + 淡入（位移 350ms enter/exit、透明度 300ms standard；
          // 减动效时时长归零）。选中镜片在 GlassTabsWithIcons 内
          // 滑动（350ms easeOutBack），此处只报选中下标。
          // 357 短视频模式下方导航栏渐渐透明（动画淡到半透，
          // 不消失、仍可点；切出短视频/首页渐渐恢复）
          val navAlpha by animateFloatAsState(
              targetValue = if (
                  appState.shortVideoMode && tab == Tab.HOME
              ) {
                  0.38f
              } else {
                  1f
              },
              animationSpec = tween(700),
              label = "shortNavAlpha",
          )
          if (!isTv) AnimatedVisibility(
              visible = playRequest == null && appState.webPlayRequest == null && login == null && noSubPage && !shortSheetOpen, // 256: 进详情等子页藏底栏；418 网页播放藏底栏，免导航栏压播放画面且点tab黑层不走
              modifier = Modifier.align(Alignment.BottomCenter)
                  .graphicsLayer { alpha = navAlpha },
              // 262: 底栏显隐 350/300->250/150ms，玻璃+阴影
              // 在转场中逐帧重绘的时间减半，观感仍顺滑
              enter = slideInVertically(
                  tween(lvMotionDuration(LvMotion.MEDIUM),
                      easing = LvMotion.enter),
              ) { (it * 1.6f).toInt() } + fadeIn(
                  tween(lvMotionDuration(LvMotion.SHORT),
                      easing = LvMotion.standard),
              ),
              exit = slideOutVertically(
                  tween(lvMotionDuration(LvMotion.MEDIUM),
                      easing = LvMotion.exit),
              ) { (it * 1.6f).toInt() } + fadeOut(
                  tween(lvMotionDuration(LvMotion.SHORT),
                      easing = LvMotion.standard),
              ),
          ) {
              val anySelected = detailDrama == null && !showResources &&
                  !showDiagnostics && !searchActive
              // 493 底栏改 Kyant GlassTabsWithIcons：四项页签
              // + 搜索为 actions 独立槽（槽宽56，不计入选中），
              // 不传 backdrop 走分层光影。474 收起态保留：收成
              // 左圆钮（当前页图标，点按恢复）+ 右搜索圆钮，
              // 与展开条交叉淡入；搜索态恒展开。TV 无此底栏。
              val navCollapse by animateFloatAsState(
                  targetValue = if (navCollapsed && !searchActive) 1f else 0f,
                  animationSpec = if (lvMotionDuration(LvMotion.MEDIUM) == 0) {
                      tween(0)
                  } else {
                      spring(dampingRatio = 0.82f, stiffness = Spring.StiffnessMediumLow)
                  },
                  label = "navCollapse",
              )
              // 466 搜索态实心高亮底色/图标色渐变（原硬切）
              val searchFace by animateColorAsState(
                  targetValue = if (searchActive) {
                      scheme.onSurface
                  } else {
                      scheme.onSurface.copy(alpha = 0f)
                  },
                  animationSpec = tween(
                      lvMotionDuration(LvMotion.MEDIUM),
                      easing = LvMotion.standard,
                  ),
                  label = "searchFace",
              )
              val searchTint by animateColorAsState(
                  targetValue = if (searchActive) {
                      scheme.background
                  } else {
                      scheme.onSurface
                  },
                  animationSpec = tween(
                      lvMotionDuration(LvMotion.MEDIUM),
                      easing = LvMotion.standard,
                  ),
                  label = "searchTint",
              )
              val onSearchClick: () -> Unit = {
                  if (!searchActive) {
                      tabBeforeSearch = tab
                      searchViaBottomBar = true
                      tab = Tab.HOME
                      detailDrama = null
                      showResources = false
                      showDiagnostics = false
                      appState.closeWebPlay()
                      searchRequest++
                  }
              }
              // 498 底栏对齐 iOS：左 Kyant 液态玻璃胶囊四项
              // （首页/收藏/历史/我的，高 56）+ 右独立搜索正圆
              // （56x56，与胶囊同高、间距 12、右距 16 与回顶部同列）；
              // 收起态左当前页圆钮+右搜索圆钮。真折射取样页面层。
              Box(
                  Modifier.fillMaxWidth().navigationBarsPadding()
                      .padding(start = 16.dp, end = 16.dp, bottom = 8.dp)
                      .height(56.dp),
              ) {
                  if (navCollapse < 0.5f) {
                      Row(
                          Modifier.fillMaxWidth()
                              .graphicsLayer {
                                  alpha = (1f - navCollapse * 1.7f)
                                      .coerceIn(0f, 1f)
                              },
                          verticalAlignment = Alignment.CenterVertically,
                          horizontalArrangement = Arrangement.spacedBy(12.dp),
                      ) {
                          KyantBottomTabs(
                              selected = visibleTabs.indexOf(tab)
                                  .coerceAtLeast(0),
                              onSelect = { idx ->
                                  visibleTabs.getOrNull(idx)?.let { t ->
                                      if (t != tab) {
                                          com.lvguo.video.data
                                              .LvHaptics.tick()
                                      }
                                      if (searchActive) {
                                          searchCloseRequest++
                                      }
                                      tab = t; detailDrama = null
                                      showResources = false
                                      showDiagnostics = false
                                      appState.closeWebPlay()
                                  }
                              },
                              backdrop = pageBackdrop,
                              tabsCount = visibleTabs.size,
                              modifier = Modifier.weight(1f).height(56.dp),
                          ) { i, scale ->
                              val t = visibleTabs[i]
                              val selected = anySelected && tab == t
                              Column(
                                  Modifier.weight(1f)
                                      .semantics {
                                          role = Role.Tab
                                          this.selected = selected
                                          contentDescription = t.label
                                          onClick {
                                              if (searchActive) {
                                                  searchCloseRequest++
                                              }
                                              tab = t; detailDrama = null
                                              showResources = false
                                              showDiagnostics = false
                                              appState.closeWebPlay()
                                              true
                                          }
                                      }
                                      .graphicsLayer {
                                          scaleX = scale
                                          scaleY = scale
                                      },
                                  horizontalAlignment =
                                      Alignment.CenterHorizontally,
                                  verticalArrangement =
                                      Arrangement.spacedBy(1.dp),
                              ) {
                                  com.lvguo.video.ui.LvIconView(
                                      t.icon, size = 22.dp,
                                      tint = if (selected) {
                                          scheme.onSurface
                                      } else {
                                          scheme.onSurfaceVariant
                                      },
                                  )
                                  Text(
                                      t.label, fontSize = 9.sp,
                                      lineHeight = 11.sp,
                                      fontWeight = if (selected) {
                                          FontWeight.SemiBold
                                      } else {
                                          FontWeight.Normal
                                      },
                                      color = if (selected) {
                                          scheme.onSurface
                                      } else {
                                          scheme.onSurfaceVariant
                                      },
                                  )
                              }
                          }
                          GlassButton(
                              onClick = onSearchClick,
                              modifier = Modifier.size(56.dp)
                                  .semantics {
                                      role = Role.Tab
                                      this.selected = searchActive
                                      contentDescription = "搜索"
                                  },
                              style = lvGlassStyle(
                                  reflection = LvReflection.SOFT,
                                  radiusDp = 28f,
                                  neutralAccent = true,
                              ),
                              backdrop = pageBackdrop,
                              surfaceColor = if (searchActive) {
                                  searchFace
                              } else {
                                  androidx.compose.ui.graphics
                                      .Color.Unspecified
                              },
                          ) {
                              com.lvguo.video.ui.LvIconView(
                                  com.lvguo.video.ui.LvIcon.SEARCH,
                                  size = 23.dp, tint = searchTint,
                              )
                          }
                      }
                  } else {
                      Row(
                          Modifier.fillMaxWidth()
                              .graphicsLayer {
                                  alpha = ((navCollapse - 0.35f) /
                                      0.65f).coerceIn(0f, 1f)
                              },
                          verticalAlignment = Alignment.CenterVertically,
                          horizontalArrangement =
                              Arrangement.SpaceBetween,
                      ) {
                          GlassButton(
                              onClick = { navCollapsed = false },
                              modifier = Modifier.size(56.dp)
                                  .semantics {
                                      contentDescription =
                                          "展开导航栏，当前页" +
                                              (if (searchActive) {
                                                  "搜索"
                                              } else {
                                                  tab.label
                                              })
                                  },
                              style = lvGlassStyle(
                                  reflection = LvReflection.SOFT,
                                  radiusDp = 28f,
                                  neutralAccent = true,
                              ),
                              backdrop = pageBackdrop,
                          ) {
                              com.lvguo.video.ui.LvIconView(
                                  tab.icon, size = 23.dp,
                                  tint = scheme.onSurface,
                              )
                          }
                          GlassButton(
                              onClick = onSearchClick,
                              modifier = Modifier.size(56.dp)
                                  .semantics {
                                      role = Role.Tab
                                      this.selected = searchActive
                                      contentDescription = "搜索"
                                  },
                              style = lvGlassStyle(
                                  reflection = LvReflection.SOFT,
                                  radiusDp = 28f,
                                  neutralAccent = true,
                              ),
                              backdrop = pageBackdrop,
                              surfaceColor = if (searchActive) {
                                  searchFace
                              } else {
                                  androidx.compose.ui.graphics
                                      .Color.Unspecified
                              },
                          ) {
                              com.lvguo.video.ui.LvIconView(
                                  com.lvguo.video.ui.LvIcon.SEARCH,
                                  size = 23.dp, tint = searchTint,
                              )
                          }
                      }
                  }
              }
          }
        }
      }
    }
}
