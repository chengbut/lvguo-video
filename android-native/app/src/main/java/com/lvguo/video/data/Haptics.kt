package com.lvguo.video.data

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

/**
 * 306 系统震动：任何操作震一下，设置「操作震动」开关控制
 * （默认开）。走系统 Vibrator（EFFECT_TICK 轻触感），不依赖
 * 系统触摸反馈开关——关了系统触摸震动的用户在本 App 里
 * 仍能震，关不关由本 App 开关决定。
 *
 * 覆盖面：主窗口触摸/按键由 MainActivity dispatch 拦截；
 * Dialog/下拉菜单是独立窗口，触摸不经 Activity，由
 * Modifier.hapticTouch() 在弹窗根部补（见 Glass.kt）。
 */
object LvHaptics {
    @Volatile
    var enabled: Boolean = true

    /** 310 震动强度 0..1 无极（设置滑杆，拖动预览）。 */
    @Volatile
    var intensity: Float = 0.5f

    @Volatile
    private var vibrator: Vibrator? = null

    @Volatile
    private var lastTickMs: Long = 0L

    fun init(context: Context) {
        if (vibrator != null) return
        vibrator = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val manager = context.applicationContext
                    .getSystemService(VibratorManager::class.java)
                manager?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.applicationContext
                    .getSystemService(Context.VIBRATOR_SERVICE)
                    as? Vibrator
            }
        }.getOrNull()
    }

    /** 轻震一下；50ms 内重复触发合并（多指/弹窗+主窗同触）。 */
    fun tick() {
        if (!enabled) return
        val now = System.currentTimeMillis()
        if (now - lastTickMs < 50L) return
        lastTickMs = now
        val v = vibrator ?: return
        runCatching {
            if (!v.hasVibrator()) return
            // 强度无极：时长 6..30ms、幅度 20..255 连续
            // 映射（预定义 EFFECT_TICK 不可调强弱）
            val level = intensity.coerceIn(0f, 1f)
            val durationMs = (6f + level * 24f).toLong()
            val amplitude = (20f + level * 235f).toInt()
                .coerceIn(1, 255)
            val effect = VibrationEffect.createOneShot(
                durationMs, amplitude,
            )
            v.vibrate(effect)
        }
    }
}
