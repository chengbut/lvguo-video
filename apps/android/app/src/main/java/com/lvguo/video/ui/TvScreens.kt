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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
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
 * 电视详情头（Apple TV 式）：左竖海报不裁切 + 右标题/元信息/
 * 简介/按钮行。旧大图背景头图占近半屏且竖封面横裁，真机
 * 反馈布局不合理，改此形态给选集留首屏。无大模糊/大阴影，
 * 海报按显示尺寸解码（性能）。
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TvDetailHeader(
    drama: UiDrama,
    isFavorite: Boolean,
    isFollowing: Boolean,
    blurCover: Boolean,
    playTitle: String,
    onPlay: () -> Unit,
    onBack: () -> Unit,
    onToggleFavorite: () -> Unit,
    onToggleFollow: () -> Unit,
    // 详情错误卡可见时播放钮不挂初始焦点（初始焦点只归
    // 错误卡重试，防双初始竞态）；错误卡移除后调用方以
    // playFocusKey 变化重新请求，焦点归还播放钮
    playInitialFocus: Boolean = true,
    playFocusKey: Any? = drama.id,
) {
    var descExpanded by remember(drama.id) { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth()) {
        CoverImage(
            drama.coverUrl, drama.title,
            Modifier.size(width = 220.dp, height = 330.dp)
                .clip(RoundedCornerShape(14.dp)),
            blur = blurCover,
            maxPixelSize = 960, // 显示220dp宽,长边960≈宽640,走#big缓存键不与网格小图互顶
        )
        Spacer(Modifier.width(28.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.Top) {
                Text(
                    drama.title.ifBlank { "短剧" },
                    fontSize = 34.sp, lineHeight = 40.sp,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Spacer(Modifier.width(12.dp))
                TvRoundButton(
                    LvIcon.CHEVRON_LEFT, onBack,
                    tint = MaterialTheme.colorScheme.onSurface,
                )
            }
            val meta = listOf(
                drama.score.takeIf { it.isNotBlank() }?.let { "评分 $it" } ?: "",
                drama.year,
                if (drama.totalEpisodes > 0) "共 ${drama.totalEpisodes} 集" else "",
                drama.source,
            ).filter { it.isNotBlank() }.joinToString(" · ")
            if (meta.isNotBlank()) {
                Spacer(Modifier.height(8.dp))
                Text(
                    meta, fontSize = 16.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (drama.tags.isNotEmpty()) {
                Spacer(Modifier.height(12.dp))
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    drama.tags.take(5).forEach { tag ->
                        Text(
                            tag, fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier
                                .background(
                                    MaterialTheme.colorScheme.onSurface
                                        .copy(alpha = 0.10f),
                                    RoundedCornerShape(50),
                                )
                                .padding(horizontal = 10.dp, vertical = 4.dp),
                        )
                    }
                }
            }
            if (drama.desc.isNotBlank()) {
                Spacer(Modifier.height(14.dp))
                Row(verticalAlignment = Alignment.Top) {
                    Text(
                        drama.desc, fontSize = 16.sp, lineHeight = 24.sp,
                        color = MaterialTheme.colorScheme.onSurface
                            .copy(alpha = 0.86f),
                        maxLines = if (descExpanded) Int.MAX_VALUE else 3,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    if (descExpanded || drama.desc.length > 90) {
                        Spacer(Modifier.width(10.dp))
                        Text(
                            if (descExpanded) "收起" else "展开",
                            fontSize = 15.sp, fontWeight = FontWeight.Medium,
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier
                                .tvFocusHighlight(RoundedCornerShape(8.dp))
                                .background(
                                    MaterialTheme.colorScheme.onSurface
                                        .copy(alpha = 0.10f),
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
            Spacer(Modifier.height(20.dp))
            // 按钮行：播放主按钮（初始焦点）+ 追剧 + 收藏
            Row(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    Modifier.height(52.dp)
                        .then(
                            if (playInitialFocus) {
                                Modifier.tvInitialFocus(playFocusKey)
                            } else {
                                Modifier
                            }
                        )
                        // 实心播放钮随深浅翻（深色白底黑字/
                        // 浅色黑底白字）：焦点框传反色 background
                        .tvFocusHighlight(
                            RoundedCornerShape(50),
                            focusedBorderColor = MaterialTheme
                                .colorScheme.background
                                .copy(alpha = 0.85f),
                        )
                        .background(
                            MaterialTheme.colorScheme.onSurface,
                            RoundedCornerShape(50),
                        )
                        .semantics {
                            role = Role.Button
                            contentDescription = playTitle
                        }
                        .clickable { onPlay() }
                        .padding(horizontal = 28.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    LvIconView(
                        LvIcon.PLAY, size = 16.dp,
                        tint = MaterialTheme.colorScheme.background,
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        playTitle, fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.background,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                TvPillButton(
                    if (isFollowing) "已追剧" else "追剧",
                    selected = isFollowing,
                    onClick = onToggleFollow,
                )
                TvPillButton(
                    if (isFavorite) "已收藏" else "收藏",
                    selected = isFavorite,
                    onClick = onToggleFavorite,
                )
            }
        }
    }
}

@Composable
private fun TvPillButton(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Box(
        Modifier.height(52.dp)
            // 选中实心底传反色框，未选半透底传 onSurface 框，
            // 深浅两档都与底色拉开
            .tvFocusHighlight(
                RoundedCornerShape(50),
                focusedBorderColor = if (selected) {
                    MaterialTheme.colorScheme.background
                        .copy(alpha = 0.85f)
                } else {
                    MaterialTheme.colorScheme.onSurface
                        .copy(alpha = 0.95f)
                },
            )
            .background(
                if (selected) {
                    MaterialTheme.colorScheme.onSurface
                        .copy(alpha = 0.92f)
                } else {
                    MaterialTheme.colorScheme.onSurface.copy(alpha = 0.18f)
                },
                RoundedCornerShape(50),
            )
            .semantics {
                role = Role.Button
                contentDescription = label
                this.selected = selected
            }
            .clickable { onClick() }
            .padding(horizontal = 24.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label, fontSize = 16.sp, fontWeight = FontWeight.Medium,
            color = if (selected) {
                MaterialTheme.colorScheme.background
            } else {
                MaterialTheme.colorScheme.onSurface
            },
        )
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
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.12f), RoundedCornerShape(50))
            .clickable { onClick() },
        contentAlignment = Alignment.Center,
    ) {
        LvIconView(icon, size = 22.dp, tint = tint)
    }
}
