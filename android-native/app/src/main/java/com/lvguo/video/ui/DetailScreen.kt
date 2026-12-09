package com.lvguo.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * 详情页：逐项对照 iOS DramaDetailView——头部玻璃卡（圆角20、内边距14、
 * 封面100×150圆角14、标题headline+收藏星、简介caption最多5行）、
 * 选季胶囊（footnote、横12纵6）、选集网格（最小宽76、间距10、格高约38
 * 圆角12）、底部悬浮双胶囊（下载选集 + 主播放钮主题色tint 0.30）。
 */
@OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)
@Composable
fun DetailScreen(
    drama: UiDrama,
    chapters: List<UiChapter>,
    loading: Boolean = false,
    isFavorite: Boolean = false,
    lastChapterIndex: Int = -1,
    lastPositionMs: Long = 0L,
    onBack: () -> Unit = {},
    onPlay: (chapterIndex: Int) -> Unit = {},
    onToggleFavorite: () -> Unit = {},
    onDownloadAll: () -> Unit = {},
    onDownloadChapter: (Int) -> Unit = {},
    onShare: () -> Unit = {},
) {
    val seasons = remember(chapters) {
        chapters.map { it.season }.filter { it.isNotBlank() }.distinct()
    }
    var season by remember(seasons) { mutableStateOf(seasons.firstOrNull() ?: "") }
    var expanded by remember { mutableStateOf(false) }
    var descending by remember { mutableStateOf(false) }
    val visible = chapters.withIndex()
        .filter { season.isBlank() || it.value.season == season }
        .let { if (descending) it.reversed() else it }
    val primary = MaterialTheme.colorScheme.primary

    Box(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize()) {
            item {
                // 导航行：玻璃圆钮返回/分享（iOS inline 标题栏）
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier.size(36.dp)
                            .glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                            .clickable { onBack() },
                        contentAlignment = Alignment.Center,
                    ) {
                        LvIconView(LvIcon.CHEVRON_LEFT, size = 18.dp,
                            tint = MaterialTheme.colorScheme.onSurface)
                    }
                    Spacer(Modifier.weight(1f))
                    Box(
                        Modifier.size(36.dp)
                            .glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                            .clickable { onShare() },
                        contentAlignment = Alignment.Center,
                    ) {
                        LvIconView(LvIcon.SHARE, size = 18.dp,
                            tint = MaterialTheme.colorScheme.onSurface)
                    }
                }
                // 头部卡
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp)
                        .glassSurface(RoundedCornerShape(20.dp), elevation = 4.dp)
                        .background(primary.copy(alpha = 0.08f), RoundedCornerShape(20.dp))
                        .padding(14.dp),
                ) {
                    CoverImage(
                        drama.coverUrl, drama.title,
                        Modifier.size(width = 100.dp, height = 150.dp)
                            .clip(RoundedCornerShape(14.dp)),
                    )
                    Spacer(Modifier.width(14.dp))
                    Column(Modifier.weight(1f)) {
                        Row(verticalAlignment = Alignment.Top) {
                            Text(
                                drama.title.ifBlank { "短剧" },
                                fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.weight(1f),
                            )
                            Spacer(Modifier.width(8.dp))
                            Box(
                                Modifier.size(32.dp).clickable { onToggleFavorite() },
                                contentAlignment = Alignment.Center,
                            ) {
                                LvIconView(
                                    if (isFavorite) LvIcon.STAR_FILL else LvIcon.STAR,
                                    size = 20.dp,
                                    tint = if (isFavorite) primary
                                        else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        Spacer(Modifier.height(6.dp))
                        val meta = listOf(
                            drama.score.takeIf { it.isNotBlank() }?.let { "评分 $it" } ?: "",
                            drama.year,
                            if (drama.totalEpisodes > 0) "共 ${drama.totalEpisodes} 集" else "",
                            drama.source,
                        ).filter { it.isNotBlank() }.joinToString(" · ")
                        if (meta.isNotBlank()) Text(
                            meta, fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        if (drama.tags.isNotEmpty()) {
                            Spacer(Modifier.height(8.dp))
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                drama.tags.forEach { tag ->
                                    Text(
                                        tag, fontSize = 11.sp,
                                        modifier = Modifier
                                            .background(
                                                MaterialTheme.colorScheme.onSurface
                                                    .copy(alpha = 0.06f),
                                                RoundedCornerShape(50),
                                            )
                                            .padding(horizontal = 8.dp, vertical = 3.dp),
                                    )
                                }
                            }
                        }
                        if (drama.desc.isNotBlank()) {
                            Spacer(Modifier.height(8.dp))
                            Text(
                                drama.desc, fontSize = 12.sp, lineHeight = 17.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = if (expanded) Int.MAX_VALUE else 5,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                if (expanded) "收起" else "展开",
                                fontSize = 12.sp, fontWeight = FontWeight.Medium,
                                color = primary,
                                modifier = Modifier.clickable { expanded = !expanded }
                                    .padding(vertical = 4.dp),
                            )
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
                if (seasons.size > 1) {
                    Column(Modifier.padding(horizontal = 16.dp)) {
                        Text("选季", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.height(8.dp))
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            seasons.forEach { s ->
                                GlassChip(s, selected = s == season, small = true) {
                                    season = s
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(16.dp))
                }
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "选集（${chapters.size}）",
                        fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    )
                    Spacer(Modifier.weight(1f))
                    Text(
                        if (descending) "倒序" else "正序",
                        fontSize = 13.sp, color = primary,
                        modifier = Modifier.clickable { descending = !descending }
                            .padding(6.dp),
                    )
                }
                Spacer(Modifier.height(10.dp))
            }
            item {
                when {
                    loading && chapters.isEmpty() -> Box(
                        Modifier.fillMaxWidth().padding(32.dp), Alignment.Center,
                    ) { CircularProgressIndicator() }
                    chapters.isEmpty() -> Text(
                        "暂无剧集，源可能还没更新或加载失败",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp),
                    )
                    else -> FlowRow(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        visible.forEach { (index, chapter) ->
                            val isLast = index == lastChapterIndex
                            Box(
                                Modifier.width(76.dp).height(38.dp)
                                    .tvFocusHighlight(RoundedCornerShape(12.dp))
                                    .then(
                                        if (isLast) {
                                            Modifier.clip(RoundedCornerShape(12.dp))
                                                .background(
                                                    MaterialTheme.colorScheme.onSurface
                                                        .copy(alpha = 0.88f)
                                                )
                                        } else {
                                            Modifier.glassSurface(
                                                RoundedCornerShape(12.dp), elevation = 2.dp)
                                        }
                                    )
                                    .combinedClickable(
                                        onClick = { onPlay(index) },
                                        onLongClick = { onDownloadChapter(index) },
                                    ),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    chapter.episodeLabel.ifBlank { "${index + 1}" },
                                    fontSize = 13.sp, maxLines = 1,
                                    fontWeight = if (isLast) FontWeight.SemiBold
                                        else FontWeight.Normal,
                                    color = if (isLast) {
                                        MaterialTheme.colorScheme.background
                                    } else {
                                        MaterialTheme.colorScheme.onSurface
                                    },
                                )
                            }
                        }
                    }
                }
                if (chapters.isNotEmpty()) {
                    Spacer(Modifier.height(12.dp))
                    Text(
                        "长按集数可单集下载",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp),
                    )
                }
                Spacer(Modifier.height(110.dp))
            }
        }
        // 底部悬浮双胶囊（iOS safeAreaInset）
        if (chapters.isNotEmpty()) {
            Row(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    Modifier.glassSurface(RoundedCornerShape(50), elevation = 6.dp)
                        .clickable { onDownloadAll() }
                        .padding(horizontal = 14.dp, vertical = 11.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    LvIconView(LvIcon.DOWNLOAD, size = 17.dp,
                        tint = MaterialTheme.colorScheme.onSurface)
                    Text("下载全集", fontSize = 15.sp, fontWeight = FontWeight.Medium)
                }
                Row(
                    Modifier.weight(1f)
                        .glassSurface(RoundedCornerShape(50), elevation = 6.dp)
                        .background(primary.copy(alpha = 0.30f), RoundedCornerShape(50))
                        .clickable {
                            onPlay(
                                if (lastChapterIndex in chapters.indices) {
                                    lastChapterIndex
                                } else {
                                    0
                                }
                            )
                        }
                        .padding(vertical = 11.dp),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    LvIconView(LvIcon.PLAY, size = 15.dp,
                        tint = MaterialTheme.colorScheme.onSurface)
                    Spacer(Modifier.width(6.dp))
                    Text(
                        when {
                            lastChapterIndex in chapters.indices && lastPositionMs > 0 ->
                                "继续播放 · ${chapters[lastChapterIndex].title}"
                            else -> "播放 · 第 1 集"
                        },
                        fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}
