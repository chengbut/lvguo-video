package com.lvguo.video.ui

import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min

/**
 * 476 宿主画质标签回填：源菜单档名只是名义值（黄果/ai2048
 * 常见名义 720、实际 1080 或 480），真实档只能由播放器
 * 当前轨道的宽高判定。纯函数、无 Android 依赖，便于核对
 * 横竖屏/裁切画幅的归档口径；码率只随轨道记录作日记
 * 佐证，宽高拿不到时绝不单凭码率猜档（不虚标）。
 */
private val QUALITY_TIERS = listOf(
    144, 240, 360, 480, 540, 720, 1080, 1440, 2160,
)

/** 标准档就近归一（1079/1078 这类线路优先级编码归 1080）。 */
fun nominalQualityTier(quality: Int, label: String = ""): Int {
    if (quality > 0) {
        val nearest = QUALITY_TIERS.minByOrNull {
            kotlin.math.abs(ln(quality.toDouble() / it))
        } ?: 0
        // 离最近标准档太远（如 900 这类非标准名义值）不硬归，
        // 免得日记把源标与实际的差异判错。
        if (nearest > 0 &&
            kotlin.math.abs(ln(quality.toDouble() / nearest)) <=
            ln(1.12)
        ) {
            return nearest
        }
    }
    val text = label.trim()
    if (text.contains("4K", ignoreCase = true)) return 2160
    val match = Regex(
        "(?<!\\d)(144|240|360|480|540|720|1080|1440|2160)" +
            "(?!\\d)",
    ).find(text)
    return match?.groupValues?.getOrNull(1)?.toIntOrNull() ?: 0
}

/**
 * 实际轨道宽高 -> 标准档。
 *
 * 口径与源档名对齐：16:9 及更方（4:3、方形、竖版短剧）
 * 以短边为准（1080x1920 与 1920x1080 同为 1080，960x720
 * 为 720）；更宽的裁切画幅（电影 2.39:1、超宽屏）短边
 * 被裁掉一部分，改用偏重长边的加权几何等效值归档
 * （1920x800 -> 1080、1280x536 -> 720、3440x1440 -> 1440），
 * 不把裁切误报成低一档。归档按对数就近，档间中点为界。
 */
fun actualQualityTier(
    width: Int,
    height: Int,
    @Suppress("UNUSED_PARAMETER") bitrate: Int = 0,
): Int {
    if (width <= 0 || height <= 0) return 0
    val longEdge = max(width, height).toDouble()
    val shortEdge = min(width, height).toDouble()
    val aspect = longEdge / shortEdge
    val equivalent = if (aspect <= 16.0 / 9.0) {
        shortEdge
    } else {
        // 长边等效档（长边 x 9/16）权重 0.6、短边 0.4：
        // 裁切越狠越信长边，但超宽屏不被长边顶到下一档。
        val longTier = longEdge * 9.0 / 16.0
        exp(0.4 * ln(shortEdge) + 0.6 * ln(longTier))
    }
    return QUALITY_TIERS.minByOrNull {
        kotlin.math.abs(ln(equivalent / it))
    } ?: 0
}

/**
 * 当前档显示名：有实际档就以实际档为准，保留线路名
 * （「超清2 · 720P」实际 1080 -> 「超清2 · 1080P」；
 * 「极速蓝光」无数字档 -> 「极速蓝光 · 1080P」）；
 * 拿不到实际档原样保留源标签，不虚标。
 */
fun correctedQualityLabel(
    sourceLabel: String,
    sourceQuality: Int,
    actualTier: Int,
): String {
    val raw = sourceLabel.trim()
    if (actualTier <= 0) return raw.ifEmpty { "自动" }
    val unknown = raw.isEmpty() || "未知" in raw ||
        raw.equals("unknown", ignoreCase = true) ||
        raw == "自动"
    if (unknown) return "${actualTier}P"
    val tierToken = Regex(
        "(?<!\\d)(144|240|360|480|540|720|1080|1440|2160)" +
            "(\\s*[Pp])?(?!\\d)",
    )
    val match = tierToken.find(raw)
    if (match != null) {
        val suffix = if (match.groupValues[2].isNotEmpty()) {
            "P"
        } else {
            ""
        }
        return raw.replaceRange(
            match.range,
            "${actualTier}$suffix",
        )
    }
    if (raw.contains("4K", ignoreCase = true)) {
        return raw.replace(
            Regex("4K", RegexOption.IGNORE_CASE),
            "${actualTier}P",
        )
    }
    // 描述型线路名（超清/蓝光/极速蓝光等）保留原名补真实档；
    // 「超清2」的 2 是线路序号不是画质，不许替换。
    return "$raw · ${actualTier}P"
}
