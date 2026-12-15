package com.lvguo.video.ui

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed as lazyItemsIndexed
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.itemsIndexed as staggeredItemsIndexed
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.pager.PageSize
import androidx.compose.foundation.pager.PagerDefaults
import androidx.compose.foundation.pager.VerticalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.text.input.ImeAction
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.delay
import com.lvguo.video.playback.MpvEngine
import com.lvguo.video.data.FileSource
import com.lvguo.video.data.LibraryStore
import com.lvguo.video.data.ScrapedShow
import com.lvguo.video.data.UiRankingItem
import com.lvguo.video.module.RankingBoard

/*
 * UI 层占位模型：字段与 iOS ModuleModels（DramaItem/ChapterItem/MediaVariant/
 * CatalogCategory）对应。module 层落地后只在回调层做 Models -> Ui* 映射。
 * rawJson 保留模块原始章节 JSON，resolveMedia 时原样回传（同 iOS ChapterItem.raw）。
 */
data class UiCategory(
    val id: String = "", val name: String = "",
    val group: String = "", // 308 模块分组，弹窗按组展示
)

// 285 @Immutable：tags/headers 构造后从不原地改（全仓只读），
// 标注后 FeedPage/DramaCard 参数判稳，滑动期父级重组
// （预取回填 variants 映射等）不再连带三页全量重组
@Immutable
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

@Immutable
data class UiVariant(
    val id: String = "", val label: String = "", val url: String = "",
    val headers: Map<String, String> = emptyMap(), val isDefault: Boolean = false,
    /** CENC 解密密钥 hex（只在内存流转，不落盘不进日志；空 = 无加密）。 */
    val decryptionKeyHex: String = "",
    val quality: Int = 0,
    /**
     * CENC tenc 默认 KID hex（VariantGate 探针从 MP4 头解析，只在
     * 内存流转、不进日志）。ClearKey JWK 的 kid 必须与流里 tenc
     * 的 KID 一致，全零 kid 会被 MediaDrm 拒解密（黑屏无声）。
     * 空 = 未探到，注入时回落全零。
     */
    val decryptionKidHex: String = "",
    /** VariantGate 探针可达结论：false = 明确不可达（如 403），
     *  恢复链/推荐流换源时绝不许再选它；null = 未探/未知。 */
    val probeReachable: Boolean? = null,
    /** VariantGate 探针容器结论（HLS/DASH/MP4/TS/UNKNOWN，空=未探）：
     *  带密钥时决定走 ClearKey（HLS/DASH）还是 libmpv（MP4）。 */
    val probeContainer: String = "",
    /** schm scheme_type（如 cenc/cbcs，空=未探到；只记方案名）。 */
    val decryptionScheme: String = "",
    /**
     * 模块已拉好的 HLS 播放列表文本（taiav 1.1.6 主 variant
     * playlist，相对密钥/分片已补绝对）。非空时播放器直接
     * 用文本建源、不再重拉列表（重拉走代理加密 HLS 易卡
     * 片头）。只在内存流转：含签名分片地址，绝不落盘
     * （CatalogCache 落盘清洗不带此字段）、不进日志。
     */
    val playlistText: String = "",
)

data class PlayRequest(
    val drama: UiDrama, val chapters: List<UiChapter> = emptyList(),
    val chapterIndex: Int = 0, val variants: List<UiVariant> = emptyList(),
    val startPositionMs: Long = 0L,
    /** variants 属于哪一集（-1 = 尚无变体）；切集后旧变体不许串播。 */
    val variantsChapterIndex: Int = -1,
    /** 本地/文件源播放：每集一个直达变体，切集不走模块 resolve。 */
    val chapterVariants: List<UiVariant> = emptyList(),
    /**
     * 文件源播放（Batch 4）：fileSourceId + 每集定位符 fileRefs。
     * 云盘直链有时效，只预取点播集（chapterVariants 对应位），
     * 切集时经 onChapterChange/onNeedVariants 现取（同 iOS 会话
     * onNext/onSelectEpisode 现取址）；进度按 progressKey 写
     * FileSourceStore。空 = 非文件源播放。
     */
    val fileSourceId: String = "",
    val fileRefs: List<String> = emptyList(),
)

enum class HomeMode { FEED, GRID }

/**
 * 封面图（对齐 iOS CoverImageView + CoverLoader）：走 CoverLoader 双层
 * 缓存 + 降采样 + 在途合并；命中内存缓存直接显示不淡入，网络载入
 * 淡入 0.25 秒；格子复用到新 URL 先撤旧图不串图。失败/无图显示标题
 * 首字占位。blur 为封面模糊判定结果（数据层 blursCover 算好传入）。
 */
@Composable
fun CoverImage(
    url: String,
    title: String,
    modifier: Modifier = Modifier,
    blur: Boolean = false,
    maxPixelSize: Int = 512,
    /** 横版视频完整显示（fit 留黑边，同播放页自动档）时
     * 封面同口径，避免首帧跳变；默认裁切填满不变。 */
    fit: Boolean = false,
    /** 图到位后回报真实宽高比（1.12 瀑布流钳制用）；null = 不需要。 */
    onBitmapRatio: ((Float) -> Unit)? = null,
) {
    var bitmap by remember(url) { mutableStateOf(CoverLoader.cached(url)) }
    var fadedIn by remember(url) {
        mutableStateOf(CoverLoader.cached(url) != null)
    }
    // 已按哪个尺寸请求过：格子复用到更大尺寸（网格 512→feed 720）
    // 时缓存里的小图不够清晰要补拉大图，但源图本身小于目标时
    // 不许反复请求，故记下已请求尺寸只补拉一次
    var requestedSize by remember(url) { mutableIntStateOf(0) }
    LaunchedEffect(url, maxPixelSize) {
        if (url.isBlank()) return@LaunchedEffect
        val current = bitmap
        val longEdge = current?.let { maxOf(it.width, it.height) } ?: 0
        if (current != null &&
            (longEdge >= maxPixelSize || requestedSize >= maxPixelSize)
        ) {
            return@LaunchedEffect
        }
        requestedSize = maxPixelSize
        val loaded = CoverLoader.load(url, maxPixelSize)
        if (loaded != null) {
            bitmap = loaded
            fadedIn = true
        }
    }
    LaunchedEffect(bitmap) {
        val bmp = bitmap
        if (bmp != null && bmp.height > 0) {
            onBitmapRatio?.invoke(bmp.width.toFloat() / bmp.height)
        }
    }
    val alphaState = animateFloatAsState(
        targetValue = if (fadedIn) 1f else 0f,
        animationSpec = tween(150, easing = LvMotion.standard), // 262 淡入缩短，滑动中少占帧
        label = "coverFade",
    )
    val alpha by alphaState
    // 285 淡入完成只翻转一次（derivedStateOf 不逐帧重组）：
    // 完成后撤 graphicsLayer，全屏海报不再常驻一层离屏合成，
    // pager 滑动时三页海报直接绘制少一层 GPU 合成
    val fadeDone by remember {
        derivedStateOf { alphaState.value >= 0.999f }
    }
    // API 31 以下无 RenderEffect：先缩成小图再放大显示，
    // 线性插值即毛玻璃效果，模糊判定不落空
    val shown = remember(bitmap, blur) {
        val bmp = bitmap
        if (bmp != null && blur &&
            android.os.Build.VERSION.SDK_INT < 31
        ) {
            Bitmap.createScaledBitmap(
                bmp,
                (bmp.width / 16).coerceAtLeast(1),
                (bmp.height / 16).coerceAtLeast(1),
                true,
            )
        } else {
            bmp
        }
    }
    val imageBitmap = remember(shown) { shown?.asImageBitmap() }
    val blurEffect = remember(blur) {
        if (blur && android.os.Build.VERSION.SDK_INT >= 31) {
            android.graphics.RenderEffect.createBlurEffect(
                // 262: 全屏海报模糊半径 24->16，pager 滑动逐帧
                // RenderEffect 成本降，毛玻璃观感仍在
                16f, 16f, android.graphics.Shader.TileMode.CLAMP,
            ).asComposeRenderEffect()
        } else {
            null
        }
    }
    // fit 时黑底续 feed 根容器/播放页黑边，不露灰面
    Box(
        modifier.background(
            if (fit) Color.Black
            else MaterialTheme.colorScheme.surfaceVariant,
        ),
        Alignment.Center,
    ) {
        val bmp = bitmap
        if (bmp != null && imageBitmap != null) {
            Image(
                // 封面是装饰图：剧名在相邻文本/胶囊里，读屏不重复念
                imageBitmap, null,
                Modifier.fillMaxSize().then(
                    if (!fadeDone || blurEffect != null) {
                        Modifier.graphicsLayer {
                            // alpha 在绘制相位读，淡入不逐帧重组整格
                            this.alpha = alpha
                            renderEffect = blurEffect
                        }
                    } else {
                        Modifier
                    }
                ),
                contentScale = if (fit) ContentScale.Fit
                else ContentScale.Crop,
            )
        } else {
            // iOS CoverFrameContent 占位：quaternary 底 + secondary 图标
            LvIconView(
                LvIcon.PLAY, size = 28.dp,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
fun DramaCard(
    drama: UiDrama,
    progress: Float = 0f,
    blurCover: Boolean = false,
    /** 瀑布流可变比例（1.12）：封面按真实比例钳制 0.55–0.9，未到位先 2:3。 */
    variableRatio: Boolean = false,
    onClick: () -> Unit,
) {
    var coverAspect by remember(drama.id, variableRatio) {
        mutableFloatStateOf(2f / 3f)
    }
    // 对照 iOS DramaCell：VStack spacing 6、封面 2:3 圆角 14
    // （瀑布流 VariableCoverFrame 圆角 10、比例钳制 2:3–16:9）、
    // 标题 footnote medium 13 预留两行、集数 caption2 11 secondary
    val coverRadius = if (variableRatio) 10.dp else 14.dp
    Column(Modifier.tvFocusHighlight(RoundedCornerShape(14.dp)).clickable { onClick() }) {
        Box {
            val ratioCallback = remember(variableRatio) {
                if (variableRatio) {
                    { ratio: Float ->
                        coverAspect = ratio.coerceIn(2f / 3f, 16f / 9f)
                    }
                } else {
                    null
                }
            }
            CoverImage(drama.coverUrl, drama.title,
                Modifier.fillMaxWidth()
                    .aspectRatio(if (variableRatio) coverAspect else 2f / 3f)
                    .clip(RoundedCornerShape(coverRadius)),
                blur = blurCover,
                onBitmapRatio = ratioCallback)
            if (progress > 0f) Box(Modifier.align(Alignment.BottomStart)
                .clip(RoundedCornerShape(
                    bottomStart = coverRadius, bottomEnd = coverRadius,
                ))
                .fillMaxWidth(progress.coerceIn(0f, 1f)).height(3.dp)
                .background(MaterialTheme.colorScheme.primary))
        }
        Spacer(Modifier.height(6.dp))
        Text(drama.title.ifBlank { "短剧" }, maxLines = 2, minLines = 2,
            fontSize = 13.sp, lineHeight = 18.sp,
            overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
        val sub = remember(drama.totalEpisodes, drama.score, drama.year) {
            listOf(
                if (drama.totalEpisodes > 0) "共 ${drama.totalEpisodes} 集" else "",
                drama.score, drama.year,
            ).filter { it.isNotBlank() }.joinToString(" · ")
        }
        if (sub.isNotBlank()) Text(sub, fontSize = 11.sp, lineHeight = 14.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
fun EmptyState(
    text: String,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
    description: String = "",
) {
    Column(Modifier.fillMaxSize().padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center) {
        LvIconView(LvIcon.GRID, size = 52.dp,
            tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f))
        Spacer(Modifier.height(16.dp))
        Text(text, fontSize = 20.sp, fontWeight = FontWeight.SemiBold,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            color = MaterialTheme.colorScheme.onSurface)
        if (description.isNotBlank()) {
            Spacer(Modifier.height(8.dp))
            Text(description, fontSize = 15.sp, lineHeight = 20.sp,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (actionLabel != null && onAction != null) {
            Spacer(Modifier.height(20.dp))
            Box(Modifier.tvFocusHighlight(RoundedCornerShape(50))
                .glassSurface(RoundedCornerShape(50), elevation = 2.dp, dense = true)
                .clickable { onAction() }
                .padding(horizontal = 20.dp, vertical = 12.dp)) {
                Text(actionLabel, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            }
        }
    }
}

@Composable
fun GlassIconButton(
    icon: LvIcon,
    size: androidx.compose.ui.unit.Dp = 44.dp,
    contentDescription: String? = null,
    // 307 嵌在玻璃胶囊内时关 dense，只留一层垫底防叠白
    dense: Boolean = true,
    onClick: () -> Unit,
) {
    // 视觉圆钮按 iOS 36/38，触控区补到 44（外层透明可点，
    // 玻璃圆居中不变大），读屏带名称+按钮角色
    Box(
        Modifier.size(maxOf(size, LvSpace.touch))
            .tvFocusHighlight(RoundedCornerShape(50))
            .semantics {
                role = Role.Button
                if (contentDescription != null) {
                    this.contentDescription = contentDescription
                }
            }
            .clickable { onClick() },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(size)
                .glassSurface(RoundedCornerShape(50), elevation = 2.dp, dense = dense),
            contentAlignment = Alignment.Center,
        ) {
            LvIconView(icon, size = 18.dp, tint = MaterialTheme.colorScheme.onSurface)
        }
    }
}

/** 封面模糊眼睛按钮（对照 iOS eye / eye.slash，Icons.kt 无此图标就地绘制）。 */
@Composable
private fun EyeGlassButton(
    blurred: Boolean,
    size: androidx.compose.ui.unit.Dp = 44.dp,
    dense: Boolean = true, // 307 胶囊内关 dense 防叠白
    onClick: () -> Unit,
) {
    val tint = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.size(maxOf(size, LvSpace.touch))
            .tvFocusHighlight(RoundedCornerShape(50))
            .semantics {
                role = Role.Button
                contentDescription = if (blurred) "显示封面" else "模糊封面"
            }
            .clickable { onClick() },
        contentAlignment = Alignment.Center,
    ) {
      Box(
        Modifier.size(size)
            .glassSurface(RoundedCornerShape(50), elevation = 2.dp, dense = dense),
        contentAlignment = Alignment.Center,
      ) {
        Canvas(Modifier.size(20.dp)) {
            val w = this.size.width
            val h = this.size.height
            val outline = Path().apply {
                moveTo(w * 0.04f, h * 0.50f)
                quadraticBezierTo(w * 0.50f, h * 0.02f, w * 0.96f, h * 0.50f)
                quadraticBezierTo(w * 0.50f, h * 0.98f, w * 0.04f, h * 0.50f)
                close()
            }
            drawPath(outline, tint, style = Stroke(width = w * 0.09f))
            drawCircle(tint, radius = w * 0.16f, center = center)
            if (!blurred) {
                // eye.slash：未模糊时带斜杠（同 iOS mode == off 显示 eye.slash）
                drawLine(
                    tint,
                    Offset(w * 0.14f, h * 0.88f),
                    Offset(w * 0.86f, h * 0.12f),
                    strokeWidth = w * 0.10f,
                )
            }
        }
      }
    }
}

/** 首页加载骨架（对齐 iOS HomeSkeletonGrid）：无缓存冷启动时格子占位+呼吸透明度。 */
@Composable
private fun HomeSkeletonGrid(columns: Int, topPadding: androidx.compose.ui.unit.Dp = 8.dp) {
    val transition = rememberInfiniteTransition(label = "skeleton")
    val alpha by transition.animateFloat(
        initialValue = 1f,
        targetValue = 0.55f,
        animationSpec = infiniteRepeatable(
            // EaseInOut 在 animation-core 1.7.2 还不存在（BOM
            // 2024.09.02），用等价的 CSS ease-in-out 贝塞尔代替
            animation = tween(
                900, easing = CubicBezierEasing(0.42f, 0f, 0.58f, 1f),
            ),
            repeatMode = RepeatMode.Reverse,
        ),
        label = "skeletonAlpha",
    )
    LazyVerticalGrid(
        GridCells.Fixed(columns),
        Modifier.fillMaxSize().graphicsLayer { this.alpha = alpha },
        contentPadding = PaddingValues(
            start = 16.dp, end = 16.dp, top = topPadding, bottom = 96.dp,
        ),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
        userScrollEnabled = false,
    ) {
        items(9) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(
                    Modifier.fillMaxWidth().aspectRatio(2f / 3f)
                        .clip(RoundedCornerShape(14.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                )
                Box(
                    Modifier.fillMaxWidth().height(10.dp)
                        .clip(RoundedCornerShape(4.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                )
                Box(
                    Modifier.width(56.dp).height(10.dp)
                        .clip(RoundedCornerShape(4.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                )
            }
        }
    }
}

/** 首页：源名+搜索+分类+推荐流(竖滑一屏一条)/网格，对齐 iOS 2.4.1。 */
@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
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
    // feed 真全屏开关上报主界面：决定边到边是否垫 insets 与
    // 状态栏图标明暗（searching/榜单/空列表退出全屏时同步）
    onFeedOverlayChange: (Boolean) -> Unit = {},
    /** 推荐流：已 resolve 的第 1 集变体 / 取流错误 / 取流中（dramaId 为键）。 */
    feedVariants: Map<String, List<UiVariant>> = emptyMap(),
    feedErrors: Map<String, String> = emptyMap(),
    feedLoadingIds: Set<String> = emptySet(),
    /** 当前页变化：数据层 resolve 当前页并预取下一条、临近末尾分页。 */
    onFeedPageChanged: (Int) -> Unit = {},
    onFeedRetry: (UiDrama) -> Unit = {},
    /** 275 当前条首帧回报（冷启动独占门释放 + 分段日记）。 */
    onFeedFirstFrame: (String) -> Unit = {},
    /** 275 pager 会话键：切分类/切源才变，后台尾部合并不变。 */
    feedSessionKey: Int = 0,
    onFeedProgress: (UiDrama, Long, Long) -> Unit = { _, _, _ -> },
    blurCovers: Boolean = false,
    /** 封面模糊眼睛按钮（外观设置开启才显示；blurred = 会话模式非 off）。 */
    showBlurButton: Boolean = false,
    coverBlurred: Boolean = false,
    onToggleBlur: () -> Unit = {},
    /** 是否有可用当前源（无模块空态引导去资源页，对齐 iOS 1.13）。 */
    hasModule: Boolean = true,
    onOpenResources: () -> Unit = {},
    /** 推荐流可见性仲裁：切 tab/开子页时为 false，当前条暂停（对齐 iOS gate）。 */
    feedActive: Boolean = true,
    /** 推荐流恢复位置（切 tab/进详情返回后回到这一条）。 */
    initialFeedIndex: Int = 0,
    initialFeedItemId: String = "",
    // 搜索分页/状态（对齐 iOS SearchView）
    searchQuery: String = "",
    searchLoading: Boolean = false,
    searchLoadingMore: Boolean = false,
    searchHasMore: Boolean = false,
    searchError: String = "",
    onLoadMoreSearch: () -> Unit = {},
    onRetrySearch: () -> Unit = {},
    onClearSearchHistory: () -> Unit = {},
    onResetSearch: () -> Unit = {},
    // 首页文件模式（1.3/7.12）：跟随资源页统一当前，不设分段开关
    fileMode: Boolean = false,
    fileSource: FileSource? = null,
    fileHomeMode: String = "grid",
    libraryShows: List<ScrapedShow> = emptyList(),
    libraryStore: LibraryStore? = null,
    onOpenLibraryShow: (ScrapedShow) -> Unit = {},
    onOpenLibrarySettings: () -> Unit = {},
    onBrowseFiles: () -> Unit = {},
    // 榜单（1.14，模块 rankings 能力）+ 搜索建议（2.6）
    rankingBoards: List<RankingBoard> = emptyList(),
    selectedRankingBoardId: String = "",
    rankingItems: List<UiRankingItem> = emptyList(),
    rankingLoading: Boolean = false,
    rankingHasMore: Boolean = false,
    rankingError: String = "",
    onSelectRankingBoard: (String) -> Unit = {},
    onLoadMoreRankings: () -> Unit = {},
    searchSuggestions: List<String> = emptyList(),
    onQueryChange: (String) -> Unit = {},
) {
    var mode by remember(initialMode) { mutableStateOf(initialMode) }
    var searching by remember { mutableStateOf(false) }
    var showRankings by remember { mutableStateOf(false) }
    var showCategoryPicker by remember { mutableStateOf(false) } // 307 类别弹窗
    var query by remember { mutableStateOf("") }
    val isTv = LocalIsTv.current
    val columns = gridColumns() // span lambda 非 Composable，先捕获列数
    // 独立搜索页（2.1）：推入式全屏，返回键先退搜索页不退首页
    BackHandler(enabled = searching) { searching = false }
    Column(Modifier.fillMaxSize()) {
        // 推荐流真全屏（对齐 iOS 截图）：流独占整屏，顶部只悬浮
        // 一行——左源名胶囊、右搜索圆钮；分类胶囊行（推荐/真人剧
        // 等）流模式不显示（切分类走网格模式/资源页），不占布局
        // 高度。网格/文件/搜索模式恢复流内页头+分类行
        val feedOverlay = !fileMode && !searching && !showRankings &&
            mode == HomeMode.FEED && !isTv && hasModule &&
            items.isNotEmpty()
        val headerButtonSize = if (feedOverlay) 36.dp else 38.dp
        // 305 网格模式顶部改悬浮胶囊（同下方导航栏）：删源名
        // 胶囊/标志/刷新等不起作用或重复控件，分类一排进胶囊
        val gridTop = !fileMode && !searching && mode == HomeMode.GRID && !isTv
        // 307 类别按模块提供的原样原序（宿主不硬造、不重排
        // 题材）；首项为合成「推荐」，选种类后 catalogPage
        // 出该类别推荐，排序由源决定
        val sortedCategories = categories
        LaunchedEffect(feedOverlay) { onFeedOverlayChange(feedOverlay) }
        @Composable
        fun HomeHeader() {
            // iOS 悬浮页头：h16/top4、源名胶囊高 36、圆钮 36；
            // 流内页头：padding 16、圆钮 38（HomeView floatingHeader
            // / headerRow）。搜索页有自己的页头，此行整行让位
            Row(Modifier.fillMaxWidth().padding(
                start = 16.dp, end = 16.dp,
                top = if (feedOverlay) 4.dp else 16.dp, bottom = 8.dp,
            ), verticalAlignment = Alignment.CenterVertically) {
            if (sourceName.isNotBlank()) {
                Box(Modifier.height(36.dp).glassSurface(RoundedCornerShape(50), elevation = 2.dp, dense = true)
                    .padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                    Text(sourceName, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, color = MaterialTheme.colorScheme.onSurface)
                }
            }
            // 305 去「绿果视频」标志：源名为空时顶行左侧留空
            Spacer(Modifier.weight(1f))
            // feed 真全屏顶行只留源胶囊+搜索圆钮（iOS 截图口径），
            // 眼睛/刷新钮只在非 feed 页头出现
            if (!fileMode && !feedOverlay && showBlurButton) {
                EyeGlassButton(coverBlurred, size = headerButtonSize) { onToggleBlur() }
                Spacer(Modifier.size(8.dp))
            }
            if (!fileMode) GlassIconButton(
                LvIcon.SEARCH, size = headerButtonSize,
                contentDescription = "搜索",
            ) {
                // 推入独立搜索页，每次打开回到最近搜索态（对齐 iOS SearchView）
                query = ""
                onResetSearch()
                searching = true
            }
            if (!fileMode && !feedOverlay) Spacer(Modifier.size(8.dp))
            if (!fileMode && !feedOverlay) GlassIconButton(
                LvIcon.REFRESH, size = headerButtonSize,
                contentDescription = "刷新",
            ) { onRefresh() }
        }
        }
        @Composable
        fun HomeChips() {
        if (categories.isNotEmpty()) {
            // 分类胶囊横排 spacing 8（iOS LazyHStack）；选中项自动
            // 滚到可见（Flutter CategoryTabs ensureVisible 同意）
            val categoryListState = rememberLazyListState()
            LaunchedEffect(selectedCategoryId) {
                val idx = sortedCategories.indexOfFirst {
                    it.id == selectedCategoryId
                }
                if (idx >= 0) {
                    categoryListState.animateScrollToItem(idx)
                }
            }
            LazyRow(
                state = categoryListState,
                contentPadding = PaddingValues(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(sortedCategories, key = { it.id }) { c ->
                    Box(Modifier.tvFocusHighlight(RoundedCornerShape(50))) {
                        GlassChip(c.name, selected = !showRankings && c.id == selectedCategoryId, dense = true) {
                            // 305 重点击已选分类 = 刷新（顶行刷新钮已删）
                            if (!showRankings && c.id == selectedCategoryId) onRefresh()
                            else { showRankings = false; onCategory(c) }
                        }
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
        }
        if (rankingBoards.isNotEmpty()) {
            LazyRow(contentPadding = PaddingValues(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(rankingBoards, key = { it.id }) { b ->
                    Box(Modifier.tvFocusHighlight(RoundedCornerShape(50))) {
                        GlassChip(
                            b.name.ifBlank { "榜单" },
                            selected = showRankings && b.id == selectedRankingBoardId,
                            dense = true,
                        ) {
                            showRankings = true
                            onSelectRankingBoard(b.id)
                        }
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
        }
        if (warning.isNotBlank()) {
            // 错误卡 + 重试（对照 iOS stationContent errorText 卡片）
            Row(
                Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 8.dp)
                    .glassSurface(RoundedCornerShape(16.dp), elevation = 2.dp, dense = true)
                    .background(
                        MaterialTheme.colorScheme.error.copy(alpha = 0.14f), // 304 错误卡加实
                        RoundedCornerShape(16.dp),
                    )
                    .padding(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(warning, fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.weight(1f))
                TextButton(onClick = onRefresh,
                    modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50))) { Text("重试") }
            }
        }
        }
    Box(Modifier.fillMaxSize()) {
    Column(Modifier.fillMaxSize()) {
        if (!searching && !feedOverlay && !gridTop && !fileMode) HomeHeader() // 305 网格/文件模式删顶行
        if (fileMode) {
            val source = fileSource
            if (source == null) {
                EmptyState(
                    "还没有文件源",
                    "去资源页添加",
                    onOpenResources,
                    description = "去「资源」页添加 WebDAV / FTP / HTTP 直链，" +
                        "或天翼 / 移动云盘。",
                )
            } else {
                Column(
                    Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                        .statusBarsPadding() // 305 顶行删后自避状态栏
                        .padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 96.dp),
                    // iOS fileContent VStack spacing 20
                    verticalArrangement = Arrangement.spacedBy(20.dp),
                ) {
                    if (fileHomeMode != "list") {
                        if (libraryShows.isNotEmpty() && libraryStore != null) {
                            LibrarySection(
                                source = source,
                                shows = libraryShows,
                                library = libraryStore,
                                onOpenShow = onOpenLibraryShow,
                                onOpenSettings = onOpenLibrarySettings,
                                onBrowseFiles = onBrowseFiles,
                            )
                        } else if (libraryShows.isEmpty()) {
                            Text(
                                "这个源还没有片库。点下方卡片进文件浏览，" +
                                    "长按一个文件夹选「刮削此文件夹」，" +
                                    "刮完这里就是海报墙。",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme
                                    .onSurfaceVariant,
                            )
                            if (libraryStore != null) {
                                LibrarySection(
                                    source = source,
                                    shows = libraryShows,
                                    library = libraryStore,
                                    onOpenShow = onOpenLibraryShow,
                                    onOpenSettings = onOpenLibrarySettings,
                                    onBrowseFiles = onBrowseFiles,
                                )
                            }
                        }
                    }
                    CurrentFileSourceCard(source, onBrowseFiles)
                }
            }
            return@Column
        }
        if (searching) {
            // 搜索页头：返回 + 标题（推入式，2.1）
            // iOS SearchView 页边距 16、区块 spacing 16
            Row(Modifier.fillMaxWidth().padding(
                start = 16.dp, end = 16.dp, top = 16.dp, bottom = 16.dp,
            ), verticalAlignment = Alignment.CenterVertically) {
                GlassIconButton(
                    LvIcon.CHEVRON_LEFT, size = 38.dp,
                    contentDescription = "返回",
                ) {
                    searching = false
                }
                Spacer(Modifier.size(10.dp))
                Text(
                    if (sourceName.isNotBlank()) "在 $sourceName 中搜索" else "搜索",
                    fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                )
            }
            if (isTv) {
                // TV 搜索（11.7）：常驻查询行 + 遥控字母键盘，不弹系统键盘
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)
                    .glassSurface(RoundedCornerShape(16.dp), elevation = 3.dp, dense = true)
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    LvIconView(LvIcon.SEARCH, size = 20.dp,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.size(10.dp))
                    Text(
                        query.ifBlank { "用方向键选字母，确认键输入" },
                        fontSize = 18.sp,
                        color = if (query.isBlank()) {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        } else {
                            MaterialTheme.colorScheme.onSurface
                        },
                    )
                }
                Spacer(Modifier.height(12.dp))
                TvLetterKeyboard(
                    query = query,
                    onQueryChange = { query = it; onQueryChange(it) },
                    onSearch = { onSearch(query.trim()) },
                    modifier = Modifier.fillMaxWidth()
                        .padding(horizontal = 16.dp),
                )
                Spacer(Modifier.height(8.dp))
            } else {
                // 常驻搜索框：结果滚动时不随内容滚走（2.1）
                val searchFocus = remember { FocusRequester() }
                LaunchedEffect(Unit) {
                    runCatching { searchFocus.requestFocus() }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)
                    .glassSurface(RoundedCornerShape(28.dp), elevation = 3.dp, specular = true, dense = true)
                    .padding(start = 8.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    OutlinedTextField(query, { query = it; onQueryChange(it) },
                        Modifier.weight(1f).heightIn(min = 44.dp)
                            .focusRequester(searchFocus),
                        shape = RoundedCornerShape(50),
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedBorderColor = Color.Transparent,
                            unfocusedBorderColor = Color.Transparent,
                            focusedContainerColor = Color.Transparent,
                            unfocusedContainerColor = Color.Transparent,
                        ),
                        placeholder = {
                            Text(
                                if (sourceName.isNotBlank()) {
                                    "在 $sourceName 中搜索"
                                } else {
                                    "搜剧名"
                                }
                            )
                        }, singleLine = true,
                        keyboardOptions = KeyboardOptions(
                            imeAction = ImeAction.Search,
                        ),
                        keyboardActions = KeyboardActions(
                            onSearch = {
                                if (query.isNotBlank()) {
                                    onSearch(query.trim())
                                }
                            },
                        ))
                    Spacer(Modifier.size(8.dp))
                    Button(
                        onClick = {
                            if (query.isNotBlank()) onSearch(query.trim())
                        },
                        modifier = Modifier.heightIn(min = 44.dp)
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) {
                        Text("搜")
                    }
                }
            }
            if (query.isNotBlank() && searchSuggestions.isNotEmpty()) {
                LazyRow(
                    Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    lazyItemsIndexed(searchSuggestions, key = { i, s -> "$i:$s" }) { _, s ->
                        Box(Modifier.tvFocusHighlight(RoundedCornerShape(50))) {
                            GlassChip(s, dense = true) { query = s; onSearch(s) }
                        }
                    }
                }
            }
            when {
                !hasModule -> EmptyState(
                    "还没有可用的站源模块，先去「资源」页安装。",
                    "去资源页", onOpenResources,
                )
                searchQuery.isEmpty() -> {
                    if (searchHistory.isEmpty()) {
                        Text(
                            "输入关键词搜索当前站源的内容",
                            fontSize = 15.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(16.dp),
                        )
                    } else {
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(horizontal = 16.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            // iOS：最近标题 subheadline semibold 15、
                            // 清除 caption 12、触控高 min 44
                            Text(
                                "最近搜索", fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.weight(1f),
                            )
                            TextButton(
                                onClick = onClearSearchHistory,
                                modifier = Modifier
                                    .heightIn(min = 44.dp)
                                    .tvFocusHighlight(RoundedCornerShape(50)),
                            ) {
                                Text("清除", fontSize = 12.sp)
                            }
                        }
                        // iOS 最近胶囊：footnote 13、h10、minH 44、
                        // primary .06 胶囊、自适应 min 72、流式排布
                        // spacing 8/8（不是单行横滚）
                        FlowRow(
                            Modifier.fillMaxWidth()
                                .padding(horizontal = 16.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            searchHistory.forEach { h ->
                                Box(
                                    Modifier.heightIn(min = 44.dp)
                                        .tvFocusHighlight(RoundedCornerShape(50))
                                        .clip(RoundedCornerShape(50))
                                        .background(
                                            MaterialTheme.colorScheme.primary
                                                .copy(alpha = 0.06f),
                                            RoundedCornerShape(50),
                                        )
                                        .clickable {
                                            query = h; onSearch(h)
                                        }
                                        .padding(horizontal = 10.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        h, fontSize = 13.sp, maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        textAlign = androidx.compose.ui.text
                                            .style.TextAlign.Center,
                                        modifier = Modifier.widthIn(min = 52.dp),
                                    )
                                }
                            }
                        }
                    }
                }
                searchLoading && searchResults.isEmpty() -> Column(
                    Modifier.fillMaxSize().padding(vertical = 40.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    CircularProgressIndicator()
                    Spacer(Modifier.height(12.dp))
                    Text("正在搜索…", fontSize = 14.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                searchError.isNotBlank() && searchResults.isEmpty() -> Column(
                    Modifier.fillMaxWidth().padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text("搜索失败", fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold)
                    Text(searchError, fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.error)
                    Box(Modifier.heightIn(min = 44.dp)
                        .tvFocusHighlight(RoundedCornerShape(50))
                        .clip(RoundedCornerShape(50))
                        .background(
                            MaterialTheme.colorScheme.primary
                                .copy(alpha = 0.06f),
                            RoundedCornerShape(50),
                        )
                        .clickable { onRetrySearch() }
                        .padding(horizontal = 16.dp),
                        contentAlignment = Alignment.Center) {
                        Text("重试", fontSize = 13.sp,
                            fontWeight = FontWeight.Medium)
                    }
                }
                searchResults.isEmpty() -> EmptyState(
                    "没有找到相关内容",
                    description = "换个关键词试试。",
                )
                // iOS 结果网格：adaptive min 104、列距 12、行距 14、
                // 格子固定 2:3（同首页网格 DramaCell）
                else -> LazyVerticalGrid(
                    if (isTv || LocalIsPad.current) {
                        GridCells.Fixed(columns)
                    } else {
                        GridCells.Adaptive(96.dp)
                    },
                    Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(
                        start = 16.dp, end = 16.dp, top = 16.dp, bottom = 96.dp,
                    ),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    if (searchError.isNotBlank()) {
                        // 已有结果时加载更多失败也要看得见、能重试（同 iOS：
                        // footnote 13 红 + 重试 footnote medium 13 min44）
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    searchError, fontSize = 13.sp, maxLines = 2,
                                    color = MaterialTheme.colorScheme.error,
                                    modifier = Modifier.weight(1f),
                                )
                                Box(
                                    Modifier.heightIn(min = 44.dp)
                                        .tvFocusHighlight(RoundedCornerShape(50))
                                        .clickable { onRetrySearch() }
                                        .padding(horizontal = 12.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        "重试", fontSize = 13.sp,
                                        fontWeight = FontWeight.Medium,
                                    )
                                }
                            }
                        }
                    }
                    items(searchResults, key = { it.id }) {
                        DramaCard(it, blurCover = blurCovers) {
                            onOpenDrama(it)
                        }
                    }
                    if (searchHasMore) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            Box(Modifier.fillMaxWidth(), Alignment.Center) {
                                if (searchLoadingMore) {
                                    CircularProgressIndicator()
                                } else {
                                    // iOS 加载更多：minH 44、primary .06
                                    // 胶囊、subheadline 15
                                    Box(Modifier.fillMaxWidth()
                                        .heightIn(min = 44.dp)
                                        .tvFocusHighlight(RoundedCornerShape(50))
                                        .clip(RoundedCornerShape(50))
                                        .background(
                                            MaterialTheme.colorScheme.primary
                                                .copy(alpha = 0.06f),
                                            RoundedCornerShape(50),
                                        )
                                        .clickable { onLoadMoreSearch() },
                                        contentAlignment = Alignment.Center) {
                                        Text("加载更多", fontSize = 15.sp)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return@Column
        }
        if (!feedOverlay && !gridTop) HomeChips() // 305 网格分类进悬浮胶囊
        if (showRankings) {
            when {
                rankingLoading && rankingItems.isEmpty() -> Column(
                    Modifier.fillMaxSize(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    CircularProgressIndicator()
                    Spacer(Modifier.height(12.dp))
                    Text("正在加载榜单…", fontSize = 14.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                rankingError.isNotBlank() && rankingItems.isEmpty() ->
                    EmptyState(rankingError, "重试", {
                        onSelectRankingBoard(selectedRankingBoardId)
                    })
                rankingItems.isEmpty() -> EmptyState(
                    "这个榜单暂时没有内容", "刷新", {
                        onSelectRankingBoard(selectedRankingBoardId)
                    })
                else -> LazyVerticalStaggeredGrid(
                    StaggeredGridCells.Fixed(columns), Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = if (gridTop) 84.dp else 12.dp, bottom = 96.dp), // 305 避悬浮胶囊
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalItemSpacing = 18.dp) {
                    staggeredItemsIndexed(rankingItems, key = { _, it -> it.drama.id }) { index, item ->
                        LaunchedEffect(index, rankingItems.size) {
                            if (rankingHasMore && !rankingLoading &&
                                index >= rankingItems.size - 6) {
                                onLoadMoreRankings()
                            }
                        }
                        Column {
                            Text(
                                if (item.metric.isNotBlank()) {
                                    "第 ${item.rank} 名 · ${item.metric}"
                                } else {
                                    "第 ${item.rank} 名"
                                },
                                fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.padding(bottom = 4.dp),
                            )
                            DramaCard(item.drama, blurCover = blurCovers,
                                variableRatio = true) { onOpenDrama(item.drama) }
                        }
                    }
                }
            }
        } else when {
            !hasModule && items.isEmpty() && !loading -> EmptyState(
                "还没有可用的站源模块",
                "去资源页", onOpenResources,
                description =
                    "去「资源」页从 URL 安装一个模块，或先装内置示例模块验证链路。",
            )
            loading && items.isEmpty() -> HomeSkeletonGrid(columns, if (gridTop) 84.dp else 8.dp)
            items.isEmpty() -> EmptyState(
                "这个分类暂时没有内容",
                "刷新", onRefresh,
                description = "换个分类看看。",
            )
            // TV 无竖滑手势通路，推荐流在电视上落网格（遥控选片）
            mode == HomeMode.FEED && !isTv -> {
                // 275 pager key 只认会话（切分类/切源递增）+
                // 分类：旧版以首条 id 为 key，后台刷新/尾部
                // 合并换首条就整 pager 重建打断当前条。会话内
                // items 尾部增删 pager 不重建、当前页不动；
                // 恢复位置优先按条目 id 对位，其次按下标钳制
                key(feedSessionKey, selectedCategoryId) {
                    // 283 闪退根因：尾部合并 60→499 时 Pager
                    // count 已按新表、key lambda 却捕获旧表，
                    // items[60] 越界连崩。count/key/content
                    // 统一读 rememberUpdatedState 最新快照，
                    // 且全部 getOrNull 兜底，收缩也不崩。
                    val feedItems = remember(items) {
                        items.distinctBy { it.id }
                    }
                    val feedItemsState = rememberUpdatedState(feedItems)
                    val restoreIndex = remember {
                        val byId = feedItems.indexOfFirst {
                            it.id == initialFeedItemId
                        }
                        when {
                            byId >= 0 -> byId
                            else -> initialFeedIndex.coerceIn(
                                0, (feedItems.size - 1).coerceAtLeast(0),
                            )
                        }
                    }
                    val pager = rememberPagerState(
                        initialPage = restoreIndex,
                        pageCount = { feedItemsState.value.size },
                    )
                    // 285 滑动卡顿根因：currentPage 过半即翻转，
                    // 旧写法在 fling 动画帧里同步触发数据层
                    // resolve/预取 + 新页建播放器/mpv 引擎 +
                    // 旧页停放释放，帧预算被重活吃光（日记丢帧
                    // 0、卡在 UI/切换）。改认 settledPage：落定
                    // 才切当前页/报数据层，滑动全程只有一台
                    // 解码器在播、预载创建与预取都等落定后做；
                    // 预载不拆（落定即预备下一条），快速连滑
                    // 中间页不做无用 resolve，停在哪页补哪页。
                    // snapshotFlow 收集不在组合期读页号，
                    // 翻页不连带整块 key 作用域重组
                    val onFeedPageChangedState =
                        rememberUpdatedState(onFeedPageChanged)
                    LaunchedEffect(pager, feedItems.size) {
                        snapshotFlow { pager.settledPage }
                            .collect { page ->
                                onFeedPageChangedState.value(page)
                                // 285 多线程配合：落定后把邻近
                                // 几页海报丢 CoverLoader 的 IO
                                // 线程池并行预取（自带并发封顶+
                                // 在途合并），滑动时海报已在
                                // 内存缓存即时上屏，不等网络/
                                // 解码、不占主线程帧。首开同理：
                                // 当前页播放器组合期同步建+
                                // prepare、落定页即当前页，
                                // 打开就播无额外等待门
                                val itemsNow = feedItemsState.value
                                CoverLoader.prefetch(
                                    (page - 1..page + 3).mapNotNull {
                                        itemsNow.getOrNull(it)
                                            ?.coverUrl
                                    }
                                )
                            }
                    }
                    // 285 回调稳住身份：父级每重组新 lambda 会
                    // 让 FeedPage 永远不可跳过；经 UpdatedState
                    // 转发的 remember lambda 身份恒定且不抓旧值
                    val onPlayFeedState =
                        rememberUpdatedState(onPlayFeed)
                    val onOpenDramaState =
                        rememberUpdatedState(onOpenDrama)
                    val onFeedRetryState =
                        rememberUpdatedState(onFeedRetry)
                    val onFeedFirstFrameState =
                        rememberUpdatedState(onFeedFirstFrame)
                    val onFeedProgressState =
                        rememberUpdatedState(onFeedProgress)
                    val stableOnPlayFeed = remember {
                        { drama: UiDrama, pos: Long ->
                            onPlayFeedState.value(drama, pos)
                        }
                    }
                    val stableOnOpenDrama = remember {
                        { drama: UiDrama ->
                            onOpenDramaState.value(drama)
                        }
                    }
                    // 页高 = 视口高 + 2dp 超高，下一页起点恒在
                    // 视口底边之外。旧写法页高取宿主 View 高度再
                    // px→dp→px 往返：ComposeView 高度在沉浸切换/
                    // 导航栏形态下与 pager 实际视口并不恒等，
                    // 往返取整还可能差 1-2px，页高只要比视口矮
                    // 一点，底部就露出下一条（2.5.2 真机照片）。
                    // 改为只认 BoxWithConstraints 实测视口并超高
                    // 2dp：当前页底部 2dp 被裁（信息胶囊/渐变
                    // 同步下移 2dp，无感），取整误差与 insets
                    // 过渡帧的视口增减都吃得掉。再加吸附校正兜住
                    // 任何高度变化（旋转/分屏/insets 动画）后的
                    // 残余偏移。
                    LaunchedEffect(pager) {
                        snapshotFlow {
                            Triple(
                                pager.isScrollInProgress,
                                pager.layoutInfo.viewportSize.height,
                                pager.layoutInfo.pageSize,
                            )
                        }.collect { (scrolling, _, _) ->
                            if (!scrolling &&
                                kotlin.math.abs(
                                    pager.currentPageOffsetFraction,
                                ) > 0.001f &&
                                pager.pageCount > 0
                            ) {
                                pager.scrollToPage(
                                    pager.settledPage.coerceIn(
                                        0, pager.pageCount - 1,
                                    )
                                )
                            }
                        }
                    }
                    BoxWithConstraints(Modifier.fillMaxSize()) {
                        val pageHeight = maxHeight + 2.dp
                        // 285 上下滑可操控区：pager 本就 fillMaxSize
                        // 铺满全屏（顶行源胶囊/渐变/信息胶囊行均无
                        // pointerInput 不挡拖，搜索钮/胶囊只吃点按，
                        // 底栏导航在 MainActivity 层不在此列）。真正
                        // 显小的是门槛：系统 touchSlop 起拖晚、慢拖
                        // 须过半页（snapPositionalThreshold 默认
                        // 0.5）才切条，轻滑常回弹。touchSlop 压到
                        // 55% 起拖更早（页内点按暂停/胶囊点按静止
                        // 不受影响，移动即取消点按让给竖滑），慢拖
                        // 过 18% 页高即切下一条；横滑 pager 不认、
                        // 不抢。只作用于 pager 子树，不动全局手势
                        val baseViewConfig =
                            LocalViewConfiguration.current
                        val feedViewConfig = remember(baseViewConfig) {
                            object : ViewConfiguration by baseViewConfig {
                                override val touchSlop: Float =
                                    baseViewConfig.touchSlop * 0.55f
                            }
                        }
                        CompositionLocalProvider(
                            LocalViewConfiguration provides feedViewConfig,
                        ) {
                        VerticalPager(
                            state = pager,
                            modifier = Modifier.fillMaxSize(),
                            flingBehavior = PagerDefaults.flingBehavior(
                                state = pager,
                                snapPositionalThreshold = 0.18f,
                            ),
                            contentPadding = PaddingValues(0.dp),
                            pageSize = PageSize.Fixed(pageHeight),
                            // 下一页提前组合：影子预备播放器先
                            // prepare，滑到即播（有界预备池，
                            // 只预备下一条）
                            beyondViewportPageCount = 1, // 261: 两侧各2页预组合过宽
                            key = { page ->
                                feedItemsState.value.getOrNull(page)?.id
                                    ?: "page-$page"
                            },
                            pageSpacing = 0.dp,
                        ) { page ->
                            val drama = feedItemsState.value
                                .getOrNull(page)
                            if (drama == null) {
                                Box(Modifier.fillMaxSize())
                                return@VerticalPager
                            }
                            // 262 滑动卡顿：页号在组合期直读会让
                            // 已组合的 3 页在翻页瞬间全量重组；
                            // derivedStateOf 只让布尔翻转的页重组。
                            // 285 认 settledPage（落定页）不认
                            // currentPage（过半翻转）：滑动中旧页
                            // 继续播、新页只露海报/已预载首帧，
                            // 建播放器/停放释放/换源全等落定，
                            // 不在 fling 帧里抢主线程
                            val isCurrentPage by remember(page) {
                                derivedStateOf { page == pager.settledPage }
                            }
                            val isNextPage by remember(page) {
                                derivedStateOf {
                                    page == pager.settledPage + 1
                                }
                            }
                            val stableOnRetry = remember(drama) {
                                { onFeedRetryState.value(drama) }
                            }
                            val stableOnFirstFrame =
                                remember(drama.id) {
                                    {
                                        onFeedFirstFrameState.value(
                                            drama.id,
                                        )
                                    }
                                }
                            val stableOnProgress =
                                remember(drama) {
                                    { pos: Long, dur: Long ->
                                        onFeedProgressState.value(
                                            drama, pos, dur,
                                        )
                                    }
                                }
                            // 285 包装身份按列表引用稳住：映射
                            // 回填别页时本页包装不变、FeedPage 跳过
                            val pageVariants =
                                feedVariants[drama.id].orEmpty()
                            val stableVariants =
                                remember(pageVariants) {
                                    FeedVariantList(pageVariants)
                                }
                            FeedPage(
                                drama = drama,
                                pageHeight = pageHeight,
                                isCurrent = isCurrentPage,
                                isNext = isNextPage,
                                feedActive = feedActive,
                                blurCover = blurCovers,
                                variantList = stableVariants,
                                resolveError = feedErrors[drama.id] ?: "",
                                resolving = drama.id in feedLoadingIds,
                                onPlayFeed = stableOnPlayFeed,
                                onOpenDrama = stableOnOpenDrama,
                                onRetry = stableOnRetry,
                                onFirstFrame = stableOnFirstFrame,
                                onProgress = stableOnProgress,
                            )
                        }
                        } // CompositionLocalProvider（285 touchSlop）
                    }
                }
            }
            // iOS 首页网格：LazyVGrid adaptive min 104、列距 12、
            // 行距 14、格子固定 2:3（旧版安卓瀑布流可变比例，
            // 与 iOS 首页不一致、行高参差）。TV/平板保留固定列数
            else -> LazyVerticalGrid(
                if (isTv || LocalIsPad.current) {
                    GridCells.Fixed(columns)
                } else {
                    GridCells.Adaptive(96.dp)
                },
                Modifier.fillMaxSize(),
                contentPadding = PaddingValues(
                    start = 16.dp, end = 16.dp,
                    top = if (gridTop) 84.dp else 8.dp, // 305 避悬浮胶囊
                    bottom = 96.dp,
                ),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                itemsIndexed(items, key = { _, it -> it.id }) { index, drama ->
                    // 分页提前量（对齐 iOS）：滚到距尾部约两行就预拉下一页
                    LaunchedEffect(index, items.size) {
                        if (hasMore && !loading &&
                            index >= items.size - 6
                        ) {
                            onLoadMore()
                        }
                    }
                    DramaCard(drama, blurCover = blurCovers) {
                        onOpenDrama(drama)
                    }
                }
                if (hasMore) item(span = { GridItemSpan(maxLineSpan) }) {
                    Box(Modifier.fillMaxWidth(), Alignment.Center) {
                        if (loading) CircularProgressIndicator()
                        else Box(Modifier.fillMaxWidth()
                            .heightIn(min = 44.dp)
                            .tvFocusHighlight(RoundedCornerShape(50))
                            .clip(RoundedCornerShape(50))
                            .background(
                                MaterialTheme.colorScheme.primary
                                    .copy(alpha = 0.06f),
                                RoundedCornerShape(50),
                            )
                            .clickable { onLoadMore() },
                            contentAlignment = Alignment.Center) {
                            Text("加载更多", fontSize = 15.sp)
                        }
                    }
                }
            }
        }
    }
    if (feedOverlay) {
        // 真全屏悬浮层：只有顶行（源胶囊+搜索）；分类/榜单胶囊
        // 行不进 feed。warning 错误卡仍要看得见，单独悬浮在顶行下
        // 视频铺到状态栏下，悬浮顶行自避状态栏 inset（主界面
        // 沉浸态不垫），顶行落在状态栏正下方不被图标压住
        Column(
            Modifier.align(Alignment.TopStart).fillMaxWidth()
                .statusBarsPadding()
        ) {
            HomeHeader()
            if (warning.isNotBlank()) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(start = 16.dp, end = 16.dp, bottom = 8.dp)
                        .glassSurface(RoundedCornerShape(16.dp), elevation = 2.dp, dense = true)
                        .background(
                            MaterialTheme.colorScheme.error
                                .copy(alpha = 0.14f),
                            RoundedCornerShape(16.dp),
                        )
                        .padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(warning, fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.weight(1f))
                    TextButton(onClick = onRefresh,
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50))) {
                        Text("重试")
                    }
                }
            }
        }
    }
    if (gridTop) {
        // 307 网格顶部悬浮液态玻璃胶囊（同下方导航栏/微信
        // 底胶囊：半透灰白磨砂+细亮边，左右边距 20，不刷
        // 全白）：类别缩成最小点击——只显示当前种类（默认
        // 「推荐」）一个小胶囊，点击以缩放效果展开弹窗，
        // 弹窗里按模块提供的类别原样原序选择，选后展示
        // 该类别推荐；榜单也收进弹窗。statusBarsPadding
        // 自避状态栏不重叠，源名/标志/刷新钮已删
        BackHandler(enabled = showCategoryPicker) {
            showCategoryPicker = false
        }
        if (showCategoryPicker) {
            // 308 点弹窗外关闭（透明层盖网格、不盖顶部胶囊）
            Box(
                Modifier.fillMaxSize().clickable(
                    interactionSource = remember {
                        MutableInteractionSource()
                    },
                    indication = null,
                ) { showCategoryPicker = false }
            )
        }
        Column(
            Modifier.align(Alignment.TopStart).fillMaxWidth()
                .statusBarsPadding()
        ) {
            Row(
                Modifier.fillMaxWidth()
                    .padding(start = 20.dp, end = 20.dp, top = 8.dp)
                    .height(58.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                // 308 胶囊缩到最小：只包「推荐」小钮，不再全宽条
                Box(
                    Modifier.height(58.dp)
                        .glassSurface(
                            RoundedCornerShape(50), elevation = 8.dp,
                            specular = true, dense = true,
                        )
                        .padding(horizontal = 8.dp),
                    contentAlignment = Alignment.Center,
                ) {
                val pickerLabel = when {
                    showRankings -> rankingBoards.firstOrNull {
                        it.id == selectedRankingBoardId
                    }?.name?.ifBlank { "榜单" } ?: "榜单"
                    else -> categories.firstOrNull {
                        it.id == selectedCategoryId
                    }?.name?.ifBlank { "推荐" } ?: "推荐"
                }
                    GlassChip(
                        pickerLabel + " \u25BE",
                        selected = true,
                        small = true, dense = false,
                    ) { showCategoryPicker = !showCategoryPicker }
                }
                Spacer(Modifier.weight(1f))
                if (showBlurButton) {
                    EyeGlassButton(coverBlurred, size = 36.dp) {
                        onToggleBlur()
                    }
                }
                GlassIconButton(
                    LvIcon.SEARCH, size = 36.dp,
                    contentDescription = "搜索",
                ) {
                    showCategoryPicker = false
                    query = ""
                    onResetSearch()
                    searching = true
                }
            }
            AnimatedVisibility(
                visible = showCategoryPicker,
                enter = scaleIn(
                    initialScale = 0.6f,
                    transformOrigin = TransformOrigin(0.12f, 0f),
                ) + fadeIn(),
                exit = scaleOut(
                    targetScale = 0.7f,
                    transformOrigin = TransformOrigin(0.12f, 0f),
                ) + fadeOut(),
            ) {
                Column(
                    Modifier.fillMaxWidth()
                        .padding(start = 20.dp, end = 20.dp, top = 8.dp)
                        .glassSurface(
                            RoundedCornerShape(28.dp), elevation = 8.dp,
                            specular = true, dense = true,
                        )
                        .heightIn(max = 360.dp)
                        .verticalScroll(rememberScrollState())
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (categories.isEmpty() &&
                        rankingBoards.isEmpty()
                    ) {
                        Text(
                            "这个源没有提供类别",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                    if (categories.isNotEmpty()) {
                        // 308 按模块分组展示（组序/组内序都按
                        // 模块提供），无分组的源平铺一排
                        val groups = categories.groupBy {
                            it.group
                        }
                        groups.forEach { (group, cats) ->
                            if (group.isNotBlank()) {
                                Text(
                                    group,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = MaterialTheme.colorScheme
                                        .onSurfaceVariant,
                                )
                            }
                            FlowRow(
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp),
                                verticalArrangement =
                                    Arrangement.spacedBy(8.dp),
                            ) {
                                cats.forEach { c ->
                                    GlassChip(
                                        c.name.ifBlank { "推荐" },
                                        selected = !showRankings &&
                                            c.id ==
                                            selectedCategoryId,
                                        small = true,
                                        dense = false,
                                    ) {
                                        showCategoryPicker = false
                                        if (!showRankings &&
                                            c.id ==
                                            selectedCategoryId
                                        ) {
                                            onRefresh()
                                        } else {
                                            showRankings = false
                                            onCategory(c)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (rankingBoards.isNotEmpty()) {
                        Text(
                            "榜单",
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                        FlowRow(
                            horizontalArrangement =
                                Arrangement.spacedBy(8.dp),
                            verticalArrangement =
                                Arrangement.spacedBy(8.dp),
                        ) {
                            rankingBoards.forEach { b ->
                                GlassChip(
                                    b.name.ifBlank { "榜单" },
                                    selected = showRankings &&
                                        b.id ==
                                        selectedRankingBoardId,
                                    small = true, dense = false, // 307 弹窗内单层
                                ) {
                                    showCategoryPicker = false
                                    showRankings = true
                                    onSelectRankingBoard(b.id)
                                }
                            }
                        }
                    }
                }
            }
            if (warning.isNotBlank()) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(
                            start = 20.dp, end = 20.dp,
                            top = 8.dp, bottom = 8.dp,
                        )
                        .glassSurface(
                            RoundedCornerShape(16.dp),
                            elevation = 2.dp, dense = true,
                        )
                        .background(
                            MaterialTheme.colorScheme.error
                                .copy(alpha = 0.14f),
                            RoundedCornerShape(16.dp),
                        )
                        .padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        warning, fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(
                        onClick = onRefresh,
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) { Text("重试") }
                }
            }
        }
    }
    }
    }
}

/**
 * 285 变体列表稳定包装：List 类型本身判不稳，FeedPage
 * 参数里有它就永远不可跳过，父级一重组三页全重组。
 * data equals 走列表内容比较（同引用快速命中），
 * @Immutable 后参数判稳、FeedPage 可跳过。
 */
@Immutable
private data class FeedVariantList(
    val items: List<UiVariant> = emptyList(),
)

/**
 * 推荐流一页：当前页自动播放（正常声音、循环第 1 集）；下一页影子
 * 预备（prepare 但暂停静音，滑到即播）。播放器经 FeedShadowRegistry
 * 影子池借还（1.7）：滑走停回池中保留缓冲/进度，滑回直接复用；
 * 播放出错的播放器剔除释放、绝不回池。暂停仲裁（对齐 iOS gate）：
 * 只有 当前页 && feedActive（首页 tab 可见且无子页覆盖）&& 前台 &&
 * 非用户暂停 才出声播放，任一不成立立即暂停——切 tab/进详情/退
 * 后台都不会双声道，池中播放器恒暂停静音不算激活。
 * 取流/播放失败显示封面 + 重试；点画面暂停/继续，点「播放」带进度
 * 进全屏续播。
 */
@OptIn(UnstableApi::class)
@Composable
private fun FeedPage(
    drama: UiDrama,
    /** 一页的固定高度（真全屏 = 窗口高），根容器按此撑满，
     *  不靠 pager 约束猜测，页与页之间不留缝不露下一条。 */
    pageHeight: Dp,
    isCurrent: Boolean,
    isNext: Boolean = false,
    feedActive: Boolean = true,
    blurCover: Boolean = false,
    /** 本条全部变体（VariantGate 探测排序，首项默认）；播放失败
     *  自动顺位换下一条可达变体，全挂才显示错误+重试。 */
    variantList: FeedVariantList,
    resolveError: String,
    resolving: Boolean,
    onPlayFeed: (UiDrama, Long) -> Unit,
    onOpenDrama: (UiDrama) -> Unit,
    onRetry: () -> Unit,
    onProgress: (Long, Long) -> Unit,
    /** 275 当前页首帧回报（独占门/分段日记在数据层）。 */
    onFirstFrame: () -> Unit = {},
) {
    val variants = variantList.items
    val context = LocalContext.current
    var playError by remember(drama.id) { mutableStateOf("") }
    var retryTick by remember(drama.id) { mutableIntStateOf(0) }
    // 当前尝试的变体下标（失败自动 +1 换源）；变体列表换新
    // （重取址）时归零。探针明确不可达的变体跳过不试
    // 266 初值认 isDefault（数据层已排首，这里再兜底：
    // 缓存里旧顺序列表也不播错线路）
    var variantIndex by remember(drama.id) {
        mutableIntStateOf(
            variants.indexOfFirst { it.isDefault }.coerceAtLeast(0),
        )
    }
    val playableVariants = remember(variants) {
        variants.filter { it.probeReachable != false }.ifEmpty { variants }
    }
    LaunchedEffect(variants) {
        variantIndex = playableVariants.indexOfFirst { it.isDefault }
            .coerceAtLeast(0)
    }
    val variant = playableVariants.getOrNull(variantIndex)
    var firstFrameSeen by remember(drama.id, variant?.url) {
        mutableStateOf(false)
    }
    // 视频真实宽高比（0=未知）：横版（宽>高）首页完整
    // 显示不裁切（同播放页自动档 FIT/黑边），竖版保持
    // 全屏裁切填充。双核尺寸回调写入，换变体归零重判
    var videoAspect by remember(drama.id, variant?.url) {
        mutableFloatStateOf(0f)
    }
    val isLandscapeVideo = videoAspect > 1f
    fun noteExoVideoSize(
        videoSize: androidx.media3.common.VideoSize,
    ) {
        if (videoSize.width > 0 && videoSize.height > 0) {
            val aspect = videoSize.width *
                videoSize.pixelWidthHeightRatio / videoSize.height
            // 旋转 90/270 的竖拍横存按显示方向判横竖
            videoAspect =
                if (videoSize.unappliedRotationDegrees % 180 != 0) {
                    1f / aspect
                } else {
                    aspect
                }
        }
    }
    // 260 预载错误暂存：下一条预载时出错不吞、不等 12 秒
    // 看门狗，滑到当前页立即换源（旧版预载错误被吞，变
    // 当前后还要等首帧看门狗 12 秒才换源）
    var preloadError by remember(drama.id, variant?.url) {
        mutableStateOf("")
    }
    // 首帧耗时日记：记变当前页时刻，首帧到时打一条
    var currentSinceMs by remember(drama.id) { mutableLongStateOf(0L) }
    var firstFrameDiaryDone by remember(drama.id, variant?.url) {
        mutableStateOf(false)
    }
    fun advanceOrFail(message: String) {
        // 260 日记问题（252 日记：同主机变体逐条
        // CONTAINER_MALFORMED 换源 30+ 次）：失败后跳过
        // 同主机其余变体（同源加密容器大概率全挂），直接
        // 试异主机线路；无异主机才报错，不逐条烧时间
        // 294 日记#230-232：本地/瞬时错误（Subprocess、
        // 内核创建失败、超时）与主机无关，只顺位试下一
        // 条，不跳光同主机线路；确定性主机/容器类才跳
        val lowerMsg = message.lowercase()
        val skipSameHost = listOf(
            "container_malformed", "parsing_container",
            "parsing_manifest", "response code: 403",
            "failed to open", "invalid response",
        ).any { it in lowerMsg }
        val failedHost = if (skipSameHost) variant?.url?.let {
            runCatching { android.net.Uri.parse(it).host }.getOrNull()
        } else {
            null
        }
        var next = variantIndex + 1
        while (next < playableVariants.size && failedHost != null &&
            runCatching {
                android.net.Uri.parse(playableVariants[next].url).host
            }.getOrNull() == failedHost
        ) {
            next++
        }
        if (next < playableVariants.size) {
            com.lvguo.video.data.DiaryStore.add(
                "推荐流换源：《${drama.title}》当前变体失败" +
                    "（$message），" +
                    if (skipSameHost) {
                        "跳过同主机 ${next - variantIndex - 1} 条改试异主机线路"
                    } else {
                        "顺位试下一条线路"
                    },
            )
            variantIndex = next
        } else {
            // 294：终局才落「播放失败：」触发失败日记；
            // 预载/换源可恢复的错误行已改非触发措辞
            com.lvguo.video.data.DiaryStore.add(
                "播放失败：推荐流《${drama.title}》全部线路失败：$message",
            )
            playError = message
        }
    }
    LaunchedEffect(isCurrent, variant?.url) {
        if (isCurrent) {
            currentSinceMs = android.os.SystemClock.elapsedRealtime()
            if (preloadError.isNotEmpty() && playError.isEmpty()) {
                val msg = preloadError
                preloadError = ""
                com.lvguo.video.data.DiaryStore.add(
                    "推荐流预载错误变当前立即换源：《${drama.title}》$msg",
                )
                advanceOrFail(msg)
            }
        }
    }
    LaunchedEffect(firstFrameSeen, isCurrent, variant?.url) {
        if (firstFrameSeen && isCurrent && !firstFrameDiaryDone) {
            firstFrameDiaryDone = true
            onFirstFrame()
            val base = currentSinceMs
            com.lvguo.video.data.DiaryStore.add(
                "推荐流首帧耗时：《${drama.title}》变当前后 " +
                    if (base > 0) {
                        "${android.os.SystemClock.elapsedRealtime() - base}ms"
                    } else {
                        "已预载就绪"
                    },
            )
        }
    }
    var userPaused by remember(drama.id) { mutableStateOf(false) }
    var lifecycleResumed by remember { mutableStateOf(true) }
    // 进度只在点「播放」/离开时读，不参与重组
    val positionMs = remember(drama.id) { mutableLongStateOf(0L) }
    // 出过错的播放器实例：离开时释放而非停回池中（坏的不许复用）
    val failedPlayer = remember(drama.id) {
        mutableStateOf<ExoPlayer?>(null)
    }
    val errorText = playError.ifEmpty { resolveError }
    // 当前页播放、下一页影子预备；其余页只显示封面，不借播放器。
    // 带密钥 MP4 走 libmpv（下方 mpvEngine），不借系统内核、
    // 也不做影子预备（mpv 实例重，只给当前页建）
    val mpvVariant = variant?.takeIf { usesMpvKernel(it) }
    val showPlayer = (isCurrent || isNext) &&
        variant != null && mpvVariant == null && playError.isEmpty()
    val shouldPlay = isCurrent && feedActive &&
        lifecycleResumed && !userPaused
    // 263 播放时不息屏：首页当前条在播即常亮，滑走/暂停释放
    val feedActivity = (context as? android.app.Activity)
    DisposableEffect(shouldPlay) {
        if (shouldPlay) {
            feedActivity?.window?.addFlags(
                android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
            )
        }
        onDispose {
            if (shouldPlay) {
                feedActivity?.window?.clearFlags(
                    android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
                )
            }
        }
    }

    // 所有权：acquire 从影子池借出（或新建并 prepare），本页持有；
    // 下方 DisposableEffect 离开时 park 交回或出错释放，只交一次。
    val player = if (showPlayer && variant != null) {
        remember(drama.id, variant.url, retryTick) {
            FeedShadowRegistry.acquire(
                context, drama.id, variant,
                // 代理按站源（模块）id 取设置，与播放页同口径；
                // drama.sourceId 是剧目 id，传错会取不到代理配置
                drama.source.ifBlank { null },
            )
        }
    } else {
        null
    }

    if (player != null && variant != null) {
        DisposableEffect(player, variant.url) {
            val listener = object : Player.Listener {
                override fun onPlayerError(error: PlaybackException) {
                    // 坏播放器剔除出池并标记，onDispose 直接释放，
                    // 重试走 acquire 必然拿到新建的
                    failedPlayer.value = player
                    FeedShadowRegistry.evict(drama.id, variant.url)
                    com.lvguo.video.data.DiaryStore.add(
                        "推荐流播放错误（待换源）：《${drama.title}》" +
                            error.errorCodeName
                    )
                    // 当前页立即换源；预载页先暂存，变当前
                    // 立即换源（260，不吞错误等看门狗）
                    if (isCurrent) {
                        advanceOrFail(error.message ?: "系统内核错误")
                    } else {
                        preloadError = error.message ?: "系统内核错误"
                    }
                }
                override fun onRenderedFirstFrame() {
                    firstFrameSeen = true
                }
                override fun onVideoSizeChanged(
                    videoSize: androidx.media3.common.VideoSize,
                ) {
                    noteExoVideoSize(videoSize)
                }
                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    // 影子池复用的播放器换 surface 后首帧回调未必
                    // 再触发（播放页同款教训）；已在播且进度推进
                    // 即视为有画面，撤海报覆盖层
                    if (isPlaying && player.currentPosition > 0 &&
                        player.videoSize.width > 0
                    ) {
                        firstFrameSeen = true
                    }
                }
            }
            player.addListener(listener)
            // 影子池复用已备好尺寸时回调未必补发，先读现值
            // 定横竖，封面/视频面首帧前就同口径
            noteExoVideoSize(player.videoSize)
            // 媒体源已在 acquire 时注入并 prepare（池中复用的更是
            // 已缓冲好），这里不重设，免把预备成果清掉。进度与
            // 离开时记录的偏差大才 seek（复用时通常本就停在原地）
            val drift = player.currentPosition - positionMs.longValue
            if (positionMs.longValue > 0 && (drift > 1_500 || drift < -1_500)) {
                player.seekTo(positionMs.longValue)
            }
            onDispose {
                // 滑走/进全屏/切 tab：记进度后交回影子池停放
                // （暂停静音、保留缓冲，滑回即播）；出过错的释放
                val pos = player.currentPosition.coerceAtLeast(0)
                val dur = player.duration.takeIf { it > 0 } ?: 0L
                if (pos > 0) onProgress(pos, dur)
                player.removeListener(listener)
                // 285 surface 随交回/释放失效：复位首帧标记，
                // 滑回重绑 surface 前海报先挡，不露黑面
                firstFrameSeen = false
                if (failedPlayer.value === player) {
                    player.pause()
                    player.release()
                } else {
                    FeedShadowRegistry.park(drama.id, variant.url, player)
                }
            }
        }
        // 首帧看门狗：当前页不出首帧（黑屏无声）按失败换源/
        // 显示错误，不许无限转圈。影子页不计（无 surface 本就无帧）
        LaunchedEffect(player, isCurrent, variant.url, shouldPlay) {
            if (!isCurrent || !shouldPlay) return@LaunchedEffect
            // 日记正常首帧 300-900ms，6s 起判（同 mpv 口径，
            // 旧版系统内核 8s+4s 干等）；缓冲已攒到 0.5s
            // 以上说明分片在来，延长一轮 3s 不误判慢网，
            // 只滴了几十 ms 的慢链直接换源不陪等
            delay(6_000)
            if (!firstFrameSeen && playError.isEmpty() &&
                player.bufferedPosition - player.currentPosition >= 500
            ) {
                delay(3_000)
            }
            if (!firstFrameSeen && playError.isEmpty()) {
                failedPlayer.value = player
                FeedShadowRegistry.evict(drama.id, variant.url)
                advanceOrFail("起播超时")
            }
        }
        // 暂停仲裁单一出口：shouldPlay 变化即应用（影子页恒暂停静音）
        LaunchedEffect(player, shouldPlay) {
            player.volume = if (shouldPlay) 1f else 0f
            player.playWhenReady = shouldPlay
            if (!shouldPlay) player.pause()
        }
        // 285 预载首帧认帧：下一页暂停预备时旧轮询只认
        // 当前页、且要求在播+进度>0，暂停在 0 的首帧永远
        // 认不出来（池复用换 surface 后 onRenderedFirstFrame
        // 又未必补发）——滑动中封面一直压着、落定变当前
        // 还要闪一层封面+转圈等播放推进。改下一页也轮询：
        // READY+有视频尺寸后同位 seek 一次，逼渲染器把
        // 当前帧真绘到本页 surface 上（暂停 seek 必出帧），
        // 回调补发即认帧；回调仍不来则 seek 后两轮
        // （约 300ms，帧早已上屏）兜底认帧撤封面，滑动中
        // 直接露首帧、落定即播无封面闪。未 READY 不认，
        // 封面继续挡黑。认帧后下一页停轮询，落定变当前
        // 时本效应按 isCurrent 重启记进度
        LaunchedEffect(player, isCurrent, isNext) {
            if (!isCurrent && !isNext) return@LaunchedEffect
            var forcedFrameSeek = false
            var seekPolls = 0
            while (true) {
                if (isNext && firstFrameSeen) return@LaunchedEffect
                if (isCurrent) {
                    positionMs.longValue =
                        player.currentPosition.coerceAtLeast(0)
                }
                if (!firstFrameSeen) {
                    when {
                        isCurrent && player.isPlaying &&
                            player.currentPosition > 0 &&
                            player.videoSize.width > 0 ->
                            firstFrameSeen = true
                        isNext &&
                            player.playbackState ==
                                Player.STATE_READY &&
                            player.videoSize.width > 0 -> {
                            if (!forcedFrameSeek) {
                                forcedFrameSeek = true
                                player.seekTo(player.currentPosition)
                            } else if (++seekPolls >= 2) {
                                firstFrameSeen = true
                            }
                        }
                    }
                }
                delay(if (firstFrameSeen) 1_000 else 150)
            }
        }
    }

    // 退后台暂停、回前台按仲裁恢复（用户手动暂停的不自动续）；
    // 双核共用，恒注册（旧版只在系统内核分支里，mpv 页会漏）
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                // 271 前台误判：ON_PAUSE 在弹窗/PiP/多窗也
                // 触发，不等于退后台；ON_STOP 才算真后台
                Lifecycle.Event.ON_STOP -> lifecycleResumed = false
                Lifecycle.Event.ON_START -> lifecycleResumed = true
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // libmpv feed 页（带密钥 MP4）：当前页播、只预载下一页
    // （260：上一页预载纯浪费带宽/引擎，三引擎各囤 120 秒
    // 缓存抢当前页；预载限缓存见 MpvEngine）。预载出错先
    // 暂存，滑到当前页立即换源，不等 12 秒看门狗。
    val isCurrentState = rememberUpdatedState(isCurrent)
    val mpvEngine = if ((isCurrent || isNext) &&
        mpvVariant != null && playError.isEmpty()
    ) {
        remember(drama.id, mpvVariant.url, variantIndex, retryTick) {
            MpvEngine.create(
                context,
                object : MpvEngine.Listener {
                    override fun onFirstFrame() {
                        firstFrameSeen = true
                    }
                    override fun onVideoSize(
                        width: Int,
                        height: Int,
                    ) {
                        if (width > 0 && height > 0) {
                            videoAspect =
                                width.toFloat() / height
                        }
                    }
                    override fun onEnded() {
                        // loop-file=inf 本不应播完；真播完手动回头
                    }
                    override fun onError(message: String) {
                        com.lvguo.video.data.DiaryStore.add(
                            "推荐流mpv播放错误（待换源）：《${drama.title}》$message" +
                                "（当前页=${isCurrentState.value}）",
                        )
                        if (isCurrentState.value) {
                            advanceOrFail(message)
                        } else {
                            preloadError = message
                        }
                    }
                },
            )?.also { engine ->
                engine.load(
                    url = mpvVariant.url,
                    headers = sanitizeHeaders(mpvVariant.headers),
                    keyHex = mpvKeyHex(mpvVariant) ?: "",
                    startMs = positionMs.longValue,
                    loop = true,
                    autoplay = isCurrent,
                    muted = !isCurrent,
                    preload = !isCurrent,
                    proxyUrl = mpvProxyFor(
                        drama.source.ifBlank { null },
                    ),
                )
            }
        }
    } else {
        null
    }
    if (mpvEngine != null) {
        DisposableEffect(mpvEngine) {
            onDispose {
                val pos = mpvEngine.positionMs()
                if (pos > 0) onProgress(pos, mpvEngine.durationMs())
                // 285 同系统内核：引擎释放后首帧标记复位，
                // 重建前海报挡黑面
                firstFrameSeen = false
                mpvEngine.release()
            }
        }
        // 暂停仲裁单一出口（同系统内核口径）
        LaunchedEffect(mpvEngine, shouldPlay) {
            mpvEngine.setMuted(!shouldPlay)
            if (shouldPlay) mpvEngine.play() else mpvEngine.pause()
        }
        // 首帧看门狗 6 秒：日记正常首帧<1s，12s干等太卡
        LaunchedEffect(mpvEngine, shouldPlay) {
            if (!shouldPlay) return@LaunchedEffect
            delay(6_000)
            if (!firstFrameSeen && playError.isEmpty() &&
                mpvEngine.bufferedMs() > 0
            ) {
                delay(4_000)
            }
            if (!firstFrameSeen && playError.isEmpty()) {
                advanceOrFail("起播超时")
            }
        }
        // 285 预载首帧认帧（同系统内核口径）：下一页暂停
        // 预载旧轮询不查、且认帧条件要位置>0，暂停在 0
        // 的首帧认不出来，滑动中封面压着、落定闪封面。
        // 改下一页也轮询并调引擎 checkFirstFrame 严格认帧
        // （vo+尺寸+已缓冲，suppress 残留/纯音频不误认），
        // 认帧即撤封面露首帧、落定即播；未就绪封面挡黑。
        // 认帧后下一页停轮询，落定变当前时按 isCurrent 重启
        LaunchedEffect(mpvEngine, isCurrent, isNext) {
            if (!isCurrent && !isNext) return@LaunchedEffect
            while (true) {
                if (isNext && firstFrameSeen) return@LaunchedEffect
                if (isCurrent) {
                    positionMs.longValue = mpvEngine.positionMs()
                }
                // 263: 首帧信号可能在 surface 挂上前发过而
                // 丢失（声音已出、转圈不撤）。每 250ms 查
                // vo+视频尺寸，真有画面才撤海报；纯音频
                // vo 为空不误撤（261 有声无画口径保留）。
                // 266 放宽：isPlaying+video-params>0 即认
                // 首帧（current-vo 读不到时旧口径画面已出
                // 海报不撤）；或 vo+尺寸+位置推进
                if (!firstFrameSeen &&
                    mpvEngine.bufferedMs() > 0 &&
                    mpvEngine.checkFirstFrame(
                        if (isNext) "285预载轮询" else "285当前轮询",
                    )
                ) {
                    firstFrameSeen = true
                } else if (!firstFrameSeen && isCurrent &&
                    ((mpvEngine.isPlaying &&
                        mpvEngine.videoParamsReady()) ||
                        (mpvEngine.hasVideoFrame() &&
                            positionMs.longValue > 0))
                ) {
                    firstFrameSeen = true
                }
                // 285 首帧到后降到 1s 一查（同系统内核口径）：
                // native 属性读在主线程，250ms 轮询整段播放期
                // 都在抢滑动帧；首帧前保持 250ms 快撤海报
                delay(if (firstFrameSeen) 1_000 else 250)
            }
        }
    }
    // mpv 引擎创建失败（.so 载入不了）：换下一条线路，
    // 不许停在海报+转圈
    LaunchedEffect(isCurrent, mpvVariant?.url, variantIndex, retryTick) {
        if (isCurrent && mpvVariant != null && mpvEngine == null &&
            playError.isEmpty()
        ) {
            advanceOrFail("libmpv内核创建失败")
        }
    }

    Box(
        Modifier.fillMaxWidth().height(pageHeight)
            .background(Color.Black)
    ) {
        // 262 海报单层（旧版底层+覆盖层双份全屏解码绘制，
        // 首帧后底层仍在视频下每帧合成）：当前页首帧前覆盖
        // 层挡 surface 黑洞、首帧到即撤；非当前/无播放器页
        // 只画一层海报（见下方）。feed 封面 720→512 减解码。
        // 267 真预载：下一页也挂 surface。旧版下一页 mpv
        // load 挂在 pendingLoad 等 surface，根本没缓冲，
        // 滑到才从零起播（desired 修复后能播但不快）。
        // 下一页 surface 在海报下预载暂停静音，滑到首帧
        // 已就绪直接出画；Exo 影子同理提前绑 surface。
        if ((player != null || mpvEngine != null) &&
            (isCurrent || isNext)
        ) {
            if (mpvEngine != null) {
                MpvSurface(
                    engine = mpvEngine,
                    // 横版 fit 完整显示（panscan=0 留黑边，
                    // 同播放页自动档）；竖版 fill 裁切填满不变
                    aspectMode = if (isLandscapeVideo) "fit"
                    else "fill",
                    modifier = Modifier.fillMaxSize().clickable {
                        if (isCurrent) userPaused = !userPaused
                    },
                )
            } else if (player != null) {
            AndroidView(
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        this.player = player
                        useController = false
                        // shutter 透明：首帧前不许 PlayerView 自带
                        // 黑幕盖住海报（surface 黑洞由覆盖层挡）
                        setShutterBackgroundColor(
                            android.graphics.Color.TRANSPARENT,
                        )
                        setResizeMode(
                            // 横版 FIT 完整显示留黑边（同播放页
                            // 自动档）；竖版 ZOOM 裁切填满不变
                            if (isLandscapeVideo) {
                                AspectRatioFrameLayout.RESIZE_MODE_FIT
                            } else {
                                AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                            },
                        )
                    }
                },
                // 262: 同 player 不重设（重设触发 surface 重绑/
                // 首帧重走）；resize 随横竖判定更新（尺寸回调
                // 晚于 factory 到达，只改模式不重绑 surface）
                update = {
                    if (it.player !== player) it.player = player
                    it.setResizeMode(
                        if (isLandscapeVideo) {
                            AspectRatioFrameLayout.RESIZE_MODE_FIT
                        } else {
                            AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                        },
                    )
                },
                modifier = Modifier.fillMaxSize().clickable {
                    if (isCurrent) userPaused = !userPaused
                },
            )
            }
            if (!firstFrameSeen && isCurrent) {
                // 首帧前海报覆盖层：挡住 surface 黑洞；点按同样
                // 暂停/继续，不吞手势。起播中叠转圈明示在加载，
                // 不是黑屏卡死
                Box(
                    Modifier.fillMaxSize().clickable {
                        userPaused = !userPaused
                    },
                ) {
                    // 301 切集不要封面,黑底+转圈
                    if (!userPaused && errorText.isEmpty()) {
                        CircularProgressIndicator(
                            color = Color.White,
                            modifier = Modifier.align(Alignment.Center),
                        )
                    }
                }
            }
            if (userPaused) {
                // iOS flashSymbol：40 semibold、white .95、padding 20、
                // black .35 圆底（直径 80）
                Box(Modifier.align(Alignment.Center).size(80.dp)
                    .background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(50)), // 304 暂停圆底加实
                    contentAlignment = Alignment.Center) {
                    LvIconView(
                        LvIcon.PAUSE, size = 40.dp,
                        tint = Color.White.copy(alpha = 0.95f),
                    )
                }
            }
        }
        // 285 下一页首帧已预载就绪时不再叠全屏海报：旧写法
        // 非当前页恒压一层海报在 surface 上，滑动时 GPU 要
        // 同时合成视频面 + 全屏位图（开模糊还有 RenderEffect）。
        // 首帧未到仍压海报挡黑洞，不黑屏；当前页首帧前走
        // 上方覆盖层，这里不重复叠（262 单层口径）。
        // 285 追加：预载暂停首帧由上方双内核轮询认帧（不再
        // 等落定播放推进），滑动中直接露 surface 首帧；
        // 落定 isNext→isCurrent 时播放器/引擎与 firstFrameSeen
        // 都不重建不复位（复位只在交回/释放的 onDispose），
        // 上方当前页覆盖层同样不出现，落定即播无封面闪
        if ((player == null && mpvEngine == null) ||
            (!isCurrent && !firstFrameSeen)
        ) {
            // 301 下一页不要封面,直接露首帧/黑底
            Box(Modifier.fillMaxSize().background(Color.Black))
        }
        // 错误/取流态叠在海报（及覆盖层）之上，任何分支都看得见：
        // 旧版只在「无播放器」分支显示，借到播放器后失败即黑屏
        when {
            isCurrent && errorText.isNotEmpty() -> Column(
                Modifier.align(Alignment.Center).padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    "播放失败：$errorText", color = Color.White, fontSize = 13.sp,
                    modifier = Modifier.background(
                        Color.Black.copy(alpha = 0.70f), RoundedCornerShape(8.dp) // 304 错误提示加实
                    ).padding(10.dp),
                )
                Spacer(Modifier.height(10.dp))
                Button(
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                    onClick = {
                    // 重试不许复用失败的池中播放器（出错时已
                    // evict，这里再兜一层同 key 残留）
                    variant?.let {
                        FeedShadowRegistry.evict(drama.id, it.url)
                    }
                    playError = ""
                    variantIndex = 0
                    retryTick++
                    onRetry()
                }) { Text("重试") }
            }
            isCurrent && player == null && mpvEngine == null &&
                (resolving || variant == null) ->
                CircularProgressIndicator(
                    color = Color.White,
                    modifier = Modifier.align(Alignment.Center),
                )
        }
        // 底部渐变罩（iOS FeedCellView）：高 160、clear→black .65
        Box(
            Modifier.align(Alignment.BottomStart).fillMaxWidth()
                .height(160.dp)
                .drawWithCache {
                    // 有限 endY + 按尺寸缓存 Brush（260 玻璃/
                    // 渐变口径：绝不无穷坐标、不逐帧分配）
                    val brush = Brush.verticalGradient(
                        listOf(
                            Color.Transparent,
                            Color.Black.copy(alpha = 0.65f),
                        ),
                        startY = 0f,
                        endY = size.height,
                    )
                    onDrawBehind { drawRect(brush) }
                }
        )
        // 信息胶囊（对齐 iOS 截图）：剧名+第1集+箭头合并一个
        // white .22 胶囊，h12/v8、spacing 8、剧名 headline 17
        // semibold、集数 caption semibold 12 white .9、箭头 12 bold；
        // 容器 h16、底距 = 导航栏 inset + 86（底栏底距 10 +
        // 栏高 66 + 间隔 10，胶囊恒在悬浮底栏上方，三键导航
        // 也不被压）。简介整段
        // 不显示（iOS 已删）。点胶囊进全屏播放（详情走网格/搜索）
        Row(
            Modifier.align(Alignment.BottomStart).fillMaxWidth()
                .navigationBarsPadding()
                .padding(start = 16.dp, end = 16.dp, bottom = 86.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                Modifier.weight(1f, fill = false)
                    .tvFocusHighlight(RoundedCornerShape(50))
                    .clip(RoundedCornerShape(50))
                    // 304 信息胶囊加实体感：原白 .22 压亮
                    // 画面上近乎隐形，改黑 .48 实底+细亮边，
                    // 白字在任何画面上都读得清
                    .background(
                        Color.Black.copy(alpha = 0.48f),
                        RoundedCornerShape(50),
                    )
                    .border(
                        1.dp,
                        Color.White.copy(alpha = 0.35f),
                        RoundedCornerShape(50),
                    )
                    .clickable {
                        // iOS handleInfoTap：失败态点按先重试激活
                        if (errorText.isNotEmpty()) onRetry()
                        else onPlayFeed(drama, positionMs.longValue)
                    }
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    drama.title, color = Color.White, fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (resolving) {
                    CircularProgressIndicator(
                        color = Color.White,
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.dp,
                    )
                } else if (errorText.isNotEmpty()) {
                    Text(
                        "打开失败，重试", color = Color(0xFFFF9500),
                        fontSize = 12.sp, maxLines = 1,
                    )
                } else {
                    // iOS 截图口径：胶囊内「第1集」+ 箭头（feed 播的
                    // 就是第 1 集），不再显示总集数
                    Text(
                        "第1集",
                        color = Color.White.copy(alpha = 0.9f),
                        fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                    )
                }
                LvIconView(
                    LvIcon.CHEVRON_RIGHT, size = 12.dp, tint = Color.White,
                )
            }
        }
    }
}

/** 首页文件模式恒有的当前源卡片（同 iOS fileContent 底部 FileSourceRow）。 */
@Composable
private fun CurrentFileSourceCard(source: FileSource, onClick: () -> Unit) {
    // iOS fileContent 当前源卡：regular 玻璃、圆角 16、padding 14
    Box(
        Modifier.fillMaxWidth().tvFocusHighlight(RoundedCornerShape(16.dp))
            .glassSurface(RoundedCornerShape(16.dp), elevation = 2.dp, dense = true)
            .clickable { onClick() }
    ) {
        Row(
            Modifier.padding(14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            LvIconView(
                if (source.nativeMode) LvIcon.CLOUD else LvIcon.DRIVE,
                size = 22.dp,
                tint = MaterialTheme.colorScheme.primary,
            )
            Column(Modifier.weight(1f)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        source.name, fontWeight = FontWeight.Medium,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    Box(
                        Modifier.clip(RoundedCornerShape(50))
                            .glassSurface(RoundedCornerShape(50), elevation = 1.dp, dense = true)
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    ) {
                        Text("当前", fontSize = 10.sp)
                    }
                }
                Text(
                    "${source.type.label} · ${source.host}",
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            LvIconView(
                LvIcon.CHEVRON_RIGHT, size = 16.dp,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}
