package com.lvguo.video.ui

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.zIndex
import androidx.compose.foundation.background
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.lvguo.video.BuildConfig


/** TV 统一背景：深蓝灰到近黑静态渐变（液态玻璃氛围），不纯黑、不逐帧模糊。 */
fun Modifier.tvGradientBackground(): Modifier = background(
    androidx.compose.ui.graphics.Brush.verticalGradient(
        listOf(Color(0xFF1B2436), Color(0xFF111827), Color(0xFF0B0F16))
    )
)

/** TV 判定结果经 CompositionLocal 传给各屏（侧边栏/列数/overscan 共用一份）。 */
val LocalIsTv = compositionLocalOf { false }

/** 平板判定（界面模式 pad 或 auto 且最小宽 ≥600dp）；列数/布局密度用。 */
val LocalIsPad = compositionLocalOf { false }

/**
 * TV 判定与 UpdateChecker.isTvFormFactor / Kernel 同口径：
 * tv flavor、UiMode 电视模式、leanback 特性、无触摸屏
 * 任一命中即 TV。国产盒子常不声明 leanback、UiMode 也
 * 不是 television，但没有触摸屏；装了 TV 包更应强制 TV
 * 界面（遥控焦点/横屏），不因设备信号缺失落回手机形态。
 * 误判风险：phone flavor 必有触摸屏，正常手机不命中；
 * 触摸屏特性声明异常的手机会进 TV 界面，用户可在设置
 * 界面模式手动切回手机（resolveDisplayMode 手动档优先）。
 */
fun Context.isTvDevice(): Boolean {
    if (BuildConfig.FLAVOR == "tv") return true
    val uiMode = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
    if (uiMode?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) return true
    val pm = packageManager
    if (pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK)) return true
    return !pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
}

@Composable
fun rememberIsTv(): Boolean {
    val context = LocalContext.current
    return remember(context) { context.isTvDevice() }
}

/**
 * 界面模式（9.3/11.2，对齐 iOS AppearanceStore.displayModes：
 * auto 自动识别设备 / television 电视 / phone 手机 / pad 平板）。
 * 手动档直接覆盖自动判定；auto 时 TV 看设备、平板看最小宽。
 * 返回 (isTv, isPad)，两者互斥。
 */
fun resolveDisplayMode(
    displayMode: String,
    autoIsTv: Boolean,
    smallestScreenWidthDp: Int,
): Pair<Boolean, Boolean> = when (displayMode) {
    "television" -> true to false
    "phone" -> false to false
    "pad" -> false to true
    else -> if (autoIsTv) {
        true to false
    } else {
        false to (smallestScreenWidthDp >= 600)
    }
}

/** 当前界面模式解析结果（MainActivity 注入 LocalIsTv/LocalIsPad 前调用）。 */
@Composable
fun rememberDisplayMode(displayMode: String): Pair<Boolean, Boolean> {
    val autoIsTv = rememberIsTv()
    val smallestWidth = LocalConfiguration.current.smallestScreenWidthDp
    return remember(displayMode, autoIsTv, smallestWidth) {
        resolveDisplayMode(displayMode, autoIsTv, smallestWidth)
    }
}

/**
 * 网格列数按实际屏宽分档（TV 盒子密度不一：1080p@2.0 是
 * 960dp、@1.5 是 1280dp，写死 6 列前者卡太小后者卡太大）。
 * TV 内容宽还要扣 overscan 96 + 侧栏约 80，960dp 落 6 列
 * （卡约 115dp）、1280dp 落 7 列、更宽 8 列；平板同理分档。
 */
@Composable
fun gridColumns(): Int {
    val widthDp = LocalConfiguration.current.screenWidthDp
    return when {
        LocalIsTv.current -> when {
            widthDp >= 1500 -> 8
            widthDp >= 1100 -> 7
            widthDp >= 800 -> 6
            else -> 5
        }
        LocalIsPad.current -> if (widthDp >= 900) 6 else 5
        else -> 3
    }
}

/**
 * 隐藏保活页焦点封堵：切 tab 时首页常驻组合只盖指针屏障，
 * D-pad 空间搜索仍能把焦点落进看不见的卡片、确认误触发。
 * [blocked] 时整棵子树 canFocus=false；手机触摸不走焦点，
 * 且调用方只在 TV 传 true，触摸路径零影响。
 */
fun Modifier.tvBlockFocus(blocked: Boolean): Modifier =
    if (blocked) {
        this.focusProperties { canFocus = false }
    } else {
        this
    }

/**
 * 遥控焦点高亮（11.4）：获焦时主色边框 + 轻微放大，失焦还原。
 * 须放在 clickable 之前，靠 hasFocus 感知子级 clickable 的焦点；
 * 手机触摸不产生焦点，表现与原来一致。白色主题档 primary 为
 * 中性色时边框仍可见（MainActivity 白色档已给中性 primary）。
 */
// 用 composed 而非 @Composable：调用点含 forEach 等非组合 lambda，@Composable 扩展在那里未解析。
fun Modifier.tvFocusHighlight(
    shape: Shape = RoundedCornerShape(12.dp),
    // 焦点框色可调：选中白胶囊上白框看不见，调用方按
    // 选中态传黑框，焦点与选中一眼分开（默认白框不变）
    focusedBorderColor: Color = Color.White.copy(alpha = 0.95f),
    focusedScale: Float = 1.06f,
): Modifier = composed {
    var focused by remember { mutableStateOf(false) }
    // TV 低端 GPU：焦点只做 graphicsLayer 缩放（动画值在
    // layer 块读，不逐帧重组/重排）+ 常驻 2dp 描边换色。
    // 删 18dp 动画阴影——阴影逐帧重绘是网格焦点移动卡顿
    // 主因；浮起感靠放大+zIndex+亮描边。120ms 跟手。
    // 手机触摸不产生焦点，表现与原来一致
    val scale = animateFloatAsState(
        targetValue = if (focused) focusedScale else 1f,
        // 90ms 跟手：120ms 时连按方向键两张卡动画叠
        // 滚动，低端 TV 肉眼掉帧；缩短动画占帧时长
        animationSpec = tween(90),
        label = "tvFocusScale",
    )
    this
        .onFocusChanged { focused = it.hasFocus }
        // graphicsLayer 在 border 外层：框与内容同层
        // 缩放一次合成；旧序 border 在 layer 外、内容
        // 在 layer 内，逐帧两层分别重绘。translationZ
        // 代替 zIndex 修饰符：zIndex 变化触发父级
        // relayout，layer 属性只走绘制相位
        .graphicsLayer {
            scaleX = scale.value
            scaleY = scale.value
            translationZ = if (focused) 1f else 0f
        }
        .border(
            // TV 常驻 2dp 只换色不改布局；手机保持 0 不回归
            width = if (LocalIsTv.current) 2.dp else 0.dp,
            color = if (focused) {
                focusedBorderColor
            } else {
                Color.Transparent
            },
            shape = shape,
        )
}

/**
 * TV 海报卡焦点框（Apple TV 式）：白框/放大/阴影只作用于海报图，
 * 片名与状态文字在框外下方完整显示，不被框切。焦点状态由整卡
 * clickable 的 onFocusChanged 传入，这里只绘制。
 */
fun Modifier.tvCoverFocus(
    shape: Shape,
    // 传 State 而非 Boolean：焦点翻转只重组本 modifier
    // 工厂，不连带整张卡（CoverImage/标题）重组——
    // 旧版 tvFocused 在 DramaCard 体内读，每次移焦
    // 失焦+获焦两张卡全量重组，是掉帧大头
    focusedState: State<Boolean>,
): Modifier = composed {
    // TV 门控：调用方已按 isTv 挂载，这里再兜一层——
    // 界面模式运行时切回手机/新调用方漏门控时，手机
    // 触摸焦点不许冒白框/放大，整段原样返回
    val isTv = LocalIsTv.current
    val focused = focusedState.value
    val scale = animateFloatAsState(
        targetValue = if (isTv && focused) 1.05f else 1f,
        animationSpec = tween(90),
        label = "tvCoverScale",
    )
    if (!isTv) {
        this
    } else {
        this
        // 删 10dp 焦点阴影：阴影随缩放逐帧重绘整卡，
        // 低端 GPU 最贵；浮起靠放大+白框+translationZ。
        // graphicsLayer 外层包 border，框图同层缩放
        .graphicsLayer {
            scaleX = scale.value
            scaleY = scale.value
            translationZ = if (focused) 1f else 0f
        }
        .border(
            width = 2.dp,
            color = if (focused) {
                Color.White.copy(alpha = 0.95f)
            } else {
                Color.Transparent
            },
            shape = shape,
        )
    }
}

/**
 * TV 初始焦点（11.4）：进屏时把遥控焦点落到主操作上，免得
 * 用户先按方向键「找」焦点。仅 TV 模式请求，手机不抢触摸焦点；
 * [key] 变化（如切季/换条目）时重新请求一次。
 * requestFocus 返回 false（目标还没进组合/被 tvBlockFocus
 * 封堵/焦点系统未就绪）不抛异常，旧版只看 isFailure 会把
 * false 当成功、焦点落空无人补——必须查返回值，false 时
 * 延帧重试 3 次（共 4 次尝试），仍失败就停，不无限抢焦，
 * 用户按方向键仍可自行找回。
 */
fun Modifier.tvInitialFocus(key: Any? = Unit): Modifier = composed {
    val isTv = LocalIsTv.current
    val requester = remember { FocusRequester() }
    LaunchedEffect(isTv, key) {
        if (isTv) {
            var attempt = 0
            while (attempt <= 3) {
                val focused = runCatching {
                    requester.requestFocus()
                }.getOrDefault(false)
                if (focused) break
                attempt++
                if (attempt <= 3) {
                    kotlinx.coroutines.delay(80)
                }
            }
        }
    }
    this.focusRequester(requester)
}

/** 源切换焦点状态：记住切源前焦点是否在内容区，切源后据此恢复。 */
@Composable
fun rememberTvSourceFocusState(): androidx.compose.runtime.MutableState<Boolean> =
    remember { mutableStateOf(false) }
