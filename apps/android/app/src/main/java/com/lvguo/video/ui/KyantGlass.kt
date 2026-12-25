package com.lvguo.video.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.fastCoerceIn
import androidx.compose.ui.util.fastRoundToInt
import androidx.compose.ui.util.lerp
import com.kyant.backdrop.Backdrop
import com.kyant.backdrop.backdrops.emptyBackdrop
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberBackdrop
import com.kyant.backdrop.backdrops.rememberCombinedBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.kyant.backdrop.catalog.utils.DampedDragAnimation
import com.kyant.backdrop.catalog.utils.InteractiveHighlight
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.isRuntimeShaderSupported
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.lens
import com.kyant.backdrop.effects.vibrancy
import com.kyant.backdrop.highlight.Highlight
import com.kyant.backdrop.shadow.InnerShadow
import com.kyant.backdrop.shadow.Shadow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * 498 Kyant0/AndroidLiquidGlass（Backdrop 2.0.2，Apache-2.0）组件层：
 * 上游只给折射引擎不给高层组件，底栏/按钮/滑杆/开关照上游 catalog
 * 示例（LiquidBottomTabs/LiquidButton/LiquidSlider/LiquidToggle）适配
 * 本仓尺寸与 iOS 口径。旧玻璃组件全删，调用点统一走这里。
 * backdrop 为空时（播放器/弹窗无可靠背景取样）走单层玻璃面降级，
 * 不叠第二层底（496 单层定规保留）。
 */
/** 502: Android12(API31)无RuntimeShader,Kyant折射链闪退降级静态玻璃 */
private val kyantEnabled: Boolean get() = isRuntimeShaderSupported()

enum class LvReflection { CRYSTAL, SOFT, SUBTLE }

data class LvGlassStyle(
    val reflection: LvReflection = LvReflection.SOFT,
    val onDark: Boolean = false,
    val radiusDp: Float? = null,
    val material: Float? = null,
    val neutralAccent: Boolean = false,
    val dark: Boolean = false,
    val reducedMotion: Boolean = false,
)

private fun LvGlassStyle.shape(): Shape =
    if (radiusDp != null) RoundedCornerShape(radiusDp.dp)
    else RoundedCornerShape(50)

private fun LvGlassStyle.containerColor(): Color = when {
    onDark -> Color(0xFF121212).copy(alpha = 0.40f)
    dark -> Color(0xFF121212).copy(alpha = 0.40f)
    else -> Color(0xFFFAFAFA).copy(alpha = 0.40f)
}

private fun LvGlassStyle.lensHeight(): Float = when (reflection) {
    LvReflection.CRYSTAL -> 16f
    LvReflection.SOFT -> 12f
    LvReflection.SUBTLE -> 8f
}

/** 玻璃表面（弹窗/气泡）：有 backdrop 真折射，无则单层玻璃面。 */
@Composable
fun GlassSurface(
    modifier: Modifier = Modifier,
    style: LvGlassStyle = LvGlassStyle(),
    backdrop: Backdrop? = null,
    content: @Composable () -> Unit,
) {
    val shape = style.shape()
    val m = if (kyantEnabled && backdrop != null && !LocalIsTv.current) {
        modifier.drawBackdrop(
            backdrop = backdrop,
            shape = { shape },
            effects = {
                vibrancy()
                blur(8f.dp.toPx())
                lens(style.lensHeight().dp.toPx(), 24f.dp.toPx())
            },
            onDrawSurface = { drawRect(style.containerColor()) },
        )
    } else {
        modifier.glassSurface(
            shape, elevation = 6.dp, specular = true,
            solid = style.material != null && style.material >= 1f,
            reflection = style.reflection, onDark = style.onDark,
        )
    }
    Box(m, contentAlignment = Alignment.Center) { content() }
}

/** 玻璃按钮（搜索圆钮/收起圆钮/播放器锁钮）：Kyant LiquidButton 口径。 */
@Composable
fun GlassButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    style: LvGlassStyle = LvGlassStyle(),
    backdrop: Backdrop? = null,
    surfaceColor: Color = Color.Unspecified,
    content: @Composable () -> Unit,
) {
    val shape = style.shape()
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        targetValue = if (pressed && !style.reducedMotion) 1.06f else 1f,
        animationSpec = if (style.reducedMotion) tween(0)
        else spring(dampingRatio = 0.55f, stiffness = 300f),
        label = "kyantButtonPress",
    )
    val face = when {
        surfaceColor != Color.Unspecified -> surfaceColor
        style.onDark -> Color(0xFF121212).copy(alpha = 0.40f)
        else -> style.containerColor()
    }
    val m = if (kyantEnabled && backdrop != null && !LocalIsTv.current) {
        modifier.drawBackdrop(
            backdrop = backdrop,
            shape = { shape },
            effects = {
                vibrancy()
                blur(2f.dp.toPx())
                lens(12f.dp.toPx(), 24f.dp.toPx())
            },
            layerBlock = {
                scaleX = pressScale
                scaleY = pressScale
            },
            onDrawSurface = { drawRect(face) },
        )
    } else {
        modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }.glassSurface(
            shape, elevation = 4.dp, specular = true,
            reflection = style.reflection, onDark = style.onDark,
        ).then(
            if (surfaceColor != Color.Unspecified) {
                Modifier.background(surfaceColor, shape)
            } else Modifier,
        )
    }
    Box(
        m.clickable(
            interactionSource = interaction,
            indication = null,
            role = Role.Button,
            onClick = onClick,
        ),
        contentAlignment = Alignment.Center,
    ) { content() }
}

/**
 * 玻璃滑杆（Kyant LiquidSlider）：拇指透镜拖动跟手（DampedDragAnimation
 * 阻尼弹簧+速度形变），deferred 时拖动只 onPreview、松手才提交。
 */
@Composable
fun GlassSlider(
    value: Float,
    onValueChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
    valueRange: ClosedFloatingPointRange<Float> = 0f..1f,
    steps: Int = 0,
    deferred: Boolean = false,
    onPreview: ((Float) -> Unit)? = null,
    onCancel: (() -> Unit)? = null,
    style: LvGlassStyle = LvGlassStyle(),
    backdrop: Backdrop? = null,
) {
    val dark = style.onDark || glassDark()
    val accent = if (style.onDark) Color.White
    else MaterialTheme.colorScheme.onSurface
    val trackColor = if (dark) Color(0xFF787880).copy(alpha = 0.36f)
    else Color(0xFF787878).copy(alpha = 0.20f)
    val trackBackdrop = rememberLayerBackdrop()
    val animationScope = rememberCoroutineScope()
    val isLtr = LocalLayoutDirection.current == LayoutDirection.Ltr
    var didDrag by remember { mutableStateOf(false) }
    val onValueChangeState = rememberUpdatedState(onValueChange)
    val onPreviewState = rememberUpdatedState(onPreview)
    val onCancelState = rememberUpdatedState(onCancel)
    val deferredState = rememberUpdatedState(deferred)
    fun snap(v: Float): Float {
        val c = v.coerceIn(valueRange)
        if (steps <= 0) return c
        val stepSize = (valueRange.endInclusive - valueRange.start) / (steps + 1)
        if (stepSize <= 0f) return c
        val n = ((c - valueRange.start) / stepSize).roundToInt()
        return (valueRange.start + n * stepSize).coerceIn(valueRange)
    }
    BoxWithConstraints(
        modifier,
        contentAlignment = Alignment.CenterStart,
    ) {
        val trackWidth = constraints.maxWidth.coerceAtLeast(1)
        val drag = remember(animationScope) {
            DampedDragAnimation(
                animationScope = animationScope,
                initialValue = value.coerceIn(valueRange),
                valueRange = valueRange,
                visibilityThreshold = (valueRange.endInclusive -
                    valueRange.start) / 1000f,
                initialScale = 1f,
                pressedScale = 1.5f,
                onDragStarted = {},
                onDragStopped = {
                    if (didDrag) {
                        onValueChangeState.value(snap(targetValue))
                    } else if (deferredState.value) {
                        onCancelState.value?.invoke()
                    }
                    didDrag = false
                },
                onDrag = { _, dragAmount ->
                    if (!didDrag) didDrag = dragAmount.x != 0f
                    val delta = (valueRange.endInclusive -
                        valueRange.start) * (dragAmount.x / trackWidth)
                    val next = snap(
                        if (isLtr) targetValue + delta
                        else targetValue - delta,
                    )
                    updateValue(next)
                    if (deferredState.value) {
                        onPreviewState.value?.invoke(next)
                    } else onValueChangeState.value(next)
                },
            )
        }
        LaunchedEffect(drag) {
            snapshotFlow { value }.collectLatest { v ->
                if (!didDrag && drag.targetValue != v) {
                    drag.updateValue(v.coerceIn(valueRange))
                }
            }
        }
        Box(Modifier.layerBackdrop(trackBackdrop).fillMaxWidth()) {
            Box(
                Modifier.clip(RoundedCornerShape(50))
                    .background(trackColor)
                    .pointerInput(animationScope) {
                        detectTapGestures { position ->
                            val delta = (valueRange.endInclusive -
                                valueRange.start) *
                                (position.x / trackWidth)
                            val target = snap(
                                if (isLtr) valueRange.start + delta
                                else valueRange.endInclusive - delta,
                            )
                            drag.animateToValue(target)
                            onValueChange(target)
                        }
                    }
                    .height(6.dp).fillMaxWidth(),
            )
            Box(
                Modifier.clip(RoundedCornerShape(50))
                    .background(accent)
                    .height(6.dp)
                    .layout { measurable, constraints ->
                        val placeable = measurable.measure(constraints)
                        val w = (constraints.maxWidth *
                            drag.progress).fastRoundToInt()
                        layout(w, placeable.height) { placeable.place(0, 0) }
                    },
            )
        }
        Box(
            Modifier.graphicsLayer {
                translationX = (-size.width / 2f +
                    trackWidth * drag.progress)
                    .fastCoerceIn(
                        -size.width / 4f,
                        trackWidth - size.width * 3f / 4f,
                    ) * if (isLtr) 1f else -1f
            }.then(drag.modifier)
                .then(if (!kyantEnabled) Modifier.background(Color.White, RoundedCornerShape(50)) else Modifier.drawBackdrop(
                    backdrop = rememberCombinedBackdrop(
                        backdrop ?: emptyBackdrop(),
                        rememberBackdrop(trackBackdrop) { drawBackdrop ->
                            val progress = drag.pressProgress
                            scale(
                                lerp(2f / 3f, 1f, progress),
                                lerp(0f, 1f, progress),
                            ) { drawBackdrop() }
                        },
                    ),
                    shape = { RoundedCornerShape(50) },
                    effects = {
                        val progress = drag.pressProgress
                        blur(8f.dp.toPx() * (1f - progress))
                        lens(
                            10f.dp.toPx() * progress,
                            14f.dp.toPx() * progress,
                            chromaticAberration = true,
                        )
                    },
                    highlight = {
                        val progress = drag.pressProgress
                        Highlight.Ambient.copy(
                            width = Highlight.Ambient.width / 1.5f,
                            blurRadius = Highlight.Ambient.blurRadius / 1.5f,
                            alpha = progress,
                        )
                    },
                    shadow = {
                        Shadow(
                            radius = 4.dp,
                            color = Color.Black.copy(alpha = 0.05f),
                        )
                    },
                    innerShadow = {
                        val progress = drag.pressProgress
                        InnerShadow(radius = 4.dp * progress, alpha = progress)
                    },
                    layerBlock = {
                        scaleX = drag.scaleX
                        scaleY = drag.scaleY
                        val velocity = drag.velocity / 10f
                        scaleX /= 1f - (velocity * 0.75f)
                            .fastCoerceIn(-0.2f, 0.2f)
                        scaleY *= 1f - (velocity * 0.25f)
                            .fastCoerceIn(-0.2f, 0.2f)
                    },
                    onDrawSurface = {
                        drawRect(
                            Color.White.copy(alpha = 1f - drag.pressProgress),
                        )
                    },
                ))
                .size(40.dp, 24.dp),
        )
    }
}

/** 玻璃开关（Kyant LiquidToggle）：拇指透镜可拖可点，iOS 绿轨。 */
@Composable
fun GlassSwitch(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    style: LvGlassStyle = LvGlassStyle(),
) {
    val dark = style.onDark || glassDark()
    val accent = if (dark) Color(0xFF30D158) else Color(0xFF34C759)
    val trackColor = if (dark) Color(0xFF787880).copy(alpha = 0.36f)
    else Color(0xFF787878).copy(alpha = 0.20f)
    val density = LocalDensity.current
    val isLtr = LocalLayoutDirection.current == LayoutDirection.Ltr
    // 轨 52x32、拇指 28x28、行程 20（调用点 size(52,32)）
    val dragWidth = with(density) { 20f.dp.toPx() }
    val animationScope = rememberCoroutineScope()
    var didDrag by remember { mutableStateOf(false) }
    var fraction by remember {
        mutableStateOf(if (checked) 1f else 0f)
    }
    val checkedState = rememberUpdatedState(checked)
    val onCheckedChangeState = rememberUpdatedState(onCheckedChange)
    val drag = remember(animationScope) {
        DampedDragAnimation(
            animationScope = animationScope,
            initialValue = fraction,
            valueRange = 0f..1f,
            visibilityThreshold = 0.001f,
            initialScale = 1f,
            pressedScale = 1.5f,
            onDragStarted = {},
            onDragStopped = {
                if (didDrag) {
                    fraction = if (targetValue >= 0.5f) 1f else 0f
                    onCheckedChangeState.value(fraction == 1f)
                    didDrag = false
                } else {
                    fraction = if (checkedState.value) 0f else 1f
                    onCheckedChangeState.value(fraction == 1f)
                }
            },
            onDrag = { _, dragAmount ->
                if (!didDrag) didDrag = dragAmount.x != 0f
                val delta = dragAmount.x / dragWidth
                fraction = if (isLtr) {
                    (fraction + delta).fastCoerceIn(0f, 1f)
                } else {
                    (fraction - delta).fastCoerceIn(0f, 1f)
                }
            },
        )
    }
    LaunchedEffect(drag) {
        snapshotFlow { fraction }.collectLatest { drag.updateValue(it) }
    }
    LaunchedEffect(checked) {
        val target = if (checked) 1f else 0f
        if (target != fraction && !didDrag) {
            fraction = target
            drag.animateToValue(target)
        }
    }
    val trackBackdrop = rememberLayerBackdrop()
    Box(modifier, contentAlignment = Alignment.CenterStart) {
        Box(
            Modifier.layerBackdrop(trackBackdrop)
                .clip(RoundedCornerShape(50))
                .background(
                    androidx.compose.ui.graphics.lerp(
                        trackColor, accent, drag.value,
                    ),
                )
                .size(52.dp, 32.dp),
        )
        Box(
            Modifier.graphicsLayer {
                val padding = 2f.dp.toPx()
                translationX = if (isLtr) {
                    lerp(padding, padding + dragWidth, drag.value)
                } else {
                    lerp(-padding, -(padding + dragWidth), drag.value)
                }
            }.semantics { role = Role.Switch }
                .then(drag.modifier)
                .then(if (!kyantEnabled) Modifier.background(Color.White, RoundedCornerShape(50)) else Modifier.drawBackdrop(
                    backdrop = rememberCombinedBackdrop(
                        emptyBackdrop(),
                        rememberBackdrop(trackBackdrop) { drawBackdrop ->
                            val progress = drag.pressProgress
                            scale(
                                lerp(2f / 3f, 0.75f, progress),
                                lerp(0f, 0.75f, progress),
                            ) { drawBackdrop() }
                        },
                    ),
                    shape = { RoundedCornerShape(50) },
                    effects = {
                        val progress = drag.pressProgress
                        blur(8f.dp.toPx() * (1f - progress))
                        lens(
                            5f.dp.toPx() * progress,
                            10f.dp.toPx() * progress,
                            chromaticAberration = true,
                        )
                    },
                    highlight = {
                        val progress = drag.pressProgress
                        Highlight.Ambient.copy(
                            width = Highlight.Ambient.width / 1.5f,
                            blurRadius = Highlight.Ambient.blurRadius / 1.5f,
                            alpha = progress,
                        )
                    },
                    shadow = {
                        Shadow(
                            radius = 4.dp,
                            color = Color.Black.copy(alpha = 0.05f),
                        )
                    },
                    innerShadow = {
                        val progress = drag.pressProgress
                        InnerShadow(radius = 4.dp * progress, alpha = progress)
                    },
                    layerBlock = {
                        scaleX = drag.scaleX
                        scaleY = drag.scaleY
                        val velocity = drag.velocity / 50f
                        scaleX /= 1f - (velocity * 0.75f)
                            .fastCoerceIn(-0.2f, 0.2f)
                        scaleY *= 1f - (velocity * 0.25f)
                            .fastCoerceIn(-0.2f, 0.2f)
                    },
                    onDrawSurface = {
                        drawRect(
                            Color.White.copy(alpha = 1f - drag.pressProgress),
                        )
                    },
                ))
                .size(28.dp, 28.dp),
        )
    }
}

/**
 * 底栏胶囊（Kyant LiquidBottomTabs 适配 iOS 尺寸）：
 * 高 56（与搜索正圆同高）、内透镜药丸高 48、选中药丸可拖跟手
 * （阻尼弹簧+速度形变+色散）、点按切页、标签基准缩放 0.92、
 * 选中 0.92*1.08、切换先弹 0.92*1.16 再回落（iOS 口径）、
 * 拖动中相邻钮随进度放大到 0.92*1.12、边界停住不绕圈。
 * content(index, scale) 由调用方画图标+9sp 标签并挂点按/语义。
 */
@Composable
fun KyantBottomTabs(
    selected: Int,
    onSelect: (Int) -> Unit,
    backdrop: Backdrop,
    tabsCount: Int,
    modifier: Modifier = Modifier,
    content: @Composable RowScope.(Int, Float) -> Unit,
) {
    val dark = glassDark()
    val containerColor = if (dark) {
        Color(0xFF121212).copy(alpha = 0.40f)
    } else {
        Color(0xFFFAFAFA).copy(alpha = 0.40f)
    }
    val accentColor = MaterialTheme.colorScheme.onSurface
    BoxWithConstraints(
        modifier.pointerInput(tabsCount, selected) {
            // 整条可点可横滑（iOS 底栏横滑切相邻页签）：点按落点定页，
            // 横滑药丸跟手、松手按最近页落定，边界停住不绕圈；
            // 15dp 内不取消点按（detectHorizontalDragGestures slop）
            detectTapGestures { offset ->
                val w = size.width.toFloat() / tabsCount
                val idx = (offset.x / w).toInt()
                    .coerceIn(0, tabsCount - 1)
                if (idx != selected) onSelect(idx)
            }
        },
        contentAlignment = Alignment.CenterStart,
    ) {
        val density = LocalDensity.current
        val tabWidth = with(density) {
            (constraints.maxWidth.toFloat() - 8f.dp.toPx()) / tabsCount
        }
        val isLtr = LocalLayoutDirection.current == LayoutDirection.Ltr
        val animationScope = rememberCoroutineScope()
        var currentIndex by remember { mutableStateOf(selected) }
        val bounce = remember { Animatable(1f) }
        val drag = remember(animationScope) {
            DampedDragAnimation(
                animationScope = animationScope,
                initialValue = selected.toFloat(),
                valueRange = 0f..(tabsCount - 1).toFloat(),
                visibilityThreshold = 0.001f,
                initialScale = 1f,
                pressedScale = 56f / 48f,
                onDragStarted = {},
                onDragStopped = {
                    val target = targetValue.fastRoundToInt()
                        .coerceIn(0, tabsCount - 1)
                    currentIndex = target
                    animateToValue(target.toFloat())
                },
                onDrag = { _, dragAmount ->
                    updateValue(
                        (targetValue + dragAmount.x / tabWidth *
                            if (isLtr) 1f else -1f)
                            .fastCoerceIn(0f, (tabsCount - 1).toFloat()),
                    )
                },
            )
        }
        LaunchedEffect(selected) {
            if (selected != currentIndex) {
                currentIndex = selected
                drag.animateToValue(selected.toFloat())
            }
        }
        LaunchedEffect(drag) {
            snapshotFlow { currentIndex }.drop(1).collectLatest { index ->
                onSelect(index)
                // iOS 切换回弹：先弹 1.16/1.08 再 spring 回落
                bounce.snapTo(1.16f / 1.08f)
                bounce.animateTo(
                    1f,
                    spring(dampingRatio = 0.55f, stiffness = 220f),
                )
            }
        }
        val interactiveHighlight = if (!kyantEnabled) null else remember(animationScope) {
            InteractiveHighlight(
                animationScope = animationScope,
                position = { size, _ ->
                    Offset(
                        if (isLtr) {
                            (drag.value + 0.5f) * tabWidth
                        } else {
                            size.width - (drag.value + 0.5f) * tabWidth
                        },
                        size.height / 2f,
                    )
                },
            )
        }
        val barDragModifier = Modifier.pointerInput(tabsCount) {
            var startValue = 0f
            var totalX = 0f
            detectHorizontalDragGestures(
                onDragStart = {
                    startValue = drag.value
                    totalX = 0f
                    drag.press()
                },
                onHorizontalDrag = { change, dragAmount ->
                    change.consume()
                    totalX += dragAmount
                    drag.updateValue(
                        (startValue + totalX / tabWidth *
                            if (isLtr) 1f else -1f)
                            .fastCoerceIn(
                                0f, (tabsCount - 1).toFloat(),
                            ),
                    )
                },
                onDragEnd = {
                    val target = drag.targetValue.fastRoundToInt()
                        .coerceIn(0, tabsCount - 1)
                    currentIndex = target
                    drag.animateToValue(target.toFloat())
                    drag.release()
                },
                onDragCancel = {
                    drag.animateToValue(currentIndex.toFloat())
                    drag.release()
                },
            )
        }
        fun tabScale(index: Int): Float {
            val dist = abs(drag.value - index).coerceAtMost(1f)
            val base = 0.92f * (1.08f - 0.08f * dist)
            val neighbor = if (index != currentIndex) {
                0.92f * 0.04f * (1f - dist) * drag.pressProgress
            } else 0f
            val b = if (index == currentIndex) bounce.value else 1f
            return (base + neighbor) * b
        }
        Row(
            (if (!kyantEnabled) Modifier.background(containerColor, RoundedCornerShape(50)) else Modifier.drawBackdrop(
                backdrop = backdrop,
                shape = { RoundedCornerShape(50) },
                effects = {
                    vibrancy()
                    blur(8f.dp.toPx())
                    lens(24f.dp.toPx(), 24f.dp.toPx())
                },
                layerBlock = {
                    val progress = drag.pressProgress
                    val scale = lerp(
                        1f, 1f + 16f.dp.toPx() / size.width, progress,
                    )
                    scaleX = scale
                    scaleY = scale
                },
                onDrawSurface = { drawRect(containerColor) },
            )).then(interactiveHighlight?.modifier ?: Modifier)
                .then(interactiveHighlight?.gestureModifier ?: Modifier)
                .then(barDragModifier)
                .height(56.dp).fillMaxWidth().padding(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            for (i in 0 until tabsCount) content(i, tabScale(i))
        }
        // 可拖透镜药丸
        Box(
            Modifier.padding(horizontal = 4.dp)
                .graphicsLayer {
                    translationX = if (isLtr) {
                        drag.value * tabWidth
                    } else {
                        size.width - (drag.value + 1f) * tabWidth
                    }
                }
                .then(if (!kyantEnabled) Modifier.background(if (dark) Color.White.copy(alpha=0.10f) else Color.Black.copy(alpha=0.10f), RoundedCornerShape(50)) else Modifier.drawBackdrop(
backdrop = backdrop,
                    shape = { RoundedCornerShape(50) },
                    effects = {
                        val progress = drag.pressProgress
                        lens(
                            10f.dp.toPx() * progress,
                            14f.dp.toPx() * progress,
                            chromaticAberration = true,
                        )
                    },
                    highlight = {
                        Highlight.Default.copy(alpha = drag.pressProgress)
                    },
                    shadow = { Shadow(alpha = drag.pressProgress) },
                    innerShadow = {
                        val progress = drag.pressProgress
                        InnerShadow(
                            radius = 8.dp * progress, alpha = progress,
                        )
                    },
                    layerBlock = {
                        scaleX = drag.scaleX
                        scaleY = drag.scaleY
                        val velocity = drag.velocity / 10f
                        scaleX /= 1f - (velocity * 0.75f)
                            .fastCoerceIn(-0.2f, 0.2f)
                        scaleY *= 1f - (velocity * 0.25f)
                            .fastCoerceIn(-0.2f, 0.2f)
                    },
                    onDrawSurface = {
                        val progress = drag.pressProgress
                        drawRect(
                            if (dark) Color.White.copy(alpha = 0.10f)
                            else Color.Black.copy(alpha = 0.10f),
                            alpha = 1f - progress,
                        )
                        drawRect(Color.Black.copy(alpha = 0.03f * progress))
                    },
                ))
                .height(48.dp)
                .fillMaxWidth(1f / tabsCount),
        )
    }
}
