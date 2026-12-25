/* Copyright Kyant0/AndroidLiquidGlass (Backdrop 2.0.2) | SPDX-License-Identifier: Apache-2.0
 * 498 复制上游源码进工程（Maven 版以 Kotlin 2.5/Compose 1.13 编译，
 * 与本仓 Kotlin 2.1/Compose 1.7 元数据不兼容，故源码适配：
 * expect/actual 合并为 Android 实现、去掉 shapes 依赖与新版 API）。
 * 许可证全文见同目录 LICENSE-Apache-2.0.txt。 */
package com.kyant.backdrop.internal

import android.graphics.BlurMaskFilter
import androidx.compose.ui.graphics.Paint
import com.kyant.backdrop.RuntimeShader
import com.kyant.backdrop.asAndroidRuntimeShader
import java.lang.reflect.Field

// Compose 1.7 无 Paint.nativePaint/asAndroidPaint 公开 API
// （上游以 Compose 1.13 编译），反射取 AndroidPaint 的
// nativePaint 字段，字段查找只做一次并缓存。
private var nativePaintField: Field? = null

private fun Paint.androidPaint(): android.graphics.Paint? {
    return try {
    val field = nativePaintField ?: run {
        var cls: Class<*>? = javaClass
        var found: Field? = null
        while (cls != null && found == null) {
            found = cls.declaredFields.firstOrNull {
                it.type == android.graphics.Paint::class.java
            }
            cls = cls.superclass
        }
        val f = requireNotNull(found) { "nativePaint field not found" }
        f.isAccessible = true
        nativePaintField = f
        f
    }
    field.get(this) as? android.graphics.Paint
    } catch (_: Throwable) { null }
}

internal fun Paint.blur(radius: Float) {
    this.androidPaint()?.maskFilter =
        if (radius > 0f) BlurMaskFilter(radius, BlurMaskFilter.Blur.NORMAL)
        else null
}

internal fun Paint.setRuntimeShader(runtimeShader: RuntimeShader?) {
    this.androidPaint()?.shader = runtimeShader?.asAndroidRuntimeShader()
}
