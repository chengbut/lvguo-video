package com.lvguo.video.ui

import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lvguo.video.data.DiaryStore
import java.io.File
import java.io.FileOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume

/**
 * TV 沉浸背景 + CatTV 第一段左下标题区（学版式不抄代码）：
 * 焦点卡只上报剧目（写 State，不重组网格）；背景停稳 900ms
 * 才取 384 档封面放大直达换图，无双层交叉淡入、无 alpha
 * 动画，遥控连移零解码。封面不模糊，左/下暗角渐变托文字
 * （浅色主题反向压白）。横图/logo/多评分不假造：源给什么
 * 显什么，评分/年份/类型/简介有才显。
 */
object TvImmersiveBackdrop {
    var focusedCoverUrl by mutableStateOf("")
        private set
    var focusedDrama by mutableStateOf<UiDrama?>(null)
        private set

    fun report(drama: UiDrama) {
        if (drama.coverUrl.isNotBlank() &&
            drama.coverUrl != focusedCoverUrl
        ) {
            focusedCoverUrl = drama.coverUrl
        }
        if (focusedDrama?.id != drama.id) {
            focusedDrama = drama
        }
    }

    fun report(url: String) {
        // 历史/收藏等页只报封面：清剧目，首页 hero 回退
        // 当前分类首条并由种子 effect 重报背景，不串页
        focusedDrama = null
        if (url.isNotBlank() && url != focusedCoverUrl) {
            focusedCoverUrl = url
        }
    }
}

@Composable
fun TvImmersiveBackground(enabled: Boolean, dark: Boolean) {
    val reported = TvImmersiveBackdrop.focusedCoverUrl
    var current by remember { mutableStateOf<Bitmap?>(null) }
    var currentUrl by remember { mutableStateOf("") }
    LaunchedEffect(reported, enabled) {
        if (!enabled || reported.isBlank() ||
            reported == currentUrl
        ) {
            return@LaunchedEffect
        }
        // 防抖 900ms：连移/切页中途停顿不换大图抢 GPU，
        // 停稳才取 384 档低清图（全屏放大+暗角足够）
        delay(900)
        val loaded = CoverLoader.load(reported, 384)
            ?: return@LaunchedEffect
        // 直达换图无淡入：全屏 alpha 混合是低端电视
        // 焦点移动同帧掉帧大头，背景已压暗角差异小
        current = loaded
        currentUrl = reported
    }
    if (!enabled || current == null) return
    Box(Modifier.fillMaxSize()) {
        current?.let { bmp ->
            Image(
                bmp.asImageBitmap(), null, Modifier.fillMaxSize(),
                contentScale = ContentScale.Crop,
            )
        }
        // 暗角渐变：左压深托标题简介、下压深托胶囊横卡，
        // 右上留画面；浅色主题压白保深字可读
        val shade = if (dark) Color(0xFF05070B) else Color.White
        Box(
            Modifier.fillMaxSize().background(
                Brush.horizontalGradient(
                    0f to shade.copy(alpha = if (dark) 0.82f else 0.88f),
                    0.55f to shade.copy(alpha = if (dark) 0.38f else 0.45f),
                    1f to shade.copy(alpha = if (dark) 0.08f else 0.12f),
                ),
            ),
        )
        Box(
            Modifier.fillMaxSize().background(
                Brush.verticalGradient(
                    0f to shade.copy(alpha = if (dark) 0.28f else 0.30f),
                    0.45f to Color.Transparent,
                    1f to shade.copy(alpha = if (dark) 0.88f else 0.92f),
                ),
            ),
        )
    }
}

/**
 * CatTV 左下标题区：读焦点剧目（独立作用域，移焦只重组
 * 本块不重组横卡行）；焦点剧不在当前分类/继续观看里
 * （切分类/冷启动）回退当前分类首条。compactHeight 为
 * 可用高度档：矮屏先收简介、再收元信息，标题常显不压行。
 */
@Composable
fun TvCatTvHero(
    items: List<UiDrama>,
    continueDramas: List<UiDrama>,
    availableHeightDp: Float,
) {
    val focused = TvImmersiveBackdrop.focusedDrama
    val drama = focused?.takeIf { f ->
        items.any { it.id == f.id } ||
            continueDramas.any { it.id == f.id }
    } ?: items.firstOrNull() ?: return
    val onSurface = MaterialTheme.colorScheme.onSurface
    val onVariant = MaterialTheme.colorScheme.onSurfaceVariant
    Column(
        Modifier.widthIn(max = 580.dp)
            .padding(start = 8.dp, end = 24.dp, bottom = 10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(
            drama.title.ifBlank { "短剧" },
            fontSize = if (availableHeightDp < 120f) 32.sp else 42.sp,
            lineHeight = if (availableHeightDp < 120f) 38.sp else 48.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
            color = onSurface,
        )
        if (availableHeightDp >= 70f) {
            // 元信息只显源给的：年份/集数/类型标签，
            // 不合成「全N集」、不编类型
            val meta = listOf(
                drama.year,
                if (drama.totalEpisodes > 0) {
                    "共${drama.totalEpisodes}集"
                } else {
                    ""
                },
                drama.tags.filter { it.isNotBlank() }
                    .take(2).joinToString(" / "),
            ).filter { it.isNotBlank() }.joinToString(" · ")
            if (meta.isNotBlank() || drama.score.isNotBlank()) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (drama.score.isNotBlank()) {
                        // 单评分胶囊：源给的评分原样显，
                        // 不标来源品牌、不假造多评分
                        Text(
                            "评分 ${drama.score}",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.background,
                            modifier = Modifier
                                .background(onSurface, RoundedCornerShape(50))
                                .padding(horizontal = 12.dp, vertical = 4.dp),
                        )
                    }
                    if (meta.isNotBlank()) {
                        Text(
                            meta, fontSize = 16.sp, maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            color = onVariant,
                        )
                    }
                }
            }
        }
        if (availableHeightDp >= 140f && drama.desc.isNotBlank()) {
            Text(
                drama.desc, fontSize = 16.sp, lineHeight = 23.sp,
                maxLines = 2, overflow = TextOverflow.Ellipsis,
                color = onVariant,
            )
        }
    }
}

/**
 * TV 界面自测（诊断页）：自动移动焦点走 3x3 网格并逐格
 * 核对落点，再自动截图存缓存并验非空白，结果写日记自动
 * 上报。老板问为什么不能自己测试——这就是自己测：焦点
 * 移动、落点、高亮所在格、截图内容都由程序核对，不靠人眼。
 */
@Composable
fun TvSelfTestCard() {
    val context = LocalContext.current
    val view = LocalView.current
    val focusManager = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    var focusedIndex by remember { mutableIntStateOf(-1) }
    var running by remember { mutableStateOf(false) }
    var result by remember { mutableStateOf("") }
    var shot by remember { mutableStateOf<Bitmap?>(null) }
    val firstRequester = remember { FocusRequester() }

    fun runSelfTest() {
        if (running) return
        running = true
        result = "自测中…"
        scope.launch {
            val lines = mutableListOf<String>()
            var pass = 0
            var total = 0
            runCatching { firstRequester.requestFocus() }
            delay(400)
            // 期望落点按 3x3 网格几何算：右右下左下右上上
            val steps = listOf(
                FocusDirection.Right to 1,
                FocusDirection.Right to 2,
                FocusDirection.Down to 5,
                FocusDirection.Left to 4,
                FocusDirection.Down to 7,
                FocusDirection.Right to 8,
                FocusDirection.Up to 5,
                FocusDirection.Up to 2,
                FocusDirection.Left to 1,
                FocusDirection.Left to 0,
            )
            total++
            if (focusedIndex == 0) {
                pass++
                lines += "初始焦点落第1格 ✓"
            } else {
                lines += "初始焦点落第${focusedIndex + 1}格 ✗（期望第1格）"
            }
            for ((dir, expect) in steps) {
                val moved = runCatching {
                    focusManager.moveFocus(dir)
                }.getOrDefault(false)
                delay(320)
                total++
                if (moved && focusedIndex == expect) {
                    pass++
                    lines += "移$dir 落第${expect + 1}格 ✓"
                } else {
                    lines += "移$dir 落第${focusedIndex + 1}格 ✗" +
                        "（期望第${expect + 1}格）"
                }
            }
            // 自动截图：PixelCopy 抓窗口真像素（API26+），
            // 失败回退 view.draw；存缓存并抽样验非空白
            delay(200)
            val bmp = captureWindowBitmap(view)
            total++
            if (bmp != null) {
                shot = bmp
                val file = File(context.cacheDir, "tv-selftest.png")
                val saved = withContext(Dispatchers.IO) {
                    runCatching {
                        FileOutputStream(file).use { out ->
                            bmp.compress(
                                Bitmap.CompressFormat.PNG, 100, out,
                            )
                        }
                        file.length()
                    }.getOrDefault(0L)
                }
                val colors = HashSet<Int>()
                var x = 0
                while (x < bmp.width) {
                    var y = 0
                    while (y < bmp.height) {
                        colors += bmp.getPixel(x, y)
                        y += (bmp.height / 16).coerceAtLeast(1)
                    }
                    x += (bmp.width / 16).coerceAtLeast(1)
                }
                if (saved > 0 && colors.size > 8) {
                    pass++
                    lines += "截图 ${bmp.width}x${bmp.height}" +
                        " 存${saved / 1024}KB 抽样${colors.size}色非空白 ✓"
                } else {
                    lines += "截图存${saved}B 抽样${colors.size}色 ✗"
                }
            } else {
                lines += "截图失败 ✗"
            }
            val summary = "TV界面自测 $pass/$total 通过"
            result = summary + "\n" + lines.joinToString("\n")
            DiaryStore.add(summary + "：" + lines.joinToString("；"))
            running = false
        }
    }

    Column(Modifier.fillMaxWidth().padding(16.dp)) {
        Text(
            "界面自测（焦点+截图）",
            fontWeight = FontWeight.Bold, fontSize = 15.sp,
        )
        Text(
            "自动走焦点网格核对落点，再自动截图验非空白，" +
                "结果写日记上报。",
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(10.dp))
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (row in 0 until 3) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (col in 0 until 3) {
                        val index = row * 3 + col
                        Box(
                            Modifier.size(64.dp)
                                .then(
                                    if (index == 0) {
                                        Modifier.focusRequester(
                                            firstRequester,
                                        )
                                    } else {
                                        Modifier
                                    },
                                )
                                .tvFocusHighlight(
                                    RoundedCornerShape(12.dp),
                                )
                                .onFocusChanged {
                                    if (it.hasFocus) {
                                        focusedIndex = index
                                    }
                                }
                                .clip(RoundedCornerShape(12.dp))
                                .background(
                                    MaterialTheme.colorScheme
                                        .surfaceVariant,
                                )
                                .border(
                                    1.dp,
                                    MaterialTheme.colorScheme
                                        .onSurfaceVariant
                                        .copy(alpha = 0.3f),
                                    RoundedCornerShape(12.dp),
                                )
                                .clickable { },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                "${index + 1}", fontSize = 16.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(
                onClick = { runSelfTest() },
                enabled = !running,
                modifier = Modifier.tvFocusHighlight(
                    RoundedCornerShape(50),
                ),
            ) { Text(if (running) "自测中…" else "开始自测") }
            Spacer(Modifier.width(12.dp))
            Text(
                if (focusedIndex >= 0) {
                    "当前焦点第${focusedIndex + 1}格"
                } else {
                    "焦点未进网格"
                },
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        shot?.let { bmp ->
            Spacer(Modifier.height(8.dp))
            Image(
                bmp.asImageBitmap(), "自测截图",
                Modifier.fillMaxWidth().height(180.dp)
                    .clip(RoundedCornerShape(12.dp)),
                contentScale = ContentScale.Crop,
            )
        }
        if (result.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            Text(result, fontSize = 12.sp, lineHeight = 17.sp)
        }
    }
}

private suspend fun captureWindowBitmap(
    view: android.view.View,
): Bitmap? {
    if (view.width <= 0 || view.height <= 0) return null
    val bmp = Bitmap.createBitmap(
        view.width, view.height, Bitmap.Config.ARGB_8888,
    )
    if (Build.VERSION.SDK_INT >= 26) {
        val window = (view.context as? android.app.Activity)?.window
        if (window != null) {
            val ok = suspendCancellableCoroutine { cont ->
                PixelCopy.request(
                    window, bmp,
                    { copyResult ->
                        if (cont.isActive) {
                            cont.resume(
                                copyResult == PixelCopy.SUCCESS,
                            )
                        }
                    },
                    Handler(Looper.getMainLooper()),
                )
            }
            if (ok) return bmp
        }
    }
    return runCatching {
        val canvas = android.graphics.Canvas(bmp)
        view.draw(canvas)
        bmp
    }.getOrNull()
}
