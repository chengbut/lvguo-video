package com.lvguo.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * TV 专用屏件（Batch8）：字母键盘（11.7）+ 电视详情头图（11.5）。
 * 只在 LocalIsTv 时被调用；手机路径不经过这里。
 */

/**
 * 遥控字母键盘：方向键移动、确认键输入。字母/数字/空格/删除/
 * 清空/搜索全是可聚焦键格，首键带初始焦点。中文剧名靠拼音
 * 首字母或英文名搜（站源 search 一般支持拼音），与 Flutter
 * letter_keyboard 同形态；系统键盘在 TV 上不弹出。
 */
@Composable
fun TvLetterKeyboard(
    query: String,
    onQueryChange: (String) -> Unit,
    onSearch: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val rows = listOf(
        "ABCDEFGHIJ",
        "KLMNOPQRST",
        "UVWXYZ",
        "1234567890",
    )
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        rows.forEachIndexed { rowIndex, row ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEachIndexed { colIndex, ch ->
                    TvKey(
                        label = ch.toString(),
                        modifier = Modifier.weight(1f)
                            .then(
                                if (rowIndex == 0 && colIndex == 0) {
                                    Modifier.tvInitialFocus()
                                } else {
                                    Modifier
                                }
                            ),
                    ) { onQueryChange(query + ch) }
                }
                // 第三行只有 6 个字母，补空格/删除占满整行，焦点不跳空
                if (rowIndex == 2) {
                    TvKey("空格", Modifier.weight(2f)) {
                        onQueryChange("$query ")
                    }
                    TvKey("删除", Modifier.weight(2f)) {
                        onQueryChange(query.dropLast(1))
                    }
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TvKey("清空", Modifier.weight(1f)) { onQueryChange("") }
            TvKey(
                "搜索",
                Modifier.weight(2f),
                emphasized = query.isNotBlank(),
            ) { if (query.isNotBlank()) onSearch() }
        }
    }
}

@Composable
private fun TvKey(
    label: String,
    modifier: Modifier = Modifier,
    emphasized: Boolean = false,
    onClick: () -> Unit,
) {
    val primary = MaterialTheme.colorScheme.primary
    Box(
        modifier.height(56.dp)
            .tvFocusHighlight(RoundedCornerShape(10.dp))
            .then(
                if (emphasized) {
                    Modifier.clip(RoundedCornerShape(10.dp))
                        .background(primary.copy(alpha = 0.30f))
                } else {
                    Modifier.glassSurface(RoundedCornerShape(10.dp), elevation = 2.dp)
                }
            )
            .clickable { onClick() },
        contentAlignment = Alignment.Center,
    ) {
        Text(label, fontSize = 17.sp, fontWeight = FontWeight.Medium)
    }
}

/**
 * 电视详情头图（11.5）：封面作大图背景（裁切铺满 + 底部渐隐
 * 压暗），标题/元信息/标签/简介压在左下，返回/收藏/分享为
 * 大号可聚焦圆钮。选集区仍由 DetailScreen 共享（TV 格子放大）。
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TvDetailHeader(
    drama: UiDrama,
    isFavorite: Boolean,
    blurCover: Boolean,
    onBack: () -> Unit,
    onToggleFavorite: () -> Unit,
    onShare: () -> Unit,
) {
    val primary = MaterialTheme.colorScheme.primary
    Box(
        Modifier.fillMaxWidth().height(340.dp)
            .clip(RoundedCornerShape(20.dp)),
    ) {
        CoverImage(
            drama.coverUrl, drama.title,
            Modifier.fillMaxWidth().height(340.dp),
            blur = blurCover,
            maxPixelSize = 1080,
        )
        // 底部压暗渐变，保证白字可读（封面再亮也不糊）
        Box(
            // 260 有限 endY：background 渐变默认 endY=∞，
            // 魅族等 GPU shader 错乱（整屏花），改 drawWithCache
            Modifier.fillMaxWidth().height(340.dp).drawWithCache {
                val brush = Brush.verticalGradient(
                    listOf(
                        Color.Black.copy(alpha = 0.25f),
                        Color.Transparent,
                        Color.Black.copy(alpha = 0.82f),
                    ),
                    startY = 0f,
                    endY = size.height,
                )
                onDrawBehind { drawRect(brush) }
            },
        )
        Row(
            Modifier.fillMaxWidth().padding(16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TvRoundButton(LvIcon.CHEVRON_LEFT, onBack)
            Spacer(Modifier.weight(1f))
            TvRoundButton(
                if (isFavorite) LvIcon.STAR_FILL else LvIcon.STAR,
                onToggleFavorite,
                tint = if (isFavorite) primary else Color.White,
            )
            Spacer(Modifier.width(10.dp))
            TvRoundButton(LvIcon.SHARE, onShare)
        }
        Column(
            Modifier.align(Alignment.BottomStart)
                .fillMaxWidth(0.72f).padding(24.dp),
        ) {
            Text(
                drama.title.ifBlank { "短剧" },
                fontSize = 34.sp, lineHeight = 40.sp,
                fontWeight = FontWeight.Bold, color = Color.White,
                maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            val meta = listOf(
                drama.score.takeIf { it.isNotBlank() }?.let { "评分 $it" } ?: "",
                drama.year,
                if (drama.totalEpisodes > 0) "共 ${drama.totalEpisodes} 集" else "",
                drama.source,
            ).filter { it.isNotBlank() }.joinToString(" · ")
            if (meta.isNotBlank()) {
                Spacer(Modifier.height(6.dp))
                Text(meta, fontSize = 15.sp, color = Color.White.copy(alpha = 0.85f))
            }
            if (drama.tags.isNotEmpty()) {
                Spacer(Modifier.height(10.dp))
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    drama.tags.forEach { tag ->
                        Text(
                            tag, fontSize = 12.sp, color = Color.White,
                            modifier = Modifier
                                .background(
                                    Color.White.copy(alpha = 0.18f),
                                    RoundedCornerShape(50),
                                )
                                .padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }
            }
            if (drama.desc.isNotBlank()) {
                Spacer(Modifier.height(10.dp))
                Text(
                    drama.desc, fontSize = 14.sp, lineHeight = 20.sp,
                    color = Color.White.copy(alpha = 0.88f),
                    maxLines = 3, overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun TvRoundButton(
    icon: LvIcon,
    onClick: () -> Unit,
    tint: Color = Color.White,
) {
    Box(
        Modifier.size(48.dp)
            .tvFocusHighlight(RoundedCornerShape(50))
            .background(Color.Black.copy(alpha = 0.45f), RoundedCornerShape(50))
            .clickable { onClick() },
        contentAlignment = Alignment.Center,
    ) {
        LvIconView(icon, size = 22.dp, tint = tint)
    }
}
