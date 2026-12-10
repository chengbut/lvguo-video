package com.lvguo.video.playback

import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.RgbMatrix

/**
 * 画面调节（对齐 iOS CIColorControls 映射）：亮度/对比度/饱和度各 -100..100。
 * out = contrast * (satMatrix(1+s/100) * in) + brightness/200 + (1-contrast)*0.5
 * 矩阵按 OpenGL 列主序填写，偏移在第 4 列（下标 12/13/14）。
 */
@UnstableApi
class PictureEqEffect(
    private val brightness: Int,
    private val contrast: Int,
    private val saturation: Int,
) : RgbMatrix {
    override fun getMatrix(presentationTimeUs: Long, useHdr: Boolean): FloatArray {
        val b = brightness / 200f
        val c = 1f + contrast / 100f
        val s = 1f + saturation / 100f
        // Rec.709 亮度权重
        val r = 0.2126f
        val g = 0.7152f
        val bl = 0.0722f
        val sr = (1f - s) * r
        val sg = (1f - s) * g
        val sb = (1f - s) * bl
        val offset = b + (1f - c) * 0.5f
        // 行向量语义：out_r = c*((sr+s)*R + sg*G + sb*B) + offset 等；
        // 列主序存储时 m[col*4+row]
        return floatArrayOf(
            c * (sr + s), c * sr, c * sr, 0f,
            c * sg, c * (sg + s), c * sg, 0f,
            c * sb, c * sb, c * (sb + s), 0f,
            offset, offset, offset, 1f,
        )
    }
}
