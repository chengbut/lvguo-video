package com.lvguo.video.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * SF Symbols 风格矢量图标（对照 iOS house.fill / clock.arrow.circlepath /
 * star.fill / arrow.down.circle.fill / person.crop.circle.fill 等）。
 * 全部用 Canvas 路径绘制，替代旧版 Unicode 字形（⌂◷★↓☺），
 * 字形在各厂商字体下粗细不一、与 iOS 差距最明显。
 */
enum class LvIcon {
    HOUSE, HISTORY, STAR, STAR_FILL, DOWNLOAD, PERSON,
    SEARCH, GRID, PLAY, PAUSE, REFRESH, CLOSE, CHEVRON_LEFT,
    CHEVRON_RIGHT, SHARE, LOCK, UNLOCK, PLUS, CHECK,
    FOLDER, CLOUD, FILE, LINK, DRIVE,
}

@Composable
fun LvIconView(
    icon: LvIcon,
    modifier: Modifier = Modifier,
    size: Dp = 22.dp,
    tint: Color = LocalContentColor.current,
) {
    Canvas(modifier.size(size)) {
        val w = this.size.width
        val h = this.size.height
        fun x(f: Float) = w * f
        fun y(f: Float) = h * f
        val stroke = Stroke(width = w * 0.09f, cap = StrokeCap.Round)
        when (icon) {
            LvIcon.HOUSE -> {
                val p = Path().apply {
                    moveTo(x(0.50f), y(0.08f))
                    lineTo(x(0.92f), y(0.44f)); lineTo(x(0.82f), y(0.44f))
                    lineTo(x(0.82f), y(0.92f)); lineTo(x(0.62f), y(0.92f))
                    lineTo(x(0.62f), y(0.66f)); lineTo(x(0.38f), y(0.66f))
                    lineTo(x(0.38f), y(0.92f)); lineTo(x(0.18f), y(0.92f))
                    lineTo(x(0.18f), y(0.44f)); lineTo(x(0.08f), y(0.44f))
                    close()
                }
                drawPath(p, tint)
            }
            LvIcon.HISTORY -> {
                drawArc(tint, -60f, 300f, false,
                    topLeft = Offset(x(0.14f), y(0.14f)),
                    size = Size(x(0.72f), y(0.72f)), style = stroke)
                val p = Path().apply {
                    moveTo(x(0.86f), y(0.06f)); lineTo(x(0.86f), y(0.30f))
                    lineTo(x(0.62f), y(0.30f)); close()
                }
                drawPath(p, tint)
                drawLine(tint, Offset(x(0.50f), y(0.50f)), Offset(x(0.50f), y(0.30f)), w * 0.09f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.50f), y(0.50f)), Offset(x(0.66f), y(0.60f)), w * 0.09f, StrokeCap.Round)
            }
            LvIcon.STAR, LvIcon.STAR_FILL -> {
                val p = Path()
                for (i in 0 until 10) {
                    val r = if (i % 2 == 0) 0.46f else 0.19f
                    val a = Math.toRadians(-90.0 + i * 36.0)
                    val px = 0.5f + r * kotlin.math.cos(a).toFloat()
                    val py = 0.52f + r * kotlin.math.sin(a).toFloat()
                    if (i == 0) p.moveTo(x(px), y(py)) else p.lineTo(x(px), y(py))
                }
                p.close()
                if (icon == LvIcon.STAR_FILL) drawPath(p, tint)
                else drawPath(p, tint, style = Stroke(width = w * 0.08f))
            }
            LvIcon.DOWNLOAD -> {
                drawCircle(tint, radius = x(0.44f), center = Offset(x(0.5f), y(0.5f)))
                drawLine(Color.White, Offset(x(0.5f), y(0.26f)), Offset(x(0.5f), y(0.62f)), w * 0.11f, StrokeCap.Round)
                val p = Path().apply {
                    moveTo(x(0.34f), y(0.50f)); lineTo(x(0.5f), y(0.68f))
                    lineTo(x(0.66f), y(0.50f)); lineTo(x(0.58f), y(0.50f))
                    lineTo(x(0.5f), y(0.59f)); lineTo(x(0.42f), y(0.50f)); close()
                }
                drawPath(p, Color.White)
                drawLine(Color.White, Offset(x(0.34f), y(0.76f)), Offset(x(0.66f), y(0.76f)), w * 0.09f, StrokeCap.Round)
            }
            LvIcon.PERSON -> {
                drawCircle(tint, radius = x(0.44f), center = Offset(x(0.5f), y(0.5f)))
                drawCircle(Color.White, radius = x(0.16f), center = Offset(x(0.5f), y(0.40f)))
                drawArc(Color.White, 180f, 180f, true,
                    topLeft = Offset(x(0.22f), y(0.52f)),
                    size = Size(x(0.56f), y(0.56f)))
            }
            LvIcon.SEARCH -> {
                drawCircle(tint, radius = x(0.30f), center = Offset(x(0.42f), y(0.42f)),
                    style = Stroke(width = w * 0.10f))
                drawLine(tint, Offset(x(0.64f), y(0.64f)), Offset(x(0.88f), y(0.88f)), w * 0.11f, StrokeCap.Round)
            }
            LvIcon.GRID -> {
                listOf(0.10f to 0.10f, 0.54f to 0.10f, 0.10f to 0.54f, 0.54f to 0.54f)
                    .forEach { (lx, ty) ->
                        drawRoundRect(tint, Offset(x(lx), y(ty)),
                            Size(x(0.36f), y(0.36f)), CornerRadius(x(0.08f), y(0.08f)))
                    }
            }
            LvIcon.PLAY -> {
                val p = Path().apply {
                    moveTo(x(0.30f), y(0.16f)); lineTo(x(0.84f), y(0.50f))
                    lineTo(x(0.30f), y(0.84f)); close()
                }
                drawPath(p, tint)
            }
            LvIcon.PAUSE -> {
                drawRoundRect(tint, Offset(x(0.24f), y(0.16f)), Size(x(0.18f), y(0.68f)), CornerRadius(x(0.05f), y(0.05f)))
                drawRoundRect(tint, Offset(x(0.58f), y(0.16f)), Size(x(0.18f), y(0.68f)), CornerRadius(x(0.05f), y(0.05f)))
            }
            LvIcon.REFRESH -> {
                drawArc(tint, -40f, 290f, false,
                    topLeft = Offset(x(0.16f), y(0.16f)),
                    size = Size(x(0.68f), y(0.68f)), style = stroke)
                val p = Path().apply {
                    moveTo(x(0.88f), y(0.08f)); lineTo(x(0.88f), y(0.34f))
                    lineTo(x(0.62f), y(0.34f)); close()
                }
                drawPath(p, tint)
            }
            LvIcon.CLOSE -> {
                drawLine(tint, Offset(x(0.22f), y(0.22f)), Offset(x(0.78f), y(0.78f)), w * 0.10f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.78f), y(0.22f)), Offset(x(0.22f), y(0.78f)), w * 0.10f, StrokeCap.Round)
            }
            LvIcon.CHEVRON_LEFT -> {
                drawLine(tint, Offset(x(0.64f), y(0.16f)), Offset(x(0.34f), y(0.50f)), w * 0.11f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.34f), y(0.50f)), Offset(x(0.64f), y(0.84f)), w * 0.11f, StrokeCap.Round)
            }
            LvIcon.CHEVRON_RIGHT -> {
                drawLine(tint, Offset(x(0.36f), y(0.16f)), Offset(x(0.66f), y(0.50f)), w * 0.11f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.66f), y(0.50f)), Offset(x(0.36f), y(0.84f)), w * 0.11f, StrokeCap.Round)
            }
            LvIcon.SHARE -> {
                drawLine(tint, Offset(x(0.5f), y(0.62f)), Offset(x(0.5f), y(0.14f)), w * 0.09f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.32f), y(0.32f)), Offset(x(0.5f), y(0.12f)), w * 0.09f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.68f), y(0.32f)), Offset(x(0.5f), y(0.12f)), w * 0.09f, StrokeCap.Round)
                drawArc(tint, 0f, 180f, false,
                    topLeft = Offset(x(0.18f), y(0.34f)),
                    size = Size(x(0.64f), y(0.64f)), style = stroke)
                drawLine(tint, Offset(x(0.18f), y(0.66f)), Offset(x(0.18f), y(0.44f)), w * 0.09f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.82f), y(0.66f)), Offset(x(0.82f), y(0.44f)), w * 0.09f, StrokeCap.Round)
            }
            LvIcon.LOCK, LvIcon.UNLOCK -> {
                drawRoundRect(tint, Offset(x(0.20f), y(0.44f)), Size(x(0.60f), y(0.44f)), CornerRadius(x(0.08f), y(0.08f)))
                drawArc(tint, 180f, if (icon == LvIcon.LOCK) 180f else 130f, false,
                    topLeft = Offset(x(0.30f), y(0.14f)),
                    size = Size(x(0.40f), y(0.44f)), style = stroke)
            }
            LvIcon.PLUS -> {
                drawLine(tint, Offset(x(0.5f), y(0.16f)), Offset(x(0.5f), y(0.84f)), w * 0.10f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.16f), y(0.5f)), Offset(x(0.84f), y(0.5f)), w * 0.10f, StrokeCap.Round)
            }
            LvIcon.CHECK -> {
                drawLine(tint, Offset(x(0.16f), y(0.54f)), Offset(x(0.42f), y(0.78f)), w * 0.11f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.42f), y(0.78f)), Offset(x(0.86f), y(0.24f)), w * 0.11f, StrokeCap.Round)
            }
            LvIcon.FOLDER -> {
                // folder.fill：后盖 + 前身
                val p = Path().apply {
                    moveTo(x(0.06f), y(0.24f))
                    lineTo(x(0.38f), y(0.24f))
                    lineTo(x(0.48f), y(0.36f))
                    lineTo(x(0.94f), y(0.36f))
                    lineTo(x(0.88f), y(0.82f))
                    lineTo(x(0.06f), y(0.82f))
                    close()
                }
                drawPath(p, tint)
            }
            LvIcon.CLOUD -> {
                drawCircle(tint, x(0.24f), Offset(x(0.36f), y(0.58f)))
                drawCircle(tint, x(0.28f), Offset(x(0.60f), y(0.46f)))
                drawRoundRect(
                    tint, Offset(x(0.14f), y(0.52f)),
                    Size(x(0.72f), y(0.30f)),
                    CornerRadius(x(0.15f), y(0.15f)),
                )
            }
            LvIcon.FILE -> {
                val p = Path().apply {
                    moveTo(x(0.24f), y(0.06f))
                    lineTo(x(0.58f), y(0.06f))
                    lineTo(x(0.78f), y(0.26f))
                    lineTo(x(0.78f), y(0.94f))
                    lineTo(x(0.24f), y(0.94f))
                    close()
                }
                drawPath(p, tint, style = stroke)
                drawLine(tint, Offset(x(0.58f), y(0.06f)), Offset(x(0.58f), y(0.26f)), w * 0.08f, StrokeCap.Round)
                drawLine(tint, Offset(x(0.58f), y(0.26f)), Offset(x(0.78f), y(0.26f)), w * 0.08f, StrokeCap.Round)
            }
            LvIcon.LINK -> {
                drawArc(tint, 90f, 270f, false,
                    topLeft = Offset(x(0.08f), y(0.34f)),
                    size = Size(x(0.44f), y(0.44f)), style = stroke)
                drawArc(tint, 270f, 270f, false,
                    topLeft = Offset(x(0.48f), y(0.22f)),
                    size = Size(x(0.44f), y(0.44f)), style = stroke)
                drawLine(tint, Offset(x(0.36f), y(0.64f)), Offset(x(0.64f), y(0.36f)), w * 0.09f, StrokeCap.Round)
            }
            LvIcon.DRIVE -> {
                // externaldrive：圆角矩形 + 指示灯
                drawRoundRect(
                    tint, Offset(x(0.08f), y(0.28f)),
                    Size(x(0.84f), y(0.46f)),
                    CornerRadius(x(0.10f), y(0.10f)), style = stroke,
                )
                drawCircle(tint, x(0.045f), Offset(x(0.80f), y(0.51f)))
            }
        }
    }
}
