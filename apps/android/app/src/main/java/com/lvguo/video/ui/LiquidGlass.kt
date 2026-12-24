/* Copyright (c) 2026 Qyin24 | SPDX-License-Identifier: MIT
 *
 * 液态玻璃参数/手感借自 Qyin24/qyin-liquid-glass v3.0.1
 * （assets/android，MIT，文件头版权声明保留如上）：
 * - Reflection 三档反光增益 CRYSTAL 1 / SOFT .55 / SUBTLE .29
 *   （GlassStyle.Reflection + GlassLens gain 口径）；
 * - 按压弹簧 GlassMotion.press Spring(28,.78)、底栏药丸
 *   position Spring(39,.86)、开关 position Spring(27,.82)、
 *   滑杆 position Spring(55,.92)：Compose spring 的 stiffness
 *   = k²、dampingRatio = z，与原 dimensionless spring 同式；
 * - Governor 帧预算降档（GlassStyle.Governor：慢帧计数降档、
 *   好帧累计升档、冷却/探针防抖）；
 * - 滑杆 deferred 延迟提交（GlassTrack.GlassSlider deferred/
 *   onPreview/onCommit：拖动只预览、松手才提交）。
 *
 * 本地适配（绿果定规，不照搬折射采样）：液态玻璃实心不破
 * （面 alpha 不降到很透明）、视频画面无可靠背景取样时退
 * 分层光影（顶柔光+细亮边+折射环静态绘制）不硬折射、
 * 不加逐卡图层，跟手帧率第一。TV 全程走原静态路径，
 * 本文件组件只在手机分支启用。
 */
package com.lvguo.video.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.progressSemantics
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt

/** 反光三档（qyin GlassStyle.Reflection）：增益乘到高光/折射环。 */
enum class LvGlassReflection(val gain: Float) {
    CRYSTAL(1f),
    SOFT(0.55f),
    SUBTLE(0.29f),
}

/** 光影档位（qyin GlassStyle.Quality 的 AUTO 落点）。 */
enum class LvGlassTier { HIGH, STANDARD, LIGHT }

/**
 * 帧预算 Governor（移植 qyin GlassStyle.Governor 计数逻辑）：
 * 帧耗时超预算 1.43 倍记慢帧，连慢降档；好帧累计够数升档；
 * 降档后探针期再慢则拉长重试间隔，防档位来回跳。只描述
 * 活跃帧，闲置间隔不算慢帧（>120ms 重置计数、>1.2s 回满档）。
 */
class LvGlassGovernor {
    var refreshRate: Float = 60f
    private var level = 0
    private var bad = 0
    private var good = 0
    private var cooldown = 0
    private var probe = 0
    private var retry = 0
    private var last = 0L

    fun tier(): LvGlassTier = when (level) {
        0 -> LvGlassTier.HIGH
        1 -> LvGlassTier.STANDARD
        else -> LvGlassTier.LIGHT
    }

    fun frame(nanos: Long) {
        val d = nanos - last
        if (d < 4_000_000L) return
        last = nanos
        if (d > 120_000_000L) {
            bad = 0; good = 0
            if (d >= 1_200_000_000L) {
                level = 0; cooldown = 0; probe = 0; retry = 0
            }
            return
        }
        sample(d / 1_000_000f)
    }

    fun sample(ms: Float) {
        val budget = 1000f / refreshRate.coerceIn(24f, 240f)
        val slow = ms > budget * 1.43f
        bad = if (slow) bad + 1 else maxOf(0, bad - 2)
        good = if (slow) 0 else good + 1
        if (probe > 0) probe--
        if (cooldown > 0) {
            cooldown--
            return
        }
        val step = when {
            bad >= 10 && level < 2 -> 1
            good >= 180 + retry && level > 0 -> -1
            else -> 0
        }
        if (step != 0) {
            retry = if (step > 0 && probe > 0) {
                minOf(2700, 720 + 2 * retry)
            } else {
                0
            }
            probe = if (step < 0) 120 else 0
            level += step
            bad = 0; good = 0
            cooldown = if (step < 0) 48 else 24
        }
    }
}

/**
 * 全局光影档：底栏绘制时喂帧时间（闲置不绘制不喂，不常驻
 * 帧回调耗电），档位变化才触发读档位的玻璃面重组。
 * HIGH 全光影 / STANDARD 去折射环+模糊降档 /
 * LIGHT 只留面+细边（面更实、少混合），跟手优先。
 */
object LvGlassQuality {
    private val governor = LvGlassGovernor()
    var tier by mutableStateOf(LvGlassTier.HIGH)
        private set

    fun onFrame(nanos: Long) {
        governor.frame(nanos)
        val next = governor.tier()
        if (next != tier) tier = next
    }
}

/** qyin press Spring(28,.78) -> Compose spring(k²=784, z=.78)。 */
val LvGlassPressSpring = spring<Float>(dampingRatio = 0.78f, stiffness = 784f)

/** qyin 底栏 position Spring(39,.86) -> stiffness 1521。 */
val LvGlassTabSpring = spring<Float>(dampingRatio = 0.86f, stiffness = 1521f)

/** qyin 开关 position Spring(27,.82) -> stiffness 729。 */
val LvGlassSwitchSpring = spring<Float>(dampingRatio = 0.82f, stiffness = 729f)

/** qyin 滑杆 position Spring(55,.92) -> stiffness 3025。 */
val LvGlassSliderSpring = spring<Float>(dampingRatio = 0.92f, stiffness = 3025f)

/**
 * 按压回弹（手机）：按下缩到 [pressedScale]、松手弹簧过冲
 * 回弹（damping .78 带 overshoot），只动 graphicsLayer。
 * TV/减动效不挂层（TV 有焦点放大，口径同 lvPressScale）。
 */
@Composable
fun Modifier.lvGlassPress(
    interaction: MutableInteractionSource,
    pressedScale: Float = 0.97f,
): Modifier {
    if (LocalIsTv.current) return this
    val pressed by interaction.collectIsPressedAsState()
    val scaleState = animateFloatAsState(
        targetValue = if (pressed) pressedScale else 1f,
        animationSpec = if (lvMotionDuration(LvMotion.SHORT) == 0) {
            spring(dampingRatio = 1f, stiffness = 100_000f)
        } else {
            LvGlassPressSpring
        },
        label = "lvGlassPress",
    )
    return this.graphicsLayer {
        scaleX = scaleState.value
        scaleY = scaleState.value
    }
}

/**
 * 玻璃开关（手机）：玻璃轨道+玻璃旋钮，点按切换、横拖跟手
 * 松手过半提交（qyin GlassSwitch 口径），旋钮位置走开关
 * 弹簧。TV 调用方保留 Material Switch（焦点/遥控口径不变）。
 */
@Composable
fun LvGlassSwitch(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val dark = glassDark()
    var dragFraction by remember { mutableFloatStateOf(-1f) }
    val settled by animateFloatAsState(
        targetValue = if (checked) 1f else 0f,
        animationSpec = if (lvMotionDuration(LvMotion.SHORT) == 0) {
            spring(dampingRatio = 1f, stiffness = 100_000f)
        } else {
            LvGlassSwitchSpring
        },
        label = "lvGlassSwitchPos",
    )
    val fraction = if (dragFraction >= 0f) dragFraction else settled
    val trackShape = RoundedCornerShape(50)
    Box(
        modifier
            .size(width = 52.dp, height = 32.dp)
            .semantics {
                role = Role.Switch
                stateDescription = if (checked) "开" else "关"
            }
            .clip(trackShape)
            .background(
                when {
                    !enabled -> MaterialTheme.colorScheme.onSurface
                        .copy(alpha = 0.08f)
                    checked -> MaterialTheme.colorScheme.primary
                        .copy(alpha = if (dark) 0.55f else 0.45f)
                    else -> MaterialTheme.colorScheme.onSurface
                        .copy(alpha = if (dark) 0.22f else 0.14f)
                },
                trackShape,
            )
            .drawWithCache {
                val sheen = Brush.verticalGradient(
                    listOf(
                        Color.White.copy(
                            alpha = 0.16f * LvGlassReflection.SOFT.gain + 0.06f,
                        ),
                        Color.Transparent,
                    ),
                    startY = 0f,
                    endY = size.height * 0.55f,
                )
                onDrawBehind { drawRect(sheen) }
            }
            .border(
                1.dp,
                if (dark) Color.White.copy(alpha = 0.28f)
                else Color.Black.copy(alpha = 0.10f),
                trackShape,
            )
            .pointerInput(enabled, checked) {
                if (!enabled) return@pointerInput
                detectHorizontalDragGestures(
                    onDragStart = {
                        dragFraction = if (checked) 1f else 0f
                    },
                    onHorizontalDrag = { change, dragAmount ->
                        change.consume()
                        val span = (size.width - 28.dp.toPx())
                            .coerceAtLeast(1f)
                        dragFraction = ((if (dragFraction >= 0f) {
                            dragFraction
                        } else {
                            if (checked) 1f else 0f
                        }) + dragAmount / span).coerceIn(0f, 1f)
                    },
                    onDragEnd = {
                        val next = dragFraction >= 0.5f
                        dragFraction = -1f
                        if (next != checked) onCheckedChange(next)
                    },
                    onDragCancel = { dragFraction = -1f },
                )
            }
            .clickable(enabled = enabled, role = Role.Switch) {
                onCheckedChange(!checked)
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        // 玻璃旋钮：实心白面+顶柔光+细边，拖动/切换弹簧跟手
        Box(
            Modifier
                .offset {
                    IntOffset(
                        (2.dp.toPx() + fraction * 20.dp.toPx()).roundToInt(),
                        0,
                    )
                }
                .size(width = 28.dp, height = 28.dp)
                .graphicsLayer {
                    val s = if (dragFraction >= 0f) 1.08f else 1f
                    scaleX = s; scaleY = s
                }
                .clip(RoundedCornerShape(50))
                .background(Color.White.copy(alpha = 0.96f), RoundedCornerShape(50))
                .drawWithCache {
                    val sheen = Brush.verticalGradient(
                        listOf(
                            Color.White.copy(alpha = 0.55f),
                            Color.Transparent,
                        ),
                        startY = 0f,
                        endY = size.height * 0.6f,
                    )
                    onDrawBehind {
                        drawRect(sheen)
                        drawRoundRect(
                            brush = Brush.verticalGradient(
                                listOf(
                                    Color.White.copy(alpha = 0.9f),
                                    Color.Black.copy(alpha = 0.12f),
                                ),
                                startY = 0f,
                                endY = size.height,
                            ),
                            topLeft = Offset(0.5f, 0.5f),
                            size = Size(size.width - 1f, size.height - 1f),
                            cornerRadius = CornerRadius(
                                size.height / 2f, size.height / 2f,
                            ),
                            style = Stroke(width = 1f),
                        )
                    }
                },
        )
    }
}

/**
 * 玻璃滑杆（手机）：玻璃轨道+已填段+玻璃拇指，拖动预览、
 * 松手提交。deferred=true 时拖动只走 onPreview（播放进度
 * 口径：预览时间、松手才 seek），false 时拖动实时
 * onValueChange（设置项实时预览），松手都走 onFinished。
 * TV 调用方保留 Material Slider（遥控步进口径不变）。
 */
@Composable
fun LvGlassSlider(
    value: Float,
    onValueChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
    valueRange: ClosedFloatingPointRange<Float> = 0f..1f,
    steps: Int = 0,
    enabled: Boolean = true,
    deferred: Boolean = false,
    onPreview: ((Float) -> Unit)? = null,
    onFinished: ((Float) -> Unit)? = null,
    // 播放器控件压在视频上：crystal 强高光+白轨；设置页 soft
    reflection: LvGlassReflection = LvGlassReflection.SOFT,
    onDark: Boolean = false,
) {
    val min = valueRange.start
    val max = valueRange.endInclusive
    val span = (max - min).coerceAtLeast(0.0001f)
    fun snap(v: Float): Float {
        val f = v.coerceIn(min, max)
        if (steps <= 0) return f
        val inc = span / (steps + 1)
        return (min + ((f - min) / inc).roundToInt() * inc)
            .coerceIn(min, max)
    }
    var dragValue by remember { mutableFloatStateOf(Float.NaN) }
    val shown = if (dragValue.isNaN()) value.coerceIn(min, max) else dragValue
    val fraction = ((shown - min) / span).coerceIn(0f, 1f)
    val thumbScale by animateFloatAsState(
        targetValue = if (dragValue.isNaN()) 1f else 1.18f,
        animationSpec = LvGlassPressSpring,
        label = "lvGlassSliderThumb",
    )
    val dark = onDark || glassDark()
    BoxWithConstraints(
        modifier
            .height(40.dp)
            .progressSemantics(shown, valueRange, steps)
            .pointerInput(enabled, min, max, steps, deferred) {
                if (!enabled) return@pointerInput
                detectTapGestures { offset ->
                    val pad = 14.dp.toPx()
                    val usable = (size.width - pad * 2).coerceAtLeast(1f)
                    val next = snap(
                        min + ((offset.x - pad) / usable)
                            .coerceIn(0f, 1f) * span,
                    )
                    onValueChange(next)
                    onFinished?.invoke(next)
                }
            }
            .pointerInput(enabled, min, max, steps, deferred) {
                if (!enabled) return@pointerInput
                detectHorizontalDragGestures(
                    onDragStart = { offset ->
                        val pad = 14.dp.toPx()
                        val usable = (size.width - pad * 2)
                            .coerceAtLeast(1f)
                        val next = snap(
                            min + ((offset.x - pad) / usable)
                                .coerceIn(0f, 1f) * span,
                        )
                        dragValue = next
                        onPreview?.invoke(next)
                        if (!deferred) onValueChange(next)
                    },
                    onHorizontalDrag = { change, _ ->
                        change.consume()
                        val pad = 14.dp.toPx()
                        val usable = (size.width - pad * 2)
                            .coerceAtLeast(1f)
                        val next = snap(
                            min + ((change.position.x - pad) / usable)
                                .coerceIn(0f, 1f) * span,
                        )
                        if (abs(next - dragValue) > 0f) {
                            dragValue = next
                            onPreview?.invoke(next)
                            if (!deferred) onValueChange(next)
                        }
                    },
                    onDragEnd = {
                        val next = dragValue
                        dragValue = Float.NaN
                        if (!next.isNaN()) {
                            if (deferred) onValueChange(next)
                            onFinished?.invoke(next)
                        }
                    },
                    onDragCancel = { dragValue = Float.NaN },
                )
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        val trackW = maxWidth - 28.dp
        // 玻璃轨道：半透实面+顶柔光（分层光影，不采样背景）
        Box(
            Modifier
                .offset(x = 14.dp)
                .width(trackW)
                .height(6.dp)
                .clip(RoundedCornerShape(50))
                .background(
                    if (dark) Color.White.copy(alpha = 0.22f)
                    else Color.Black.copy(alpha = 0.12f),
                    RoundedCornerShape(50),
                )
                .drawWithCache {
                    val sheen = Brush.verticalGradient(
                        listOf(
                            Color.White.copy(
                                alpha = 0.20f * reflection.gain + 0.04f,
                            ),
                            Color.Transparent,
                        ),
                        startY = 0f,
                        endY = size.height,
                    )
                    onDrawBehind { drawRect(sheen) }
                },
        )
        // 已填段
        Box(
            Modifier
                .offset(x = 14.dp)
                .width(trackW * fraction)
                .height(6.dp)
                .clip(RoundedCornerShape(50))
                .background(
                    if (onDark) Color.White
                    else MaterialTheme.colorScheme.primary
                        .copy(alpha = 0.85f),
                    RoundedCornerShape(50),
                ),
        )
        // 玻璃拇指：实心白+crystal/soft 高光环，拖动弹簧放大
        Box(
            Modifier
                .offset(x = trackW * fraction)
                .size(width = 28.dp, height = 20.dp)
                .graphicsLayer {
                    scaleX = thumbScale; scaleY = thumbScale
                }
                .clip(RoundedCornerShape(50))
                .background(Color.White.copy(alpha = 0.97f), RoundedCornerShape(50))
                .drawWithCache {
                    val sheen = Brush.verticalGradient(
                        listOf(
                            Color.White.copy(
                                alpha = 0.35f + 0.45f * reflection.gain,
                            ),
                            Color.Transparent,
                        ),
                        startY = 0f,
                        endY = size.height * 0.65f,
                    )
                    val ring = Brush.horizontalGradient(
                        listOf(
                            Color.Transparent,
                            Color.White.copy(alpha = 0.85f * reflection.gain),
                            Color.Transparent,
                        ),
                        startX = 0f,
                        endX = size.width,
                    )
                    onDrawBehind {
                        drawRect(sheen)
                        drawRoundRect(
                            brush = ring,
                            topLeft = Offset(1f, 1f),
                            size = Size(size.width - 2f, size.height - 2f),
                            cornerRadius = CornerRadius(
                                size.height / 2f, size.height / 2f,
                            ),
                            style = Stroke(width = 2f),
                        )
                    }
                }
                .border(
                    1.dp,
                    Color.Black.copy(alpha = 0.10f),
                    RoundedCornerShape(50),
                ),
        )
    }
}
