/* Copyright (c) 2026 Qyin24 | SPDX-License-Identifier: MIT
 * Governor/反光档自测:参数口径见 LiquidGlass.kt 文件头。
 */
package com.lvguo.video.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LiquidGlassTest {
    @Test
    fun reflectionGains() {
        assertEquals(1f, LvGlassReflection.CRYSTAL.gain, 0.001f)
        assertEquals(0.55f, LvGlassReflection.SOFT.gain, 0.001f)
        assertEquals(0.29f, LvGlassReflection.SUBTLE.gain, 0.001f)
    }

    @Test
    fun governorDowngradesOnSlowFrames() {
        val g = LvGlassGovernor()
        assertEquals(LvGlassTier.HIGH, g.tier())
        // 60Hz 预算 16.7ms,30ms 慢帧连喂降档
        repeat(60) { g.sample(30f) }
        assertTrue(g.tier() != LvGlassTier.HIGH)
        repeat(120) { g.sample(30f) }
        assertEquals(LvGlassTier.LIGHT, g.tier())
    }

    @Test
    fun governorRecoversOnGoodFrames() {
        val g = LvGlassGovernor()
        repeat(200) { g.sample(30f) }
        assertEquals(LvGlassTier.LIGHT, g.tier())
        repeat(3000) { g.sample(10f) }
        assertEquals(LvGlassTier.HIGH, g.tier())
    }

    @Test
    fun governorIgnoresIdleGaps() {
        val g = LvGlassGovernor()
        var t = 1_000_000_000L
        g.frame(t)
        // 闲置 2 秒后一帧:不算慢帧且回满档
        t += 2_000_000_000L
        g.frame(t)
        assertEquals(LvGlassTier.HIGH, g.tier())
    }
}
