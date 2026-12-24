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
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.foundation.focusGroup
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.focus.FocusDirection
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


/** TV 统一背景：深色深蓝灰到近黑、浅色近白到浅灰，
 *  静态渐变（液态玻璃氛围），不纯黑/纯白、不逐帧模糊。 */
private val tvGradientBrush =
    androidx.compose.ui.graphics.Brush.verticalGradient(
        listOf(Color(0xFF1B2436), Color(0xFF111827), Color(0xFF0B0F16))
    )

private val tvLightGradientBrush =
    androidx.compose.ui.graphics.Brush.verticalGradient(
        listOf(Color(0xFFF7F7FA), Color(0xFFF2F2F7), Color(0xFFE9E9EE))
    )

fun Modifier.tvGradientBackground(dark: Boolean): Modifier =
    background(if (dark) tvGradientBrush else tvLightGradientBrush)

/** TV 判定结果经 CompositionLocal 传给各屏（侧边栏/列数/overscan 共用一份）。 */
val LocalIsTv = compositionLocalOf { false }

/** 平板判定（界面模式 pad 或 auto 且最小宽 ≥600dp）；列数/布局密度用。 */
val LocalIsPad = compositionLocalOf { false }

/** TV 网格密度档（compact/standard/large，MainActivity
 *  按 settings.tvGridDensity 注入）；gridColumns 偏移与
 *  行式墙卡宽共用一份，手机/平板恒 standard 不受影响。 */
val LocalTvGridDensity = compositionLocalOf { "standard" }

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
        LocalIsTv.current -> {
            val base = when {
                widthDp >= 1500 -> 8
                widthDp >= 1100 -> 7
                widthDp >= 800 -> 6
                else -> 5
            }
            // 密度档偏移：大卡少一列、紧凑多一列；
            // 基准 5~8 列，偏移后外扩钳 4~9 列
            val offset = when (LocalTvGridDensity.current) {
                "large" -> -1
                "compact" -> 1
                else -> 0
            }
            (base + offset).coerceIn(4, 9)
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
 * 内容区上键回本页导航：内容区做成焦点组，上键搜索
 * 要离开内容区时显式交当前选中 tab 的 requester，
 * 不走空间搜索按几何最近猜——我的页内容行宽、焦点
 * 靠左，上键曾落到导航栏中间的收藏而非本页的我的
 * （真机反馈）。组内上键（下行回上行）不离开组，
 * 不受影响；其余方向 Default 照常空间搜索。只在
 * 顶栏可见时由调用方挂载，子页/播放/短视频全屏
 * 不挂，上键语义不变。
 */
@OptIn(ExperimentalComposeUiApi::class)
fun Modifier.tvContentExitUpToTab(
    tabFocusRequester: FocusRequester,
): Modifier =
    this.focusGroup().focusProperties {
        exit = {
            if (it == FocusDirection.Up) {
                tabFocusRequester
            } else {
                FocusRequester.Default
            }
        }
    }

/**
 * TV 焦点光晕：三层静态描边模拟发光 + 一圈对比色外环，
 * 只在获焦项绘制（失焦不挂此 modifier），无阴影/模糊
 * 离屏成本，动画只走 graphicsLayer 缩放不逐帧重绘光晕
 * 几何。白框配黑外环、黑框配白外环，亮海报/白胶囊/
 * 深蓝底上都一眼可见（三米外强可见，用户真机反馈）。
 */
// (外扩 dp, 描边 dp, alpha)：由外向内渐强。静态数组，
// draw 阶段零分配（旧版每帧建 list/Triple 并算 luminance）
// 焦点强调收一档（用户：别太夸张）：光晕外扩/描边/
// alpha 全降，仍三米可见但不抢画面
private val tvGlowRings = arrayOf(
    floatArrayOf(5f, 5f, 0.10f),
    floatArrayOf(3.5f, 4f, 0.20f),
    floatArrayOf(1.5f, 2.5f, 0.38f),
)

/**
 * TV 焦点强调统一口径（收一档不夸张）：三套旧口径
 * （tvFocusHighlight 默认 1.09/3.5dp、tvCoverFocus
 * 1.07/3.5dp、调用方显式传参最高导航 1.15/5dp）
 * 在此收口封顶——放大最高 1.05、框最宽 3dp、光晕
 * 共用 tvGlowRings。调用方传更小放大（整宽行 1.02
 * 防溢出被裁）原样保留，不再乘系数缩到看不见。
 */
private const val TV_FOCUS_MAX_SCALE = 1.05f
private val TV_FOCUS_BORDER_WIDTH = 3.dp

private fun Modifier.tvFocusGlow(shape: Shape, color: Color): Modifier {
    val contrast = if (color.luminance() > 0.5f) {
        Color.Black.copy(alpha = 0.55f)
    } else {
        Color.White.copy(alpha = 0.55f)
    }
    return drawBehind {
        for (ring in tvGlowRings) {
            val expandDp = ring[0]
            val strokeDp = ring[1]
            val ringColor = color.copy(alpha = ring[2])
            val expand = expandDp.dp.toPx()
            val outline = shape.createOutline(
                Size(size.width + expand * 2, size.height + expand * 2),
                layoutDirection,
                this,
            )
            val stroke = Stroke(width = strokeDp.dp.toPx())
            when (outline) {
                is Outline.Rectangle -> drawRect(ringColor, Offset(-expand, -expand), outline.rect.size, style = stroke)
                is Outline.Rounded -> drawRoundRect(ringColor, Offset(-expand, -expand), outline.roundRect.run { Size(width, height) }, CornerRadius(outline.roundRect.topLeftCornerRadius.x, outline.roundRect.topLeftCornerRadius.y), style = stroke)
                is Outline.Generic -> translate(-expand, -expand) { drawPath(outline.path, ringColor, style = stroke) }
            }
        }
        // 对比外环（0.5dp 外扩/2dp 描边）
        val expand = 0.5f.dp.toPx()
        val outline = shape.createOutline(
            Size(size.width + expand * 2, size.height + expand * 2),
            layoutDirection,
            this,
        )
        val stroke = Stroke(width = 2f.dp.toPx())
        when (outline) {
            is Outline.Rectangle -> drawRect(contrast, Offset(-expand, -expand), outline.rect.size, style = stroke)
            is Outline.Rounded -> drawRoundRect(contrast, Offset(-expand, -expand), outline.roundRect.run { Size(width, height) }, CornerRadius(outline.roundRect.topLeftCornerRadius.x, outline.roundRect.topLeftCornerRadius.y), style = stroke)
            is Outline.Generic -> translate(-expand, -expand) { drawPath(outline.path, contrast, style = stroke) }
        }
    }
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
    focusedBorderColor: Color = Color.White,
    focusedScale: Float = 1.09f,
    // 默认/显式传参只作上限意愿，TV 实际值在下方
    // 按统一口径封顶（放大 ≤1.05、框 ≤3dp）
    focusedBorderWidth: androidx.compose.ui.unit.Dp = 3.5.dp,
): Modifier = composed {
    val isTv = LocalIsTv.current
    // 焦点框色随深浅：默认白框在浅色底（TV 浅色主题/
    // 手机浅色）上看不见，翻近黑框；调用方显式传的
    // 对比色（选中白胶囊传黑框等）原样保留
    val effectiveBorderColor =
        if (focusedBorderColor == Color.White && !glassDark()) {
            Color.Black.copy(alpha = 0.85f)
        } else {
            focusedBorderColor
        }
    // TV 统一封顶：默认 1.09/导航 1.15 都落 1.05，
    // 整宽行 1.02 等小放大原样保留；手机沿旧七折
    // 不回归（触摸本不产生焦点）
    val effectiveScale = if (isTv) {
        1f + (focusedScale - 1f)
            .coerceIn(0f, TV_FOCUS_MAX_SCALE - 1f)
    } else {
        1f + (focusedScale - 1f) * 0.7f
    }
    val effectiveBorderWidth =
        minOf(focusedBorderWidth, TV_FOCUS_BORDER_WIDTH)
    var focused by remember { mutableStateOf(false) }
    // TV 低端 GPU：焦点只做 graphicsLayer 缩放（动画值在
    // layer 块读，不逐帧重组/重排）+ 常驻 2dp 描边换色。
    // 删 18dp 动画阴影——阴影逐帧重绘是网格焦点移动卡顿
    // 主因；浮起感靠放大+zIndex+亮描边。120ms 跟手。
    // 手机触摸不产生焦点，表现与原来一致
    val scale = animateFloatAsState(
        targetValue = if (focused) effectiveScale else 1f,
        // 130ms 明显放大动画（用户要求看得清放大过程）；
        // 只走 graphicsLayer 不重组/重排，连按时新动画
        // 直接接管当前值，不叠帧
        animationSpec = tween(120),
        label = "tvFocusScale",
    )
    // 只在获焦/动画中挂 graphicsLayer：一屏几十个常驻
    // 离屏层是低端盒子合成硬成本，scale 回 1 即摘层
    // derivedStateOf 只在布尔翻转时通知：旧版组合期直读
    // scale.value，130ms 动画每帧重组失焦+获焦两项的
    // modifier 链并失效其绘制层，是焦点转移卡顿主因
    val layerActive by remember {
        derivedStateOf { focused || scale.value != 1f }
    }
    this
        .onFocusChanged { focused = it.hasFocus }
        .then(
            if (layerActive) {
                Modifier.graphicsLayer {
                    scaleX = scale.value
                    scaleY = scale.value
                }
            } else {
                Modifier
            },
        )
        // 光晕只挂获焦项：失焦零绘制成本
        .then(
            if (isTv && focused) {
                Modifier.tvFocusGlow(shape, effectiveBorderColor)
            } else {
                Modifier
            },
        )
        .border(
            // TV 常驻框只换色不改布局（获焦显框，
            // 失焦同宽透明）；手机保持 0 不回归
            width = if (isTv) effectiveBorderWidth else 0.dp,
            color = if (focused) {
                effectiveBorderColor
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
    // 海报焦点框随深浅：深底白框、浅底近黑框，
    // 光晕对比外环由 tvFocusGlow 按框色自动翻
    val coverBorderColor = if (glassDark()) {
        Color.White
    } else {
        Color.Black.copy(alpha = 0.85f)
    }
    val focused = focusedState.value
    val scale = animateFloatAsState(
        // 与 tvFocusHighlight 同一封顶口径（旧 1.07）
        targetValue = if (isTv && focused) {
            TV_FOCUS_MAX_SCALE
        } else {
            1f
        },
        animationSpec = tween(120),
        label = "tvCoverScale",
    )
    if (!isTv) {
        this
    } else {
        // 删 10dp 焦点阴影；graphicsLayer 只在获焦/动画
        // 中挂，网格 24 张卡不再常驻 24 个离屏层
        val layerActive by remember {
            derivedStateOf { focusedState.value || scale.value != 1f }
        }
        this
        .then(
            if (layerActive) {
                Modifier.graphicsLayer {
                    scaleX = scale.value
                    scaleY = scale.value
                }
            } else {
                Modifier
            },
        )
        .then(
            if (focused) {
                Modifier.tvFocusGlow(shape, coverBorderColor)
            } else {
                Modifier
            },
        )
        .border(
            // 统一口径 3dp 框 + 收档光晕：可见不夸张
            width = TV_FOCUS_BORDER_WIDTH,
            color = if (focused) {
                coverBorderColor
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
/**
 * TV 顶栏获焦切页的抢焦闸：导航栏焦点移到哪个 tab 就
 * 切到哪页（不用按确认），切过去的页面若按 tvInitialFocus
 * 把焦点抢进内容区，用户就没法继续在导航栏左右移动。
 * 顶栏获焦时 MainActivity 调 suppress() 续期，焦点离开
 * 导航栏（按下键进内容/点确认/开子页）调 clear() 解除；
 * 2.5s 自动过期兜底，防闸卡死后弹窗/子页初始焦点被误伤。
 */
object TvNavFocusGate {
    @Volatile
    private var suppressUntilMs: Long = 0L

    fun suppress() {
        suppressUntilMs = System.currentTimeMillis() + 2500L
    }

    fun clear() {
        suppressUntilMs = 0L
    }

    fun isSuppressed(): Boolean =
        System.currentTimeMillis() < suppressUntilMs
}

fun Modifier.tvInitialFocus(key: Any? = Unit): Modifier = composed {
    val isTv = LocalIsTv.current
    val requester = remember { FocusRequester() }
    // 真获焦闩锁：requestFocus() 无返回值，不抛异常不
    // 等于已获焦（目标未挂载/被封堵时静默落空，旧版
    // isSuccess 假判成功就停重试，冷启动焦点无人补）。
    // 以 onFocusChanged 实测为准，没真获焦就延帧重试
    var granted by remember { mutableStateOf(false) }
    LaunchedEffect(isTv, key) {
        // 顶栏获焦切页期间不抢焦：焦点留在导航栏，用户
        // 才能继续左右移 tab；按下键进内容走焦点搜索，
        // 不依赖这里的初始请求。重试中途闸关上也停，
        // 防旧页初始焦点迟到抢走导航栏焦点
        if (isTv && !TvNavFocusGate.isSuppressed()) {
            granted = false
            var attempt = 0
            while (attempt <= 10 && !granted &&
                !TvNavFocusGate.isSuppressed()
            ) {
                runCatching { requester.requestFocus() }
                attempt++
                if (!granted && attempt <= 10) {
                    kotlinx.coroutines.delay(100)
                }
            }
        }
    }
    this.onFocusChanged { if (it.hasFocus) granted = true }
        .focusRequester(requester)
}
