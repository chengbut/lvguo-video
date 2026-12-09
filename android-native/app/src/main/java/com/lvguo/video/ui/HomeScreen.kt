package com.lvguo.video.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.VerticalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL

/*
 * UI 层占位模型：字段与 iOS ModuleModels（DramaItem/ChapterItem/MediaVariant/
 * CatalogCategory）对应。module 层落地后只在回调层做 Models -> Ui* 映射。
 * rawJson 保留模块原始章节 JSON，resolveMedia 时原样回传（同 iOS ChapterItem.raw）。
 */
data class UiCategory(val id: String = "", val name: String = "")

data class UiDrama(
    val id: String = "", val source: String = "", val sourceId: String = "",
    val title: String = "", val desc: String = "", val coverUrl: String = "",
    val totalEpisodes: Int = 0, val score: String = "", val year: String = "",
    val tags: List<String> = emptyList(), val watched: Boolean = false,
)

data class UiChapter(
    val id: String = "", val title: String = "", val episodeLabel: String = "",
    val season: String = "", val referer: String = "", val mediaType: String = "",
    val rawJson: String = "",
)

data class UiVariant(
    val id: String = "", val label: String = "", val url: String = "",
    val headers: Map<String, String> = emptyMap(), val isDefault: Boolean = false,
    /** CENC 解密密钥 hex（只在内存流转，不落盘不进日志；空 = 无加密）。 */
    val decryptionKeyHex: String = "",
    val quality: Int = 0,
)

data class PlayRequest(
    val drama: UiDrama, val chapters: List<UiChapter> = emptyList(),
    val chapterIndex: Int = 0, val variants: List<UiVariant> = emptyList(),
    val startPositionMs: Long = 0L,
    /** variants 属于哪一集（-1 = 尚无变体）；切集后旧变体不许串播。 */
    val variantsChapterIndex: Int = -1,
    /** 本地/文件源播放：每集一个直达变体，切集不走模块 resolve。 */
    val chapterVariants: List<UiVariant> = emptyList(),
)

enum class HomeMode { FEED, GRID }

/** 无 Coil 依赖的封面加载；失败/无图显示标题首字占位，横竖封面撑满裁切。 */
@Composable
fun CoverImage(url: String, title: String, modifier: Modifier = Modifier, blur: Boolean = false) {
    var bitmap by remember(url) { mutableStateOf<android.graphics.Bitmap?>(null) }
    LaunchedEffect(url) {
        if (url.isBlank()) return@LaunchedEffect
        bitmap = withContext(Dispatchers.IO) {
            runCatching {
                val conn = URL(url).openConnection() as HttpURLConnection
                conn.connectTimeout = 8000; conn.readTimeout = 8000
                conn.inputStream.use { BitmapFactory.decodeStream(it) }
            }.getOrNull()
        }
    }
    Box(modifier.background(MaterialTheme.colorScheme.surfaceVariant), Alignment.Center) {
        val bmp = bitmap
        if (bmp != null) Image(bmp.asImageBitmap(), title,
            Modifier.fillMaxSize().then(
                if (blur && android.os.Build.VERSION.SDK_INT >= 31) {
                    Modifier.graphicsLayer {
                        renderEffect = android.graphics.RenderEffect
                            .createBlurEffect(24f, 24f, android.graphics.Shader.TileMode.CLAMP)
                            .asComposeRenderEffect()
                    }
                } else {
                    Modifier
                }
            ),
            contentScale = ContentScale.Crop)
        else Text(title.take(2).ifBlank { "绿果" }, fontSize = 22.sp,
            fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
fun DramaCard(drama: UiDrama, progress: Float = 0f, blurCover: Boolean = false, onClick: () -> Unit) {
    // 对照 iOS CoverFrame+标题：封面 2:3 圆角 14 无玻璃外框，标题在封面下
    Column(Modifier.tvFocusHighlight(RoundedCornerShape(14.dp)).clickable { onClick() }) {
        Box {
            CoverImage(drama.coverUrl, drama.title,
                Modifier.fillMaxWidth().aspectRatio(2f / 3f).clip(RoundedCornerShape(14.dp)),
                blur = blurCover)
            if (progress > 0f) Box(Modifier.align(Alignment.BottomStart)
                .fillMaxWidth(progress.coerceIn(0f, 1f)).height(3.dp)
                .background(MaterialTheme.colorScheme.primary))
        }
        Spacer(Modifier.height(6.dp))
        Text(drama.title.ifBlank { "短剧" }, maxLines = 2, minLines = 2,
            fontSize = 13.sp, lineHeight = 16.sp,
            overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
        val sub = listOf(
            if (drama.totalEpisodes > 0) "共 ${drama.totalEpisodes} 集" else "",
            drama.score, drama.year,
        ).filter { it.isNotBlank() }.joinToString(" · ")
        if (sub.isNotBlank()) Text(sub, fontSize = 11.sp, maxLines = 1,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
fun EmptyState(text: String, actionLabel: String? = null, onAction: (() -> Unit)? = null) {
    Column(Modifier.fillMaxSize().padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center) {
        LvIconView(LvIcon.GRID, size = 44.dp,
            tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f))
        Spacer(Modifier.height(14.dp))
        Text(text, fontSize = 15.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (actionLabel != null && onAction != null) {
            Spacer(Modifier.height(12.dp))
            Box(Modifier.glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                .clickable { onAction() }
                .padding(horizontal = 20.dp, vertical = 10.dp)) {
                Text(actionLabel, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            }
        }
    }
}

@Composable
fun GlassIconButton(icon: LvIcon, onClick: () -> Unit) {
    Box(Modifier.size(36.dp).glassSurface(RoundedCornerShape(50), elevation = 2.dp)
        .clickable { onClick() }, contentAlignment = Alignment.Center) {
        LvIconView(icon, size = 18.dp, tint = MaterialTheme.colorScheme.onSurface)
    }
}

/** 首页：源名+搜索+分类+推荐流(竖滑一屏一条)/网格，对齐 iOS 2.4.1。 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun HomeScreen(
    sourceName: String,
    categories: List<UiCategory>,
    selectedCategoryId: String,
    items: List<UiDrama>,
    loading: Boolean,
    hasMore: Boolean,
    warning: String = "",
    initialMode: HomeMode = HomeMode.FEED,
    onCategory: (UiCategory) -> Unit = {},
    onSearch: (String) -> Unit = {},
    searchResults: List<UiDrama> = emptyList(),
    searchHistory: List<String> = emptyList(),
    onOpenDrama: (UiDrama) -> Unit = {},
    /** 点推荐流「播放」进全屏，带当前进度续播。 */
    onPlayFeed: (UiDrama, Long) -> Unit = { _, _ -> },
    onRefresh: () -> Unit = {},
    onLoadMore: () -> Unit = {},
    onModeChange: (HomeMode) -> Unit = {},
    /** 推荐流：已 resolve 的第 1 集变体 / 取流错误 / 取流中（dramaId 为键）。 */
    feedVariants: Map<String, List<UiVariant>> = emptyMap(),
    feedErrors: Map<String, String> = emptyMap(),
    feedLoadingIds: Set<String> = emptySet(),
    /** 当前页变化：数据层 resolve 当前页并预取下一条、临近末尾分页。 */
    onFeedPageChanged: (Int) -> Unit = {},
    onFeedRetry: (UiDrama) -> Unit = {},
    onFeedProgress: (UiDrama, Long, Long) -> Unit = { _, _, _ -> },
    blurCovers: Boolean = false,
) {
    var mode by remember(initialMode) { mutableStateOf(initialMode) }
    var searching by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    val columns = gridColumns() // span lambda 非 Composable，先捕获列数
    Column(Modifier.fillMaxSize()) {
        // 对照 iOS 页头：源名玻璃胶囊 + 玻璃圆钮（搜索/模式/刷新），无文字按钮
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically) {
            if (sourceName.isNotBlank()) {
                Box(Modifier.height(36.dp).glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                    .padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                    Text(sourceName, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, color = MaterialTheme.colorScheme.onSurface)
                }
            } else {
                Text("绿果视频", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            }
            Spacer(Modifier.weight(1f))
            GlassIconButton(if (searching) LvIcon.CLOSE else LvIcon.SEARCH) { searching = !searching }
            Spacer(Modifier.size(8.dp))
            GlassIconButton(if (mode == HomeMode.FEED) LvIcon.GRID else LvIcon.PLAY) {
                mode = if (mode == HomeMode.FEED) HomeMode.GRID else HomeMode.FEED
                onModeChange(mode)
            }
            Spacer(Modifier.size(8.dp))
            GlassIconButton(LvIcon.REFRESH) { onRefresh() }
        }
        if (searching) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)
                .glassSurface(RoundedCornerShape(24.dp), elevation = 3.dp)
                .padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(query, { query = it }, Modifier.weight(1f),
                    placeholder = { Text("搜剧名") }, singleLine = true)
                Spacer(Modifier.size(8.dp))
                Button(onClick = { if (query.isNotBlank()) onSearch(query.trim()) }) {
                    Text("搜")
                }
            }
            if (searchHistory.isNotEmpty()) {
                LazyRow(Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(searchHistory) { h ->
                        GlassChip(h) { query = h; onSearch(h) }
                    }
                }
            }
            if (searchResults.isEmpty()) EmptyState(if (loading) "搜索中…" else "输入剧名搜索当前源")
            else LazyVerticalGrid(GridCells.Fixed(columns), Modifier.fillMaxSize(),
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 96.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)) {
                items(searchResults, key = { it.id }) { DramaCard(it, blurCover = blurCovers) { onOpenDrama(it) } }
            }
            return@Column
        }
        if (categories.isNotEmpty()) {
            LazyRow(Modifier.padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(categories, key = { it.id }) { c ->
                    GlassChip(c.name, selected = c.id == selectedCategoryId) {
                        onCategory(c)
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
        }
        if (warning.isNotBlank()) Text(warning, fontSize = 13.sp,
            color = MaterialTheme.colorScheme.error,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
        when {
            loading && items.isEmpty() -> Box(Modifier.fillMaxSize(), Alignment.Center) {
                CircularProgressIndicator()
            }
            items.isEmpty() -> EmptyState("当前源暂无内容，换个源或刷新试试", "刷新", onRefresh)
            mode == HomeMode.FEED -> {
                // 首条变化（切分类/换源/刷新出新内容）时 pager 回到第一页
                key(items.firstOrNull()?.id, selectedCategoryId) {
                    val pager = rememberPagerState(pageCount = { items.size })
                    LaunchedEffect(pager.currentPage, items.size) {
                        onFeedPageChanged(pager.currentPage)
                    }
                    VerticalPager(pager, Modifier.fillMaxSize()) { page ->
                        val drama = items[page]
                        // 只播当前页：非当前页只显示封面，不建播放器
                        FeedPage(
                            drama = drama,
                            isCurrent = page == pager.currentPage,
                            variant = feedVariants[drama.id]
                                ?.firstOrNull { it.isDefault }
                                ?: feedVariants[drama.id]?.firstOrNull(),
                            resolveError = feedErrors[drama.id] ?: "",
                            resolving = drama.id in feedLoadingIds,
                            onPlayFeed = onPlayFeed,
                            onOpenDrama = onOpenDrama,
                            onRetry = { onFeedRetry(drama) },
                            onProgress = { pos, dur -> onFeedProgress(drama, pos, dur) },
                        )
                    }
                }
            }
            else -> LazyVerticalGrid(GridCells.Fixed(columns), Modifier.fillMaxSize(),
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 96.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)) {
                items(items, key = { it.id }) { DramaCard(it, blurCover = blurCovers) { onOpenDrama(it) } }
                if (hasMore) item(span = { GridItemSpan(columns) }) {
                    Box(Modifier.fillMaxWidth().padding(8.dp), Alignment.Center) {
                        if (loading) CircularProgressIndicator()
                        else Box(Modifier.fillMaxWidth()
                            .glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                            .clickable { onLoadMore() }
                            .padding(vertical = 10.dp),
                            contentAlignment = Alignment.Center) {
                            Text("加载更多", fontSize = 15.sp)
                        }
                    }
                }
            }
        }
    }
}

/**
 * 推荐流一页：当前页自动 resolve（数据层）并 ExoPlayer 播放（正常声音、
 * 循环第 1 集），滑走即暂停释放；取流/播放失败显示封面 + 重试；
 * 点画面暂停/继续，点「播放」带进度进全屏续播。
 */
@OptIn(UnstableApi::class)
@Composable
private fun FeedPage(
    drama: UiDrama,
    isCurrent: Boolean,
    variant: UiVariant?,
    resolveError: String,
    resolving: Boolean,
    onPlayFeed: (UiDrama, Long) -> Unit,
    onOpenDrama: (UiDrama) -> Unit,
    onRetry: () -> Unit,
    onProgress: (Long, Long) -> Unit,
) {
    val context = LocalContext.current
    var playError by remember(drama.id) { mutableStateOf("") }
    var retryTick by remember(drama.id) { mutableIntStateOf(0) }
    var userPaused by remember(drama.id) { mutableStateOf(false) }
    // 进度只在点「播放」/离开时读，不参与重组
    val positionMs = remember(drama.id) { mutableLongStateOf(0L) }
    val errorText = playError.ifEmpty { resolveError }
    val showPlayer = isCurrent && variant != null && playError.isEmpty()

    val player = if (showPlayer) {
        remember(drama.id, variant?.url, retryTick) {
            ExoPlayer.Builder(context).build().apply {
                repeatMode = Player.REPEAT_MODE_ONE
                volume = 1f
                playWhenReady = true
            }
        }
    } else {
        null
    }

    if (player != null && variant != null) {
        DisposableEffect(player, variant.url) {
            val listener = object : Player.Listener {
                override fun onPlayerError(error: PlaybackException) {
                    playError = error.message ?: "播放失败"
                }
            }
            player.addListener(listener)
            player.setMediaSource(mediaSourceFor(context, variant))
            player.prepare()
            // 滑回这一页/重试时从离开的进度续播，不从头播
            if (positionMs.longValue > 0) player.seekTo(positionMs.longValue)
            player.playWhenReady = !userPaused
            onDispose {
                // 滑走/进全屏/切 tab：记进度后暂停释放，只播当前页
                val pos = player.currentPosition.coerceAtLeast(0)
                val dur = player.duration.takeIf { it > 0 } ?: 0L
                if (pos > 0) onProgress(pos, dur)
                player.removeListener(listener)
                player.pause()
                player.release()
            }
        }
        LaunchedEffect(player) {
            while (true) {
                positionMs.longValue = player.currentPosition.coerceAtLeast(0)
                delay(500)
            }
        }
        // 退后台暂停、回前台续播（用户手动暂停的不自动续）
        val lifecycleOwner = LocalLifecycleOwner.current
        DisposableEffect(lifecycleOwner, player) {
            val observer = LifecycleEventObserver { _, event ->
                when (event) {
                    Lifecycle.Event.ON_PAUSE -> player.pause()
                    Lifecycle.Event.ON_RESUME -> if (!userPaused) player.play()
                    else -> Unit
                }
            }
            lifecycleOwner.lifecycle.addObserver(observer)
            onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
        }
    }

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        if (player != null) {
            AndroidView(
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        this.player = player
                        useController = false
                        setResizeMode(AspectRatioFrameLayout.RESIZE_MODE_FIT)
                    }
                },
                update = { it.player = player },
                modifier = Modifier.fillMaxSize().clickable {
                    userPaused = !userPaused
                    if (userPaused) player.pause() else player.play()
                },
            )
            if (userPaused) {
                Box(Modifier.align(Alignment.Center).size(72.dp)
                    .background(Color.Black.copy(alpha = 0.45f), RoundedCornerShape(50)),
                    contentAlignment = Alignment.Center) {
                    LvIconView(LvIcon.PAUSE, size = 34.dp, tint = Color.White)
                }
            }
        } else {
            CoverImage(drama.coverUrl, drama.title, Modifier.fillMaxSize())
            when {
                isCurrent && errorText.isNotEmpty() -> Column(
                    Modifier.align(Alignment.Center).padding(24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(
                        "播放失败：$errorText", color = Color.White, fontSize = 13.sp,
                        modifier = Modifier.background(
                            Color.Black.copy(alpha = 0.55f), RoundedCornerShape(8.dp)
                        ).padding(10.dp),
                    )
                    Spacer(Modifier.height(10.dp))
                    Button(onClick = {
                        playError = ""
                        retryTick++
                        onRetry()
                    }) { Text("重试") }
                }
                isCurrent && (resolving || variant == null) -> CircularProgressIndicator(
                    color = Color.White, modifier = Modifier.align(Alignment.Center)
                )
            }
        }
        Column(
            Modifier.align(Alignment.BottomStart).fillMaxWidth()
                .padding(start = 12.dp, end = 12.dp, top = 12.dp, bottom = 84.dp)
                .glassSurface(RoundedCornerShape(22.dp))
                .background(Color.Black.copy(alpha = 0.35f), RoundedCornerShape(22.dp))
                .padding(16.dp)
        ) {
            Text(
                drama.title, color = Color.White, fontSize = 19.sp,
                fontWeight = FontWeight.Bold, maxLines = 2,
            )
            if (drama.desc.isNotBlank()) Text(
                drama.desc, color = Color.White, fontSize = 13.sp, maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(onClick = { onPlayFeed(drama, positionMs.longValue) }) {
                    LvIconView(LvIcon.PLAY, size = 14.dp, tint = Color.White)
                    Spacer(Modifier.size(6.dp))
                    Text("播放", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                }
                OutlinedButton(onClick = { onOpenDrama(drama) }) {
                    Text(
                        if (drama.totalEpisodes > 0) "选集 · 共${drama.totalEpisodes}集"
                        else "详情"
                    )
                }
            }
        }
        if (drama.watched) Text(
            "看过", color = Color.White, fontSize = 11.sp,
            modifier = Modifier.align(Alignment.TopEnd).padding(14.dp)
                .background(Color.Black.copy(alpha = 0.5f), RoundedCornerShape(4.dp))
                .padding(horizontal = 6.dp, vertical = 2.dp),
        )
    }
}
