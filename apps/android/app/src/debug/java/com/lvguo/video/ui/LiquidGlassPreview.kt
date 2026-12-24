/* Copyright (c) 2026 Qyin24 | SPDX-License-Identifier: MIT
 * 液态玻璃三处自测预览（底栏 soft/弹窗 subtle/播放器 crystal），
 * 参数口径见 LiquidGlass.kt 文件头。仅 debug 预览，不进发布包
 * 逻辑（ui-tooling-preview 为 debugImplementation）。
 */
package com.lvguo.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Preview(name = "底栏 soft", widthDp = 390, heightDp = 140)
@Composable
private fun PreviewBottomBarSoft() {
    MaterialTheme(colorScheme = lightColorScheme()) {
        Box(
            Modifier.fillMaxWidth().height(140.dp)
                .background(Color(0xFF8FA3BF)).padding(16.dp),
            contentAlignment = Alignment.BottomCenter,
        ) {
            GlassBottomBar(selectedIndex = 0, tabCount = 4) { scaleFor ->
                listOf("首页", "短剧", "收藏", "我的").forEachIndexed { i, t ->
                    Box(
                        Modifier.weight(1f).height(56.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(t, fontSize = (13 * scaleFor(i)).sp)
                    }
                }
            }
        }
    }
}

@Preview(name = "弹窗 subtle", widthDp = 390, heightDp = 260)
@Composable
private fun PreviewDialogSubtle() {
    MaterialTheme(colorScheme = lightColorScheme()) {
        Box(
            Modifier.fillMaxWidth().height(260.dp)
                .background(Color(0xFF8FA3BF)).padding(24.dp),
            contentAlignment = Alignment.Center,
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .glassSurface(
                        RoundedCornerShape(28.dp),
                        elevation = 6.dp, specular = true, solid = true,
                        reflection = LvGlassReflection.SUBTLE,
                    )
                    .background(
                        Color(0xFFECECF0).copy(alpha = 0.98f),
                        RoundedCornerShape(28.dp),
                    )
                    .padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text("删除这条记录？", fontSize = 17.sp)
                Text("弹窗 subtle 档：近实底不透字，顶柔光弱一档。", fontSize = 14.sp)
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End,
                ) {
                    GlassChip("取消") {}
                    GlassChip("删除", danger = true) {}
                }
            }
        }
    }
}

@Preview(name = "播放器 crystal", widthDp = 390, heightDp = 220)
@Composable
private fun PreviewPlayerCrystal() {
    MaterialTheme(colorScheme = darkColorScheme()) {
        Box(
            Modifier.fillMaxWidth().height(220.dp)
                .background(Color(0xFF1B2432)).padding(16.dp),
            contentAlignment = Alignment.BottomCenter,
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .glassSurface(
                        RoundedCornerShape(24.dp),
                        elevation = 2.dp, specular = true, solid = true,
                        reflection = LvGlassReflection.CRYSTAL,
                    )
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                LvGlassSlider(
                    value = 0.42f,
                    onValueChange = {},
                    deferred = true,
                    reflection = LvGlassReflection.CRYSTAL,
                    onDark = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    GlassChip("选集", small = true) {}
                    GlassChip("暂停", selected = true, small = true) {}
                    LvGlassSwitch(checked = true, onCheckedChange = {})
                    GlassChip("全屏", small = true) {}
                }
            }
        }
    }
}
