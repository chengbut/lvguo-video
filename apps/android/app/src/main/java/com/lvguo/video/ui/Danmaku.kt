package com.lvguo.video.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.produceState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import com.lvguo.video.module.DanmakuItem
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

/**
 * 弹幕偏好（对齐 iOS DanmakuPreferencesStore / Flutter
 * PlaybackPreferences 的 danmaku 一组：字段、默认值、范围一致，
 * 落盘键名同 danmakuScale/danmakuColor/...）。
 */
data class DanmakuPrefs(
    val scale: Float = 1f,                 // 0.6..2.0
    val colorValue: Int = 0xFFFFFFFF.toInt(),
    val opacity: Float = 1f,               // 0.1..1.0
    val bold: Boolean = true,
    val stroke: Float = 0f,                // 0..6
    val shadow: Float = 3f,                // 0..12
    val coverage: String = "half",         // quarter/half/full
    val speed: Float = 1f,                 // 0.5..2.0
    val merge: String = "ten",             // off/ten/twenty/thirty
    val words: List<String> = emptyList(),
) {
    val coverageFraction: Float
        get() = when (coverage) {
            "quarter" -> 0.25f
            "full" -> 1f
            else -> 0.5f
        }
    val mergeSeconds: Int
        get() = when (merge) {
            "off" -> 0
            "twenty" -> 20
            "thirty" -> 30
            else -> 10
        }
}

val DANMAKU_COLORS = listOf(
    0xFFFFFFFF.toInt(), 0xFFFFE066.toInt(), 0xFF66E0FF.toInt(),
    0xFFFF8FB8.toInt(), 0xFF8CF08C.toInt(),
)
val DANMAKU_COLOR_LABELS = listOf("白色", "黄色", "青色", "粉色", "绿色")

private val DANMAKU_PUNCTUATION =
    "，。！？、：；·「」『』（）《》“”‘’.,!?:;-_/()[]{}".toSet()

/** 屏蔽词归一化（对齐 iOS normalizedDanmakuText）：全角转半角、转小写、去空白标点。 */
fun normalizedDanmakuText(text: String): String {
    val builder = StringBuilder()
    for (ch in text) {
        var code = ch.code
        if (code in 0xFF01..0xFF5E) code -= 0xFEE0
        val converted = code.toChar()
        if (converted.isWhitespace()) continue
        if (converted in DANMAKU_PUNCTUATION) continue
        builder.append(converted.lowercaseChar())
    }
    return builder.toString()
}

/**
 * 屏蔽词过滤 + 时间窗内同文合并计数（对齐 iOS
 * DanmakuController.process / Flutter _mergeItems）。
 */
fun processDanmaku(
    source: List<DanmakuItem>, words: List<String>, mergeSeconds: Int,
): List<DanmakuItem> {
    val blocked = words.map { normalizedDanmakuText(it) }.filter { it.isNotEmpty() }
    val kept = source.filter { item ->
        if (blocked.isEmpty()) {
            true
        } else {
            val text = normalizedDanmakuText(item.text)
            blocked.none { text.contains(it) }
        }
    }.sortedBy { it.timeMs }
    val window = mergeSeconds * 1000L
    if (window <= 0) return kept
    val merged = ArrayList<DanmakuItem>()
    val slots = HashMap<String, Int>()
    for (item in kept) {
        val slot = slots[item.text]
        if (slot != null && item.timeMs - merged[slot].timeMs <= window) {
            merged[slot] = merged[slot].copy(count = merged[slot].count + 1)
        } else {
            slots[item.text] = merged.size
            merged.add(item.copy(count = 1))
        }
    }
    return merged
}

/**
 * 弹幕滚动渲染层（对齐 iOS DanmakuOverlay）：条目在 timeMs
 * 出生、从右向左划过（9 秒/速度划过全屏），轨道数由覆盖
 * 区域决定；不拦截触摸。positionMsProvider 每次帧读播放器
 * 当前位置，暂停时画面冻结在当前时刻。
 *
 * 263 治理：轨道分配（全集 O(n×轨道)）走 Dispatchers.Default
 * 不在主线程算，算完前不画（封面/画面先行）；maxOnScreen
 * 同屏上限与 frameIntervalMs 降频给首页推荐流用（流内
 * 滑动帧预算紧），播放页默认不限/不降频口径不变。
 * 解析/合并在数据层 IO 线程（AppState.loadDanmaku），
 * 这里只渲染已处理条目。
 */
@Composable
fun DanmakuOverlay(
    items: List<DanmakuItem>,
    prefs: DanmakuPrefs,
    positionMsProvider: () -> Long,
    modifier: Modifier = Modifier,
    maxOnScreen: Int = Int.MAX_VALUE,
    frameIntervalMs: Long = 0L,
) {
    // 帧时钟只写状态、只在 Canvas 绘制相位读：旧版 nowMs 在
    // 组合相位读，每帧整层重组+最多 80 个 Text 重新排版。
    // 现在每帧只重绘 Canvas，文字排版结果按内容缓存复用。
    // 空表不起帧循环；降频时按帧时间节流；位置没变不写
    // 状态（暂停冻结不空转重绘）
    val nowMsState = remember { mutableLongStateOf(0L) }
    LaunchedEffect(items, frameIntervalMs) {
        if (items.isEmpty()) return@LaunchedEffect
        var lastFrameMs = 0L
        while (true) {
            val frameMs = withFrameMillis { it }
            if (frameIntervalMs > 0 &&
                frameMs - lastFrameMs < frameIntervalMs
            ) {
                continue
            }
            lastFrameMs = frameMs
            val pos = positionMsProvider()
            if (pos != nowMsState.longValue) {
                nowMsState.longValue = pos
            }
        }
    }
    if (items.isEmpty()) return
    BoxWithConstraints(modifier.fillMaxSize()) {
        val density = LocalDensity.current
        val widthPx = with(density) { maxWidth.toPx() }
        val heightPx = with(density) { maxHeight.toPx() }
        val fontSize = 16f * prefs.scale
        val laneHeightPx = with(density) { (fontSize + 10f).sp.toPx() }
        val laneCount = maxOf(
            1, (heightPx * prefs.coverageFraction / laneHeightPx).toInt(),
        )
        val travelSec = 9.0 / prefs.speed
        // 全集轨道分配缓存（对齐 iOS computeLanes）：只取决于
        // 条目集/轨道数/宽度/字号/速度，算一次复用。263：
        // 上万条时主线程同步算会吃滑动帧，改后台线程算、
        // 算完前 lanes 空表不画任何一条（不闪错位弹幕）
        val lanes by produceState(
            initialValue = emptyList<Int>(),
            items, laneCount, widthPx, prefs.scale, prefs.speed,
            density.density, density.fontScale,
        ) {
            value = withContext(Dispatchers.Default) {
                computeDanmakuLanes(
                    items, laneCount, widthPx, prefs.scale,
                    travelSec, density.density * density.fontScale,
                )
            }
        }
        val textMeasurer = rememberTextMeasurer()
        // 排版缓存：同文（含合并计数）只排一次；样式变化整表失效
        val layoutCache = remember(
            items, prefs.scale, prefs.bold, prefs.colorValue,
            prefs.opacity, prefs.stroke, prefs.shadow,
        ) { HashMap<String, TextLayoutResult>() }
        val strokeCache = remember(
            items, prefs.scale, prefs.bold, prefs.opacity, prefs.stroke,
        ) { HashMap<String, TextLayoutResult>() }
        val fillStyle = remember(prefs) {
            TextStyle(
                color = Color(prefs.colorValue).copy(alpha = prefs.opacity),
                fontSize = fontSize.sp,
                fontWeight = if (prefs.bold) {
                    FontWeight.Bold
                } else {
                    FontWeight.Normal
                },
                shadow = if (prefs.shadow > 0f) {
                    Shadow(
                        color = Color.Black.copy(alpha = 0.55f),
                        offset = Offset(1f, 1f),
                        blurRadius = prefs.shadow / 2,
                    )
                } else {
                    null
                },
            )
        }
        val strokeStyle = remember(prefs) {
            if (prefs.stroke > 0f) {
                TextStyle(
                    color = Color.Black.copy(alpha = prefs.opacity),
                    fontSize = fontSize.sp,
                    fontWeight = if (prefs.bold) {
                        FontWeight.Bold
                    } else {
                        FontWeight.Normal
                    },
                    drawStyle = Stroke(width = prefs.stroke),
                )
            } else {
                null
            }
        }
        Canvas(Modifier.fillMaxSize()) {
            val nowMs = nowMsState.longValue
            val windowStart = nowMs - (travelSec * 1000).toLong()
            // 二分定位可见窗口
            var low = 0
            var high = items.size
            while (low < high) {
                val mid = (low + high) / 2
                if (items[mid].timeMs < windowStart) low = mid + 1 else high = mid
            }
            var shown = 0
            for (index in low until items.size) {
                val item = items[index]
                if (item.timeMs > nowMs) break
                // 355: 轨道满时放不下的条目 lane=-1 直接不画，
                // 不再哈希硬塞重叠；上限随轨道数走
                if (lanes.getOrElse(index) { -1 } < 0) continue
                // 同屏上限：轨道物理上限与调用方上限取小
                // （推荐流 40 条封顶，滑动不被弹幕排版拖）
                if (shown >= minOf(laneCount * 20, maxOnScreen)) break
                shown++
                val text = item.displayText
                if (layoutCache.size > 400) layoutCache.clear()
                val layout = layoutCache.getOrPut(text) {
                    textMeasurer.measure(
                        text, fillStyle, maxLines = 1, softWrap = false,
                    )
                }
                val textWidthPx = layout.size.width.toFloat()
                val ageSec = (nowMs - item.timeMs) / 1000.0
                val progress = ageSec / travelSec
                // 与旧版同轨迹：中心点从右外侧划到左外侧
                val centerX = widthPx + textWidthPx / 2 -
                    progress * (widthPx + textWidthPx)
                val lane = lanes.getOrElse(index) { 0 }
                    .coerceIn(0, laneCount - 1)
                val topLeft = Offset(
                    (centerX - textWidthPx / 2).toFloat(),
                    laneHeightPx * lane +
                        (laneHeightPx - layout.size.height) / 2f,
                )
                if (strokeStyle != null) {
                    if (strokeCache.size > 400) strokeCache.clear()
                    val strokeLayout = strokeCache.getOrPut(text) {
                        textMeasurer.measure(
                            text, strokeStyle,
                            maxLines = 1, softWrap = false,
                        )
                    }
                    drawText(strokeLayout, topLeft = topLeft)
                }
                drawText(layout, topLeft = topLeft)
            }
        }
    }
}

private fun computeDanmakuLanes(
    items: List<DanmakuItem>, laneCount: Int,
    widthPx: Float, scale: Float, travelSec: Double,
    densityScale: Float = 1f,
): List<Int> {
    // 355 防追尾：固定时长划过 => 文本越长速度越快，短在前
    // 长在后必追尾。准入间隔须同时满足两端：前车尾巴进屏、
    // 且前车尾巴出屏时后车头还没进屏。轨道满返回 -1 不绘制
    // （超密必然丢弃一部分，这是物理容量，所有弹幕实现同理），
    // 绝不哈希硬塞。
    val lastBirth = LongArray(laneCount) { Long.MIN_VALUE }
    val lastWidth = FloatArray(laneCount)
    val lanes = ArrayList<Int>(items.size)
    for (item in items) {
        val textWidth = (item.displayText.length * 16f * scale * 0.98f + 8f) * densityScale
        var lane = -1
        for (candidate in 0 until laneCount) {
            if (lastBirth[candidate] == Long.MIN_VALUE) { lane = candidate; break }
            val deltaSec = (item.timeMs - lastBirth[candidate]) / 1000.0
            val need = travelSec * maxOf(
                lastWidth[candidate] / (widthPx + lastWidth[candidate]),
                textWidth / (widthPx + textWidth),
            ) + 0.4
            if (deltaSec >= need) { lane = candidate; break }
        }
        if (lane >= 0) {
            lastBirth[lane] = item.timeMs
            lastWidth[lane] = textWidth
        }
        lanes.add(lane)
    }
    return lanes
}

/**
 * 弹幕设置表单（对齐 iOS DanmakuSettingsForm）：外观（字号/
 * 颜色/透明度/加粗/描边/阴影）、滚动速度、合并重复、
 * 显示区域、屏蔽词。
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DanmakuSettingsForm(
    prefs: DanmakuPrefs,
    onChange: (DanmakuPrefs) -> Unit,
) {
    var showWords by remember { mutableStateOf(false) }
    Column(
        Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
            .then(
                if (LocalIsTv.current) {
                    Modifier
                } else {
                    // 386 弹幕表单整块液态玻璃
                    Modifier.glassSurface(
                        RoundedCornerShape(18.dp),
                        elevation = 2.dp, dense = true,
                    )
                },
            )
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        DanmakuSection("外观")
        DanmakuSliderRow(
            "字号", "相对默认字号的比例",
            prefs.scale, 0.6f..2.0f, 13,
            { "${(it * 100).roundToInt()}%" },
        ) { onChange(prefs.copy(scale = it)) }
        FlowRow(
            Modifier.fillMaxWidth().padding(vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            DANMAKU_COLORS.forEachIndexed { index, value ->
                val selected = prefs.colorValue == value
                Row(
                    Modifier.heightIn(min = 44.dp)
                        .then(
                            if (LocalIsTv.current) {
                                Modifier.clip(RoundedCornerShape(50))
                                    .background(
                                        MaterialTheme.colorScheme.surface,
                                    )
                            } else {
                                Modifier.glassSurface(
                                    RoundedCornerShape(50),
                                    elevation = 1.dp, dense = true,
                                )
                            },
                        )
                        .border(
                            if (selected) 1.5.dp else 0.dp,
                            if (selected) MaterialTheme.colorScheme.primary
                            else Color.Transparent,
                            RoundedCornerShape(50),
                        )
                        .semantics {
                            role = Role.Button
                            this.selected = selected
                        }
                        .clickable { onChange(prefs.copy(colorValue = value)) }
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier.size(14.dp).clip(CircleShape)
                            .background(Color(value))
                            .border(0.5.dp, Color.Gray.copy(alpha = 0.4f), CircleShape),
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(DANMAKU_COLOR_LABELS[index], fontSize = 14.sp)
                }
            }
        }
        DanmakuSliderRow(
            "透明度", "调低后弹幕更透，不挡画面",
            prefs.opacity, 0.1f..1.0f, 17,
            { "${(it * 100).roundToInt()}%" },
        ) { onChange(prefs.copy(opacity = it)) }
        Row(
            Modifier.fillMaxWidth().padding(vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text("加粗", fontSize = 16.sp)
                Text(
                    "加粗的字在亮背景上更清楚", fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (LocalIsTv.current) {
                Switch(prefs.bold, { onChange(prefs.copy(bold = it)) })
            } else {
                GlassSwitch(
                    prefs.bold, { onChange(prefs.copy(bold = it)) },
                    modifier = Modifier.size(52.dp, 32.dp),
                    style = lvGlassStyle(),
                )
            }
        }
        DanmakuSliderRow(
            "描边", if (prefs.stroke == 0f) "关闭" else "描边越粗字越突出",
            prefs.stroke, 0f..6f, 11,
            { if (it == 0f) "关闭" else "%.1f".format(it) },
        ) { onChange(prefs.copy(stroke = it)) }
        DanmakuSliderRow(
            "阴影", if (prefs.shadow == 0f) "关闭" else "阴影越浓字越清晰",
            prefs.shadow, 0f..12f, 11,
            { if (it == 0f) "关闭" else "%.1f".format(it) },
        ) { onChange(prefs.copy(shadow = it)) }
        DanmakuSection("滚动")
        DanmakuSliderRow(
            "滚动速度", "弹幕划过屏幕的快慢",
            prefs.speed, 0.5f..2.0f, 14,
            { "%.1fx".format(it) },
        ) { onChange(prefs.copy(speed = it)) }
        DanmakuSection("合并重复")
        Text(
            if (prefs.mergeSeconds == 0) {
                "关闭时每条弹幕单独滚动。"
            } else {
                "时间相近、文字完全相同的弹幕并成一条，后面标上出现的次数。"
            },
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        DanmakuChipRow(
            listOf("off" to "关闭", "ten" to "10 秒", "twenty" to "20 秒", "thirty" to "30 秒"),
            prefs.merge,
        ) { onChange(prefs.copy(merge = it)) }
        DanmakuSection("显示区域")
        DanmakuChipRow(
            listOf(
                "quarter" to "顶部四分之一",
                "half" to "顶部一半",
                "full" to "全部",
            ),
            prefs.coverage,
        ) { onChange(prefs.copy(coverage = it)) }
        DanmakuSection("屏蔽词")
        Text(
            if (prefs.words.isEmpty()) {
                "没有屏蔽词，含屏蔽词的弹幕会直接不显示。"
            } else {
                "已屏蔽 ${prefs.words.size} 个词：" + prefs.words.joinToString("、")
            },
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        TextButton(
            onClick = { showWords = true },
            modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50)),
        ) { Text("管理屏蔽词") }
    }
    if (showWords) {
        DanmakuWordsDialog(
            initial = prefs.words,
            onDismiss = { showWords = false },
            onSave = { words ->
                onChange(prefs.copy(words = words))
                showWords = false
            },
        )
    }
}

@Composable
private fun DanmakuSection(text: String) {
    Text(
        text, fontWeight = FontWeight.Bold, fontSize = 14.sp,
        modifier = Modifier.padding(top = 14.dp, bottom = 4.dp),
    )
}

@Composable
private fun DanmakuSliderRow(
    title: String, subtitle: String,
    value: Float, range: ClosedFloatingPointRange<Float>, steps: Int,
    label: (Float) -> String,
    onChange: (Float) -> Unit,
) {
    Column(Modifier.padding(vertical = 2.dp)) {
        Row(Modifier.fillMaxWidth()) {
            Text(title, fontSize = 16.sp, modifier = Modifier.weight(1f))
            Text(
                label(value), fontSize = 14.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Text(
            subtitle, fontSize = 12.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (!LocalIsTv.current) {
            // 493 Kyant玻璃滑杆(soft):拖动实时预览
            GlassSlider(
                value = value, onValueChange = onChange,
                valueRange = range, steps = steps,
                modifier = Modifier.fillMaxWidth().height(40.dp),
                style = lvGlassStyle(),
            )
        } else Slider(
            value = value, onValueChange = onChange,
            valueRange = range, steps = steps,
            colors = SliderDefaults.colors(
                thumbColor = MaterialTheme.colorScheme.onSurface,
                activeTrackColor = MaterialTheme.colorScheme.onSurface,
                inactiveTrackColor = MaterialTheme.colorScheme
                    .onSurface.copy(alpha = 0.18f),
            ),
            // TV 获焦高亮：左右键调值、上下键移焦
            modifier = Modifier.tvFocusHighlight(RoundedCornerShape(12.dp)),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DanmakuChipRow(
    options: List<Pair<String, String>>,
    selection: String,
    onSelect: (String) -> Unit,
) {
    FlowRow(
        Modifier.fillMaxWidth().padding(vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        options.forEach { (value, label) ->
            val selected = selection == value
            Text(
                label, fontSize = 14.sp,
                modifier = Modifier.heightIn(min = 44.dp)
                    .then(
                        if (LocalIsTv.current) {
                            Modifier.clip(RoundedCornerShape(50))
                                .background(
                                    MaterialTheme.colorScheme.surface,
                                )
                        } else {
                            Modifier.glassSurface(
                                RoundedCornerShape(50),
                                elevation = 1.dp, dense = true,
                            )
                        },
                    )
                    .border(
                        if (selected) 1.5.dp else 0.dp,
                        if (selected) MaterialTheme.colorScheme.primary
                        else Color.Transparent,
                        RoundedCornerShape(50),
                    )
                    .semantics {
                        role = Role.Button
                        this.selected = selected
                    }
                    .tvFocusHighlight(RoundedCornerShape(50))
                    .clickable { onSelect(value) }
                    .padding(horizontal = 14.dp, vertical = 10.dp),
            )
        }
    }
}

/** 屏蔽词管理（对齐 iOS DanmakuWordsEditor）：单词 ≤40 字、总数 ≤60、归一化去重。 */
@Composable
private fun DanmakuWordsDialog(
    initial: List<String>,
    onDismiss: () -> Unit,
    onSave: (List<String>) -> Unit,
) {
    var draft by remember { mutableStateOf(initial) }
    var input by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    GlassAlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("弹幕屏蔽词") },
        text = {
            Column {
                if (LocalIsTv.current) {
                    Text(
                        "屏蔽词请在手机上添加，电视上可查看与删除。",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                    )
                    Spacer(Modifier.height(8.dp))
                }
                if (!LocalIsTv.current) Row(
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    OutlinedTextField(
                        input, { input = it }, Modifier.weight(1f),
                        placeholder = { Text("输入要屏蔽的词") },
                        singleLine = true,
                        shape = RoundedCornerShape(18.dp),
                        colors = glassFieldColors(),
                    )
                    Spacer(Modifier.width(8.dp))
                    TextButton(
                        enabled = input.isNotBlank(),
                        onClick = {
                            val word = input.trim()
                            val key = normalizedDanmakuText(word)
                            error = when {
                                word.length > 40 -> "单个屏蔽词最多 40 个字"
                                key.isEmpty() -> "只有标点或空格的词无法匹配弹幕"
                                draft.any { normalizedDanmakuText(it) == key } ->
                                    "这个词已经在列表里了"
                                draft.size >= 60 -> "最多只能添加 60 个屏蔽词"
                                else -> null
                            }
                            if (error == null) {
                                draft = draft + word
                                input = ""
                            }
                        },
                    ) { Text("添加") }
                }
                error?.let {
                    Text(
                        it, fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.padding(top = 6.dp),
                    )
                }
                Spacer(Modifier.height(10.dp))
                if (draft.isEmpty()) {
                    Text(
                        "还没有屏蔽词", fontSize = 14.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    Column(
                        Modifier.heightIn(max = 320.dp)
                            .verticalScroll(rememberScrollState()),
                    ) {
                    draft.forEach { word ->
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(word, Modifier.weight(1f), fontSize = 15.sp)
                            TextButton(
                                onClick = {
                                    draft = draft.filter { it != word }
                                },
                                modifier = Modifier
                                    .tvFocusHighlight(
                                        RoundedCornerShape(50),
                                    ),
                            ) { Text("删除") }
                        }
                    }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(draft) }) { Text("保存") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("取消") }
        },
    )
}
