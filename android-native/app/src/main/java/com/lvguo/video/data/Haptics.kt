package com.lvguo.video.data

import android.content.Context
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

/**
 * 306 系统震动：除滑动外任何操作震一下，设置「操作震动」
 * 开关控制（默认开），强度滑杆无极调节。
 *
 * 317 修无感：旧口径默认仅 18ms/半幅，魅族等机型马达
 * 起振就结束、用户完全感觉不到。改时长 30..90ms、幅度
 * 90..255（默认 60ms/约 170，明确可感又不拖）；无幅度
 * 控制的机型用 DEFAULT_AMPLITUDE 全幅，只靠时长分档。
 * 初始化失败不再永久哑火：tick 时懒重试取 Vibrator，
 * VibratorManager 取不到回落旧 VIBRATOR_SERVICE。
 * 首次触发记一条日记（有无马达/幅度控制/开关/强度），
 * 真机再无感可直接看日记定位。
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
    private var appContext: Context? = null

    @Volatile
    private var vibrator: Vibrator? = null

    @Volatile
    private var lastTickMs: Long = 0L

    @Volatile
    private var loggedOnce: Boolean = false

    fun init(context: Context) {
        appContext = context.applicationContext
        resolveVibrator()
    }

    private fun resolveVibrator(): Vibrator? {
        vibrator?.let { return it }
        val context = appContext ?: return null
        val resolved = runCatching {
            val fromManager = if (
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
            ) {
                context.getSystemService(VibratorManager::class.java)
                    ?.defaultVibrator
            } else {
                null
            }
            fromManager ?: @Suppress("DEPRECATION") (
                context.getSystemService(Context.VIBRATOR_SERVICE)
                    as? Vibrator
                )
        }.getOrNull()
        vibrator = resolved
        return resolved
    }

    /** 轻震一下；50ms 内重复触发合并（多指/弹窗+主窗同触）。 */
    fun tick(force: Boolean = false) {
        if (!enabled) return
        val now = System.currentTimeMillis()
        if (!force && now - lastTickMs < 50L) return
        lastTickMs = now
        val v = resolveVibrator()
        if (!loggedOnce) {
            loggedOnce = true
            runCatching {
                DiaryStore.add(
                    "震动317 vibrator=${v != null} " +
                        "hasVibrator=${v?.hasVibrator()} " +
                        "amplitudeControl=" +
                        "${v?.hasAmplitudeControl()} " +
                        "enabled=$enabled intensity=$intensity",
                )
            }
        }
        if (v == null) return
        runCatching {
            if (!v.hasVibrator()) return
            // 强度无极：时长 30..90ms、幅度 90..255 连续
            // 映射；默认 50% = 60ms/172，明确可感
            val level = intensity.coerceIn(0.15f, 1f)
            val durationMs = (45f + level * 65f).toLong()
            val amplitude = if (v.hasAmplitudeControl()) {
                (160f + level * 95f).toInt().coerceIn(1, 255)
            } else {
                VibrationEffect.DEFAULT_AMPLITUDE
            }
            // 355: USAGE_TOUCH 受系统触摸震动开关/强度缩放，
            // 用户系统里调低时 app 幅度再大也无感；改 USAGE_MEDIA
            // 不受触摸设置与静音影响。API30+ 优先 OEM 调校的
            // PRIMITIVE_CLICK，点击感最明确，滑杆调 scale。
            val effect = if (
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                v.areAllPrimitivesSupported(
                    VibrationEffect.Composition.PRIMITIVE_CLICK,
                )
            ) {
                VibrationEffect.startComposition()
                    .addPrimitive(
                        VibrationEffect.Composition.PRIMITIVE_CLICK,
                        (0.4f + 0.6f * level).coerceIn(0f, 1f),
                    ).compose()
            } else {
                VibrationEffect.createOneShot(durationMs, amplitude)
            }
            if (Build.VERSION.SDK_INT >=
                Build.VERSION_CODES.TIRAMISU
            ) {
                val attrs = VibrationAttributes.Builder()
                    .setUsage(VibrationAttributes.USAGE_MEDIA)
                    .build()
                v.vibrate(effect, attrs)
            } else {
                v.vibrate(effect)
            }
        }
    }
}
