package com.lvguo.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import com.lvguo.video.data.FileSource
import com.lvguo.video.data.LibraryStore
import com.lvguo.video.data.MetaCandidate
import com.lvguo.video.data.ScrapedEpisode
import com.lvguo.video.data.ScrapedShow
import com.lvguo.video.data.metaSourceLabel
import kotlinx.coroutines.launch

/**
 * 片库界面组（对齐 iOS Views/LibraryViews.swift，Batch 5）：
 * 首页文件模式的海报墙、剧目详情（集列表+播放）、手动改绑、
 * 片库设置（TMDB Key + 可刮削文件夹）。
 */

@Composable
private fun LibTopBar(
    title: String,
    onBack: () -> Unit,
    trailing: @Composable () -> Unit = {},
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(44.dp)
                .glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                .semantics {
                    role = Role.Button
                    contentDescription = "返回"
                }
                .clickable { onBack() },
            contentAlignment = Alignment.Center,
        ) {
            LvIconView(
                LvIcon.CHEVRON_LEFT, size = 18.dp,
                tint = MaterialTheme.colorScheme.onSurface,
            )
        }
        Spacer(Modifier.width(10.dp))
        Text(
            title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        trailing()
    }
}

/**
 * 首页片库区：当前源已刮削剧目的海报墙（两列瀑布流、奇偶
 * 分列定死，同 iOS LibrarySectionView）+ 刮削进度行。
 */
@Composable
fun LibrarySection(
    source: FileSource,
    shows: List<ScrapedShow>,
    library: LibraryStore,
    onOpenShow: (ScrapedShow) -> Unit,
    onOpenSettings: () -> Unit,
    onBrowseFiles: () -> Unit,
) {
    Column(
        Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text("片库", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            Text(
                source.name, fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            TextButton(
                onClick = onOpenSettings,
                modifier = Modifier.heightIn(min = 44.dp),
            ) { Text("片库设置", fontSize = 15.sp) }
            // iOS「浏览文件」: subheadline medium 15、h12、minH44、
            // primary 0.06 胶囊（非玻璃）
            Box(
                Modifier.heightIn(min = 44.dp)
                    .background(
                        MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f),
                        RoundedCornerShape(50),
                    )
                    .clickable { onBrowseFiles() }
                    .padding(horizontal = 12.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    "浏览文件", fontSize = 15.sp,
                    fontWeight = FontWeight.Medium,
                )
            }
        }
        val job = library.activeScrapeJob
        if (job != null && job.source.id == source.id) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp)
                Text(
                    "刮削中：${job.folderName} · ${job.phase}" +
                        if (library.queuedScrapeCount > 0) {
                            "（另有 ${library.queuedScrapeCount} 个排队）"
                        } else {
                            ""
                        },
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    modifier = Modifier.weight(1f),
                )
                TextButton(
                    onClick = { library.cancelAllScrapes() },
                    modifier = Modifier.heightIn(min = 44.dp),
                ) {
                    Text(
                        "取消", fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                    )
                }
            }
        } else {
            library.lastScrapeNote?.let { note ->
                Text(
                    note, fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                )
            }
        }
        val (left, right) = remember(shows) {
            shows.filterIndexed { index, _ -> index % 2 == 0 } to
                shows.filterIndexed { index, _ -> index % 2 == 1 }
        }
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.Top,
        ) {
            Column(
                Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                left.forEach { show ->
                    LibraryPosterCell(show) { onOpenShow(show) }
                }
            }
            Column(
                Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                right.forEach { show ->
                    LibraryPosterCell(show) { onOpenShow(show) }
                }
            }
        }
    }
}

/** 海报格：封面 + 剧名 + 集数（未匹配带橙色标记，同 iOS）。 */
@Composable
private fun LibraryPosterCell(show: ScrapedShow, onClick: () -> Unit) {
    // iOS VariableCoverFrame：真实比例撑高，未载入 2:3 占位，
    // 钳制 2:3～16:9，圆角 10
    var coverAspect by remember(show.coverURL) { mutableStateOf(2f / 3f) }
    // 比例走 CoverImage 的 onBitmapRatio 回报：旧版这里自己再
    // load 一次与 CoverImage 内部加载重复（靠在途合并才没双下）
    val ratioCallback = remember(show.coverURL) {
        { ratio: Float ->
            coverAspect = ratio.coerceIn(2f / 3f, 16f / 9f)
        }
    }
    Column(
        Modifier.fillMaxWidth().clickable { onClick() },
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        CoverImage(
            show.coverURL, show.title,
            Modifier.fillMaxWidth().aspectRatio(coverAspect)
                .clip(RoundedCornerShape(10.dp)),
            onBitmapRatio = ratioCallback,
        )
        Text(
            show.title, fontSize = 15.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        Text(
            if (show.metaSource.isEmpty()) {
                "未匹配 · ${show.episodes.size} 个文件"
            } else {
                "共 ${show.episodes.size} 集"
            },
            fontSize = 12.sp,
            color = if (show.metaSource.isEmpty()) {
                Color(0xFFF59E0B)
            } else {
                MaterialTheme.colorScheme.onSurfaceVariant
            },
            maxLines = 1,
        )
    }
}

/**
 * 片库剧目页：封面头 + 简介 + 按季集列表，点集播放绑定文件；
 * 菜单可重新匹配、重刮此文件夹、从片库移除（同 iOS）。
 */
@Composable
fun LibraryShowScreen(
    show: ScrapedShow?,
    onBack: () -> Unit,
    onPlay: (ScrapedShow, List<ScrapedEpisode>, Int) -> Unit,
    onRebind: (ScrapedShow) -> Unit,
    onRescrape: (ScrapedShow) -> Unit,
    onRemove: (ScrapedShow) -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    var infoNote by remember { mutableStateOf<String?>(null) }
    Column(Modifier.fillMaxSize().lvEntrance()) {
        LibTopBar(show?.title ?: "片库", onBack) {
            if (show != null) {
                Box {
                    TextButton(
                        onClick = { menuOpen = true },
                        modifier = Modifier.heightIn(min = 44.dp),
                    ) {
                        Text("更多", fontSize = 17.sp)
                    }
                    DropdownMenu(modifier = Modifier.hapticTouch(), containerColor = MaterialTheme.colorScheme.surface.copy(alpha = 0.84f), shape = RoundedCornerShape(20.dp),
                        expanded = menuOpen,
                        onDismissRequest = { menuOpen = false },
                    ) {
                        DropdownMenuItem(
                            text = { Text("重新匹配") },
                            onClick = {
                                menuOpen = false
                                onRebind(show)
                            },
                        )
                        DropdownMenuItem(
                            text = { Text("重刮此文件夹") },
                            onClick = {
                                menuOpen = false
                                infoNote = "已开始后台重刮「${show.folderName}」"
                                onRescrape(show)
                            },
                        )
                        DropdownMenuItem(
                            text = { Text("从片库移除") },
                            onClick = {
                                menuOpen = false
                                onRemove(show)
                                onBack()
                            },
                        )
                    }
                }
            }
        }
        if (show == null) {
            EmptyState(
                "这部剧已不在片库",
                description = "它可能已被移除或重新刮削替换。",
            )
            return@Column
        }
        val grouped = remember(show) {
            show.seasons.map { season ->
                season to show.episodesInSeason(season)
            }
        }
        val flat = remember(grouped) { grouped.flatMap { it.second } }
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 96.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            // 封面头（同 iOS header）：主题色 0.08 底 + primary
            // 0.06 描边、圆角 20，内容层不用玻璃
            Box(
                Modifier.fillMaxWidth()
                    .background(
                        MaterialTheme.colorScheme.primary.copy(alpha = 0.08f),
                        RoundedCornerShape(20.dp),
                    )
                    .border(
                        1.dp,
                        MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f),
                        RoundedCornerShape(20.dp),
                    ),
            ) {
                Row(
                    Modifier.padding(14.dp),
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    CoverImage(
                        show.coverURL, show.title,
                        Modifier.size(width = 100.dp, height = 150.dp)
                            .clip(RoundedCornerShape(14.dp)),
                        maxPixelSize = 384,
                    )
                    Column(
                        Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            show.title, fontSize = 17.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        if (show.originalTitle.isNotEmpty() &&
                            show.originalTitle != show.title
                        ) {
                            Text(
                                show.originalTitle, fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Text(
                            listOf(
                                show.year,
                                "共 ${show.episodes.size} 集",
                                metaSourceLabel(show.metaSource),
                            ).filter { it.isNotEmpty() }
                                .joinToString(" · "),
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        if (show.overview.isNotEmpty()) {
                            Text(
                                show.overview, fontSize = 12.sp, lineHeight = 16.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                                maxLines = 6,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
            infoNote?.let {
                Text(
                    it, fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (show.metaSource.isEmpty()) {
                Text(
                    "这部还没匹配到封面信息（按文件夹名展示）。" +
                        "点右上角菜单「重新匹配」可手动选正确的剧目。",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            grouped.forEach { (season, episodes) ->
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (grouped.size > 1) {
                        Text(
                            "第 $season 季", fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                    episodes.forEach { episode ->
                        Row(
                            Modifier.fillMaxWidth().clickable {
                                val index = flat.indexOfFirst {
                                    it.id == episode.id
                                }
                                if (index >= 0) onPlay(show, flat, index)
                            }.heightIn(min = 44.dp)
                                .padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Text(
                                "${episode.number}", fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.width(30.dp),
                            )
                            Column(
                                Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                Text(
                                    episode.title.ifEmpty {
                                        "第 ${episode.number} 集"
                                    },
                                    fontSize = 15.sp, maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    episode.fileName, fontSize = 11.sp,
                                    color = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            LvIconView(
                                LvIcon.PLAY, size = 17.dp,
                                tint = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * 重新匹配页：改搜索词重搜，五源结果合并列出，点一条即
 * 套用（元数据 + 集标题），文件绑定不动（同 iOS）。
 */
@Composable
fun RebindShowScreen(
    show: ScrapedShow,
    hasTmdbKey: Boolean,
    onSearch: suspend (String) -> List<MetaCandidate>,
    onApply: suspend (MetaCandidate) -> Unit,
    onBack: () -> Unit,
) {
    var query by remember(show.id) { mutableStateOf(show.queryTitle) }
    var candidates by remember(show.id) {
        mutableStateOf<List<MetaCandidate>>(emptyList())
    }
    var searching by remember { mutableStateOf(false) }
    var applying by remember { mutableStateOf(false) }
    var searched by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun search() {
        if (query.isEmpty() || searching) return
        searching = true
        scope.launch {
            candidates = runCatching { onSearch(query) }
                .getOrDefault(emptyList())
            searched = true
            searching = false
        }
    }

    LaunchedEffect(show.id) { search() }

    Column(Modifier.fillMaxSize().lvEntrance()) {
        LibTopBar("重新匹配", onBack) {
            TextButton(
                onClick = onBack,
                modifier = Modifier.heightIn(min = 44.dp),
            ) { Text("取消", fontSize = 17.sp) }
        }
        Column(
            Modifier.fillMaxSize()
                .padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 96.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 44.dp)
                    .background(
                        MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f),
                        RoundedCornerShape(12.dp),
                    )
                    .border(
                        1.dp,
                        MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f),
                        RoundedCornerShape(12.dp),
                    )
                    .padding(start = 12.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                BasicTextField(
                    value = query,
                    onValueChange = { query = it },
                    singleLine = true,
                    textStyle = TextStyle(
                        fontSize = 17.sp,
                        color = MaterialTheme.colorScheme.onSurface,
                    ),
                    cursorBrush = SolidColor(
                        MaterialTheme.colorScheme.primary,
                    ),
                    modifier = Modifier.weight(1f),
                    decorationBox = { inner ->
                        Box {
                            if (query.isEmpty()) {
                                Text(
                                    "输入正确的剧名搜索", fontSize = 17.sp,
                                    color = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                )
                            }
                            inner()
                        }
                    },
                )
                TextButton(
                    onClick = { search() },
                    enabled = !searching && query.isNotEmpty(),
                    modifier = Modifier.heightIn(min = 44.dp),
                ) { Text("搜索", fontSize = 17.sp) }
            }
            if (!hasTmdbKey) {
                Text(
                    "未填 TMDB Key，当前走豆瓣/猫眼/Bangumi/Bilibili " +
                        "匹配；填 Key 后 TMDB 优先。",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (searching || applying) {
                Box(Modifier.fillMaxWidth(), Alignment.Center) {
                    CircularProgressIndicator()
                }
            }
            if (searched && candidates.isEmpty() && !searching) {
                Text(
                    "没有搜到结果，换个剧名试试（用中文名或原名）。",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            LazyColumn(
                Modifier.fillMaxSize(),
                verticalArrangement = Arrangement.spacedBy(0.dp),
            ) {
                items(candidates, key = { it.id }) { candidate ->
                    Row(
                        Modifier.fillMaxWidth().clickable(enabled = !applying) {
                            applying = true
                            scope.launch {
                                runCatching { onApply(candidate) }
                                applying = false
                                onBack()
                            }
                        }.heightIn(min = 44.dp)
                            .padding(vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        CoverImage(
                            candidate.coverURL, candidate.title,
                            Modifier.size(width = 40.dp, height = 60.dp)
                                .clip(RoundedCornerShape(6.dp)),
                            // 40×60dp 显示位不解 512px 大图
                            maxPixelSize = 192,
                        )
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Text(
                                candidate.title, fontSize = 15.sp,
                                fontWeight = FontWeight.Medium,
                            )
                            Text(
                                listOf(
                                    candidate.year,
                                    if (candidate.kind == "movie") {
                                        "电影"
                                    } else {
                                        "剧集"
                                    },
                                    metaSourceLabel(candidate.source),
                                    candidate.originalTitle,
                                ).filter { it.isNotEmpty() }
                                    .joinToString(" · "),
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    HorizontalDivider(
                        color = MaterialTheme.colorScheme.onSurface
                            .copy(alpha = 0.08f),
                    )
                }
            }
        }
    }
}

/**
 * 片库设置：TMDB API Key（多 Key、掩码后 4 位）+ 可刮削
 * 文件夹（持续名单）+ Bangumi 说明（同 iOS LibrarySettingsView）。
 */
@Composable
fun LibrarySettingsScreen(
    source: FileSource,
    tmdbApiKeys: List<String>,
    watchedFolders: List<Map<String, String>>,
    onAddKey: (String) -> Unit,
    onRemoveKey: (String) -> Unit,
    onRemoveWatched: (String) -> Unit,
    onAddFolder: () -> Unit,
    onBack: () -> Unit,
) {
    var keyText by remember { mutableStateOf("") }
    Column(Modifier.fillMaxSize().lvEntrance()) {
        LibTopBar("片库设置", onBack) {
            TextButton(
                onClick = onBack,
                modifier = Modifier.heightIn(min = 44.dp),
            ) { Text("完成", fontSize = 17.sp) }
        }
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 96.dp),
            verticalArrangement = Arrangement.spacedBy(24.dp),
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    "TMDB API Key（自加，可多个）", fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                GlassCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) {
                        if (tmdbApiKeys.isEmpty()) {
                            Text(
                                "还没加 Key。", fontSize = 13.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                        tmdbApiKeys.forEach { key ->
                            Row(
                                Modifier.fillMaxWidth()
                                    .heightIn(min = 44.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    maskedKey(key), fontSize = 17.sp,
                                    modifier = Modifier.weight(1f),
                                )
                                TextButton(
                                    onClick = { onRemoveKey(key) },
                                    modifier = Modifier.heightIn(min = 44.dp),
                                ) {
                                    Text(
                                        "删除", fontSize = 17.sp,
                                        color = MaterialTheme.colorScheme.error,
                                    )
                                }
                            }
                        }
                        Row(
                            Modifier.heightIn(min = 44.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            BasicTextField(
                                value = keyText,
                                onValueChange = { keyText = it },
                                singleLine = true,
                                visualTransformation =
                                    PasswordVisualTransformation(),
                                keyboardOptions = KeyboardOptions(
                                    keyboardType = KeyboardType.Password,
                                ),
                                textStyle = TextStyle(
                                    fontSize = 17.sp,
                                    color = MaterialTheme.colorScheme
                                        .onSurface,
                                ),
                                cursorBrush = SolidColor(
                                    MaterialTheme.colorScheme.primary,
                                ),
                                modifier = Modifier.weight(1f),
                                decorationBox = { inner ->
                                    Box {
                                        if (keyText.isEmpty()) {
                                            Text(
                                                "粘贴 TMDB API Key（v3）",
                                                fontSize = 17.sp,
                                                color = MaterialTheme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                            )
                                        }
                                        inner()
                                    }
                                },
                            )
                            TextButton(
                                onClick = {
                                    onAddKey(keyText)
                                    keyText = ""
                                },
                                enabled = keyText.trim().isNotEmpty(),
                                modifier = Modifier.heightIn(min = 44.dp),
                            ) { Text("添加", fontSize = 17.sp) }
                        }
                    }
                }
                Text(
                    "在 themoviedb.org 注册后到「设置 → API」免费申请" +
                        "（v3 版 Key）。自加的 Key 按顺序尝试、只存在" +
                        "这台设备上；不填则只走 Bangumi 等其余源。" +
                        "列表只显示后 4 位。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    "可刮削的文件夹", fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                GlassCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) {
                        if (watchedFolders.isEmpty()) {
                            Text(
                                "还没加文件夹。", fontSize = 13.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                        }
                        watchedFolders.forEach { folder ->
                            Row(
                                Modifier.fillMaxWidth()
                                    .heightIn(min = 44.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp),
                            ) {
                                LvIconView(
                                    LvIcon.FOLDER, size = 17.dp,
                                    tint = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                )
                                Text(
                                    folder["folderName"] ?: "",
                                    fontSize = 17.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                                TextButton(
                                    onClick = {
                                        onRemoveWatched(
                                            folder["folderRef"] ?: ""
                                        )
                                    },
                                    modifier = Modifier.heightIn(min = 44.dp),
                                ) {
                                    Text(
                                        "删除", fontSize = 17.sp,
                                        color = MaterialTheme.colorScheme
                                            .error,
                                    )
                                }
                            }
                        }
                        Row(
                            Modifier.fillMaxWidth()
                                .heightIn(min = 44.dp)
                                .clickable { onAddFolder() },
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            LvIconView(
                                LvIcon.PLUS, size = 17.dp,
                                tint = MaterialTheme.colorScheme.primary,
                            )
                            Text(
                                "添加文件夹", fontSize = 17.sp,
                                color = MaterialTheme.colorScheme.primary,
                            )
                        }
                    }
                }
                Text(
                    "只刮这里列出的文件夹。移出后不再自动回查新文件，" +
                        "已入库的剧目不受影响。添加后在文件夹里长按选" +
                        "「刮削此文件夹」。",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    "Bangumi", fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                GlassCard(Modifier.fillMaxWidth()) {
                    Text(
                        "Bangumi（动漫补源）免 Key、免设置，刮削时自动" +
                            "使用。TMDB 连接不通时也会自动转 Bangumi，" +
                            "不会卡住。",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(
                            horizontal = 16.dp, vertical = 11.dp,
                        ),
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
        }
    }
}

/** Key 掩码：只显示后 4 位（同 iOS maskedKey）。 */
private fun maskedKey(key: String): String =
    if (key.length > 4) "••••" + key.takeLast(4) else "••••"
