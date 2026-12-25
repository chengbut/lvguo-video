/* Copyright Kyant0/AndroidLiquidGlass (Backdrop 2.0.2) | SPDX-License-Identifier: Apache-2.0
 * 498 复制上游源码进工程（Maven 版以 Kotlin 2.5/Compose 1.13 编译，
 * 与本仓 Kotlin 2.1/Compose 1.7 元数据不兼容，故源码适配：
 * expect/actual 合并为 Android 实现、去掉 shapes 依赖与新版 API）。
 * 许可证全文见同目录 LICENSE-Apache-2.0.txt。 */
package com.kyant.backdrop.shadow

import androidx.annotation.FloatRange
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp

@Immutable
data class Shadow(
    val radius: Dp = 24f.dp,
    val offset: DpOffset = DpOffset(0f.dp, radius / 6f),
    val color: Color = Color.Black.copy(alpha = 0.1f),
    @param:FloatRange(from = 0.0, to = 1.0) val alpha: Float = 1f,
    val blendMode: BlendMode = DrawScope.DefaultBlendMode
) {

    companion object {

        @Stable
        val Default: Shadow = Shadow()
    }
}
