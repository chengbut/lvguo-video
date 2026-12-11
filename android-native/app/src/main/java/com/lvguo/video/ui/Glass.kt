package com.lvguo.video.ui

import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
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
    val page = 16.dp
    val section = 24.dp
    val block = 16.dp
    val gap = 12.dp
    val tight = 8.dp
    val bottomBarClearance = 96.dp
    /** 玻璃圆钮/胶囊最小触控高（老版 LiquidGlassIconButton 44）。 */
    val touch = 44.dp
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
fun glassGradientColors(): List<Color> =
    if (glassDark()) {
        listOf(
            Color.White.copy(alpha = 0.20f),
            Color.White.copy(alpha = 0.08f),
            Color.White.copy(alpha = 0.14f),
        )
    } else {
        listOf(
            Color.White.copy(alpha = 0.55f),
            Color.White.copy(alpha = 0.30f),
            Color.White.copy(alpha = 0.42f),
        )
    }

/** 玻璃表面三色：顶面、底面、高光描边（兼容旧调用）。 */
@Composable
fun glassColors(): Triple<Color, Color, Color> {
    val g = glassGradientColors()
    return Triple(g[0], g[2], Color.White.copy(alpha = if (glassDark()) 0.28f else 0.50f))
}

/**
 * 玻璃面：软阴影 + 三段对角渐变 + specular 描边（顶亮、中段老版
 * 描边值、底收暗线，衬出玻璃厚度）。[specular] 再叠顶高光线 +
 * 上沿柔光带 + 底暗线（老版只给底栏等标志性表面开，小控件不开，
 * 免得文字上蒙一层光）。阴影色按老版黑 .35/.18 压低一档给
 * Compose 的 ambient/spot，避免 elevation 默认灰影发脏。
 */
@Composable
fun Modifier.glassSurface(
    shape: Shape = RoundedCornerShape(20.dp),
    elevation: Dp = 6.dp,
    specular: Boolean = false,
): Modifier {
    val dark = glassDark()
    val shadowColor = Color.Black.copy(alpha = if (dark) 0.30f else 0.16f)
    var m = this
        .shadow(
            elevation, shape, clip = false,
            ambientColor = shadowColor, spotColor = shadowColor,
        )
        .clip(shape)
        .background(
            // 切勿用无穷大坐标：部分 GPU 驱动（魅族实测）shader 直接
            // 渲染错乱，玻璃面遍布全 App 会整屏乱。用有限对角终点。
            Brush.linearGradient(
                glassGradientColors(),
                start = Offset.Zero,
                end = Offset(600f, 600f),
            )
        )
        .border(
            width = 1.dp,
            brush = Brush.verticalGradient(
                listOf(
                    Color.White.copy(alpha = if (dark) 0.50f else 0.70f),
                    Color.White.copy(alpha = if (dark) 0.28f else 0.50f),
                    Color.Black.copy(alpha = if (dark) 0.28f else 0.14f),
                )
            ),
            shape = shape,
        )
    if (specular) {
        m = m.drawWithContent {
            drawContent()
            // 上沿柔光带：上半部由亮渐隐（老版 sheen .10/.16）
            drawRect(
                brush = Brush.verticalGradient(
                    listOf(
                        Color.White.copy(alpha = if (dark) 0.10f else 0.16f),
                        Color.Transparent,
                    ),
                    startY = 0f,
                    endY = size.height * 0.5f,
                ),
                size = Size(size.width, size.height * 0.5f),
            )
            // 顶部高光线：中间最亮、两端渐隐（老版 topLine 1.4px）
            drawRect(
                brush = Brush.horizontalGradient(
                    listOf(
                        Color.Transparent,
                        Color.White.copy(alpha = if (dark) 0.50f else 0.70f),
                        Color.Transparent,
                    )
                ),
                size = Size(size.width, 1.4.dp.toPx()),
            )
            // 底部暗线：与顶亮线成对（老版 bottomLine .35/.2）
            drawRect(
                brush = Brush.horizontalGradient(
                    listOf(
                        Color.Transparent,
                        Color.Black.copy(alpha = if (dark) 0.35f else 0.20f),
                        Color.Transparent,
                    )
                ),
                topLeft = Offset(0f, size.height - 1.4.dp.toPx()),
                size = Size(size.width, 1.4.dp.toPx()),
            )
        }
    }
    return m
}

/** 玻璃容器（浮层/控件条）：玻璃面 + specular 边缘。 */
@Composable
fun GlassBox(
    modifier: Modifier = Modifier,
    shape: Shape = RoundedCornerShape(20.dp),
    contentAlignment: Alignment = Alignment.TopStart,
    content: @Composable BoxScope.() -> Unit,
) {
    Box(
        modifier.glassSurface(shape, specular = true),
        contentAlignment = contentAlignment,
        content = content,
    )
}

/**
 * 玻璃胶囊：选中 = 玻璃高亮亮面（带顶部高光渐变，老版分段开关
 * 选中胶囊同款 white .38→0）+ 描边 + 粗体字（无彩色填充）。
 * 最小高 44/小号 38（旧实现约 30/28，低于触控下限且与老版
 * 分类条 48 高、iOS 胶囊 padding h14/v7 都对不上）。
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
    val base = if (selected) {
        val face = if (dark) Color.White.copy(alpha = 0.28f)
        else Color.White.copy(alpha = 0.92f)
        Modifier.shadow(
            3.dp, shape, clip = false,
            ambientColor = Color.Black.copy(alpha = 0.16f),
            spotColor = Color.Black.copy(alpha = 0.16f),
        ).clip(shape)
            .background(face)
            .background(
                Brush.verticalGradient(
                    listOf(
                        Color.White.copy(alpha = if (dark) 0.22f else 0.38f),
                        Color.Transparent,
                    ),
                    startY = 0f,
                    endY = 60f,
                )
            )
            .border(
                1.dp,
                if (dark) Color.White.copy(alpha = 0.45f)
                else Color.Black.copy(alpha = 0.08f),
                shape,
            )
    } else {
        Modifier.glassSurface(shape, elevation = 2.dp)
    }
    Box(
        base.heightIn(min = if (small) 38.dp else LvSpace.touch)
            .clickable { onClick() }
            .padding(horizontal = if (small) 12.dp else 14.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            fontSize = if (small) 13.sp else 14.sp,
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
    content: @Composable () -> Unit,
) {
    val shape = RoundedCornerShape(20.dp)
    var m = modifier.clip(shape)
        .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f))
        .border(
            1.dp,
            MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f),
            shape,
        )
    if (onClick != null) m = m.clickable { onClick() }
    Box(m) { content() }
}

/**
 * 悬浮玻璃底栏：Haze 真 backdrop 模糊胶囊（对照 iOS 26 TabView
 * 液态玻璃底栏；老版 _CapsuleBar 专用参数 blur 30、tint 0.7、
 * specular 开、高 64）。hazeState 由内容层 hazeSource 注册；
 * 无 state 时退化为 specular 玻璃面。API < 31 无 RenderEffect，
 * Haze 退化为 tint 遮罩——此时把 tint 浓度抬高保文字对比，
 * 不让底栏在老系统上变成一片透明。
 */
@Composable
fun GlassBottomBar(
    hazeState: HazeState? = null,
    content: @Composable RowScope.() -> Unit,
) {
    val shape = RoundedCornerShape(50)
    val dark = glassDark()
    val bg = MaterialTheme.colorScheme.background
    val realBlur = Build.VERSION.SDK_INT >= 31
    var m = Modifier.navigationBarsPadding()
        .padding(horizontal = 20.dp, vertical = 12.dp)
        .shadow(
            12.dp, shape, clip = false,
            ambientColor = Color.Black.copy(alpha = if (dark) 0.35f else 0.18f),
            spotColor = Color.Black.copy(alpha = if (dark) 0.35f else 0.18f),
        )
        .clip(shape)
    m = if (hazeState != null) {
        m.hazeEffect(
            state = hazeState,
            style = HazeStyle(
                backgroundColor = bg,
                tint = HazeTint(
                    when {
                        dark && realBlur -> Color.Black.copy(alpha = 0.22f)
                        dark -> Color.Black.copy(alpha = 0.55f)
                        realBlur -> Color.White.copy(alpha = 0.28f)
                        else -> Color.White.copy(alpha = 0.72f)
                    }
                ),
                blurRadius = 30.dp,
                noiseFactor = 0.03f,
            ),
        )
    } else {
        m.glassSurface(shape, elevation = 0.dp, specular = true)
    }
    Box(
        m.border(
            width = 1.dp,
            brush = Brush.verticalGradient(
                listOf(
                    Color.White.copy(alpha = if (dark) 0.50f else 0.70f),
                    Color.White.copy(alpha = if (dark) 0.28f else 0.50f),
                    Color.Black.copy(alpha = if (dark) 0.28f else 0.14f),
                )
            ),
            shape = shape,
        )
    ) {
        Row(
            Modifier.heightIn(min = 56.dp)
                .padding(horizontal = 6.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            content = content,
        )
    }
}
