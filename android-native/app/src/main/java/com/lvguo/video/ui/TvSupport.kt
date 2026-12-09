package com.lvguo.video.ui

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

/** TV 判定结果经 CompositionLocal 传给各屏（侧边栏/列数/overscan 共用一份）。 */
val LocalIsTv = compositionLocalOf { false }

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

/** 网格列数：TV 6 列，手机 3 列。 */
@Composable
fun gridColumns(): Int = if (LocalIsTv.current) 6 else 3

/**
 * 遥控焦点高亮：获焦时主色边框 + 轻微放大，失焦还原。
 * 须放在 clickable 之前，靠 hasFocus 感知子级 clickable 的焦点；
 * 手机触摸不产生焦点，表现与原来一致。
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
