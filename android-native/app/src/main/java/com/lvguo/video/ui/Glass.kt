package com.lvguo.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect

/**
 * 液态玻璃（对照 iOS 26 .glassEffect）：
 * 底栏走 Haze 真 backdrop 模糊（内容层 hazeSource 注册，胶囊内
 * 模糊背后像素 + 中性 tint + 高光描边）；其余浮层用中性半透明
 * 玻璃表面。选中态一律玻璃高亮（中性亮面 + 描边），不用主题色
 * 实心填充——iOS 玻璃选中就是亮面高亮，不是彩色大圆。
 */
@Composable
fun glassDark(): Boolean {
    val bg = MaterialTheme.colorScheme.background
    return (0.299f * bg.red + 0.587f * bg.green + 0.114f * bg.blue) < 0.5f
}

/** 玻璃表面三色：顶面、底面、高光描边（中性，不带主题色）。 */
@Composable
fun glassColors(): Triple<Color, Color, Color> =
    if (glassDark()) {
        Triple(
            Color.White.copy(alpha = 0.14f),
            Color.White.copy(alpha = 0.05f),
            Color.White.copy(alpha = 0.35f),
        )
    } else {
        Triple(
            Color.White.copy(alpha = 0.62f),
            Color.White.copy(alpha = 0.38f),
            Color.White.copy(alpha = 0.85f),
        )
    }

@Composable
fun Modifier.glassSurface(
    shape: Shape = RoundedCornerShape(20.dp),
    elevation: Dp = 8.dp,
): Modifier {
    val (top, bottom, highlight) = glassColors()
    return this
        .shadow(elevation, shape, clip = false)
        .clip(shape)
        .background(Brush.verticalGradient(listOf(top, bottom)))
        .border(
            width = 1.dp,
            brush = Brush.verticalGradient(
                listOf(highlight, highlight.copy(alpha = 0.10f))
            ),
            shape = shape,
        )
}

/** 玻璃容器（浮层/控件条）：中性玻璃面 + 顶部镜面高光带。 */
@Composable
fun GlassBox(
    modifier: Modifier = Modifier,
    shape: Shape = RoundedCornerShape(20.dp),
    contentAlignment: Alignment = Alignment.TopStart,
    content: @Composable BoxScope.() -> Unit,
) {
    Box(modifier.glassSurface(shape), contentAlignment = contentAlignment) {
        Box(
            Modifier.matchParentSize().background(
                Brush.verticalGradient(
                    listOf(
                        Color.White.copy(alpha = if (glassDark()) 0.10f else 0.35f),
                        Color.Transparent,
                    ),
                    startY = 0f,
                    endY = 90f,
                )
            )
        )
        content()
    }
}

/** 玻璃胶囊：选中 = 玻璃高亮亮面 + 描边 + 粗体字（无彩色填充）。 */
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
        Modifier.shadow(3.dp, shape, clip = false).clip(shape)
            .background(
                if (dark) Color.White.copy(alpha = 0.28f)
                else Color.White.copy(alpha = 0.92f)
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
        base.clickable { onClick() }
            .padding(horizontal = if (small) 12.dp else 14.dp, vertical = if (small) 6.dp else 7.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            fontSize = if (small) 13.sp else 15.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
        )
    }
}

/** 玻璃卡片（列表行/设置组）：轻玻璃面，圆角 16 对齐 iOS。 */
@Composable
fun GlassCard(
    modifier: Modifier = Modifier,
    onClick: (() -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    // iOS 内容层卡片：primary 0.05 平底、圆角20、无玻璃（玻璃只留浮层）
    val shape = RoundedCornerShape(20.dp)
    var m = modifier.clip(shape)
        .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f))
    if (onClick != null) m = m.clickable { onClick() }
    Box(m) { content() }
}

/**
 * 悬浮玻璃底栏：Haze 真 backdrop 模糊胶囊（对照 iOS 26 TabView
 * 液态玻璃底栏）。hazeState 由内容层 hazeSource 注册；无 state
 * 时退化为中性玻璃面。
 */
@Composable
fun GlassBottomBar(
    hazeState: HazeState? = null,
    content: @Composable RowScope.() -> Unit,
) {
    val shape = RoundedCornerShape(50)
    val dark = glassDark()
    val bg = MaterialTheme.colorScheme.background
    var m = Modifier.padding(horizontal = 22.dp, vertical = 12.dp)
        .shadow(14.dp, shape, clip = false)
        .clip(shape)
    m = if (hazeState != null) {
        m.hazeEffect(
            state = hazeState,
            style = HazeStyle(
                backgroundColor = bg,
                tint = HazeTint(
                    if (dark) Color.Black.copy(alpha = 0.28f)
                    else Color.White.copy(alpha = 0.34f)
                ),
                blurRadius = 26.dp,
                noiseFactor = 0.04f,
            ),
        )
    } else {
        m.glassSurface(shape, elevation = 0.dp)
    }
    Box(
        m.border(
            width = 1.dp,
            brush = Brush.verticalGradient(
                listOf(
                    Color.White.copy(alpha = if (dark) 0.38f else 0.9f),
                    Color.White.copy(alpha = 0.08f),
                )
            ),
            shape = shape,
        )
    ) {
        Row(
            Modifier.padding(horizontal = 6.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            content = content,
        )
    }
}
