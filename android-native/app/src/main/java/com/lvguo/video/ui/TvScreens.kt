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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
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
    // 输出小写：拼音首字母/英文名联想按小写归一化，
    // 大写输出在部分源联想里匹配不到（键面仍显大写）
    val rows = listOf(
        "abcdefghij",
        "klmnopqrst",
        "uvwxyz",
        "1234567890",
    )
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        rows.forEachIndexed { rowIndex, row ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEachIndexed { colIndex, ch ->
                    TvKey(
                        label = ch.uppercaseChar().toString(),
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
internal fun TvKey(
    label: String,
    modifier: Modifier = Modifier,
    emphasized: Boolean = false,
    keyHeight: Dp = 56.dp,
    onClick: () -> Unit,
) {
    val primary = MaterialTheme.colorScheme.primary
    Box(
        modifier.height(keyHeight)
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
 * 遥控数字键盘（TV 登录）：3 列键格，方向键移动、确认输入。
 * 盒子系统 IME 缺失/难用时短信登录不卡死；首键可带初始焦点。
 * 输入目标（手机号/验证码）由调用方切换，本件只报数字/删除/清空。
 */
@Composable
fun TvNumericKeyboard(
    onDigit: (Char) -> Unit,
    onDelete: () -> Unit,
    onClear: () -> Unit,
    modifier: Modifier = Modifier,
    initialFocus: Boolean = false,
) {
    val rows = listOf("123", "456", "789")
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        rows.forEachIndexed { rowIndex, row ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEachIndexed { colIndex, ch ->
                    TvKey(
                        label = ch.toString(),
                        modifier = Modifier.weight(1f).then(
                            if (initialFocus && rowIndex == 0 && colIndex == 0) {
                                Modifier.tvInitialFocus()
                            } else {
                                Modifier
                            }
                        ),
                        keyHeight = 52.dp,
                    ) { onDigit(ch) }
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TvKey("清空", Modifier.weight(1f), keyHeight = 52.dp) { onClear() }
            TvKey("0", Modifier.weight(1f), keyHeight = 52.dp) { onDigit('0') }
            TvKey("删除", Modifier.weight(1f), keyHeight = 52.dp) { onDelete() }
        }
    }
}

/**
 * 电视详情头图（11.5）：封面作大图背景（裁切铺满 + 底部渐隐
 * 压暗），标题/元信息/标签/简介压在左下，返回/收藏为大号
 * 可聚焦圆钮，追剧胶囊与简介展开同在头图内（旧版 TV 无追剧
 * 入口、简介截断不能展开）。分享在盒子上基本无目标，TV 不摆。
 * 头图高由调用方按屏高比例给（旧固定 340dp 占 540dp 屏六成，
 * 选集全在折叠线下）；简介展开时头图随内容长高。
 * 选集区仍由 DetailScreen 共享（TV 格子放大）。
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TvDetailHeader(
    drama: UiDrama,
    isFavorite: Boolean,
    isFollowing: Boolean,
    blurCover: Boolean,
    headerHeight: Dp,
    onBack: () -> Unit,
    onToggleFavorite: () -> Unit,
    onToggleFollow: () -> Unit,
) {
    val primary = MaterialTheme.colorScheme.primary
    var descExpanded by remember(drama.id) { mutableStateOf(false) }
    Box(
        Modifier.fillMaxWidth().heightIn(min = headerHeight)
            .clip(RoundedCornerShape(20.dp)),
    ) {
        CoverImage(
            drama.coverUrl, drama.title,
            Modifier.matchParentSize(),
            blur = blurCover,
            maxPixelSize = 1080,
        )
        // 底部压暗渐变，保证白字可读（封面再亮也不糊）
        Box(
            // 260 有限 endY：background 渐变默认 endY=∞，
            // 魅族等 GPU shader 错乱（整屏花），改 drawWithCache
            Modifier.matchParentSize().drawWithCache {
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
            // 追剧胶囊（手机版在集数行，TV 头图补齐同入口）
            Box(
                Modifier.height(48.dp)
                    .tvFocusHighlight(RoundedCornerShape(50))
                    .background(
                        if (isFollowing) {
                            primary.copy(alpha = 0.85f)
                        } else {
                            Color.Black.copy(alpha = 0.45f)
                        },
                        RoundedCornerShape(50),
                    )
                    .semantics {
                        role = Role.Button
                        contentDescription = if (isFollowing) "取消追剧" else "追剧"
                        selected = isFollowing
                    }
                    .clickable { onToggleFollow() }
                    .padding(horizontal = 20.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    if (isFollowing) "已追剧" else "追剧",
                    fontSize = 16.sp, fontWeight = FontWeight.Medium,
                    color = Color.White,
                )
            }
            Spacer(Modifier.width(10.dp))
            TvRoundButton(
                if (isFavorite) LvIcon.STAR_FILL else LvIcon.STAR,
                onToggleFavorite,
                tint = if (isFavorite) primary else Color.White,
            )
        }
        Column(
            Modifier.align(Alignment.BottomStart)
                .fillMaxWidth(0.72f).padding(20.dp),
        ) {
            Text(
                drama.title.ifBlank { "短剧" },
                fontSize = 30.sp, lineHeight = 36.sp,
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
                    drama.tags.take(4).forEach { tag ->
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
                Row(verticalAlignment = Alignment.Top) {
                    Text(
                        drama.desc, fontSize = 14.sp, lineHeight = 20.sp,
                        color = Color.White.copy(alpha = 0.88f),
                        maxLines = if (descExpanded) Int.MAX_VALUE else 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    if (descExpanded || drama.desc.length > 60) {
                        Spacer(Modifier.width(10.dp))
                        Text(
                            if (descExpanded) "收起" else "展开",
                            fontSize = 14.sp, fontWeight = FontWeight.Medium,
                            color = Color.White,
                            modifier = Modifier
                                .tvFocusHighlight(RoundedCornerShape(8.dp))
                                .background(
                                    Color.Black.copy(alpha = 0.45f),
                                    RoundedCornerShape(8.dp),
                                )
                                .semantics {
                                    role = Role.Button
                                    contentDescription =
                                        if (descExpanded) "收起简介" else "展开简介"
                                }
                                .clickable { descExpanded = !descExpanded }
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                        )
                    }
                }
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
