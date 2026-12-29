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
 * TV 详情头（老板预览合同）：模糊封面衬底由 DetailScreen
 * 铺；此处顶行返回/搜索/换源/设置，更新徽标+大标题+
 * 元信息+星级评分+简介+来源行，绿胶囊继续播放/从头
 * 播放/简介。无收藏（TV 收藏已删）、无下载。
 */
@Composable
fun TvDetailHeader(
    drama: UiDrama,
    playTitle: String,
    totalChapters: Int,
    sourceName: String,
    danmakuEnabled: Boolean,
    onPlay: () -> Unit,
    onPlayFromStart: () -> Unit,
    onBack: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenResources: () -> Unit,
    onOpenSettings: () -> Unit,
    playInitialFocus: Boolean = true,
    playFocusKey: Any? = drama.id,
) {
    var descExpanded by remember(drama.id) { mutableStateOf(false) }
    val onSurface = MaterialTheme.colorScheme.onSurface
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TvTextButton("‹ 返回", onBack)
            Spacer(Modifier.weight(1f))
            TvTextButton("搜索", onOpenSearch)
            Spacer(Modifier.width(8.dp))
            TvTextButton("换源", onOpenResources)
            Spacer(Modifier.width(8.dp))
            TvTextButton("设置", onOpenSettings)
        }
        // 详情一屏：头部全段压缩（旧版页头+徽标+大标题+
        // 元信息+评分+简介+来源+按钮约占 380dp，选集被顶
        // 出屏外），选集首行与头部同屏
        Spacer(Modifier.height(10.dp))
        val total = maxOf(totalChapters, drama.totalEpisodes)
        val badge = com.lvguo.video.data.DetailText.episodeBadge(
            drama.finished, drama.remark, total,
        )
        if (badge.isNotBlank()) {
            Text(
                badge,
                fontSize = 13.sp, fontWeight = FontWeight.Bold,
                color = if (drama.finished) {
                    onSurface
                } else {
                    Color.White
                },
                modifier = Modifier
                    .background(
                        if (drama.finished) {
                            onSurface.copy(alpha = 0.18f)
                        } else {
                            Color(0xFF22C55E)
                        },
                        RoundedCornerShape(50),
                    )
                    .padding(horizontal = 12.dp, vertical = 4.dp),
            )
            Spacer(Modifier.height(8.dp))
        }
        Text(
            drama.title.ifBlank { "短剧" },
            fontSize = 36.sp, lineHeight = 42.sp,
            fontWeight = FontWeight.Bold, color = onSurface,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        val meta = (listOf(drama.year) + drama.tags.take(3))
            .filter { it.isNotBlank() }.joinToString(" · ")
        if (meta.isNotBlank()) {
            Spacer(Modifier.height(8.dp))
            Text(
                meta, fontSize = 16.sp,
                color = onSurface.copy(alpha = 0.75f),
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        val score = drama.score.toDoubleOrNull()
        if (score != null && score > 0) {
            Spacer(Modifier.height(6.dp))
            val stars = (score / 2).toInt().coerceIn(1, 5)
            Text(
                "★".repeat(stars) + "☆".repeat(5 - stars) +
                    "  " + drama.score,
                fontSize = 17.sp, fontWeight = FontWeight.Bold,
                color = Color(0xFFF59E0B),
            )
        }
        if (drama.desc.isNotBlank()) {
            Spacer(Modifier.height(10.dp))
            Text(
                drama.desc, fontSize = 16.sp, lineHeight = 24.sp,
                color = onSurface.copy(alpha = 0.88f),
                maxLines = if (descExpanded) 6 else 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth(0.72f),
            )
        }
        Spacer(Modifier.height(10.dp))
        Text(
            "来源：" + sourceName.ifBlank { drama.source } +
                " · 线路自动选优 · 弹幕" +
                if (danmakuEnabled) "开" else "关",
            fontSize = 14.sp, color = onSurface.copy(alpha = 0.65f),
        )
        Spacer(Modifier.height(14.dp))
        Row(
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                Modifier.height(48.dp)
                    .then(
                        if (playInitialFocus) {
                            Modifier.tvInitialFocus(playFocusKey)
                        } else {
                            Modifier
                        }
                    )
                    .tvFocusHighlight(
                        RoundedCornerShape(50),
                        focusedBorderColor = Color.White,
                    )
                    .background(Color(0xFF22C55E), RoundedCornerShape(50))
                    .semantics {
                        role = Role.Button
                        contentDescription = playTitle
                    }
                    .clickable { onPlay() }
                    .padding(horizontal = 30.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                LvIconView(LvIcon.PLAY, size = 16.dp, tint = Color.White)
                Spacer(Modifier.width(8.dp))
                Text(
                    playTitle, fontSize = 18.sp,
                    fontWeight = FontWeight.Bold, color = Color.White,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            TvPillButton("从头播放", selected = false, onClick = onPlayFromStart)
            if (drama.desc.isNotBlank()) {
                TvPillButton(
                    if (descExpanded) "收起简介" else "简介",
                    selected = descExpanded,
                ) { descExpanded = !descExpanded }
            }
        }
    }
}

@Composable
private fun TvTextButton(label: String, onClick: () -> Unit) {
    Box(
        Modifier.height(44.dp)
            .tvFocusHighlight(RoundedCornerShape(50))
            .semantics {
                role = Role.Button
                contentDescription = label
            }
            .clickable { onClick() }
            .padding(horizontal = 16.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label, fontSize = 16.sp,
            color = MaterialTheme.colorScheme.onSurface,
        )
    }
}

@Composable
private fun TvPillButton(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Box(
        Modifier.height(46.dp)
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
