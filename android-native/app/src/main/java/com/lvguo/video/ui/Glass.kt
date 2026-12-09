package com.lvguo.video.ui

import android.os.Build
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
import androidx.compose.ui.graphics.RenderEffect
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * 液态玻璃（对齐 iOS 26 玻璃质感的安卓近似）：
 * 半透明渐变底 + 顶部高光描边 + 柔和投影 + 胶囊圆角。
 * API 31+ 时对玻璃内部的装饰光晕层施加 RenderEffect 模糊，
 * 形成毛玻璃的漫射感；悬浮底栏本身半透明，内容可延伸到其下透出。
 * 注：Compose 无系统级 backdrop blur，无法真正模糊玻璃背后的像素，
 * 故以半透明 + 内部模糊光晕近似（深浅色自动适配）。
 */
@Composable
fun glassColors(): Triple<Color, Color, Color> {
    val primary = MaterialTheme.colorScheme.primary
    val bg = MaterialTheme.colorScheme.background
    val dark = (0.299f * bg.red + 0.587f * bg.green + 0.114f * bg.blue) < 0.5f
    return if (dark) {
        Triple(
            Color.White.copy(alpha = 0.10f),
            Color.White.copy(alpha = 0.04f),
            Color.White.copy(alpha = 0.28f),
        )
    } else {
        Triple(
            Color.White.copy(alpha = 0.55f),
            primary.copy(alpha = 0.10f),
            Color.White.copy(alpha = 0.75f),
        )
    }
}

/** 给任意容器套上玻璃表面（不含内容布局）。 */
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
                listOf(highlight, highlight.copy(alpha = 0.08f))
            ),
            shape = shape,
        )
}

/** 玻璃容器：内部光晕层在 API 31+ 经 RenderEffect 模糊，内容浮于其上。 */
@Composable
fun GlassBox(
    modifier: Modifier = Modifier,
    shape: Shape = RoundedCornerShape(20.dp),
    contentAlignment: Alignment = Alignment.TopStart,
    content: @Composable BoxScope.() -> Unit,
) {
    val primary = MaterialTheme.colorScheme.primary
    Box(modifier.glassSurface(shape), contentAlignment = contentAlignment) {
        // 装饰光晕：模糊后形成玻璃漫射（API < 31 时为低透明渐变，效果接近）
        Box(
            Modifier.matchParentSize()
                .then(
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        Modifier.graphicsLayer {
                            renderEffect = RenderEffect
                                .createBlurEffect(28f, 28f, android.graphics.Shader.TileMode.CLAMP)
                                .asComposeRenderEffect()
                        }
                    } else {
                        Modifier
                    }
                )
                .background(
                    Brush.radialGradient(
                        listOf(primary.copy(alpha = 0.18f), Color.Transparent)
                    )
                )
        )
        content()
    }
}

/** 玻璃胶囊按钮/标签：选中态用主题色填充，未选中为玻璃。 */
@Composable
fun GlassChip(
    text: String,
    selected: Boolean = false,
    onClick: () -> Unit = {},
) {
    val shape = RoundedCornerShape(50)
    val bg = if (selected) {
        Modifier.clip(shape).background(MaterialTheme.colorScheme.primary)
    } else {
        Modifier.glassSurface(shape, elevation = 2.dp)
    }
    Box(
        bg.clickable { onClick() }
            .padding(horizontal = 14.dp, vertical = 7.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            fontSize = 13.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
            color = if (selected) MaterialTheme.colorScheme.onPrimary
            else MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
        )
    }
}

/** 玻璃卡片（我的页/资源页/历史等列表卡）。 */
@Composable
fun GlassCard(
    modifier: Modifier = Modifier,
    onClick: (() -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    val shape = RoundedCornerShape(18.dp)
    var m = modifier.glassSurface(shape, elevation = 4.dp)
    if (onClick != null) m = m.clickable { onClick() }
    Box(m) { content() }
}

/** 悬浮玻璃底栏：一枚胶囊浮在内容之上，内容延伸到其下。 */
@Composable
fun GlassBottomBar(content: @Composable RowScope.() -> Unit) {
    GlassBox(
        modifier = Modifier.padding(horizontal = 18.dp, vertical = 12.dp),
        shape = RoundedCornerShape(50),
    ) {
        Row(
            Modifier.padding(horizontal = 6.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            content = content,
        )
    }
}
