package com.lvguo.video.ui

import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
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
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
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
 * TV 界面层重制地基（官方 Compose for TV ImmersiveList 口径）：
 * 焦点海报做全屏沉浸背景。卡片获焦只上报封面 URL（写一个
 * State，不重组网格）；背景层 350ms 防抖后才取图，长按连移
 * 不逐格解码；单张图交叉淡入 450ms，图到位才换层（不露
 * 占位灰面）；降采样 1/12 放大即毛玻璃，不跑逐帧模糊滤镜。
 * 播放/源/同步底座不动，本文件只管界面层。
 */
object TvImmersiveBackdrop {
    var focusedCoverUrl by mutableStateOf("")
        private set

    fun report(url: String) {
        if (url.isNotBlank() && url != focusedCoverUrl) {
            focusedCoverUrl = url
        }
    }
}

@Composable
fun TvImmersiveBackground(enabled: Boolean, dark: Boolean) {
    val reported = TvImmersiveBackdrop.focusedCoverUrl
    var current by remember { mutableStateOf<Bitmap?>(null) }
    var previous by remember { mutableStateOf<Bitmap?>(null) }
    var currentUrl by remember { mutableStateOf("") }
    val fade = remember { Animatable(1f) }
    LaunchedEffect(reported, enabled) {
        if (!enabled || reported.isBlank() ||
            reported == currentUrl
        ) {
            return@LaunchedEffect
        }
        // 防抖：10114 焦点停稳 600ms 才取图（旧350连移中途
        // 停顿即触发全屏双层淡入抢 GPU），长按连移零解码
        delay(600)
        val loaded = CoverLoader.load(reported, 384) ?: return@LaunchedEffect
        val blurred = withContext(Dispatchers.Default) {
            runCatching {
                Bitmap.createScaledBitmap(
                    loaded,
                    (loaded.width / 12).coerceAtLeast(1),
                    (loaded.height / 12).coerceAtLeast(1),
                    true,
                )
            }.getOrNull() ?: loaded
        }
        previous = current
        current = blurred
        currentUrl = reported
        fade.snapTo(0f)
        fade.animateTo(1f, tween(220, easing = FastOutSlowInEasing))
        previous = null
    }
    val layerAlpha by animateFloatAsState(
        targetValue = if (enabled && current != null) 1f else 0f,
        animationSpec = tween(300, easing = FastOutSlowInEasing),
        label = "tvImmersiveAlpha",
    )
    if (layerAlpha <= 0.01f) return
    Box(
        Modifier.fillMaxSize().graphicsLayer { alpha = layerAlpha },
    ) {
        previous?.let { bmp ->
            Image(
                bmp.asImageBitmap(), null, Modifier.fillMaxSize(),
                contentScale = ContentScale.Crop,
            )
        }
        current?.let { bmp ->
            Image(
                bmp.asImageBitmap(), null,
                Modifier.fillMaxSize().graphicsLayer {
                    alpha = fade.value
                },
                contentScale = ContentScale.Crop,
            )
        }
        // 压暗/压亮衬底保文字可读：深色压黑蓝、浅色压白，
        // 底部再加深一档托住网格标题
        Box(
            Modifier.fillMaxSize().background(
                Brush.verticalGradient(
                    if (dark) {
                        listOf(
                            Color(0xFF0B0F16).copy(alpha = 0.62f),
                            Color(0xFF0B0F16).copy(alpha = 0.78f),
                        )
                    } else {
                        listOf(
                            Color.White.copy(alpha = 0.72f),
                            Color.White.copy(alpha = 0.86f),
                        )
                    },
                ),
            ),
        )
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
