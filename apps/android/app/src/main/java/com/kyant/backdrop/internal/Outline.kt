/* Copyright Kyant0/AndroidLiquidGlass (Backdrop 2.0.2) | SPDX-License-Identifier: Apache-2.0
 * 498 复制上游源码进工程（Maven 版以 Kotlin 2.5/Compose 1.13 编译，
 * 与本仓 Kotlin 2.1/Compose 1.7 元数据不兼容，故源码适配：
 * expect/actual 合并为 Android 实现、去掉 shapes 依赖与新版 API）。
 * 许可证全文见同目录 LICENSE-Apache-2.0.txt。 */
package com.kyant.backdrop.internal

import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path

internal fun Canvas.clipOutline(outline: Outline, path: Path?) {
    when (outline) {
        is Outline.Rectangle -> clipRect(outline.rect)
        is Outline.Rounded -> {
            path!!.rewind()
            path.addRoundRect(outline.roundRect)
            clipPath(path)
        }

        is Outline.Generic -> clipPath(outline.path)
    }
}
