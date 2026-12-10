package com.lvguo.video.ui

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

/** TV 判定结果经 CompositionLocal 传给各屏（侧边栏/列数/overscan 共用一份）。 */
val LocalIsTv = compositionLocalOf { false }

/** 平板判定（界面模式 pad 或 auto 且最小宽 ≥600dp）；列数/布局密度用。 */
val LocalIsPad = compositionLocalOf { false }

/** UiModeManager 电视模式或声明 leanback 特性即视为 TV（phone/tv 同一份代码）。 */
fun Context.isTvDevice(): Boolean {
    val uiMode = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
    if (uiMode?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) return true
    return packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
}

@Composable
fun rememberIsTv(): Boolean {
    val context = LocalContext.current
    return remember(context) { context.isTvDevice() }
}

/**
 * 界面模式（9.3/11.2，对齐 iOS AppearanceStore.displayModes：
 * auto 自动识别设备 / television 电视 / phone 手机 / pad 平板）。
 * 手动档直接覆盖自动判定；auto 时 TV 看设备、平板看最小宽。
 * 返回 (isTv, isPad)，两者互斥。
 */
fun resolveDisplayMode(
    displayMode: String,
    autoIsTv: Boolean,
    smallestScreenWidthDp: Int,
): Pair<Boolean, Boolean> = when (displayMode) {
    "television" -> true to false
    "phone" -> false to false
    "pad" -> false to true
    else -> if (autoIsTv) {
        true to false
    } else {
        false to (smallestScreenWidthDp >= 600)
    }
}

/** 当前界面模式解析结果（MainActivity 注入 LocalIsTv/LocalIsPad 前调用）。 */
@Composable
fun rememberDisplayMode(displayMode: String): Pair<Boolean, Boolean> {
    val autoIsTv = rememberIsTv()
    val smallestWidth = LocalConfiguration.current.smallestScreenWidthDp
    return remember(displayMode, autoIsTv, smallestWidth) {
        resolveDisplayMode(displayMode, autoIsTv, smallestWidth)
    }
}

/** 网格列数：TV 6 列，平板 5 列，手机 3 列。 */
@Composable
fun gridColumns(): Int = when {
    LocalIsTv.current -> 6
    LocalIsPad.current -> 5
    else -> 3
}

/**
 * 遥控焦点高亮（11.4）：获焦时主色边框 + 轻微放大，失焦还原。
 * 须放在 clickable 之前，靠 hasFocus 感知子级 clickable 的焦点；
 * 手机触摸不产生焦点，表现与原来一致。白色主题档 primary 为
 * 中性色时边框仍可见（MainActivity 白色档已给中性 primary）。
 */
// 用 composed 而非 @Composable：调用点含 forEach 等非组合 lambda，@Composable 扩展在那里未解析。
fun Modifier.tvFocusHighlight(shape: Shape = RoundedCornerShape(12.dp)): Modifier = composed {
    var focused by remember { mutableStateOf(false) }
    val primary = MaterialTheme.colorScheme.primary
    this
        .onFocusChanged { focused = it.hasFocus }
        .border(
            width = if (focused) 3.dp else 0.dp,
            color = if (focused) primary else Color.Transparent,
            shape = shape,
        )
        .scale(if (focused) 1.05f else 1f)
}

/**
 * TV 初始焦点（11.4）：进屏时把遥控焦点落到主操作上，免得
 * 用户先按方向键「找」焦点。仅 TV 模式请求，手机不抢触摸焦点；
 * [key] 变化（如切季/换条目）时重新请求一次。
 */
fun Modifier.tvInitialFocus(key: Any? = Unit): Modifier = composed {
    val isTv = LocalIsTv.current
    val requester = remember { FocusRequester() }
    LaunchedEffect(isTv, key) {
        if (isTv) runCatching { requester.requestFocus() }
    }
    this.focusRequester(requester)
}
