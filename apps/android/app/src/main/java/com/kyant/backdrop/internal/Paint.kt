/* Copyright Kyant0/AndroidLiquidGlass (Backdrop 2.0.2) | SPDX-License-Identifier: Apache-2.0
 * 498 复制上游源码进工程（Maven 版以 Kotlin 2.5/Compose 1.13 编译，
 * 与本仓 Kotlin 2.1/Compose 1.7 元数据不兼容，故源码适配：
 * expect/actual 合并为 Android 实现、去掉 shapes 依赖与新版 API）。
 * 许可证全文见同目录 LICENSE-Apache-2.0.txt。 */
package com.kyant.backdrop.internal

import android.graphics.BlurMaskFilter
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.asAndroidPaint
import com.kyant.backdrop.RuntimeShader
import com.kyant.backdrop.asAndroidRuntimeShader

internal fun Paint.blur(radius: Float) {
    this.asAndroidPaint().maskFilter =
        if (radius > 0f) BlurMaskFilter(radius, BlurMaskFilter.Blur.NORMAL)
        else null
}

internal fun Paint.setRuntimeShader(runtimeShader: RuntimeShader?) {
    this.asAndroidPaint().shader = runtimeShader?.asAndroidRuntimeShader()
}
