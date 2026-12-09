package com.lvguo.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * 详情页：封面/简介/评分标签、收藏、继续播放、选季+选集、整剧下载。
 * 对齐 iOS DramaDetailView；章节数据由回调层（module resolveChapters）注入。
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

    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onBack) { Text("‹ 返回") }
                Spacer(Modifier.weight(1f))
                TextButton(onClick = onShare) { Text("分享") }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                CoverImage(drama.coverUrl, drama.title,
                    Modifier.width(110.dp).aspectRatio(3f / 4f).clip(RoundedCornerShape(10.dp)))
                Spacer(Modifier.width(14.dp))
                Column(Modifier.weight(1f)) {
                    Text(drama.title.ifBlank { "短剧" }, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    Spacer(Modifier.height(6.dp))
                    val meta = listOf(
                        drama.score.takeIf { it.isNotBlank() }?.let { "评分 $it" } ?: "",
                        drama.year,
                        if (drama.totalEpisodes > 0) "共${drama.totalEpisodes}集" else "",
                        drama.source,
                    ).filter { it.isNotBlank() }.joinToString(" · ")
                    if (meta.isNotBlank()) Text(meta, fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (drama.tags.isNotEmpty()) {
                        Spacer(Modifier.height(8.dp))
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            drama.tags.forEach { tag ->
                                Text(tag, fontSize = 11.sp,
                                    modifier = Modifier
                                        .glassSurface(RoundedCornerShape(20.dp), elevation = 2.dp)
                                        .padding(horizontal = 10.dp, vertical = 4.dp))
                            }
                        }
                    }
                }
            }
            if (drama.desc.isNotBlank()) {
                Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) {
                    Text(drama.desc, fontSize = 14.sp,
                        maxLines = if (expanded) Int.MAX_VALUE else 3,
                        overflow = TextOverflow.Ellipsis)
                    TextButton(onClick = { expanded = !expanded }) {
                        Text(if (expanded) "收起" else "展开简介")
                    }
                }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(onClick = {
                    onPlay(if (lastChapterIndex in chapters.indices) lastChapterIndex else 0)
                }, Modifier.weight(1f), enabled = chapters.isNotEmpty()) {
                    Text(when {
                        lastChapterIndex in chapters.indices && lastPositionMs > 0 ->
                            "▶ 继续播放 ${chapters[lastChapterIndex].title}"
                        chapters.isNotEmpty() -> "▶ 播放第1集"
                        else -> "▶ 播放"
                    }, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                OutlinedButton(onClick = onToggleFavorite) {
                    Text(if (isFavorite) "★ 已收藏" else "☆ 收藏")
                }
                OutlinedButton(onClick = onDownloadAll, enabled = chapters.isNotEmpty()) {
                    Text("下载全集")
                }
            }
            Spacer(Modifier.height(16.dp))
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text("选集", fontSize = 17.sp, fontWeight = FontWeight.Bold)
                if (chapters.isNotEmpty()) Text("  ${chapters.size}集", fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.weight(1f))
                TextButton(onClick = { descending = !descending }) {
                    Text(if (descending) "倒序" else "正序")
                }
            }
            if (seasons.size > 1) {
                FlowRow(Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    seasons.forEach { s ->
                        FilterChip(selected = s == season, onClick = { season = s },
                            label = { Text(s) })
                    }
                }
            }
        }
        item {
            when {
                loading && chapters.isEmpty() -> Box(
                    Modifier.fillMaxWidth().padding(40.dp), Alignment.Center) {
                    CircularProgressIndicator()
                }
                chapters.isEmpty() -> Text("暂无剧集，源可能还没更新或加载失败",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(16.dp))
                else -> FlowRow(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    visible.forEach { (index, chapter) ->
                        val isLast = index == lastChapterIndex
                        Box(Modifier
                            .tvFocusHighlight(RoundedCornerShape(12.dp))
                            .then(
                                if (isLast) {
                                    Modifier.clip(RoundedCornerShape(12.dp))
                                        .background(MaterialTheme.colorScheme.primary)
                                } else {
                                    Modifier.glassSurface(
                                        RoundedCornerShape(12.dp), elevation = 2.dp)
                                }
                            )
                            .combinedClickable(
                                onClick = { onPlay(index) },
                                onLongClick = { onDownloadChapter(index) },
                            )
                            .padding(horizontal = 12.dp, vertical = 9.dp)) {
                            Text(chapter.episodeLabel.ifBlank { "${index + 1}" },
                                color = if (isLast) MaterialTheme.colorScheme.onPrimary
                                    else MaterialTheme.colorScheme.onSurfaceVariant,
                                fontSize = 13.sp)
                        }
                    }
                }
            }
            if (chapters.isNotEmpty()) {
                Text("长按集数可单集下载",
                    fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp))
                TextButton(onClick = {
                    onDownloadChapter(if (lastChapterIndex in chapters.indices) lastChapterIndex else 0)
                }, Modifier.padding(horizontal = 8.dp)) { Text("下载这一集") }
            }
            Spacer(Modifier.height(96.dp))
        }
    }
}
