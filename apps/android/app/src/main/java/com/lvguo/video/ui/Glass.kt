package com.lvguo.video.ui

import android.os.Build
import android.provider.Settings
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.Animatable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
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
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.changedToDown
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.focusGroup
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
import androidx.compose.ui.platform.LocalDensity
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
    const val INDICATOR = 350
    val enter = CubicBezierEasing(0.05f, 0.7f, 0.1f, 1.0f)
    val exit = CubicBezierEasing(0.3f, 0f, 0.8f, 0.15f)
    val standard = CubicBezierEasing(0.2f, 0f, 0f, 1.0f)
    val easeOutBack = CubicBezierEasing(0.34f, 1.56f, 0.64f, 1.0f)
    // 282 参考 animate-compose 预设（FadeInUp/ZoomIn）与
    // skydoves compose-animations 弹簧口径：入场/按压一律
    // spring 物理，不用线性 tween 硬切；减动效时归零。
    val springSoft = spring<Float>(
        dampingRatio = 0.82f, stiffness = Spring.StiffnessMediumLow,
    )
    val springSnappy = spring<Float>(
        dampingRatio = 0.9f, stiffness = Spring.StiffnessMedium,
    )
}

/** 入场动画：淡入+上浮+微缩放，graphicsLayer 读值不逐帧重组。 */
@Composable
fun Modifier.lvEntrance(): Modifier {
    // TV：入场动画整批卡片同时跑 spring，低端 GPU 掉帧，
    // 直接静态呈现（手机不变）
    val reduced = LocalIsTv.current ||
        lvMotionDuration(LvMotion.MEDIUM) == 0
    val progress = remember { Animatable(if (reduced) 1f else 0.3f) } // 289防白闪
    LaunchedEffect(reduced) {
        if (!reduced) progress.animateTo(1f, LvMotion.springSoft)
    }
    // TV/减动效不挂常驻 graphicsLayer（alpha=1/scale=1 的
    // 空层也占合成，详情底栏等未门控调用点白占一层）
    if (reduced) return this
    return this.graphicsLayer {
        val p = progress.value
        alpha = (0.3f + 0.7f * p).coerceIn(0f, 1f)
        translationY = (1f - p) * 24f
        scaleX = 0.97f + 0.03f * p
        scaleY = 0.97f + 0.03f * p
    }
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
// 264 照参照截图重做：通透胶囊，背景透出带色。旧渐变奶白
// 过重（亮 .34/.14/.24）压在彩色内容上发灰发闷；降到近透明，
// 只留一层极淡白雾，玻璃感靠细亮边 + 上沿柔光撑。
private fun glassGradientColorsFor(dark: Boolean): List<Color> =
    // 307 只剩顶部柔光（微信胶囊上沿），不再整面刷白
    listOf(
        Color.White.copy(alpha = if (dark) 0.08f else 0.12f),
        Color.Transparent,
    )

/** 玻璃表面三色：顶面、底面、高光描边（兼容旧调用）。 */

/**
 * specular 边缘层（264 重做，照参照截图通透胶囊）：只留上沿
 * 柔光带 + 顶细亮线 + 底极淡暗线。旧版彩虹色散描边和入场
 * 光扫动画都删——色散边显脏、光扫逐帧重绘抢切换帧，流畅
 * 第一。静态渐变 drawWithCache 按尺寸缓存，坐标全有限
 * （绝不用无穷大，2.4.6 魅族 GPU 错乱教训）。
 */
@Composable
private fun Modifier.specularOverlay(
    dark: Boolean,
    // qyin 反光三档增益（CRYSTAL 1/SOFT .55/SUBTLE .29）；
    // Governor LIGHT 档整层不叠（调用方门控），STANDARD 去折射环
    reflection: LvGlassReflection = LvGlassReflection.SOFT,
    tier: LvGlassTier = LvGlassTier.HIGH,
): Modifier {
    val gain = reflection.gain
    return this.drawWithCache {
        val sheenBrush = Brush.verticalGradient(
            listOf(
                Color.White.copy(alpha = (if (dark) 0.08f else 0.10f) * (0.45f + gain)), // 307 高光减半不冲灰;492 反光档增益
                Color.Transparent,
            ),
            startY = 0f,
            endY = size.height * 0.55f,
        )
        val topLineBrush = Brush.horizontalGradient(
            listOf(
                Color.Transparent,
                Color.White.copy(alpha = 0.45f * (0.45f + gain)),
                Color.Transparent,
            ),
            startX = 0f,
            endX = size.width,
        )
        val bottomLineBrush = Brush.horizontalGradient(
            listOf(
                Color.Transparent,
                Color.Black.copy(alpha = if (dark) 0.25f else 0.10f),
                Color.Transparent,
            ),
            startX = 0f,
            endX = size.width,
        )
        onDrawWithContent {
            drawContent()
            drawRect(
                brush = sheenBrush,
                size = Size(size.width, size.height * 0.55f),
            )
            drawRect(
                brush = topLineBrush,
                size = Size(size.width, 1.dp.toPx()),
            )
            drawRect(
                brush = bottomLineBrush,
                topLeft = Offset(0f, size.height - 1.dp.toPx()),
                size = Size(size.width, 1.dp.toPx()),
            )
            // 273 Kyant 折射边：内圈 2dp 横向渐变亮环，
            // 模拟边缘折射高光；静态绘制不逐帧采样，流畅优先
            if (tier != LvGlassTier.HIGH) return@onDrawWithContent
            val ringPx = 2.dp.toPx()
            drawRoundRect(
                brush = topLineBrush,
                topLeft = Offset(ringPx / 2f, ringPx / 2f),
                size = Size(size.width - ringPx, size.height - ringPx),
                cornerRadius = CornerRadius(
                    size.height / 2f, size.height / 2f,
                ),
                style = Stroke(width = ringPx),
                alpha = (if (dark) 0.35f else 0.18f) * (0.45f + gain), // 307 折射环减淡;492 反光档增益
            )
        }
    }
}

/**
 * 玻璃描边渐变色（顶亮/中段/底暗）：绘制时必须给有限 endY。
 * 旧版走 Modifier.border 的 Brush.verticalGradient（默认
 * endY=Float.POSITIVE_INFINITY），与 drawBehind 里已修的无穷
 * 坐标是同一类问题（魅族 GPU shader 错乱教训），且 border
 * 拿不到实测尺寸无法给有限终点——改在 draw 阶段按 size 画。
 */
// 264：细亮边——顶边最亮、中段近隐、底边极淡暗，衬厚度
// 不画死框（参照截图胶囊边缘就是一圈透亮细线）。
private fun glassBorderColors(dark: Boolean): List<Color> = listOf(
    Color.White.copy(alpha = if (dark) 0.55f else 0.55f), // 307 细亮边不刷白
    // 307 中段改细灰线定边（微信胶囊边），白边画白面糊成团
    if (dark) Color.White.copy(alpha = 0.16f)
    else Color.Black.copy(alpha = 0.07f),
    Color.Black.copy(alpha = if (dark) 0.20f else 0.10f),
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
    // 307 全 App 液态玻璃统一微信胶囊效果：半透灰白/
    // 深灰磨砂、透出底下内容、细灰边+顶部柔光、灰选中
    // 药丸；实体感靠边框/阴影/药丸，不靠刷白刷实。
    // 三档只差浓度：默认 .44 / dense .52 / solid .68；
    // 弹窗例外走 .98 近实底（315，半透透字被用户否）
    solid: Boolean = false,
    dense: Boolean = false,
    // 492 qyin 反光三档：底栏 soft/弹窗 subtle/播放器 crystal；
    // 只调高光增益，面 alpha 不降（实心定规），TV 忽略走原路径
    reflection: LvGlassReflection = LvGlassReflection.SOFT,
): Modifier {
    val dark = glassDark()
    val isTv = LocalIsTv.current
    val tier = if (isTv) LvGlassTier.HIGH else LvGlassQuality.tier
    val shadowColor = Color.Black.copy(alpha = if (dark) 0.22f else 0.14f) // 307 实体感交阴影
    val gradient = remember(dark) { glassGradientColorsFor(dark) }
    var m = this
        // TV：跳过 shadow modifier 本身（shadow(0.dp) 仍建
        // 离屏层，每胶囊/浮层一层，滚动时整屏合成）；实体
        // 半透明面+描边定边，手机阴影不变
        .then(
            if (isTv) {
                Modifier
            } else {
                Modifier.shadow(
                    // Governor LIGHT:去阴影层少合成
                    if (tier == LvGlassTier.LIGHT) 0.dp else elevation,
                    shape, clip = false,
                    ambientColor = shadowColor,
                    spotColor = shadowColor,
                )
            },
        )
        .clip(shape)
        .drawWithCache {
            // 切勿用无穷大坐标：部分 GPU 驱动（魅族实测）shader 直接
            // 渲染错乱，玻璃面遍布全 App 会整屏乱。用实测有限对角，
            // 并按尺寸缓存 Brush，滚动/重组时不逐帧分配。
            val faceBrush = Brush.verticalGradient(
                gradient,
                startY = 0f,
                endY = size.height * 0.55f,
            )
            val borderBrush = Brush.verticalGradient(
                glassBorderColors(dark),
                startY = 0f,
                endY = size.height,
            )
            onDrawBehind {
                // 307 微信胶囊面：灰白/深灰半透垫底（透内容）
                // + 顶部一层柔光渐变，不叠旧三段白渐变防全白
                drawRect(
                    if (dark) Color(0xFF232328)
                    else Color(0xFFF2F2F4),
                    // TV 实体化：无 backdrop 模糊时半透面压在
                    // 滚动海报上既透字又逼 GPU 逐帧混合，抬高
                    // 不透明度近实体
                    alpha = when {
                        // TV 静态玻璃（学 Aerial Dock 参数）：
                        // 半透明透出沉浸背景+细描边+顶部高光，
                        // 不实时折射；弹窗 solid 保近实底可读
                        isTv && solid -> 0.96f
                        isTv && dense -> 0.80f
                        isTv -> 0.76f
                        // Governor LIGHT:面抬实少混合,实体感不降
                        tier == LvGlassTier.LIGHT && solid -> 0.80f
                        tier == LvGlassTier.LIGHT && dense -> 0.68f
                        tier == LvGlassTier.LIGHT -> 0.60f
                        solid -> 0.68f
                        dense -> 0.52f
                        else -> 0.44f
                    },
                )
                if (isTv) {
                    // TV 静态玻璃顶部高光：上沿柔光带+1dp
                    // 顶亮线，drawWithCache 缓存 Brush 零逐帧
                    // 分配；不叠 specular 四层渐变保跟手
                    drawRect(
                        brush = Brush.verticalGradient(
                            listOf(
                                Color.White.copy(
                                    alpha = if (dark) 0.10f else 0.16f,
                                ),
                                Color.Transparent,
                            ),
                            startY = 0f,
                            endY = size.height * 0.5f,
                        ),
                        size = Size(size.width, size.height * 0.5f),
                    )
                    drawRect(
                        color = Color.White.copy(
                            alpha = if (dark) 0.35f else 0.55f,
                        ),
                        size = Size(size.width, 1.dp.toPx()),
                    )
                } else {
                    drawRect(faceBrush)
                }
                // 描边同理走有限终点（旧 border 渐变 endY=∞）
                drawGlassBorder(shape, dark, borderBrush)
            }
        }
    // TV 不叠 specular（4 层渐变绘制/面）
    if (specular && !isTv && tier != LvGlassTier.LIGHT) {
        m = m.specularOverlay(dark, reflection, tier)
    }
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
    // 379 紧凑档（多账号行登录/退出胶囊）：手机 28dp
    // 压行高，TV 34dp 保遥控焦点目标（small 档 TV 只有
    // 32dp 且是选季/分类口径，不挪用）；compact 优先于
    // small。danger = 退出类红字浅红底（同账号卡旧口径）。
    compact: Boolean = false,
    danger: Boolean = false,
    // 304 首页分类/榜单胶囊加实体感（见 glassSurface dense）
    dense: Boolean = false,
    modifier: Modifier = Modifier,
    onClick: () -> Unit = {},
) {
    val shape = RoundedCornerShape(50)
    val dark = glassDark()
    val isTv = LocalIsTv.current
    val dangerColor = MaterialTheme.colorScheme.error
    // TV 选中态硬切：颜色动画逐帧重组胶囊，遥控连移时叠加掉帧
    val morphMs = if (isTv) 0
    else lvMotionDuration(LvMotion.MEDIUM)
    val faceState = animateColorAsState(
        targetValue = if (danger) {
            dangerColor.copy(alpha = if (dark) 0.22f else 0.12f)
        } else if (selected) {
            if (dark) Color.White.copy(alpha = if (dense) 0.28f else 0.22f)
            else Color.Black.copy(alpha = if (dense) 0.16f else 0.10f)
        } else {
            Color.Transparent
        },
        animationSpec = tween(morphMs, easing = LvMotion.standard),
        label = "chipFace",
    )
    val highlightState = animateFloatAsState(
        targetValue = if (selected) 1f else 0f,
        animationSpec = tween(morphMs, easing = LvMotion.standard),
        label = "chipHighlight",
    )
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScaleState = animateFloatAsState(
        // TV 已有焦点放大，按压再叠一层缩放动画纯占帧
        // 492 qyin press Spring(28,.78):按下缩、松手过冲回弹
        targetValue = if (pressed && !isTv) 0.97f else 1f,
        animationSpec = if (lvMotionDuration(LvMotion.SHORT) == 0) {
            tween(0)
        } else {
            LvGlassPressSpring
        },
        label = "chipPress",
    )
    Box(
        modifier.then(
            // TV 按压缩放恒 1：不挂常驻层，分类行一排胶囊
            // 少一排离屏层，焦点连移合成更轻（手机不变）
            if (isTv) {
                Modifier
            } else {
                Modifier.graphicsLayer {
                    // State.value 在 layer 块读，绘制相位
                    scaleX = pressScaleState.value
                    scaleY = pressScaleState.value
                }
            },
        )
            .glassSurface(shape, elevation = 2.dp, dense = dense)
            // face 在 drawBehind 读：颜色动画不逐帧
            // 重组胶囊（glassSurface 已 clip 到 shape）
            .drawBehind { drawRect(faceState.value) }
            .drawWithCache {
                // 高光 Brush 按尺寸缓存，动画只改 alpha 参数，
                // 不逐帧重建渐变 shader（有限 endY）
                val brush = Brush.verticalGradient(
                    0f to Color.White.copy(
                        alpha = 0.10f, // 307 高光不冲掉选中灰药丸
                    ),
                    0.55f to Color.Transparent,
                    startY = 0f,
                    endY = size.height,
                )
                onDrawBehind {
                    val h = highlightState.value
                    if (h > 0f) drawRect(brush, alpha = h)
                }
            }
            .heightIn(
                min = when {
                    compact -> if (isTv) 34.dp else 28.dp
                    small -> 32.dp
                    else -> LvSpace.touch
                },
            )
            .semantics {
                role = Role.Button
                this.selected = selected
            }
            // TV 焦点环内置：选季/分类/商店胶囊获焦可见
            .tvFocusHighlight(shape)
            .clickable(
                interactionSource = interaction,
                // TV 遥控确认不要水波纹动画占帧
                indication = if (isTv) null
                else LocalIndication.current,
            ) { onClick() }
            .padding(
                horizontal = when {
                    compact -> if (isTv) 12.dp else 10.dp
                    small -> 12.dp
                    else -> 14.dp
                },
                vertical = if (compact) 4.dp else 7.dp,
            ),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            fontSize = when {
                compact -> if (isTv) 13.sp else 12.sp
                small -> 13.sp
                else -> 15.sp
            },
            // compact 是动作胶囊（登录/退出），恒 semibold
            fontWeight = if (selected || compact) {
                FontWeight.SemiBold
            } else {
                FontWeight.Normal
            },
            color = if (danger) {
                dangerColor
            } else {
                MaterialTheme.colorScheme.onSurface
            },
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
    // 289动画全覆盖:卡片按压缩放回弹
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val isTv = LocalIsTv.current
    val pressScaleState = animateFloatAsState(
        // TV 焦点放大已够，按压 spring 长尾逐帧重绘整卡
        if (pressed && !isTv) 0.98f else 1f,
        LvGlassPressSpring, label = "cardPress", // 492 qyin press 弹簧回弹
    )
    if (onClick != null) m = m.tvFocusHighlight(shape).clickable(
        interactionSource = interaction,
        indication = if (isTv) null else LocalIndication.current,
        role = Role.Button,
    ) { onClick() }
    // TV 按压缩放恒 1：不挂 graphicsLayer 空层（网格/列表
    // 每卡一层常驻离屏合成），手机按压回弹不变
    Box(
        m.then(
            if (isTv) {
                Modifier
            } else {
                Modifier.graphicsLayer {
                    scaleX = pressScaleState.value
                    scaleY = pressScaleState.value
                }
            },
        ),
    ) { content() }
}

/**
 * 466 卡片按压缩放（同 GlassCard 口径：按下 .98、springSnappy
 * 回弹，只动 graphicsLayer 不重排）：给自带 clickable/
 * combinedClickable 的海报卡共用，interaction 由调用方建并
 * 传给 clickable，pressed 状态才对得上。TV 有焦点放大不叠
 * 按压；系统关动画（lvMotionDuration 归零）直达不动画。
 */
@Composable
fun Modifier.lvPressScale(
    interaction: MutableInteractionSource,
): Modifier {
    // TV 焦点放大已够：整段不挂（旧版恒挂 graphicsLayer
    // 空层，一屏 18-27 张海报卡每卡白占一层离屏合成，
    // 焦点连移合成跟不上手）；手机按压回弹不变
    if (LocalIsTv.current) return this
    val pressed by interaction.collectIsPressedAsState()
    val scaleState = animateFloatAsState(
        targetValue = if (pressed) 0.98f else 1f,
        animationSpec = if (lvMotionDuration(LvMotion.SHORT) == 0) {
            tween(0)
        } else {
            LvGlassPressSpring // 492 qyin press Spring(28,.78) 回弹
        },
        label = "lvPressScale",
    )
    return this.graphicsLayer {
        scaleX = scaleState.value
        scaleY = scaleState.value
    }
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
 * 暗 .22/亮 .45）在段间滑动，弹簧滑动微回弹；
 * 玻璃上沿另压一条高光带（左右收 28、高 26、white 暗 .22/
 * 亮 .45→0，老版原值）。[selectedIndex] < 0（详情等子页）时
 * 指示淡出。调用方须让每个 tab 等宽（weight 1）与指示段对齐。
 */
@Composable
fun GlassBottomBar(
    hazeState: HazeState? = null,
    selectedIndex: Int = -1,
    tabCount: Int = 0,
    onDragSelect: (Int) -> Unit = {},
    // 474 下滑收圆钮：0=四项胶囊，1=只剩左圆（宽由调用方动画到56dp）
    collapseFraction: Float = 0f,
    modifier: Modifier = Modifier,
    // 326 导航左右滑：外框不动，内部按钮按与滑动位置的
    // 距离动态缩放，scaleFor(index) 给每个按钮倍率。
    content: @Composable RowScope.((Int) -> Float) -> Unit,
) {
    // 282 椭圆导航栏：全圆角胶囊（用户定，改回椭圆）
    val shape = RoundedCornerShape(50)
    var dragXPx by remember { mutableFloatStateOf(-1f) }
    // 326 外框不动：删整栏拖动放大，只缩放内部按钮/药丸。
    val pillScale by animateFloatAsState(
        targetValue = if (dragXPx >= 0f) 1.12f else 1f,
        animationSpec = if (lvMotionDuration(LvMotion.SHORT) == 0) {
            tween(0)
        } else {
            LvGlassPressSpring // 492 qyin press 回弹
        },
        label = "navPillScale",
    )
    val dark = glassDark()
    val bg = MaterialTheme.colorScheme.background
    val isTv = LocalIsTv.current
    // 492 Governor:底栏绘制喂帧时间(闲置不喂),慢帧自动降光影档
    val tier = if (isTv) LvGlassTier.HIGH else LvGlassQuality.tier
    // TV 禁 Haze backdrop 模糊：18dp 模糊压在滚动网格上
    // 每帧全屏采样，低端盒子卡顿主因；走实体玻璃面
    val realBlur = !isTv && Build.VERSION.SDK_INT >= 31
    // 462 边距/安全区由调用方 Row 统一给（胶囊+搜索圆钮同排）
    var m = modifier
        // TV 跳过 shadow modifier 本身（shadow(0.dp) 仍建层，
        // 同 glassSurface 口径）；手机 8dp 阴影不变
        .then(
            if (isTv) {
                Modifier
            } else {
                Modifier.shadow(
                    8.dp, shape, clip = false, // 262 阴影降档，滑动/显隐时少重绘
                    ambientColor = Color.Black.copy(
                        alpha = if (dark) 0.25f else 0.12f,
                    ),
                    spotColor = Color.Black.copy(
                        alpha = if (dark) 0.25f else 0.12f,
                    ),
                )
            },
        )
        .clip(shape)
    val hazeStyle = remember(bg, dark, realBlur, tier) {
        HazeStyle(
            backgroundColor = bg,
            tint = HazeTint(
                when {
                    dark && realBlur -> Color.Black.copy(alpha = 0.34f) // 307 微信胶囊半透磨砂，304 的 .45 太死
                    dark -> Color.Black.copy(alpha = 0.62f)
                    realBlur -> Color(0xFFF2F2F4).copy(alpha = 0.42f) // 307 灰白半透透内容，304 纯白 .55 全白
                    else -> Color(0xFFF2F2F4).copy(alpha = 0.78f)
                }
            ),
            // 260：30->24dp 模糊 + 关噪点 shader，底栏压在
            // 视频上时 GPU 负担明显降，玻璃观感基本不变
            // （借 Kyant0 backdrop/Cloudy 的降采样模糊口径）
            // 273 Kyant 口径：真玻璃只给底栏/搜索等静态面，
            // blur 压到 8dp（2-8 档）保流畅；视频上走假玻璃
            // （glassSurface 渐变+折射边，不做 backdrop 采样）
            blurRadius = when (tier) {
                // Governor 降档:模糊半径降/关,跟手第一
                LvGlassTier.HIGH -> 18.dp // 307 磨砂靠模糊不靠刷白
                LvGlassTier.STANDARD -> 12.dp
                LvGlassTier.LIGHT -> 0.dp
            },
            noiseFactor = 0.02f,
        )
    }
    m = if (hazeState != null && !isTv) {
        m.hazeEffect(state = hazeState, style = hazeStyle)
    } else {
        m.glassSurface(shape, elevation = 0.dp, specular = true, dense = true, reflection = LvGlassReflection.SOFT) // 492 底栏 soft 档;307 首页底栏假玻璃半透灰白，同微信胶囊，不再 .94 全白
    }
    if (hazeState != null && !isTv) {
        // 有限终点描边（旧 border 渐变 endY=∞，同 glassSurface）；
        // 非 Haze 路径 glassSurface 内已画，不重复
        m = m.drawWithContent {
            drawContent()
            drawGlassBorder(shape, dark)
        }
    }
    // Haze 路径没走 glassSurface，specular 层（含色散边+入场光扫）
    // 在此补上；非 Haze 路径已在 glassSurface 内叠过，不重复
    if (hazeState != null && !isTv && tier != LvGlassTier.LIGHT) {
        m = m.specularOverlay(dark, LvGlassReflection.SOFT, tier)
    }
    // Governor 采样点:只在底栏真绘制时喂帧,无常驻帧回调
    if (!isTv) {
        m = m.drawWithContent {
            LvGlassQuality.onFrame(System.nanoTime())
            drawContent()
        }
    }
    BoxWithConstraints(m) {
        if (tabCount > 0) {
            val segment = maxWidth / tabCount
            // 278 -1（子页）原位淡出，不滑回第一格
            var lastSelected by remember { mutableIntStateOf(selectedIndex.coerceAtLeast(0)) }
            SideEffect { if (selectedIndex >= 0) lastSelected = selectedIndex }
            // 279 药丸跟手拖动：拖动中直跟手指，松手吸附最近段
            val density = LocalDensity.current
            val indicatorX by animateDpAsState(
                targetValue = if (dragXPx >= 0f) {
                    with(density) { dragXPx.toDp() }
                } else {
                    segment * lastSelected.coerceIn(0, (tabCount - 1).coerceAtLeast(0)) + 5.dp
                },
                // 277 导航切换：弹簧滑动（微回弹不抖），
                // 减动效时 lvMotionDuration 归零走 tween
                animationSpec = if (dragXPx >= 0f || isTv) {
                    // TV 药丸直达不弹簧（逐帧 offset 重绘）
                    tween(if (isTv) 120 else 0)
                } else if (lvMotionDuration(LvMotion.INDICATOR) == 0) {
                    tween(0)
                } else {
                    // 492 qyin tabs position Spring(39,.86)
                    spring(dampingRatio = 0.86f, stiffness = 1521f)
                },
                label = "tabIndicatorX",
            )
            val indicatorAlpha by animateFloatAsState(
                targetValue = if (selectedIndex >= 0) {
                    (1f - collapseFraction * 1.8f).coerceIn(0f, 1f)
                } else 0f,
                animationSpec = tween(
                    lvMotionDuration(LvMotion.MEDIUM),
                    easing = LvMotion.standard,
                ),
                label = "tabIndicatorAlpha",
            )
            // 选中药丸（iOS 截图同款）：图标+标签背后的浅色
            // 胶囊（亮色近白、暗色白 18%），段间弹簧滑动
            val indicatorShape = RoundedCornerShape(50)
            Box(
                Modifier.align(Alignment.CenterStart)
                    // 动画值在布局/绘制相位读，不逐帧重组整条底栏
                    .offset { IntOffset(indicatorX.roundToPx(), 0) }
                    .width(segment - 10.dp)
                    .height(46.dp) // 471 底栏缩小：药丸 56->46
                    .graphicsLayer {
                        alpha = indicatorAlpha
                        scaleX = pillScale; scaleY = pillScale
                    }
                    // 262: 移动中的指示药丸去掉阴影（逐帧阴影
                    // 重绘是胶囊滑动卡顿源之一），高光+描边保
                    // 液态玻璃观感
                    .clip(indicatorShape)
                    .background(
                        if (dark) {
                            Color.White.copy(alpha = 0.22f) // 307 灰药丸
                        } else {
                            Color(0xFFE6E6EA).copy(alpha = 0.88f) // 307 微信浅灰实面药丸
                        },
                        indicatorShape,
                    )
                    .drawWithCache {
                        val brush = Brush.verticalGradient(
                            0f to Color.White.copy(
                                alpha = 0.10f, // 307 药丸高光不冲灰
                            ),
                            0.55f to Color.Transparent,
                            startY = 0f,
                            endY = size.height,
                        )
                        onDrawBehind { drawRect(brush) }
                    }
                    .border(
                        1.dp,
                        if (dark) Color.White.copy(alpha = 0.30f)
                        else Color.Black.copy(alpha = 0.04f),
                        indicatorShape,
                    )
            )
            // 玻璃上沿高光带（老版 Positioned left/right 28、h26）
            Box(
                Modifier.align(Alignment.TopCenter)
                    .padding(horizontal = 28.dp)
                    .fillMaxWidth()
                    .height(18.dp)
                    .drawWithCache {
                        // 有限 endY（background 渐变默认 endY=∞）
                        val brush = Brush.verticalGradient(
                            listOf(
                                Color.White.copy(
                                    alpha = if (dark) 0.14f else 0.12f, // 307 上沿高光带减淡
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
        // 按钮缩放位置：拖动跟手，松手弹簧落到选中格，
        // 相邻按钮随进度此消彼长。
        val densityForScale = LocalDensity.current
        val settledPos by animateFloatAsState(
            targetValue = selectedIndex.coerceAtLeast(0).toFloat(),
            animationSpec = if (isTv ||
                lvMotionDuration(LvMotion.SHORT) == 0
            ) {
                // TV 按钮不做距离缩放动画（settledPos 逐帧
                // 重组整栏）；scaleFor 静态按选中格算
                tween(0)
            } else {
                spring(
                    dampingRatio = 0.55f,
                    stiffness = Spring.StiffnessMedium,
                )
            },
            label = "navButtonPos",
        )
        val buttonPos = if (dragXPx >= 0f && tabCount > 0) {
            val segmentPx = with(densityForScale) {
                (maxWidth / tabCount).toPx()
            }
            val insetPx = with(densityForScale) { 5.dp.toPx() }
            ((dragXPx - insetPx) / segmentPx)
                .coerceIn(0f, (tabCount - 1).coerceAtLeast(0).toFloat())
        } else {
            settledPos
        }
        val scaleFor: (Int) -> Float = { index ->
            if (selectedIndex < 0 && dragXPx < 0f) {
                1f
            } else {
                val proximity = (1f - kotlin.math.abs(
                    buttonPos - index,
                )).coerceIn(0f, 1f)
                1f + 0.10f * proximity // 471 选中放大收一档
            }
        }
        Row(
            Modifier.height(56.dp) /*471 胶囊高 68->56*/.pointerInput(tabCount, selectedIndex, collapseFraction > 0.5f) {
                if (tabCount <= 0 || selectedIndex < 0 || collapseFraction > 0.5f) return@pointerInput
                val segmentPx = size.width.toFloat() / tabCount
                val insetPx = 5.dp.toPx()
                detectHorizontalDragGestures(
                    onDragStart = { offset ->
                        dragXPx = (offset.x - segmentPx / 2f)
                            .coerceIn(insetPx, maxOf(insetPx, size.width - segmentPx + insetPx))
                    },
                    onHorizontalDrag = { change, dragAmount ->
                        change.consume()
                        val base = if (dragXPx >= 0f) dragXPx
                            else segmentPx * selectedIndex + insetPx
                        dragXPx = (base + dragAmount)
                            .coerceIn(insetPx, maxOf(insetPx, size.width - segmentPx + insetPx))
                    },
                    onDragEnd = {
                        val idx = kotlin.math.round(
                            (dragXPx - insetPx) / segmentPx,
                        ).toInt().coerceIn(0, tabCount - 1)
                        dragXPx = -1f
                        if (idx != selectedIndex) onDragSelect(idx)
                    },
                    onDragCancel = { dragXPx = -1f },
                )
            },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            content(scaleFor)
        }
    }
}

/**
 * 306 操作震动（弹窗版）：Dialog/下拉菜单是独立窗口，触摸
 * 不经 MainActivity.dispatchTouchEvent，在弹窗根部 Initial
 * 遍监听按下补震；不消费事件，点击/滑动照常。
 */
fun Modifier.hapticTouch(): Modifier = pointerInput(Unit) {
    // 309 滑动不震：同主窗口口径，只认点按抬起震，
    // 位移超阈值/多指即取消候选
    awaitPointerEventScope {
        var downPosition: androidx.compose.ui.geometry.Offset? =
            null
        var candidate = false
        while (true) {
            val event = awaitPointerEvent(PointerEventPass.Initial)
            val changes = event.changes
            when {
                changes.size > 1 -> candidate = false
                changes.any { it.changedToDown() } -> {
                    downPosition = changes.first().position
                    candidate = true
                }
                changes.any { it.changedToUp() } -> {
                    if (candidate) {
                        com.lvguo.video.data.LvHaptics.tick()
                    }
                    candidate = false
                    downPosition = null
                }
                candidate && downPosition != null -> {
                    val pos = changes.first().position
                    val slop = viewConfiguration.touchSlop
                    if (kotlin.math.abs(
                            pos.x - downPosition.x,
                        ) > slop ||
                        kotlin.math.abs(
                            pos.y - downPosition.y,
                        ) > slop
                    ) {
                        candidate = false
                    }
                }
            }
        }
    }
}

/**
 * 284 所有弹窗统一液态玻璃：实底+圆角+细亮边。
 * 315 登录弹窗太浅（0.84 半透压在「我的」页上，下层文字
 * 全透出来）：弹窗一律 0.98 近实底（同 314 类别弹窗口径），
 * 只留一丝玻璃感，实体感强、不透字；边框同步加深。
 */
@Composable
fun GlassAlertDialog(
    onDismissRequest: () -> Unit,
    confirmButton: @Composable () -> Unit,
    modifier: Modifier = Modifier,
    dismissButton: @Composable (() -> Unit)? = null,
    title: @Composable (() -> Unit)? = null,
    text: @Composable (() -> Unit)? = null,
) {
    AlertDialog(
        onDismissRequest = onDismissRequest,
        // TV：按钮焦点环；默认焦点落取消/安全项（无取消时落确认），
        // 删除/卸载类弹窗遥控误按不直接删。focusGroup 让初始
        // 焦点请求进入按钮本身。手机触摸不受影响。
        confirmButton = {
            Box(
                Modifier.focusGroup()
                    .tvFocusHighlight(RoundedCornerShape(50))
                    .then(
                        if (dismissButton == null) {
                            Modifier.tvInitialFocus()
                        } else {
                            Modifier
                        },
                    ),
            ) { confirmButton() }
        },
        dismissButton = dismissButton?.let { dismiss ->
            {
                Box(
                    Modifier.focusGroup()
                        .tvFocusHighlight(RoundedCornerShape(50))
                        .tvInitialFocus(),
                ) { dismiss() }
            }
        },
        title = title,
        text = text,
        modifier = modifier.hapticTouch()
            .border(
                1.dp,
                // 492 弹窗 subtle 档:细边弱一档,近实底不变(315)
                if (glassDark()) Color.White.copy(alpha = 0.20f)
                else Color.Black.copy(alpha = 0.10f),
                RoundedCornerShape(28.dp),
            )
            .then(
                if (LocalIsTv.current) {
                    Modifier
                } else {
                    // subtle 顶柔光:分层光影不采样背景,实心不透字
                    Modifier.clip(RoundedCornerShape(28.dp))
                        .drawWithCache {
                            val sheen = Brush.verticalGradient(
                                listOf(
                                    Color.White.copy(
                                        alpha = 0.10f *
                                            LvGlassReflection.SUBTLE.gain +
                                            0.03f,
                                    ),
                                    Color.Transparent,
                                ),
                                startY = 0f,
                                endY = size.height * 0.35f,
                            )
                            onDrawWithContent {
                                drawContent()
                                drawRect(
                                    sheen,
                                    size = Size(
                                        size.width, size.height * 0.35f,
                                    ),
                                )
                            }
                        }
                },
            ),
        shape = RoundedCornerShape(28.dp),
        containerColor = if (glassDark()) {
            MaterialTheme.colorScheme.surface.copy(alpha = 0.98f)
        } else {
            // 315 灰白近实底：比 307 的 0.84 深一档，不透下层字
            Color(0xFFECECF0).copy(alpha = 0.98f)
        },
        tonalElevation = 6.dp,
    )
}

/** 386 输入框玻璃底色（与玻璃行卡同灰白/深灰半透）。 */
@Composable
fun glassFieldColors() = OutlinedTextFieldDefaults.colors(
    focusedContainerColor = if (glassDark()) {
        Color(0xFF232328).copy(alpha = 0.52f)
    } else {
        Color(0xFFF2F2F4).copy(alpha = 0.52f)
    },
    unfocusedContainerColor = if (glassDark()) {
        Color(0xFF232328).copy(alpha = 0.44f)
    } else {
        Color(0xFFF2F2F4).copy(alpha = 0.44f)
    },
)
