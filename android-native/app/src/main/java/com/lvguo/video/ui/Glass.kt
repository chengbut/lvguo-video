package com.lvguo.video.ui

import android.os.Build
import android.provider.Settings
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.sp
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect

/**
 * 间距刻度（全 App 共用，勿再随手写一次性数值）：
 * 页边距 16（iOS 各页 .padding()/.padding(.horizontal,16) 与老版
 * Flutter mine/history 的 horizontal:16 一致）；区块间距 16/24；
 * 悬浮底栏避让 96（底栏高约 64 + 上下留白，网格/列表底部统一）。
 */
object LvSpace {
    /** 玻璃圆钮/胶囊最小触控高（老版 LiquidGlassIconButton 44）。 */
    val touch = 44.dp
}

/**
 * 动效刻度（恢复 Flutter lib/ui/theme/motion.dart + 底栏/分段动画，
 * 安卓移植时丢的液态玻璃动画在此补回）：
 * 时长 short 150 / medium 250 / long 300 / 底栏指示 350；
 * enter = emphasizedDecelerate、exit = emphasizedAccelerate、
 * standard = Easing.standard、指示胶囊 easeOutBack（带 overshoot
 * 回弹，Flutter Curves.easeOutBack 原值）。
 * 系统关动画（ANIMATOR_DURATION_SCALE=0）时全部归零（对齐 Flutter
 * Motion.of 的 disableAnimations）；TV 上限 150（同 Flutter）。
 */
object LvMotion {
    const val SHORT = 150
    const val MEDIUM = 250
    const val LONG = 300
    const val INDICATOR = 350
    val enter = CubicBezierEasing(0.05f, 0.7f, 0.1f, 1.0f)
    val exit = CubicBezierEasing(0.3f, 0f, 0.8f, 0.15f)
    val standard = CubicBezierEasing(0.2f, 0f, 0f, 1.0f)
    val easeOutBack = CubicBezierEasing(0.34f, 1.56f, 0.64f, 1.0f)
}

/** Flutter Motion.of(context, duration) 的安卓对应：减动效归零、TV 封顶 150。 */
@Composable
fun lvMotionDuration(baseMs: Int): Int {
    val context = LocalContext.current
    val reduced = remember(context) {
        runCatching {
            Settings.Global.getFloat(
                context.contentResolver,
                Settings.Global.ANIMATOR_DURATION_SCALE, 1f,
            ) == 0f
        }.getOrDefault(false)
    }
    if (reduced) return 0
    return if (LocalIsTv.current) minOf(baseMs, LvMotion.SHORT) else baseMs
}

/**
 * 液态玻璃（对照 iOS 26 .glassEffect 与老版 Flutter LiquidGlass）：
 * 底栏走 Haze 真 backdrop 模糊（内容层 hazeSource 注册，胶囊内
 * 模糊背后像素 + 中性 tint + 高光描边）；其余浮层在内容层内部，
 * 无法对自身做 backdrop 模糊（hazeSource 与 hazeEffect 不能同层），
 * 用老版同款三段对角渐变 + specular 边缘（顶亮线/上沿柔光/底暗线，
 * 见老版 liquid_glass.dart GlassEdgeOverlay）模拟。选中态一律玻璃
 * 高亮（中性亮面 + 描边），不用主题色实心填充。
 *
 * 参数出处（老版 lib/ui/widgets/liquid_glass.dart）：
 * 渐变暗 .22/.07/.14、亮 .55/.28/.42（topLeft→bottomRight）；
 * 描边白 暗 .28 / 亮 .5；阴影黑 暗 .35 / 亮 .18、blur 24、offset 8；
 * 顶高光线白 暗 .5 / 亮 .7，柔光带 暗 .10 / 亮 .16，底暗线黑
 * 暗 .35 / 亮 .2。无真模糊兜底时暗档顶段略降到 .20，避免压在
 * 纯色背景上发灰发闷；其余原样移植。
 */
@Composable
fun glassDark(): Boolean {
    val bg = MaterialTheme.colorScheme.background
    return (0.299f * bg.red + 0.587f * bg.green + 0.114f * bg.blue) < 0.5f
}

/** 玻璃三段渐变色（老版 LiquidGlass gradient 原值，见上）。 */
@Composable
fun glassGradientColors(): List<Color> = glassGradientColorsFor(glassDark())

private fun glassGradientColorsFor(dark: Boolean): List<Color> =
    if (dark) {
        listOf(
            Color.White.copy(alpha = 0.20f),
            Color.White.copy(alpha = 0.07f),
            Color.White.copy(alpha = 0.14f),
        )
    } else {
        listOf(
            Color.White.copy(alpha = 0.55f),
            Color.White.copy(alpha = 0.28f),
            Color.White.copy(alpha = 0.42f),
        )
    }

/** 玻璃表面三色：顶面、底面、高光描边（兼容旧调用）。 */

/**
 * specular 边缘层（恢复 Flutter GlassEdgeOverlay 全套，安卓此前只
 * 移植了顶亮线/柔光带/底暗线，丢了色散描边）：顶高光线（白
 * 暗 .5/亮 .7、1.4dp）+ 上半柔光带（.10/.16）+ 底暗线（黑
 * .35/.2）+ 一圈极淡色散渐变描边（红→橙→绿→蓝→紫、alpha
 * 0x2E≈.18、内收 .5dp，模拟玻璃边缘折射彩边）。
 * 入场光扫：表面出现时一道高光带横扫一次（700ms、enter 曲线、
 * 峰值 alpha .20），对应 Flutter 选中胶囊「滑动时像光扫过玻璃
 * 面」的观感；只扫一次不常驻循环，省电且不抢内容。减动效时
 * 时长归零、直接落在终态（无扫光）。所有渐变坐标有限（按实测
 * size 算），绝不用无穷大坐标（2.4.6 整屏错乱教训）。
 */
@Composable
private fun Modifier.specularOverlay(shape: Shape, dark: Boolean): Modifier {
    val sweep = remember { Animatable(0f) }
    // 260 光扫 700->450ms：少占 GPU 帧，观感仍在
    val duration = lvMotionDuration(450)
    LaunchedEffect(Unit) {
        if (duration > 0) {
            sweep.animateTo(1f, tween(duration, easing = LvMotion.enter))
        } else {
            sweep.snapTo(1f)
        }
    }
    // 静态渐变按尺寸缓存（drawWithCache）：入场光扫每帧重绘时
    // 不再逐帧分配 Brush/颜色表；只有光扫带本身是动态的。
    return this.drawWithCache {
        val sheenBrush = Brush.verticalGradient(
            listOf(
                Color.White.copy(alpha = if (dark) 0.10f else 0.16f),
                Color.Transparent,
            ),
            startY = 0f,
            endY = size.height * 0.5f,
        )
        val topLineBrush = Brush.horizontalGradient(
            listOf(
                Color.Transparent,
                Color.White.copy(alpha = if (dark) 0.50f else 0.70f),
                Color.Transparent,
            ),
            startX = 0f,
            endX = size.width,
        )
        val bottomLineBrush = Brush.horizontalGradient(
            listOf(
                Color.Transparent,
                Color.Black.copy(alpha = if (dark) 0.35f else 0.20f),
                Color.Transparent,
            ),
            startX = 0f,
            endX = size.width,
        )
        val dispersionBrush = Brush.sweepGradient(
            DISPERSION_COLORS,
            center = Offset(size.width / 2f, size.height / 2f),
        )
        val cornerPx = (shape as? RoundedCornerShape)
            ?.topStart?.toPx(size, this) ?: 0f
        onDrawWithContent {
        drawContent()
        // 上沿柔光带：上半部由亮渐隐（老版 sheen .10/.16）
        drawRect(
            brush = sheenBrush,
            size = Size(size.width, size.height * 0.5f),
        )
        // 入场光扫：有限坐标的斜带横移，强度随相位正弦起落
        val phase = sweep.value
        if (phase > 0f && phase < 1f) {
            val band = size.width * 0.45f
            val x = -band + phase * (size.width + band * 2f)
            val strength =
                0.20f * kotlin.math.sin(phase * kotlin.math.PI).toFloat()
            drawRect(
                brush = Brush.horizontalGradient(
                    listOf(
                        Color.Transparent,
                        Color.White.copy(alpha = strength),
                        Color.Transparent,
                    ),
                    startX = x,
                    endX = x + band,
                ),
                topLeft = Offset(x, 0f),
                size = Size(band, size.height),
            )
        }
        // 顶部高光线：中间最亮、两端渐隐（老版 topLine 1.4px）
        drawRect(
            brush = topLineBrush,
            size = Size(size.width, 1.4.dp.toPx()),
        )
        // 底部暗线：与顶亮线成对（老版 bottomLine .35/.2）
        drawRect(
            brush = bottomLineBrush,
            topLeft = Offset(0f, size.height - 1.4.dp.toPx()),
            size = Size(size.width, 1.4.dp.toPx()),
        )
        // 色散描边：极淡彩虹 sweep 渐变，收在圆角内侧 .5dp
        val inset = 0.5.dp.toPx()
        drawRoundRect(
            brush = dispersionBrush,
            topLeft = Offset(inset, inset),
            size = Size(size.width - inset * 2f, size.height - inset * 2f),
            cornerRadius = CornerRadius(
                (cornerPx - inset).coerceAtLeast(0f),
                (cornerPx - inset).coerceAtLeast(0f),
            ),
            style = Stroke(width = 1.dp.toPx()),
        )
        }
    }
}

private val DISPERSION_COLORS = listOf(
    Color(0x2EFF8A80), Color(0x2EFFD180),
    Color(0x2ECCFF90), Color(0x2E80D8FF),
    Color(0x2EEA80FC), Color(0x2EFF8A80),
)

/**
 * 玻璃描边渐变色（顶亮/中段/底暗）：绘制时必须给有限 endY。
 * 旧版走 Modifier.border 的 Brush.verticalGradient（默认
 * endY=Float.POSITIVE_INFINITY），与 drawBehind 里已修的无穷
 * 坐标是同一类问题（魅族 GPU shader 错乱教训），且 border
 * 拿不到实测尺寸无法给有限终点——改在 draw 阶段按 size 画。
 */
private fun glassBorderColors(dark: Boolean): List<Color> = listOf(
    Color.White.copy(alpha = if (dark) 0.50f else 0.70f),
    Color.White.copy(alpha = if (dark) 0.28f else 0.50f),
    Color.Black.copy(alpha = if (dark) 0.28f else 0.14f),
)

/** 按实测尺寸画 1dp 玻璃描边（有限渐变终点，圆角取 shape 顶角）。 */
private fun androidx.compose.ui.graphics.drawscope.DrawScope
    .drawGlassBorder(
        shape: Shape,
        dark: Boolean,
        cachedBrush: Brush? = null,
    ) {
    val strokePx = 1.dp.toPx()
    val inset = strokePx / 2f
    val corner = (shape as? RoundedCornerShape)
        ?.topStart?.toPx(size, this) ?: 0f
    drawRoundRect(
        // 有限 endY；调用方 drawWithCache 时传缓存 Brush，
        // 不逐帧重建 shader（260，借 Kyant0/AndroidLiquidGlass
        // backdrop 的缓存口径；绝不无穷坐标，魅族 GPU 教训）
        brush = cachedBrush ?: Brush.verticalGradient(
            glassBorderColors(dark),
            startY = 0f,
            endY = size.height,
        ),
        topLeft = Offset(inset, inset),
        size = Size(size.width - strokePx, size.height - strokePx),
        cornerRadius = CornerRadius(
            (corner - inset).coerceAtLeast(0f),
            (corner - inset).coerceAtLeast(0f),
        ),
        style = Stroke(width = strokePx),
    )
}

/**
 * 玻璃面：软阴影 + 三段对角渐变 + specular 描边（顶亮、中段老版
 * 描边值、底收暗线，衬出玻璃厚度）。[specular] 再叠
 * [specularOverlay]（老版只给底栏等标志性表面开，小控件不开，
 * 免得文字上蒙一层光）。阴影色按老版黑 .35/.18 压低一档给
 * Compose 的 ambient/spot，避免 elevation 默认灰影发脏。
 * 渐变终点按实测 size 走对角（有限坐标）：旧版写死 600px，
 * 大表面上渐变半途就到头、后半截纯色发闷。
 */
@Composable
fun Modifier.glassSurface(
    shape: Shape = RoundedCornerShape(20.dp),
    elevation: Dp = 6.dp,
    specular: Boolean = false,
): Modifier {
    val dark = glassDark()
    val shadowColor = Color.Black.copy(alpha = if (dark) 0.30f else 0.16f)
    val gradient = remember(dark) { glassGradientColorsFor(dark) }
    var m = this
        .shadow(
            elevation, shape, clip = false,
            ambientColor = shadowColor, spotColor = shadowColor,
        )
        .clip(shape)
        .drawWithCache {
            // 切勿用无穷大坐标：部分 GPU 驱动（魅族实测）shader 直接
            // 渲染错乱，玻璃面遍布全 App 会整屏乱。用实测有限对角，
            // 并按尺寸缓存 Brush，滚动/重组时不逐帧分配。
            val faceBrush = Brush.linearGradient(
                gradient,
                start = Offset.Zero,
                end = Offset(size.width, size.height),
            )
            val borderBrush = Brush.verticalGradient(
                glassBorderColors(dark),
                startY = 0f,
                endY = size.height,
            )
            onDrawBehind {
                drawRect(faceBrush)
                // 描边同理走有限终点（旧 border 渐变 endY=∞）
                drawGlassBorder(shape, dark, borderBrush)
            }
        }
    if (specular) m = m.specularOverlay(shape, dark)
    return m
}

/** 玻璃容器（浮层/控件条）：玻璃面 + specular 边缘。 */

/**
 * 玻璃胶囊：选中 = 玻璃高亮亮面（带顶部高光渐变，老版分段开关
 * 选中胶囊同款 white .38→0、stop .55）+ 描边 + 粗体字（无彩色
 * 填充）。字号/内边距对齐 iOS 首页分类胶囊：subheadline 15、
 * h14/v7、选中 semibold；亮面浓度对齐 iOS 选中 tint white .35
 * 叠在 regular 玻璃上（暗 .35、亮 .65，旧版亮 .92 近乎实心白）。
 * 最小高 44 保留触控下限（iOS 胶囊视觉高约 34、老版分段 44）。
 * 动画（恢复 Flutter 分段/分类的选中 morph）：亮面与描边颜色
 * 250ms standard 渐变切换（旧版分支硬切）、按压缩放 .97
 * （150ms，iOS .glassEffect interactive 的按压形变近似）。
 */
@Composable
fun GlassChip(
    text: String,
    selected: Boolean = false,
    small: Boolean = false,
    onClick: () -> Unit = {},
) {
    val shape = RoundedCornerShape(50)
    val dark = glassDark()
    val morphMs = lvMotionDuration(LvMotion.MEDIUM)
    val face by animateColorAsState(
        targetValue = if (selected) {
            if (dark) Color.White.copy(alpha = 0.35f)
            else Color.White.copy(alpha = 0.65f)
        } else {
            Color.Transparent
        },
        animationSpec = tween(morphMs, easing = LvMotion.standard),
        label = "chipFace",
    )
    val highlight by animateFloatAsState(
        targetValue = if (selected) 1f else 0f,
        animationSpec = tween(morphMs, easing = LvMotion.standard),
        label = "chipHighlight",
    )
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        targetValue = if (pressed) 0.97f else 1f,
        animationSpec = tween(
            lvMotionDuration(LvMotion.SHORT), easing = LvMotion.standard,
        ),
        label = "chipPress",
    )
    Box(
        Modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }
            .glassSurface(shape, elevation = 2.dp)
            .background(face, shape)
            .drawWithCache {
                // 高光 Brush 按尺寸缓存，动画只改 alpha 参数，
                // 不逐帧重建渐变 shader（有限 endY）
                val brush = Brush.verticalGradient(
                    0f to Color.White.copy(
                        alpha = if (dark) 0.22f else 0.38f,
                    ),
                    0.55f to Color.Transparent,
                    startY = 0f,
                    endY = size.height,
                )
                onDrawBehind {
                    if (highlight > 0f) drawRect(brush, alpha = highlight)
                }
            }
            .heightIn(min = LvSpace.touch)
            .semantics {
                role = Role.Button
                this.selected = selected
            }
            .clickable(
                interactionSource = interaction,
                indication = LocalIndication.current,
            ) { onClick() }
            .padding(horizontal = if (small) 12.dp else 14.dp, vertical = 7.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            fontSize = if (small) 13.sp else 15.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/**
 * 内容层卡片（列表行/设置组）：iOS 为 primary 0.05 平底、圆角 20、
 * 无玻璃（玻璃只留浮层；老版 GroupCard 是 blur16 玻璃，与 iOS
 * 冲突时取 iOS——列表里逐卡真模糊也最耗性能）。补一圈极淡描边，
 * 否则亮色背景上卡片边缘几乎看不见、行与行糊成一片。
 */
@Composable
fun GlassCard(
    modifier: Modifier = Modifier,
    onClick: (() -> Unit)? = null,
    radius: Dp = 20.dp,
    content: @Composable () -> Unit,
) {
    val shape = RoundedCornerShape(radius)
    var m = modifier.clip(shape)
        .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f))
        .border(
            1.dp,
            MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f),
            shape,
        )
    if (onClick != null) m = m.clickable(role = Role.Button) { onClick() }
    Box(m) { content() }
}

/**
 * 悬浮玻璃底栏：Haze 真 backdrop 模糊胶囊（对照 iOS 26 TabView
 * 液态玻璃底栏；老版 _CapsuleBar 专用参数 blur 30、tint 0.7、
 * specular 开、高 64、左右边距 16、底距 10 + 安全区）。hazeState
 * 由内容层 hazeSource 注册；无 state 时退化为 specular 玻璃面。
 * API < 31 无 RenderEffect，Haze 退化为 tint 遮罩——此时把 tint
 * 浓度抬高保文字对比，不让底栏在老系统上变成一片透明。
 *
 * 选中指示（恢复 Flutter _CapsuleBar 动画，安卓移植时丢了）：
 * 一块浅色高亮药丸（段宽-10 × 52、圆角 26、亮近白/暗白 .18、
 * 顶部高光渐变 white 暗 .25/亮 .5→0 stop .55、细白边
 * 暗 .22/亮 .45）在段间滑动，350ms easeOutBack 带回弹；
 * 玻璃上沿另压一条高光带（左右收 28、高 26、white 暗 .22/
 * 亮 .45→0，老版原值）。[selectedIndex] < 0（详情等子页）时
 * 指示淡出。调用方须让每个 tab 等宽（weight 1）与指示段对齐。
 */
@Composable
fun GlassBottomBar(
    hazeState: HazeState? = null,
    selectedIndex: Int = -1,
    tabCount: Int = 0,
    content: @Composable RowScope.() -> Unit,
) {
    val shape = RoundedCornerShape(50)
    val dark = glassDark()
    val bg = MaterialTheme.colorScheme.background
    val realBlur = Build.VERSION.SDK_INT >= 31
    var m = Modifier.navigationBarsPadding()
        .padding(start = 18.dp, end = 18.dp, bottom = 10.dp)
        .shadow(
            12.dp, shape, clip = false,
            ambientColor = Color.Black.copy(alpha = if (dark) 0.35f else 0.18f),
            spotColor = Color.Black.copy(alpha = if (dark) 0.35f else 0.18f),
        )
        .clip(shape)
    val hazeStyle = remember(bg, dark, realBlur) {
        HazeStyle(
            backgroundColor = bg,
            tint = HazeTint(
                when {
                    dark && realBlur -> Color.Black.copy(alpha = 0.22f)
                    dark -> Color.Black.copy(alpha = 0.55f)
                    realBlur -> Color.White.copy(alpha = 0.28f)
                    else -> Color.White.copy(alpha = 0.72f)
                }
            ),
            // 260：30->24dp 模糊 + 关噪点 shader，底栏压在
            // 视频上时 GPU 负担明显降，玻璃观感基本不变
            // （借 Kyant0 backdrop/Cloudy 的降采样模糊口径）
            blurRadius = 20.dp, // 261: 底栏压视频逐帧模糊再降档
            noiseFactor = 0f,
        )
    }
    m = if (hazeState != null) {
        m.hazeEffect(state = hazeState, style = hazeStyle)
    } else {
        m.glassSurface(shape, elevation = 0.dp, specular = true)
    }
    if (hazeState != null) {
        // 有限终点描边（旧 border 渐变 endY=∞，同 glassSurface）；
        // 非 Haze 路径 glassSurface 内已画，不重复
        m = m.drawWithContent {
            drawContent()
            drawGlassBorder(shape, dark)
        }
    }
    // Haze 路径没走 glassSurface，specular 层（含色散边+入场光扫）
    // 在此补上；非 Haze 路径已在 glassSurface 内叠过，不重复
    if (hazeState != null) m = m.specularOverlay(shape, dark)
    BoxWithConstraints(m) {
        if (tabCount > 0) {
            val segment = maxWidth / tabCount
            val indicatorX by animateDpAsState(
                targetValue = if (selectedIndex >= 0) {
                    segment * selectedIndex + 5.dp
                } else {
                    5.dp
                },
                animationSpec = tween(
                    lvMotionDuration(LvMotion.INDICATOR),
                    easing = LvMotion.easeOutBack,
                ),
                label = "tabIndicatorX",
            )
            val indicatorAlpha by animateFloatAsState(
                targetValue = if (selectedIndex >= 0) 1f else 0f,
                animationSpec = tween(
                    lvMotionDuration(LvMotion.MEDIUM),
                    easing = LvMotion.standard,
                ),
                label = "tabIndicatorAlpha",
            )
            // 选中药丸（iOS 截图同款）：图标+标签背后的浅色
            // 胶囊（亮色近白、暗色白 18%），段间 easeOutBack 滑动
            val indicatorShape = RoundedCornerShape(26.dp)
            Box(
                Modifier.align(Alignment.CenterStart)
                    // 动画值在布局/绘制相位读，不逐帧重组整条底栏
                    .offset { IntOffset(indicatorX.roundToPx(), 0) }
                    .width(segment - 10.dp)
                    .height(52.dp)
                    .graphicsLayer { alpha = indicatorAlpha }
                    .shadow(
                        4.dp, indicatorShape, clip = false,
                        ambientColor = Color.Black.copy(alpha = 0.10f),
                        spotColor = Color.Black.copy(alpha = 0.10f),
                    )
                    .clip(indicatorShape)
                    .background(
                        if (dark) {
                            Color.White.copy(alpha = 0.18f)
                        } else {
                            Color.White.copy(alpha = 0.78f)
                        },
                        indicatorShape,
                    )
                    .drawWithCache {
                        val brush = Brush.verticalGradient(
                            0f to Color.White.copy(
                                alpha = if (dark) 0.25f else 0.5f,
                            ),
                            0.55f to Color.Transparent,
                            startY = 0f,
                            endY = size.height,
                        )
                        onDrawBehind { drawRect(brush) }
                    }
                    .border(
                        1.dp,
                        Color.White.copy(alpha = if (dark) 0.22f else 0.45f),
                        indicatorShape,
                    )
            )
            // 玻璃上沿高光带（老版 Positioned left/right 28、h26）
            Box(
                Modifier.align(Alignment.TopCenter)
                    .padding(horizontal = 28.dp)
                    .fillMaxWidth()
                    .height(26.dp)
                    .drawWithCache {
                        // 有限 endY（background 渐变默认 endY=∞）
                        val brush = Brush.verticalGradient(
                            listOf(
                                Color.White.copy(
                                    alpha = if (dark) 0.22f else 0.45f,
                                ),
                                Color.Transparent,
                            ),
                            startY = 0f,
                            endY = size.height,
                        )
                        onDrawBehind { drawRect(brush) }
                    }
            )
        }
        Row(
            Modifier.height(66.dp),
            verticalAlignment = Alignment.CenterVertically,
            content = content,
        )
    }
}
