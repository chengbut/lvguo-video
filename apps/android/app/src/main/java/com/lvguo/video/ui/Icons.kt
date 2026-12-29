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
    HOUSE, HISTORY, STAR, STAR_FILL, HEART_FILL, DOWNLOAD, PERSON,
    SEARCH, GRID, PLAY, PAUSE, REFRESH, CLOSE, CHEVRON_LEFT,
    CHEVRON_RIGHT, SHARE, LOCK, UNLOCK, CHECK,
    FOLDER, RANKING, SOURCE, ARROW_UP, GEAR,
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
        // DOWNLOAD/PERSON 的镂空字形旧版写死白色：深色下选中
        // tint 本就是白色（底栏 onSurface），白圈+白字形整颗
        // 图标糊成白点。tint 接近白色时镂空改黑，其余保持白
        val cutout = if (0.299f * tint.red + 0.587f * tint.green +
            0.114f * tint.blue > 0.8f
        ) {
            Color.Black
        } else {
            Color.White
        }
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
                    val px = STAR_POINTS[i * 2]
                    val py = STAR_POINTS[i * 2 + 1]
                    if (i == 0) p.moveTo(x(px), y(py)) else p.lineTo(x(px), y(py))
                }
                p.close()
                if (icon == LvIcon.STAR_FILL) drawPath(p, tint)
                else drawPath(p, tint, style = Stroke(width = w * 0.08f))
            }
            LvIcon.HEART_FILL -> {
                // 对 iOS heart.fill（追剧页签，460 补；原安卓与收藏同星形）
                val p = Path().apply {
                    moveTo(x(0.50f), y(0.88f))
                    cubicTo(x(0.10f), y(0.60f), x(0.06f), y(0.38f), x(0.14f), y(0.24f))
                    cubicTo(x(0.22f), y(0.10f), x(0.42f), y(0.10f), x(0.50f), y(0.24f))
                    cubicTo(x(0.58f), y(0.10f), x(0.78f), y(0.10f), x(0.86f), y(0.24f))
                    cubicTo(x(0.94f), y(0.38f), x(0.90f), y(0.60f), x(0.50f), y(0.88f))
                    close()
                }
                drawPath(p, tint)
            }
            LvIcon.DOWNLOAD -> {
                // 下箭头入托盘（描边式）：旧实心圆镂空箭头
                // 小尺寸下箭杆+横线糊成感叹号，TV 真机已证
                val sw = w * 0.10f
                drawLine(tint, Offset(x(0.5f), y(0.10f)), Offset(x(0.5f), y(0.56f)), sw, StrokeCap.Round)
                drawLine(tint, Offset(x(0.30f), y(0.38f)), Offset(x(0.5f), y(0.58f)), sw, StrokeCap.Round)
                drawLine(tint, Offset(x(0.70f), y(0.38f)), Offset(x(0.5f), y(0.58f)), sw, StrokeCap.Round)
                val tray = Path().apply {
                    moveTo(x(0.14f), y(0.62f)); lineTo(x(0.14f), y(0.84f))
                    quadraticTo(x(0.14f), y(0.90f), x(0.20f), y(0.90f))
                    lineTo(x(0.80f), y(0.90f))
                    quadraticTo(x(0.86f), y(0.90f), x(0.86f), y(0.84f))
                    lineTo(x(0.86f), y(0.62f))
                }
                drawPath(tray, tint, style = Stroke(width = sw, cap = StrokeCap.Round))
            }
            LvIcon.PERSON -> {
                drawCircle(tint, radius = x(0.40f), center = Offset(x(0.5f), y(0.5f)))
                drawCircle(cutout, radius = x(0.16f), center = Offset(x(0.5f), y(0.40f)))
                drawArc(cutout, 180f, 180f, true,
                    topLeft = Offset(x(0.22f), y(0.52f)),
                    size = Size(x(0.56f), y(0.56f)))
            }
            LvIcon.SEARCH -> {
                drawCircle(tint, radius = x(0.30f), center = Offset(x(0.42f), y(0.42f)),
                    style = Stroke(width = w * 0.10f))
                drawLine(tint, Offset(x(0.64f), y(0.64f)), Offset(x(0.88f), y(0.88f)), w * 0.11f, StrokeCap.Round)
            }
            LvIcon.GRID -> {
                // 展开四格，不在 draw 里分配 list/Pair
                drawRoundRect(tint, Offset(x(0.10f), y(0.10f)),
                    Size(x(0.36f), y(0.36f)), CornerRadius(x(0.08f), y(0.08f)))
                drawRoundRect(tint, Offset(x(0.54f), y(0.10f)),
                    Size(x(0.36f), y(0.36f)), CornerRadius(x(0.08f), y(0.08f)))
                drawRoundRect(tint, Offset(x(0.10f), y(0.54f)),
                    Size(x(0.36f), y(0.36f)), CornerRadius(x(0.08f), y(0.08f)))
                drawRoundRect(tint, Offset(x(0.54f), y(0.54f)),
                    Size(x(0.36f), y(0.36f)), CornerRadius(x(0.08f), y(0.08f)))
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
            LvIcon.RANKING -> {
                // 496 榜单纯图标：三柱高低（chart.bar）
                drawRect(tint, Offset(x(0.10f), y(0.55f)), Size(x(0.20f), y(0.35f)))
                drawRect(tint, Offset(x(0.40f), y(0.28f)), Size(x(0.20f), y(0.62f)))
                drawRect(tint, Offset(x(0.70f), y(0.42f)), Size(x(0.20f), y(0.48f)))
            }
            LvIcon.SOURCE -> {
                // 496 站源纯图标：三层叠片（square.stack）
                val p = Path().apply {
                    moveTo(x(0.50f), y(0.08f)); lineTo(x(0.92f), y(0.32f))
                    lineTo(x(0.50f), y(0.56f)); lineTo(x(0.08f), y(0.32f)); close()
                }
                drawPath(p, tint)
                drawLine(tint, Offset(x(0.12f), y(0.58f)), Offset(x(0.50f), y(0.78f)), stroke.width, StrokeCap.Round)
                drawLine(tint, Offset(x(0.50f), y(0.78f)), Offset(x(0.88f), y(0.58f)), stroke.width, StrokeCap.Round)
                drawLine(tint, Offset(x(0.12f), y(0.74f)), Offset(x(0.50f), y(0.94f)), stroke.width, StrokeCap.Round)
                drawLine(tint, Offset(x(0.50f), y(0.94f)), Offset(x(0.88f), y(0.74f)), stroke.width, StrokeCap.Round)
            }
            LvIcon.GEAR -> {
                // TV 设置齿轮：八齿+外环+中心孔
                for (i in 0 until 8) {
                    val a = i * Math.PI / 4
                    drawLine(tint,
                        Offset(x(0.5f + 0.30f * kotlin.math.cos(a).toFloat()), y(0.5f + 0.30f * kotlin.math.sin(a).toFloat())),
                        Offset(x(0.5f + 0.44f * kotlin.math.cos(a).toFloat()), y(0.5f + 0.44f * kotlin.math.sin(a).toFloat())),
                        w * 0.13f, StrokeCap.Round)
                }
                drawCircle(tint, radius = x(0.30f), center = Offset(x(0.5f), y(0.5f)), style = Stroke(width = w * 0.13f))
                drawCircle(tint, radius = x(0.10f), center = Offset(x(0.5f), y(0.5f)))
            }
            LvIcon.ARROW_UP -> {
                drawLine(tint, Offset(x(0.50f), y(0.88f)), Offset(x(0.50f), y(0.16f)), stroke.width, StrokeCap.Round)
                drawLine(tint, Offset(x(0.50f), y(0.12f)), Offset(x(0.22f), y(0.42f)), stroke.width, StrokeCap.Round)
                drawLine(tint, Offset(x(0.50f), y(0.12f)), Offset(x(0.78f), y(0.42f)), stroke.width, StrokeCap.Round)
            }
        }
    }
}

/** 五角星单位坐标（预计算，draw 时不再跑三角函数）：外径 .46/内径 .19、圆心 (.5,.52)。 */
private val STAR_POINTS = floatArrayOf(
    0.5f, 0.06f, 0.6117f, 0.3663f, 0.9375f, 0.3779f, 0.6807f, 0.5787f,
    0.7704f, 0.8921f, 0.5f, 0.71f, 0.2296f, 0.8921f, 0.3193f, 0.5787f,
    0.0625f, 0.3779f, 0.3883f, 0.3663f,
)
