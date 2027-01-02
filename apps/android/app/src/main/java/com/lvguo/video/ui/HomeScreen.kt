package com.lvguo.video.ui

import androidx.compose.ui.composed
import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.draw.shadow
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.ui.input.pointer.PointerEventTimeoutCancellationException
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed as lazyItemsIndexed
import androidx.compose.foundation.lazy.staggeredgrid.LazyStaggeredGridState
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridItemSpan
import androidx.compose.foundation.lazy.staggeredgrid.itemsIndexed as staggeredItemsIndexed
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.pager.PageSize
import androidx.compose.foundation.pager.PagerDefaults
import androidx.compose.foundation.pager.VerticalPager
import androidx.compose.foundation.pager.HorizontalPager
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
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.nativeKeyCode
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.text.input.ImeAction
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.Velocity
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
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.withTimeout
import com.lvguo.video.playback.MpvEngine
import com.lvguo.video.playback.PlaybackHolder
import com.lvguo.video.playback.PlaybackService
import com.lvguo.video.module.DanmakuItem
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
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

/** 521 手机分类大类（固定六大类，TV 不派生不用）。 */
private val HOME_MAJOR_CATEGORIES = listOf(
    "全部", "电影", "剧集", "综艺", "动漫", "短剧",
    "纪录片", "原盘",
)

/**
 * 521 按模块分类 name+group 关键词归大类：短剧先于
 * 剧集（「短剧」含「剧」）、番剧归动漫先于剧集；
 * 未匹配返回 null，只进「全部」。模块分类 id 仍是
 * 子类选中键，大类只做手机端子类行过滤，不合成
 * 新分类、不改模块原序。
 */
private fun homeMajorOf(c: UiCategory): String? {
    val text = (c.name + " " + c.group).lowercase()
    return when {
        listOf("原盘", "蓝光", "remux").any { it in text } -> "原盘"
        listOf("纪录", "documentary").any { it in text } -> "纪录片"
        listOf("短剧", "微短", "竖屏", "short")
            .any { it in text } -> "短剧"
        listOf(
            "动漫", "动画", "番剧", "国漫", "日漫",
            "二次元", "anime", "cartoon",
        ).any { it in text } -> "动漫"
        listOf("综艺", "真人秀", "脱口秀", "选秀", "variety")
            .any { it in text } -> "综艺"
        listOf("电影", "影片", "院线", "movie", "film")
            .any { it in text } -> "电影"
        listOf("剧", "drama", "series")
            .any { it in text } -> "剧集"
        else -> null
    }
}

// 285 @Immutable：tags/headers 构造后从不原地改（全仓只读），
// 标注后 FeedPage/DramaCard 参数判稳，滑动期父级重组
// （预取回填 variants 映射等）不再连带三页全量重组
@Immutable
data class UiDrama(
    val id: String = "", val source: String = "", val sourceId: String = "",
    val title: String = "", val desc: String = "", val coverUrl: String = "",
    val backdropUrl: String = "",
    val totalEpisodes: Int = 0, val score: String = "", val year: String = "",
    val tags: List<String> = emptyList(), val watched: Boolean = false,
    val author: String = "", val authorId: String = "",
    val authorAvatar: String = "", val awemeId: String = "",
    val likeCount: Long = 0, val commentCount: Long = 0,
    val collectCount: Long = 0, val shareCount: Long = 0,
    val liked: Boolean = false, val collected: Boolean = false,
    val followingAuthor: Boolean = false,
    val contentType: String = "",
    val showEpisodeBar: Boolean = true,
    /** 源明确完结标记（不按集数/年份猜，完结不挂「新集」）。 */
    val finished: Boolean = false,
    /** 源更新口径原文（更新至N集/全N集等），空则按集数推导。 */
    val remark: String = "",
)

data class UiChapter(
    val id: String = "", val title: String = "", val episodeLabel: String = "",
    val season: String = "", val referer: String = "", val mediaType: String = "",
    val rawJson: String = "",
)

@Immutable
data class UiVariant(
    val id: String = "", val label: String = "", val url: String = "",
    /**
     * 504 线路健康反馈契约：源变体 siteId 与纯线路名
     * lineName 透传（label 是显示名，可能已拼「线路名 ·
     * 1080P」；lineName 保持源原名）。恢复链重取址时把
     * 失败变体的这两项回传模块记健康账降权；源未给
     * siteId 时为空。落盘只经 CatalogCache 流池清洗
     * 字段（非凭据，可存），其余不落盘。
     */
    val siteId: String = "",
    val lineName: String = "",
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
    /** 366 IP 直连 HTTPS 证书容忍（网飞猫超清2）：走 libmpv 关 tls-verify。 */
    val tlsInsecure: Boolean = false,
    /** 369 外部播放变体（爱优腾官方 App）：externalAppUrl/
     *  externalWebUrl 非空即外部跳转，不进宿主播放器。 */
    val externalAppUrl: String = "",
    val externalWebUrl: String = "",
    val externalPackage: String = "",
    val externalPlatform: String = "",
    val externalQualityLabel: String = "",
    /** 376 全部官方包名（兜底拉起逐个试）。 */
    val externalPackages: List<String> = emptyList(),
    /** 376 网页播放变体：webPlayUrl 非空即绿果内官方
     *  网页播放，不进宿主播放器、不拉起官方 App。 */
    val webPlayUrl: String = "",
    val webPlatform: String = "",
    val webAccountId: String = "",
    val webCookieDomains: List<String> = emptyList(),
    /** 网页播放原生化提示（源下发选择器/画质文案/预连接，透传播放屏）。 */
    val webNativeHints: com.lvguo.video.module.WebNativeHints? = null,
    val webFallbackUrl: String = "",
    val webRoute: String = "",
    val webBorderless: Boolean = false,
    /** 433 源trialInfo透传：试看风险门控截流/如实提示。 */
    val webTrialRisk: String = "",
    val webMayShowTrial: Boolean = false,
    val webRequiresVip: Boolean = false,
    val webAdMayPlay: Boolean = false,
    /** 434 源1.2.0播放契约透传播放屏。 */
    val webReferer: String = "",
    val webUserAgent: String = "",
    val webViewportWidth: Int = 0,
    val webLoadMode: String = "",
) {
    val isExternal: Boolean
        get() = externalAppUrl.isNotEmpty() ||
            externalWebUrl.isNotEmpty() ||
            externalPackage.isNotEmpty() ||
            externalPackages.isNotEmpty()
    val isWeb: Boolean get() = webPlayUrl.isNotEmpty()
    /** 外部/网页变体统一拦截口径：绝不进播放器/下载/投屏。 */
    val isExternalOrWeb: Boolean get() = isExternal || isWeb
    val isPlayable: Boolean
        get() = !isExternalOrWeb && url.isNotBlank()
}

data class PlayRequest(
    val drama: UiDrama, val chapters: List<UiChapter> = emptyList(),
    val chapterIndex: Int = 0, val variants: List<UiVariant> = emptyList(),
    val startPositionMs: Long = 0L,
    /** variants 属于哪一集（-1 = 尚无变体）；切集后旧变体不许串播。 */
    val variantsChapterIndex: Int = -1,
    /** 本地下载播放：每集一个直达变体，切集不走模块 resolve。 */
    val chapterVariants: List<UiVariant> = emptyList(),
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
    placeholderIcon: LvIcon = LvIcon.PLAY,
    /** TV 默认关淡入：焦点快速移动时每格一层 alpha 动画+离屏合成
     * 是卡顿大头，电视上直接显图（显式传 true 也被下方收口）。 */
    fade: Boolean = !LocalIsTv.current,
    /** 裁切对齐：hero 竖海报横裁时上部对齐少裁头。 */
    alignment: Alignment = Alignment.Center,
) {
    // TV 收口，一处覆盖所有调用点（短视频全屏衬底/封面模糊
    // 设置）：永不淡入；模糊不走 RenderEffect（逐帧 GPU 滤镜
    // 是 TV 卡顿源），改降采样小图放大，模糊语义不落空
    val isTvCover = LocalIsTv.current
    val effectiveFade = fade && !isTvCover
    // 手机 API 31+ 才用 RenderEffect；TV 与低 API 走降采样
    val renderEffectBlur = blur && !isTvCover &&
        android.os.Build.VERSION.SDK_INT >= 31
    val downsampleBlur = blur && !renderEffectBlur
    // 分档取缓存（两端同口径）：按本格目标档取图，
    // 网格不采样详情大图、小图不顶替横版大图；无够大
    // 档时 CoverLoader 用最大小档兜底先显、load 再补
    // 目标档，详情返回网格不闪占位
    val cachedSize = maxPixelSize
    var bitmap by remember(url) {
        mutableStateOf(
            // 498 手机网格磁盘缓存同步秒显（名称先显、骨架只占封面）；
            // TV/大图仍异步，不占焦点帧
            if (!isTvCover && maxPixelSize <= 512) {
                // 503 只取内存缓存：cachedSync 在组合主线程读盘+解码，
                // 网格滚动/刷新逐格卡顿、封面出不全。磁盘走异步 load。
                CoverLoader.cached(url, cachedSize)
            } else {
                CoverLoader.cached(url, cachedSize)
            },
        )
    }
    var fadedIn by remember(url) {
        mutableStateOf(bitmap != null)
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
        // 失败重试：旧逻辑只请求一次，超时即长期灰占位
        // （详情海报/网格灰卡）。有小图先显小图，升级失败
        // 保留小图不回灰；无图退避重试 3 次。
        var loaded = CoverLoader.load(url, maxPixelSize)
        var attempt = 0
        while (loaded == null && attempt < if (isTvCover) 1 else 3) {
            delay(if (attempt == 0) 2000 else 5000)
            loaded = CoverLoader.load(url, maxPixelSize)
            attempt++
        }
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
    // TV/关淡入不建动画状态：网格每格一个 Animatable 纯浪费，
    // 恒 1 直显（effectiveFade 只随设备形态定，不中途翻转）
    val alphaState: State<Float> = if (effectiveFade) {
        animateFloatAsState(
            targetValue = if (fadedIn) 1f else 0f,
            animationSpec = tween(150, easing = LvMotion.standard), // 262 淡入缩短，滑动中少占帧
            label = "coverFade",
        )
    } else {
        remember { mutableFloatStateOf(1f) }
    }
    // 285 淡入完成只翻转一次（derivedStateOf 不逐帧重组）：
    // 完成后撤 graphicsLayer，全屏海报不再常驻一层离屏合成，
    // pager 滑动时三页海报直接绘制少一层 GPU 合成
    val fadeDone by remember {
        derivedStateOf { alphaState.value >= 0.999f }
    }
    // TV 与 API 31 以下不用 RenderEffect：先缩成 1/16 小图
    // 再放大显示，线性插值即毛玻璃效果，模糊判定不落空；
    // 一次性缩放不逐帧滤镜，TV 焦点连切不掉帧
    val shown = remember(bitmap, downsampleBlur) {
        val bmp = bitmap
        if (bmp != null && downsampleBlur) {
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
    val blurEffect = remember(renderEffectBlur) {
        if (renderEffectBlur) {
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
                            // alphaState.value 在 layer 块读：
                            // 绘制相位，不逐帧重组整格
                            this.alpha = alphaState.value
                            renderEffect = blurEffect
                        }
                    } else {
                        Modifier
                    }
                ),
                contentScale = if (fit) ContentScale.Fit
                else ContentScale.Crop,
                alignment = alignment,
            )
        } else {
            // iOS CoverFrameContent 占位：quaternary 底 + secondary 图标
            LvIconView(
                placeholderIcon, size = 28.dp,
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
    /** 459 首页横版大卡（主人参考图）：手机 16:9 两列，TV/其它页不变。 */
    wide: Boolean = false,
    /** TV 横卡：16:9 封面裁切（源封面放大
     *  裁切，不假造横图），标题一行、集数角标、进度条。 */
    tvLandscape: Boolean = false,
    /** TV 预览 v4：标题/副标题压卡内底部，不在卡下占行。 */
    tvOverlaySub: String = "",
    tvNewBadge: Boolean = false,
    /** 519 豆瓣匹配分徽章（有才显，不编分）：「豆瓣 8.9」。 */
    doubanScore: String = "",
    /** 519 历史行百分比文案（压封面右下进度条上方）。 */
    progressLabel: String = "",
    /** 519 副标题覆盖（历史行「继续看 · 第N集」），空走原口径。 */
    subOverride: String = "",
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val isTv = LocalIsTv.current
    // TV 榜单固定 2:3：瀑布流可变高让 D-pad 上下焦点几何
    // 不可预测，电视上统一行高
    val effectiveVariableRatio = variableRatio && !isTv
    var coverAspect by remember(drama.id, effectiveVariableRatio) {
        mutableFloatStateOf(2f / 3f)
    }
    // 对照 iOS DramaCell：VStack spacing 6、封面 2:3 圆角 14
    // （瀑布流 VariableCoverFrame 圆角 10、比例钳制 2:3–16:9）、
    // 标题 footnote medium 13 预留两行、集数 caption2 11 secondary；
    // TV 三米外看标题放大到 15、副标题 12
    val isWide = wide && !isTv
    val isTvLandscape = tvLandscape && isTv
    val coverRadius = if (isWide || isTvLandscape) 12.dp else if (effectiveVariableRatio) 10.dp else 14.dp
    // State 对象传给 tvCoverFocus：卡体内不读 .value，
    // 移焦不重组整卡（见 TvSupport.tvCoverFocus）
    val tvFocusedState = remember { mutableStateOf(false) }
    // 466 卡片点击按压缩放（原只有水波纹）：同 GlassCard .98
    // spring 回弹，TV 焦点放大不叠、减动效直达（lvPressScale 内）
    val cardInteraction = remember { MutableInteractionSource() }
    Column(
        modifier.then(
            // TV 焦点避让：卡内预留放大空间（横 5dp/纵 4dp），
            // 选中放大 1.08 只吃预留间隙，邻块不被遮挡、
            // 不跳位；间隙随 160ms 缩放动画平滑收放
            if (isTv) Modifier.padding(horizontal = 5.dp, vertical = 4.dp)
            else Modifier,
        ).lvPressScale(cardInteraction).then(
            if (isTv) {
                // 焦点框只框海报（见 CoverImage 外层 Box），
                // 整卡只感知焦点状态，片名/副标题在框外
                Modifier.onFocusChanged {
                    tvFocusedState.value = it.hasFocus
                }
            } else {
                Modifier.tvFocusHighlight(RoundedCornerShape(14.dp))
            },
        ).clickable(
            interactionSource = cardInteraction,
            indication = if (isTv) null else LocalIndication.current,
        ) { onClick() },
    ) {
        Box(
            if (isTv) {
                Modifier.tvCoverFocus(
                    RoundedCornerShape(coverRadius), tvFocusedState,
                )
            } else {
                Modifier
            },
        ) {
            val ratioCallback = remember(effectiveVariableRatio) {
                if (effectiveVariableRatio) {
                    { ratio: Float ->
                        coverAspect = ratio.coerceIn(2f / 3f, 16f / 9f)
                    }
                } else {
                    null
                }
            }
            CoverImage(
                // 横版位（TV 横卡/手机宽卡/轮播）backdrop
                // 横图优先高清；无横图才裁竖封面，短剧竖
                // 海报上部对齐少裁头（见 alignment）
                if ((isTvLandscape || isWide) &&
                    drama.backdropUrl.isNotBlank()
                ) {
                    drama.backdropUrl
                } else {
                    drama.coverUrl
                },
                drama.title,
                Modifier.fillMaxWidth()
                    .aspectRatio(
                        if (isWide || isTvLandscape) 16f / 9f
                        else if (effectiveVariableRatio) coverAspect else 2f / 3f,
                    )
                    .clip(RoundedCornerShape(coverRadius)),
                blur = blurCover,
                // 分档解码：横版卡 720 档高清（卡宽约
                // 180dp、电视 2 倍密度约 360px，720 已
                // 2 倍过采样，再大只多解码/GPU 采样成本）；
                // TV 竖卡 512、手机竖卡 448
                maxPixelSize = when {
                    // 10130 TV 降档解码修卡顿：历史横卡
                    // 宽约223dp/子网格竖卡约150dp，2倍
                    // 密度 512/384 已够清，720/512 只多
                    // 占解码与 GPU 采样；手机宽卡不变
                    isTvLandscape -> 512
                    isWide -> 720
                    isTv -> 384
                    else -> 448
                },
                fade = !isTv,
                alignment = if ((isTvLandscape || isWide) &&
                    drama.backdropUrl.isBlank()
                ) {
                    Alignment.TopCenter
                } else {
                    Alignment.Center
                },
                onBitmapRatio = ratioCallback)
            // TV 定版：非焦点海报盖黑 18%（只盖图，标题
            // 常显不压暗，焦点项靠白框+放大+去压暗一眼
            // 跳出）。focusedState 在 drawBehind 绘制层读，
            // 焦点翻转只失效本层绘制，不重组整卡
            if (isTv) Box(
                Modifier.matchParentSize()
                    .clip(RoundedCornerShape(coverRadius))
                    .drawBehind {
                        if (!tvFocusedState.value) {
                            drawRect(
                                Color.Black, alpha = 0.28f,
                            )
                        }
                    },
            )
            // 集数角标只手机宽卡（TV 横卡底部副标题已有
            // 同口径文案，不重复挂两处）；完结显「全N集」
            if (isWide && drama.totalEpisodes > 0) Text(
                if (drama.finished) {
                    "全${drama.totalEpisodes}集"
                } else {
                    "共${drama.totalEpisodes}集"
                }, fontSize = 12.sp,
                color = Color.White,
                modifier = Modifier.align(Alignment.BottomEnd)
                    .padding(8.dp)
                    .clip(RoundedCornerShape(6.dp))
                    .background(Color.Black.copy(alpha = 0.45f))
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            )
            if (isTv && tvNewBadge) Text(
                "新集", fontSize = 12.sp, fontWeight = FontWeight.Bold,
                color = Color.White,
                modifier = Modifier.align(Alignment.TopEnd)
                    .padding(
                        top = if (doubanScore.isNotBlank()) 36.dp else 8.dp,
                        end = 8.dp,
                    )
                    .clip(RoundedCornerShape(6.dp))
                    .background(Color(0xFFE5484D))
                    .padding(horizontal = 8.dp, vertical = 3.dp),
            )
            if (isTvLandscape) Column(
                Modifier.align(Alignment.BottomStart).fillMaxWidth()
                    .background(
                        Brush.verticalGradient(
                            listOf(Color.Transparent, Color.Black.copy(alpha = 0.72f)),
                        ),
                    )
                    .padding(start = 12.dp, end = 12.dp, top = 22.dp, bottom = 10.dp),
            ) {
                Text(
                    drama.title.ifBlank { "短剧" }, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    fontSize = 17.sp, fontWeight = FontWeight.Bold,
                    color = Color.White,
                )
                if (tvOverlaySub.isNotBlank()) Text(
                    tvOverlaySub, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    fontSize = 13.sp, color = Color.White.copy(alpha = 0.82f),
                )
            }
            if (doubanScore.isNotBlank()) Text(
                "豆瓣 $doubanScore", fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                color = Color.White,
                modifier = Modifier.align(Alignment.TopEnd)
                    .padding(8.dp)
                    .clip(RoundedCornerShape(50))
                    .background(Color(0xFF00B51D).copy(alpha = 0.88f))
                    .padding(horizontal = 7.dp, vertical = 2.dp),
            )
            if (progressLabel.isNotBlank()) Text(
                progressLabel, fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = Color.White,
                modifier = Modifier.align(Alignment.BottomEnd)
                    .padding(end = 10.dp, bottom = 10.dp)
                    .clip(RoundedCornerShape(50))
                    .background(Color.Black.copy(alpha = 0.45f))
                    .padding(horizontal = 7.dp, vertical = 2.dp),
            )
            if (progress > 0f) Box(Modifier.align(Alignment.BottomStart)
                .clip(RoundedCornerShape(
                    bottomStart = coverRadius, bottomEnd = coverRadius,
                ))
                .fillMaxWidth(progress.coerceIn(0f, 1f)).height(3.dp)
                .background(MaterialTheme.colorScheme.primary))
        }
        if (!isTvLandscape) Spacer(Modifier.height(if (isWide) 8.dp else 6.dp))
        // 片名收口 onSurface：TV 深色为白、浅色为黑，
        // 随 tvThemeMode 翻；TV/宽卡 1 行省略保行高齐，
        // 手机保持原 2 行
        if (!isTvLandscape) Text(drama.title.ifBlank { "短剧" },
            maxLines = if (isTv || isWide) 1 else 2,
            minLines = if (isTv || isWide) 1 else 2,
            fontSize = if (isWide) 16.sp else if (isTv) 15.sp else 13.sp,
            lineHeight = if (isWide) 21.sp else if (isTv) 19.sp else 18.sp,
            color = MaterialTheme.colorScheme.onSurface,
            overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
        val sub = remember(drama.totalEpisodes, drama.score, drama.year, drama.desc, drama.finished, drama.remark, isWide, isTvLandscape, subOverride) {
            if (subOverride.isNotBlank()) {
                subOverride
            } else if (isTvLandscape) {
                ""
            } else if (isWide) {
                // 简介与评分同显：评分在前、简介随后，
                // 无简介时评分/年份/集数口径兜底
                listOf(
                    drama.score.takeIf { it.isNotBlank() }
                        ?.let { "★ $it" } ?: "",
                    drama.desc.ifBlank {
                        listOf(
                            drama.year,
                            com.lvguo.video.data.DetailText
                                .episodeBadge(
                                    drama.finished, drama.remark,
                                    drama.totalEpisodes,
                                ),
                        ).filter { it.isNotBlank() }
                            .joinToString(" · ")
                    },
                ).filter { it.isNotBlank() }.joinToString(" · ")
            } else {
                listOf(
                    if (drama.totalEpisodes > 0) {
                        if (drama.finished) {
                            "全 ${drama.totalEpisodes} 集"
                        } else {
                            "共 ${drama.totalEpisodes} 集"
                        }
                    } else "",
                    drama.score, drama.year,
                ).filter { it.isNotBlank() }.joinToString(" · ")
            }
        }
        if (sub.isNotBlank()) Text(
            sub, fontSize = if (isWide) 13.sp else if (isTv) 13.sp else 11.sp,
            lineHeight = if (isWide) 17.sp else if (isTv) 16.sp else 14.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/**
 * TV 初始焦点一次性守卫：同一守卫只许请求一次焦点。
 * 切分类/切形态（网格/行式/榜单）时首卡是新挂载，
 * tvInitialFocus 的 effect 会重跑、抢走分类胶囊焦点；
 * 守卫在 HomeScreen 层持有、跨挂载存活，首卡只在
 * 进首页第一次上屏时落焦，之后重挂载一律不抢。
 * consumed 是普通字段非 snapshot 状态：消费不触发
 * 重组，首卡 modifier 不因守卫翻转而新挂载再抢焦；
 * 详情返回恢复原卡时守卫预先消费（见 HomeScreen），
 * 恢复标记清空与首卡 modifier 切换彻底解耦。
 */
private class TvInitialFocusGuard {
    var consumed: Boolean = false
}

private fun Modifier.tvInitialFocusOnce(
    guard: TvInitialFocusGuard,
): Modifier = composed {
    val isTv = LocalIsTv.current
    val requester = remember { FocusRequester() }
    // 真获焦闩锁同 tvInitialFocus：requestFocus 不抛
    // 异常≠已获焦，静默落空必须重试到实测获焦为止
    var granted by remember { mutableStateOf(false) }
    LaunchedEffect(isTv) {
        if (isTv && !guard.consumed) {
            guard.consumed = true
            var attempt = 0
            while (attempt <= 10 && !granted) {
                runCatching { requester.requestFocus() }
                attempt++
                if (!granted && attempt <= 10) delay(100)
            }
        }
    }
    this.onFocusChanged { if (it.hasFocus) granted = true }
        .focusRequester(requester)
}

@Composable
fun EmptyState(
    text: String,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
    description: String = "",
    // TV 初始焦点等调用方修饰符，只作用于动作钮；
    // 默认无，其它调用方/手机不变
    actionModifier: Modifier = Modifier,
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
            Box(actionModifier.tvFocusHighlight(RoundedCornerShape(50))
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
    val isTv = LocalIsTv.current
    // TV 骨架静态 alpha 且不建无限过渡：呼吸动画整网格逐帧
    // 合成是 TV 冷启动卡顿源，静态 0.8 一次绘制完事
    // （isTv 只随设备形态定，不中途翻转）
    val alphaState: State<Float> = if (isTv) {
        remember { mutableFloatStateOf(0.8f) }
    } else {
        val transition = rememberInfiniteTransition(label = "skeleton")
        transition.animateFloat(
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
    }
    val skeletonWide = !isTv && !LocalIsPad.current
    LazyVerticalGrid(
        GridCells.Fixed(if (skeletonWide) 2 else columns),
        // alpha 在绘制相位读，呼吸不逐帧重组整网格
        Modifier.fillMaxSize().graphicsLayer {
            this.alpha = alphaState.value
        },
        contentPadding = PaddingValues(
            start = if (isTv) 8.dp else 16.dp,
            end = if (isTv) 8.dp else 16.dp,
            top = topPadding,
            // TV 无手机悬浮底栏，96 避让白垫改 24
            bottom = if (isTv) 24.dp else 96.dp,
        ),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
        userScrollEnabled = false,
    ) {
        items(9) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(
                    Modifier.fillMaxWidth()
                        .aspectRatio(if (skeletonWide) 16f / 9f else 2f / 3f)
                        .clip(RoundedCornerShape(if (skeletonWide) 12.dp else 14.dp))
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

/**
 * 网格滚动/焦点恢复缓存（进程级）：进详情/登录/播放时
 * HomeScreen 整棵销毁，remember 的 LazyGridState 跟着丢，
 * 返回回顶部、遥控焦点无处落。按源+分类存 state，返回
 * 原样接回；最后打开的卡 id + 待恢复标记让焦点落回原卡。
 * 进程被杀不恢复（冷启动回顶部可接受）。
 */
private object HomeGridStateCache {
    val grids = mutableMapOf<String, LazyGridState>()
    val rankings = mutableMapOf<String, LazyStaggeredGridState>()
    var searchState: LazyGridState? = null
    var lastOpenedId: String = ""
    var restorePending: Boolean = false

    fun grid(key: String): LazyGridState {
        if (grids.size > 16 && key !in grids) {
            grids.remove(grids.keys.first())
        }
        return grids.getOrPut(key) { LazyGridState() }
    }

    fun ranking(key: String): LazyStaggeredGridState {
        if (rankings.size > 8 && key !in rankings) {
            rankings.remove(rankings.keys.first())
        }
        return rankings.getOrPut(key) { LazyStaggeredGridState() }
    }

    fun search(): LazyGridState =
        searchState ?: LazyGridState().also { searchState = it }
}

/** 首页：源名+搜索+分类+推荐流(竖滑一屏一条)/网格，对齐 iOS 2.4.1。 */
@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)

/** 394 大海报轮播（参考布局）：现有数据前5条，标题/信息胶囊/
 *  简介两行压渐变，指示点，点按进详情。字体控件功能不变。 */
/**
 * 自动轮播开关（同 iOS homeHeroAutoplay，默认关）：
 * 自包含落盘（同自动检查更新口径，不经整包设置），
 * 设置页「首页推荐设置」读写、轮播组件读。旧版无此
 * 开关恒自动推进，与 iOS 默认关不一致。
 */
object HomeHeroAutoplay {
    private const val PREFS = "lvguo_home_hero"
    private const val KEY = "autoplay"
    fun enabled(context: android.content.Context): Boolean =
        context.applicationContext
            .getSharedPreferences(PREFS, android.content.Context.MODE_PRIVATE)
            .getBoolean(KEY, false)
    fun setEnabled(context: android.content.Context, on: Boolean) {
        context.applicationContext
            .getSharedPreferences(PREFS, android.content.Context.MODE_PRIVATE)
            .edit().putBoolean(KEY, on).apply()
    }
}

/**
 * 519/10129 首页大图：手机横滑轮播（自动推进开关口径
 * 不变），TV 单图焦点可达（白框放大、左右键换图、
 * 确认进详情）。条目顺序由调用方按豆瓣匹配排好，
 * 豆瓣分徽章有才显；当前图回报给背景主色渐变。
 */
@Composable
private fun HeroCarousel(
    items: List<UiDrama>,
    sourceName: String,
    doubanScores: Map<String, String> = emptyMap(),
    initialFocusModifier: Modifier = Modifier,
    onCurrentChange: (UiDrama?) -> Unit = {},
    onOpen: (UiDrama, Int) -> Unit,
) {
    val isTv = LocalIsTv.current
    // 10130 TV 大图三四个轮换（老板定），手机仍 5 张
    val heroes = items.take(if (isTv) 4 else 5)
    if (heroes.isEmpty()) return
    val pager = rememberPagerState(pageCount = { heroes.size })
    var tvIndex by remember(heroes.map { it.id }) {
        mutableIntStateOf(0)
    }
    val currentIndex = if (isTv) {
        tvIndex.coerceIn(0, heroes.lastIndex)
    } else {
        pager.currentPage.coerceIn(0, heroes.lastIndex)
    }
    val currentHero = heroes.getOrNull(currentIndex)
    LaunchedEffect(currentHero?.id) { onCurrentChange(currentHero) }
    // 466 海报轮播自动推进：4 秒一页、350ms；开关默认
    // 关（同 iOS 自动轮播），关时只手滑。TV 不自动轮播，
    // 焦点在 hero 上时左右键换图（见下方 onPreviewKeyEvent）
    val heroContext = LocalContext.current
    val heroAutoPlay = !isTv &&
        HomeHeroAutoplay.enabled(heroContext) &&
        lvMotionDuration(LvMotion.MEDIUM) != 0 && heroes.size > 1
    LaunchedEffect(pager, heroes.size, heroAutoPlay) {
        if (!heroAutoPlay) return@LaunchedEffect
        while (true) {
            delay(4_000L)
            if (!pager.isScrollInProgress && pager.pageCount > 1) {
                pager.animateScrollToPage(
                    (pager.currentPage + 1) % pager.pageCount,
                    animationSpec = tween(350, easing = LvMotion.enter),
                )
            }
        }
    }
    @Composable
    fun HeroPage(drama: UiDrama, page: Int) {
        Box(Modifier.fillMaxSize()) {
            CoverImage(
                // 轮播横版位 backdrop 优先、960 档高清；
                // 无横图竖封面上部对齐少裁头
                drama.backdropUrl.ifBlank { drama.coverUrl },
                drama.title,
                Modifier.fillMaxSize(),
                // TV 大图宽约1800px，960档放大糊；1280高清档只解一张
                maxPixelSize = if (isTv) 1280 else 960,
                alignment = if (drama.backdropUrl.isBlank()) {
                    Alignment.TopCenter
                } else {
                    Alignment.Center
                },
            )
            Box(
                Modifier.fillMaxSize().background(
                    Brush.verticalGradient(
                        listOf(
                            Color.Transparent,
                            Color.Black.copy(alpha = 0.78f),
                        ),
                        startY = 120f,
                    ),
                ),
            )
            Column(
                Modifier.align(Alignment.BottomStart)
                    .padding(16.dp),
            ) {
                Text(
                    drama.title, fontSize = if (isTv) 30.sp else 24.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.White, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(6.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    val chips = listOf(
                        drama.year,
                        drama.tags.firstOrNull() ?: "",
                        com.lvguo.video.data.DetailText
                            .episodeBadge(
                                drama.finished, drama.remark,
                                drama.totalEpisodes,
                            ),
                        if (drama.score.isNotBlank()) {
                            "★ ${drama.score}"
                        } else "",
                    ).filter { it.isNotBlank() }
                    chips.forEach { chip ->
                        Text(
                            chip, fontSize = 12.sp,
                            color = Color.White,
                            modifier = Modifier
                                .clip(RoundedCornerShape(50))
                                .background(
                                    Color.White.copy(alpha = 0.22f),
                                )
                                .padding(
                                    horizontal = 8.dp,
                                    vertical = 3.dp,
                                ),
                        )
                    }
                    // 豆瓣分绿徽章：源内匹配才有，不编分
                    doubanScores[drama.id]?.let { score ->
                        Text(
                            "豆瓣 $score", fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Color.White,
                            modifier = Modifier
                                .clip(RoundedCornerShape(50))
                                .background(
                                    Color(0xFF00B51D)
                                        .copy(alpha = 0.9f),
                                )
                                .padding(
                                    horizontal = 8.dp,
                                    vertical = 3.dp,
                                ),
                        )
                    }
                }
                if (drama.desc.isNotBlank()) {
                    Spacer(Modifier.height(6.dp))
                    Text(
                        drama.desc,
                        fontSize = if (isTv) 16.sp else 15.sp,
                        color = Color.White.copy(alpha = 0.92f),
                        maxLines = if (isTv) 2 else 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            // 指示点压图右下（参考图），当前页拉长
            Row(
                Modifier.align(Alignment.BottomEnd).padding(12.dp),
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                heroes.indices.forEach { i ->
                    key(i) {
                        val dotWidth by animateDpAsState(
                            targetValue = if (i == currentIndex) {
                                14.dp
                            } else {
                                6.dp
                            },
                            animationSpec = tween(
                                lvMotionDuration(LvMotion.MEDIUM),
                                easing = LvMotion.standard,
                            ),
                            label = "heroDotWidth",
                        )
                        Box(
                            Modifier.size(
                                width = dotWidth, height = 6.dp,
                            ).clip(RoundedCornerShape(50))
                                .background(
                                    if (i == currentIndex) {
                                        Color.White
                                    } else {
                                        Color.White.copy(alpha = 0.45f)
                                    },
                                ),
                        )
                    }
                }
            }
        }
    }
    if (isTv) {
        // TV hero：整图一个焦点位，白框放大；左右键换图
        // 不移焦，7 秒自动轮换（手动换图重置计时）；
        // 10130 占屏高约一半（32:9，旧 21:9 占 3/4
        // 历史被挤没），上下键照常去页头/历史行
        LaunchedEffect(currentIndex, heroes.size) {
            if (heroes.size > 1) {
                delay(7_000L)
                tvIndex = (currentIndex + 1) % heroes.size
            }
        }
        val drama = heroes[currentIndex]
        // 10131 大图分成好几个块轮换（老板定）：中间大块
        // 带评分简介、左右小块露边预告下一张，整组一个
        // 焦点位，左右键轮换、确认进中间块详情
        Box(
            Modifier.fillMaxWidth()
                .padding(horizontal = 4.dp, vertical = 2.dp)
                .height(292.dp)
                .then(initialFocusModifier)
                .onPreviewKeyEvent { event ->
                    if (event.type != KeyEventType.KeyDown ||
                        heroes.size <= 1
                    ) {
                        false
                    } else when (event.key.nativeKeyCode) {
                        android.view.KeyEvent.KEYCODE_DPAD_LEFT -> {
                            tvIndex = (currentIndex - 1 +
                                heroes.size) % heroes.size
                            true
                        }
                        android.view.KeyEvent.KEYCODE_DPAD_RIGHT -> {
                            tvIndex = (currentIndex + 1) %
                                heroes.size
                            true
                        }
                        else -> false
                    }
                }
                .clickable { onOpen(drama, currentIndex) },
        ) {
            Row(
                Modifier.fillMaxSize(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (heroes.size > 1) {
                    val prev = heroes[(currentIndex - 1 +
                        heroes.size) % heroes.size]
                    Box(
                        Modifier.weight(0.55f).fillMaxHeight()
                            .clip(RoundedCornerShape(16.dp)),
                    ) {
                        CoverImage(
                            prev.backdropUrl.ifBlank { prev.coverUrl },
                            prev.title, Modifier.fillMaxSize(),
                            maxPixelSize = 640,
                        )
                        Box(
                            Modifier.fillMaxSize().background(
                                Color.Black.copy(alpha = 0.45f),
                            ),
                        )
                        Text(
                            prev.title, fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Color.White, maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier
                                .align(Alignment.BottomStart)
                                .padding(10.dp),
                        )
                    }
                }
                Box(
                    Modifier.weight(2.4f).fillMaxHeight()
                        .tvFocusHighlight(
                            RoundedCornerShape(16.dp),
                            focusedScale = 1.015f,
                        )
                        .clip(RoundedCornerShape(16.dp)),
                ) {
                    key(drama.id) { HeroPage(drama, currentIndex) }
                }
                if (heroes.size > 1) {
                    val next = heroes[(currentIndex + 1) % heroes.size]
                    Box(
                        Modifier.weight(0.55f).fillMaxHeight()
                            .clip(RoundedCornerShape(16.dp)),
                    ) {
                        CoverImage(
                            next.backdropUrl.ifBlank { next.coverUrl },
                            next.title, Modifier.fillMaxSize(),
                            maxPixelSize = 640,
                        )
                        Box(
                            Modifier.fillMaxSize().background(
                                Color.Black.copy(alpha = 0.45f),
                            ),
                        )
                        Text(
                            next.title, fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Color.White, maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier
                                .align(Alignment.BottomStart)
                                .padding(10.dp),
                        )
                    }
                }
            }
        }
    } else {
        HorizontalPager(
            state = pager,
            modifier = Modifier.fillMaxWidth()
                .height((LocalConfiguration.current.screenHeightDp / 2).dp),
        ) { page ->
            val drama = heroes[page]
            Box(
                Modifier.fillMaxSize()
                    .clip(RoundedCornerShape(16.dp))
                    .clickable { onOpen(drama, page) },
            ) {
                HeroPage(drama, page)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)
@Composable
fun HomeScreen(
    sourceName: String,
    sourceId: String = "",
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
    /** 527 分组一键切换（点页头分组胶囊）。 */
    onSwitchGroup: () -> Unit = {},
    /** TV 减负：右上角齿轮进设置（我的页）。 */
    onOpenSettings: () -> Unit = {},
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
    shortVideoMode: Boolean = false,
    /** TV 继续观看行（账号同步历史，空表不占位）。 */
    continueItems: List<UiHistoryItem> = emptyList(),
    onContinueDrama: (UiHistoryItem) -> Unit = {},
    onShortVideoAction: (UiDrama, String, String, (String) -> Unit) -> Unit =
        { _, _, _, cb -> cb("") },
    // 358 评论/个人页打开上报，主界面藏下方导航栏
    onShortSheetChange: (Boolean) -> Unit = {},
    // 462 底栏圆形搜索钮外部触发（iOS role:.search 独立圆钮）
    searchRequest: Int = 0,
    searchCloseRequest: Int = 0,
    onSearchActiveChange: (Boolean) -> Unit = {},
    onSearchClosed: () -> Unit = {},
    // 推荐流学习 iOS 全套设置（默认值=设置落盘默认值，
    // MainActivity 接线点：longPressSpeed=settings.longPressSpeed
    // （boostSpeed 已落盘）、longPressBoostEnabled=
    // settings.longPressBoostEnabled、backgroundPlay=
    // settings.backgroundPlay、danmakuEnabled/danmakuPrefs=
    // settings 同名字段、onLoadFeedDanmaku={ drama, cb ->
    // appState.loadDanmaku(drama, 0, cb) }；未接线时按
    // 默认值跑，弹幕加载器为空转不拉取）
    longPressSpeed: Float = 2f,
    longPressBoostEnabled: Boolean = true,
    backgroundPlay: Boolean = true,
    danmakuEnabled: Boolean = true,
    danmakuPrefs: DanmakuPrefs = DanmakuPrefs(),
    onLoadFeedDanmaku: (UiDrama, (List<DanmakuItem>) -> Unit) -> Unit =
        { _, callback -> callback(emptyList()) },
    /** 大海报轮播（设置 homeCarousel）：关则网格顶部不摆轮播。 */
    homeCarousel: Boolean = true,
    /** 默认倍速（设置 defaultSpeed）：推荐流原速同 iOS
     *  套 settings.speed，旧版流内恒 1x 改了没反应。 */
    defaultSpeed: Float = 1f,
    /** 跳过片头秒数（设置 skipIntroSec）：推荐流同 iOS
     *  effectiveRequest 套跳片头，短视频不套。 */
    skipIntroSec: Int = 0,
) {
    var mode by remember(initialMode) { mutableStateOf(initialMode) }
    LaunchedEffect(shortVideoMode) {
        if (shortVideoMode) mode = HomeMode.FEED
    }
    var commentDrama by remember { mutableStateOf<UiDrama?>(null) }
    var profileDrama by remember { mutableStateOf<UiDrama?>(null) }
    LaunchedEffect(commentDrama, profileDrama) {
        onShortSheetChange(commentDrama != null || profileDrama != null)
    }
    var shortOverrides by remember {
        mutableStateOf<Map<String, Boolean>>(
            emptyMap(),
        )
    }
    // 362 评论接口 total 回填的评论数（条目 commentCount
    // 会假 0，预取/打开评论后以接口总数为准）
    var commentTotals by remember {
        mutableStateOf<Map<String, Long>>(emptyMap())
    }
    var query by remember { mutableStateOf("") }
    var searching by remember { mutableStateOf(false) }
    // 462 底栏圆钮打开搜索：每次递增回到最近搜索态
    LaunchedEffect(searchRequest) {
        if (searchRequest > 0) {
            query = ""
            onResetSearch()
            searching = true
        }
    }
    LaunchedEffect(searching) { onSearchActiveChange(searching) }
    // 462 搜索态点底栏页签离开搜索（同 iOS 切 Tab）
    LaunchedEffect(searchCloseRequest) {
        if (searchCloseRequest > 0) searching = false
    }
    // 325 切源重置榜单页：旧源榜单页不残留到新源
    var showRankings by remember(sourceId, rankingBoards.map { it.id }) {
        mutableStateOf(false)
    }
    val isTv = LocalIsTv.current
    // 1.0.93 TV 列数按屏宽分档（gridColumns：960dp 6 列/
    // 1280dp 7 列/更宽 8 列）：旧写死 8 列在 960dp 电视上
    // 卡只剩约 90dp、标题字小难读，且一屏海报解码量大
    // 滚动更卡；分档后卡变大、字可读、一屏解码更少
    val columns = gridColumns()
    // TV 短视频/行式墙已删净（CatTV 对齐）：短视频模式
    // 在 AppState 对 TV 恒关，首页恒整体滚动网格
    // 搜后收键盘（TV）：结果上屏键盘让位，改词再展开
    var tvSearchKeyboardOpen by remember { mutableStateOf(true) }
    // TV 语音搜索：系统语音识别，结果填查询并搜索；无识别服务静默
    val voiceSearchLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        val text = result.data
            ?.getStringArrayListExtra(
                android.speech.RecognizerIntent.EXTRA_RESULTS,
            )?.firstOrNull()?.trim().orEmpty()
        if (text.isNotEmpty()) {
            query = text
            searching = true
            tvSearchKeyboardOpen = false
            onSearch(text)
        }
    }
    // 返回落回原卡：进详情前记 id，HomeScreen 重建时消费
    var restoreFocusId by remember {
        mutableStateOf(
            if (HomeGridStateCache.restorePending) {
                HomeGridStateCache.lastOpenedId
            } else {
                ""
            },
        )
    }
    LaunchedEffect(restoreFocusId) {
        if (restoreFocusId.isNotEmpty()) {
            delay(600)
            restoreFocusId = ""
            HomeGridStateCache.restorePending = false
        }
    }
    // TV 初始焦点守卫（见 TvInitialFocusGuard）：首页
    // 网格/行式/榜单/空态共用一只，进首页只落一次焦，
    // 切分类/切形态首卡重挂载不抢分类胶囊。详情返回
    // 待恢复原卡时预先消费：恢复标记 600ms 后清空、
    // 首卡 modifier 随之切换也不再请求，焦点稳在原卡
    // （恢复消费与 modifier 解耦）。恢复卡本身另设
    // 守卫（按恢复 id 重建）：落焦一次后懒列表滚出
    // 再滚回重挂载不回抢。搜索结果按查询词另设守卫，
    // 每次新搜索仍落首卡；搜索页入口态（清除历史/
    // 无模块空态）按进入搜索会话另设一只。
    val homeInitialFocusGuard = remember {
        TvInitialFocusGuard().apply {
            // TV 减负无导航栏：冷启动焦点落首页首项
            // （继续观看首卡优先，否则网格首卡）
            consumed = false
        }
    }
    val restoreFocusGuard = remember(restoreFocusId) {
        TvInitialFocusGuard()
    }
    val searchInitialFocusGuard = remember(searchQuery) {
        TvInitialFocusGuard().apply {
            consumed = restoreFocusId.isNotEmpty()
        }
    }
    val searchEntryFocusGuard = remember(searching) {
        TvInitialFocusGuard()
    }
    fun openFromHome(drama: UiDrama) {
        HomeGridStateCache.lastOpenedId = drama.id
        HomeGridStateCache.restorePending = true
        onOpenDrama(drama)
    }
    fun openCard(drama: UiDrama, index: Int) {
        openFromHome(drama)
    }
    val homeGridState = remember(sourceId, selectedCategoryId) {
        HomeGridStateCache.grid("$sourceId|$selectedCategoryId")
    }
    val rankingGridState = remember(sourceId, selectedRankingBoardId) {
        HomeGridStateCache.ranking("$sourceId|$selectedRankingBoardId")
    }
    val searchGridState = remember { HomeGridStateCache.search() }
    // 519/10129 首页整体滚动（手机网格模式+TV 同序）：
    // 页头源胶囊→大图 hero→历史观看→全部分类拼图区→
    // 分类条→子网格，同一 LazyVerticalGrid 一起滚；
    // 下滑大图/历史/拼图滚走消失，分类条液态玻璃透明
    // 底吸顶（悬浮条，见 stickyPinned）。foundation
    // 1.7.2 的 LazyGridScope 只有 item/items、无
    // stickyHeader（当年编译失败即此因，本地 jar 核实），
    // 故吸顶用悬浮条实现，不升 Compose 大版本冒险。
    // 榜单/短视频/搜索/手机推荐流走各自形态不进整体滚动。
    val wholeScroll = !searching && !showRankings &&
        !shortVideoMode && (isTv || mode == HomeMode.GRID)
    // 独立搜索页（2.1）：推入式全屏，返回键先退搜索页不退首页
    BackHandler(enabled = searching) { searching = false; onSearchClosed() }
    // 354 首页手势（网格下拉刷新 + 左右滑切类别）：类别/榜单
    // 胶囊表与胶囊行状态上提，横滑切类要按胶囊行同序定位
    // 上/下一个并把胶囊行滚到选中项。329 合并去重口径不变：
    // 类别按模块原样原序在前、榜单在后，同名只留类别，
    // 类别/榜单各自内部也按 id+名称去重防重复 key。
    val chipCategories = remember(categories, isTv) {
        categories.filter {
                it.name.isNotBlank() &&
                    // TV 首页不显示热播榜类别（用户要求删除）
                    !(isTv && it.name.contains("热播榜"))
            }
            .distinctBy { it.id }
            .distinctBy { it.name.trim() }
    }
    val chipBoards = remember(rankingBoards, chipCategories, isTv) {
        val categoryNames = chipCategories
            .map { it.name.trim() }.toSet()
        rankingBoards
            .filter {
                it.name.isNotBlank() &&
                    it.name.trim() !in categoryNames &&
                    !(isTv && it.name.contains("热播榜"))
            }
            .distinctBy { it.id }
            .distinctBy { it.name.trim() }
    }
    // 521 手机大类状态（TV 恒「全部」不派生）：空大类
    // 隐藏；子类行按大类过滤，榜单不随大类过滤丢弃；
    // 未匹配分类只在「全部」下出现
    var selectedMajor by remember(sourceId) {
        mutableStateOf("全部")
    }
    val visibleMajors = remember(chipCategories, isTv) {
        if (isTv || chipCategories.all {
                it.id.startsWith("group:")
            }) {
            listOf("全部")
        } else {
            HOME_MAJOR_CATEGORIES.filter { major ->
                major == "全部" || chipCategories.any {
                    homeMajorOf(it) == major
                }
            }
        }
    }
    val majorCategories = remember(
        chipCategories, selectedMajor, isTv,
    ) {
        if (isTv || selectedMajor == "全部") {
            chipCategories
        } else {
            chipCategories.filter {
                homeMajorOf(it) == selectedMajor
            }
        }
    }
    // 横滑/外部切到当前大类外的子类时大类跟随，
    // 免得选中子类不在子类行里（点大类切首子类时
    // 新子类在大类内，不触发回跳）
    LaunchedEffect(selectedCategoryId, chipCategories) {
        if (!isTv && selectedMajor != "全部") {
            val sel = chipCategories.firstOrNull {
                it.id == selectedCategoryId
            }
            if (sel != null &&
                homeMajorOf(sel) != selectedMajor
            ) {
                selectedMajor = homeMajorOf(sel) ?: "全部"
            }
        }
    }
    val categoryListState = rememberLazyListState()
    // 519 豆瓣热门：进首页拉一次（6 小时缓存，失败
    // 静默空表），只匹配当前源 items 排序/挂徽章，
    // 未匹配豆瓣条目绝不展示；拉不到 hero 退化源内
    // score 降序、网格保原序（见 HomeRecommend）
    val homeContext = LocalContext.current
    var doubanEntries by remember {
        mutableStateOf<List<DoubanEntry>>(emptyList())
    }
    LaunchedEffect(Unit) {
        doubanEntries = DoubanHot.load(homeContext)
    }
    val distinctItems = remember(items) { items.distinctBy { it.id } }
    val doubanMatches = remember(distinctItems, doubanEntries) {
        matchDouban(distinctItems, doubanEntries)
    }
    val doubanScores = remember(doubanMatches) {
        doubanMatches.mapValues { (_, e) ->
            String.format(java.util.Locale.US, "%.1f", e.rate)
        }
    }
    val heroItems = remember(distinctItems, doubanEntries, doubanMatches) {
        orderHeroItems(distinctItems, doubanEntries, doubanMatches)
    }
    // 子分类筛选（吸顶条第二行，预览口径）：最热=豆瓣
    // 匹配序（默认）、最新=年份降序、高分=豆瓣/源分
    // 降序、完结=只看完结；均只排已加载条目、真生效
    var subFilter by remember(sourceId, selectedCategoryId) {
        mutableStateOf("hot")
    }
    val gridItemsOrdered = remember(
        distinctItems, doubanMatches, subFilter,
    ) {
        when (subFilter) {
            "new" -> distinctItems.sortedByDescending {
                it.year.filter { ch -> ch.isDigit() }
                    .take(4).toIntOrNull() ?: 0
            }
            "score" -> distinctItems.sortedByDescending {
                doubanMatches[it.id]?.rate
                    ?: it.score.toFloatOrNull() ?: 0f
            }
            "finished" -> orderGridItems(
                distinctItems.filter { it.finished },
                doubanMatches,
            )
            else -> orderGridItems(distinctItems, doubanMatches)
        }
    }
    val selectedCategoryName = chipCategories
        .firstOrNull { it.id == selectedCategoryId }?.name ?: ""
    // 分类拼图海报缓存：只记已加载过的分类前 4 张
    // （当前分类 items），未加载分类数据不够退化胶囊，
    // 不为拼图额外打源请求（防限流口径）
    var categoryPosters by remember(sourceId) {
        mutableStateOf<Map<String, List<String>>>(emptyMap())
    }
    LaunchedEffect(selectedCategoryId, distinctItems) {
        // 10130 TV 删拼图行，不再攒拼图海报
        if (!isTv && selectedCategoryId.isNotBlank() &&
            distinctItems.isNotEmpty()
        ) {
            val posters = distinctItems
                .map { it.backdropUrl.ifBlank { it.coverUrl } }
                .filter { it.isNotBlank() }
                .distinct().take(4)
            if (posters.isNotEmpty() &&
                categoryPosters[selectedCategoryId] != posters
            ) {
                categoryPosters = categoryPosters +
                    (selectedCategoryId to posters)
            }
        }
    }
    // 背景主色渐变：跟随当前 hero 海报主色（小图取色
    // 缓存），低饱和与底色混合；取不到退化默认底色
    var currentHero by remember { mutableStateOf<UiDrama?>(null) }
    val heroTintUrl = if (homeCarousel) {
        (currentHero ?: heroItems.firstOrNull())
            ?.let { it.backdropUrl.ifBlank { it.coverUrl } } ?: ""
    } else {
        ""
    }
    var heroTint by remember { mutableStateOf<Color?>(null) }
    LaunchedEffect(heroTintUrl) {
        heroTint = if (heroTintUrl.isBlank()) {
            null
        } else {
            HeroTint.tintOf(heroTintUrl)
        }
    }
    val homeBgColor = MaterialTheme.colorScheme.background
    val heroTintTarget = heroTint?.let {
        HeroTint.blend(homeBgColor, HeroTint.desaturate(it), if (isTv) 0.25f else 0.38f)
    } ?: homeBgColor
    val animatedHeroTint by animateColorAsState(
        targetValue = heroTintTarget,
        animationSpec = tween(
            if (isTv) 0 else lvMotionDuration(LvMotion.MEDIUM),
        ),
        label = "heroTint",
    )
    val homeBackgroundBrush = remember(animatedHeroTint, homeBgColor) {
        Brush.verticalGradient(
            listOf(
                animatedHeroTint,
                HeroTint.blend(homeBgColor, animatedHeroTint, 0.45f),
                homeBgColor,
            ),
        )
    }
    // 吸顶条位置：页头(1)+hero?+历史?+拼图区? 之后即
    // 分类条 item；滚过它（或它正滚出顶部）悬浮条钉顶
    val showHero = homeCarousel && heroItems.isNotEmpty()
    val showHistory = continueItems.isNotEmpty()
    // 10130 TV 删全部分类拼图行（与分类胶囊重复，
    // 老板真机指出）；手机拼图区不变
    val showCategorySection = false // 520 手机分类大图删,分类栏悬浮玻璃胶囊小条碰顶吸顶;TV10131分类固定不变
    val showStickyBar = chipCategories.isNotEmpty() ||
        chipBoards.isNotEmpty()
    // TV 分类不露：网格内不放分类条，焦点下移到子
    // 网格（或滚过子网格标题）才悬浮吸顶露出；手机
    // 仍网格内一条+滚过吸顶。stickyItemIndex TV 指
    // 子网格标题位，手机指网格内分类条位
    var tvGridCardFocused by remember { mutableStateOf(false) }
    val stickyItemIndex = if (!showStickyBar) {
        -1
    } else {
        1 + (if (showHero) 1 else 0) +
            (if (showHistory) 1 else 0) +
            (if (showCategorySection) 1 else 0)
    }
    val stickyPinned by remember(stickyItemIndex, wholeScroll, isTv) {
        derivedStateOf {
            // 10131 TV 不用悬浮副本：分类条只有网格内一份
            // 固定在历史与网格中间，焦点可上选；焦点下到
            // 网格时整页上移把分类条顶到最上（见下 effect），
            // 只显分类+网格，焦点回历史/大图自然滚回
            !isTv && wholeScroll && stickyItemIndex >= 0 &&
                (homeGridState.firstVisibleItemIndex >
                    stickyItemIndex ||
                    (homeGridState.firstVisibleItemIndex ==
                        stickyItemIndex &&
                        homeGridState
                            .firstVisibleItemScrollOffset > 0))
        }
    }
    LaunchedEffect(isTv, tvGridCardFocused, stickyItemIndex) {
        if (isTv && tvGridCardFocused && stickyItemIndex >= 0 &&
            restoreFocusId.isEmpty()
        ) {
            runCatching {
                homeGridState.animateScrollToItem(stickyItemIndex)
            }
        }
    }
    val overlayCategoryListState = rememberLazyListState()
    LaunchedEffect(stickyPinned) {
        if (stickyPinned &&
            overlayCategoryListState.layoutInfo.totalItemsCount > 0
        ) {
            runCatching {
                overlayCategoryListState.scrollToItem(
                    categoryListState.firstVisibleItemIndex,
                    categoryListState.firstVisibleItemScrollOffset,
                )
            }
        }
    }
    val gestureScope = rememberCoroutineScope()
    val gestureDensity = LocalDensity.current
    // 阈值（354 明确口径）：下拉阻尼后位移满 72dp 松手刷新、
    // 位移封顶 110dp；横滑满 72dp 且横向位移 ≥ 纵向 1.8 倍
    // 才切类，纵滑浏览/斜滑不误切。
    val pullTriggerPx = with(gestureDensity) { 72.dp.toPx() }
    val pullMaxPx = with(gestureDensity) { 110.dp.toPx() }
    val swipeThresholdPx = with(gestureDensity) { 72.dp.toPx() }
    val chipScrollLeadPx = with(gestureDensity) { 56.dp.roundToPx() }
    var pullOffsetPx by remember { mutableFloatStateOf(0f) }
    var pullRefreshing by remember { mutableStateOf(false) }
    // 374 双圈互斥：下拉胶囊圈上屏时，榜单中心圈/网格页脚圈
    // 不再同现，任一时刻至多一个加载圈
    val pullSpinnerVisible by remember {
        derivedStateOf {
            pullRefreshing || pullOffsetPx >= pullTriggerPx
        }
    }
    // 本次下拉刷的是榜单还是类别：刷新完成判定认对应 loading
    var pullForRankings by remember { mutableStateOf(false) }
    var lastSwipeAtMs by remember { mutableLongStateOf(0L) }
    // 手势只挂网格内容区：推荐流 pager 上屏时整套手势不挂，
    // 上下滑切视频零干扰；榜单/空态/骨架（pager 不在屏）照常
    // 可下拉/横滑。TV 无触摸通路不挂。搜索页在内容区外返回。
    val homeGesturesEnabled = !isTv &&
        !(mode == HomeMode.FEED && items.isNotEmpty() && !showRankings)
    // 内容区当前是否可滚：空态/骨架无滚动子项，nestedScroll
    // 收不到 overscroll，下拉改走竖拖兜底（见内容区修饰符）
    val homeContentScrollable = if (showRankings) {
        rankingItems.isNotEmpty()
    } else {
        items.isNotEmpty()
    }
    // 松手结算下拉：过阈值且不在刷新/加载中才触发一次，
    // 刷新走现有路径（类别/推荐 onRefresh=refreshHome，
    // 榜单 onSelectRankingBoard 重拉第一页），防重复触发。
    val settlePullState = rememberUpdatedState { allowTrigger: Boolean ->
        if (pullOffsetPx > 0f) {
            val busy = pullRefreshing ||
                if (showRankings) rankingLoading else loading
            val shouldRefresh = allowTrigger && !busy &&
                pullOffsetPx >= pullTriggerPx
            pullOffsetPx = 0f
            if (shouldRefresh) {
                pullForRankings = showRankings
                if (showRankings) {
                    if (selectedRankingBoardId.isNotBlank()) {
                        onSelectRankingBoard(selectedRankingBoardId)
                        pullRefreshing = true
                    }
                } else {
                    onRefresh()
                    pullRefreshing = true
                }
            }
        }
    }
    // 刷新指示收尾：等对应 loading 亮起再熄灭才算刷完；
    // 类别刷新先拉类别表、loading 可能晚亮（缓存路径），
    // 给 4 秒等亮起、20 秒等熄灭，超时解锁防指示卡死。
    // 全程 pullRefreshing 守卫，期间再下拉不重复触发。
    val pullLoadingState = rememberUpdatedState(
        if (pullForRankings) rankingLoading else loading,
    )
    LaunchedEffect(pullRefreshing) {
        if (!pullRefreshing) return@LaunchedEffect
        val sawLoading = withTimeoutOrNull(4_000L) {
            snapshotFlow { pullLoadingState.value }.first { it }
            true
        } ?: false
        if (sawLoading) {
            withTimeoutOrNull(20_000L) {
                snapshotFlow { pullLoadingState.value }.first { !it }
            }
        } else {
            // loading 始终没亮（极快完成/无源）：指示至少
            // 停留 600ms 防闪烁，也作重复下拉冷却
            delay(600L)
        }
        pullRefreshing = false
    }
    // 左右滑切类别：按胶囊行同序（类别+榜单）切上/下一个，
    // 到头/到尾不回绕；切完把胶囊行滚到选中项（留 56dp
    // 前导，不贴边）。331 口径不破：点选/首屏仍不自动滚，
    // 只有横滑切类这一次滚动。300ms 内不连切防一次手势
    // 误触发两次。
    val switchBySwipeState = rememberUpdatedState { delta: Int ->
        val nowMs = System.currentTimeMillis()
        val total = chipCategories.size + chipBoards.size
        if (total > 1 && nowMs - lastSwipeAtMs >= 300L) {
            val current = if (showRankings) {
                val boardIndex = chipBoards.indexOfFirst {
                    it.id == selectedRankingBoardId
                }
                if (boardIndex >= 0) {
                    chipCategories.size + boardIndex
                } else {
                    -1
                }
            } else {
                chipCategories.indexOfFirst {
                    it.id == selectedCategoryId
                }
            }
            // 当前选中不在胶囊表（空选中/已下架）：任一方向
            // 先落到首项，不跳过内容
            val target = if (current < 0) 0 else current + delta
            if (target in 0 until total && target != current) {
                lastSwipeAtMs = nowMs
                if (target < chipCategories.size) {
                    showRankings = false
                    onCategory(chipCategories[target])
                } else {
                    showRankings = true
                    onSelectRankingBoard(
                        chipBoards[target - chipCategories.size].id,
                    )
                }
                gestureScope.launch {
                    runCatching {
                        categoryListState.animateScrollToItem(
                            target, -chipScrollLeadPx,
                        )
                    }
                }
            }
        }
    }
    // 网格下拉的 nestedScroll 通路：网格滚到顶后继续下拉的
    // overscroll（onPostScroll 未消费的向下位移）按 0.5 阻尼
    // 累计；上推先收起下拉位移再滚网格。只认手指拖动
    // （Drag），fling 惯性 overscroll 不累计、不误触发刷新。
    val pullMaxPxState = rememberUpdatedState(pullMaxPx)
    val swipeThresholdPxState = rememberUpdatedState(swipeThresholdPx)
    val pullConnection = remember {
        object : NestedScrollConnection {
            override fun onPreScroll(
                available: Offset,
                source: NestedScrollSource,
            ): Offset {
                if (source == NestedScrollSource.Drag &&
                    pullOffsetPx > 0f && available.y < 0f
                ) {
                    val consumeY = maxOf(available.y, -pullOffsetPx)
                    pullOffsetPx += consumeY
                    return Offset(0f, consumeY)
                }
                return Offset.Zero
            }

            override fun onPostScroll(
                consumed: Offset,
                available: Offset,
                source: NestedScrollSource,
            ): Offset {
                if (source == NestedScrollSource.Drag &&
                    available.y > 0f && !pullRefreshing
                ) {
                    pullOffsetPx = (pullOffsetPx + available.y * 0.5f)
                        .coerceAtMost(pullMaxPxState.value)
                    // 向下 overscroll 全吃掉，不露系统回弹光晕
                    return Offset(0f, available.y)
                }
                return Offset.Zero
            }

            override suspend fun onPreFling(
                available: Velocity,
            ): Velocity {
                // 松手带速度：先结算下拉（慢松手无 fling 时由
                // 内容区抬手监听结算，两路幂等只触发一次）；
                // 已在刷新时吃掉向下 fling 防网格回弹
                if (pullOffsetPx > 0f) {
                    settlePullState.value(true)
                    return available
                }
                return if (pullRefreshing && available.y > 0f) {
                    available
                } else {
                    Velocity.Zero
                }
            }
        }
    }
    // 331 行首口径延续：类别异步上屏（榜单先到）时胶囊行
    // 回到行首「推荐…」，不被锚点钉在榜单项上（旧版靠整行
    // 换 key 重建，状态上提后改显式回滚，只在类别由无到有
    // 这一次，之后选中变化/点选绝不自动滚）
    var categoriesArrived by remember {
        mutableStateOf(chipCategories.isNotEmpty())
    }
    LaunchedEffect(chipCategories.isNotEmpty()) {
        if (chipCategories.isNotEmpty() && !categoriesArrived) {
            categoriesArrived = true
            if (categoryListState.layoutInfo.totalItemsCount > 0) {
                runCatching { categoryListState.scrollToItem(0) }
            }
        } else if (chipCategories.isEmpty()) {
            categoriesArrived = false
        }
    }
    // 下拉刷新指示：悬浮内容区顶部中央玻璃胶囊，随下拉位移
    // 下移+渐显；过阈值转圈提示松手，刷新中常驻转圈
    @Composable
    fun PullRefreshIndicator() {
        // 374 双圈：网格下拉刷新中切到推荐流，胶囊圈不残留叠中心圈
        if (mode == HomeMode.FEED && items.isNotEmpty() &&
            !showRankings && !searching
        ) return
        if (pullOffsetPx <= 0f && !pullRefreshing) return
        val fraction = if (pullRefreshing) {
            1f
        } else {
            (pullOffsetPx / pullTriggerPx).coerceIn(0f, 1f)
        }
        Box(
            Modifier.fillMaxWidth()
                .graphicsLayer {
                    translationY = if (pullRefreshing) {
                        pullTriggerPx * 0.55f
                    } else {
                        pullOffsetPx * 0.55f
                    }
                    alpha = fraction
                }
                .padding(top = 6.dp),
            contentAlignment = Alignment.TopCenter,
        ) {
            Row(
                Modifier.glassSurface(
                    RoundedCornerShape(50), elevation = 2.dp, dense = true,
                ).padding(horizontal = 14.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (pullRefreshing || fraction >= 1f) {
                    CircularProgressIndicator(
                        Modifier.size(16.dp), strokeWidth = 2.dp,
                    )
                }
                Text(
                    when {
                        pullRefreshing -> "刷新中…"
                        fraction >= 1f -> "松开刷新"
                        else -> "下拉刷新"
                    },
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
        }
    }
    Column(
        Modifier.fillMaxSize().background(homeBackgroundBrush),
    ) {
        // 推荐流真全屏（对齐 iOS 截图）：流独占整屏，顶部只悬浮
        // 一行——左源名胶囊、右搜索圆钮；分类胶囊行（推荐/真人剧
        // 等）流模式不显示（切分类走网格模式/资源页），不占布局
        // 高度。网格/搜索模式恢复流内页头+分类行
        val feedOverlay = (!searching && !showRankings &&
            mode == HomeMode.FEED && !isTv && hasModule &&
            items.isNotEmpty())
        val headerButtonSize = if (feedOverlay) 36.dp else 38.dp
        // 305 网格模式顶部改悬浮胶囊（同下方导航栏）：删源名
        // 胶囊/标志/刷新等不起作用或重复控件，分类一排进胶囊
        // 325 类别严格用模块 categories() 原样原序：宿主
        // 不合成、不重排、不按组改写。329 类别+榜单合并
        // 一行去重（类别在前、榜单在后，同名只留类别）。
        LaunchedEffect(feedOverlay) { onFeedOverlayChange(feedOverlay) }
        // 354 胶囊行状态上提后不再随 feed/搜索进出销毁：
        // 胶囊行重新上屏（退 feed 全屏/退搜索）显式回行首，
        // 延续旧版状态销毁重建的行首口径（331）；网格内
        // 点选/横滑切类不触发此 effect，横滑滚到的选中项不被拽回
        LaunchedEffect(feedOverlay, searching) {
            if (!feedOverlay && !searching &&
                categoryListState.layoutInfo.totalItemsCount > 0
            ) {
                runCatching { categoryListState.scrollToItem(0) }
            }
        }
        @Composable
        fun HomeHeader(showTitle: Boolean = true, compact: Boolean = false) {
            // iOS 悬浮页头：h16/top4、源名胶囊高 36、圆钮 36；
            // 流内页头：padding 16、圆钮 38（HomeView floatingHeader
            // / headerRow）。搜索页有自己的页头，此行整行让位。
            // TV compact：与分类行并一行，只留圆钮不占整行高
            Row(
                (if (compact) Modifier else Modifier.fillMaxWidth())
                    .padding(
                        start = if (compact) 8.dp else 16.dp,
                        end = if (compact) 8.dp else 16.dp,
                        top = when {
                            compact -> 2.dp
                            feedOverlay -> 4.dp
                            isTv -> 6.dp
                            else -> 16.dp
                        },
                        bottom = if (compact || isTv) 2.dp else 8.dp,
                    ),
                verticalAlignment = Alignment.CenterVertically,
            ) {
            if (showTitle) {
                // 519 顶部源胶囊替代源名大字：源名 · 分类
                // （无分类显「首页」），玻璃胶囊压 hero 上
                Box(
                    Modifier.height(36.dp)
                        .glassSurface(
                            RoundedCornerShape(50),
                            elevation = 2.dp, dense = true,
                        )
                        .tvFocusHighlight(RoundedCornerShape(50))
                        .clickable { onSwitchGroup() }
                        .padding(horizontal = 14.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        sourceName.ifBlank { "绿果视频" } + " · " +
                            selectedCategoryName.ifBlank { "首页" } +
                            " ⇄",
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }
            }
            // 305 去「绿果视频」标志：源名为空时顶行左侧留空
            if (!compact) Spacer(Modifier.weight(1f))
            // feed 真全屏顶行只留源胶囊+搜索圆钮（iOS 截图口径），
            // 眼睛/刷新钮只在非 feed 页头出现
            if (!feedOverlay && showBlurButton) {
                EyeGlassButton(coverBlurred, size = headerButtonSize) { onToggleBlur() }
                Spacer(Modifier.size(8.dp))
            }
            if (isTv) {
                GlassIconButton(
                    LvIcon.SEARCH, size = headerButtonSize,
                    contentDescription = "搜索",
                ) {
                    query = ""
                    tvSearchKeyboardOpen = true
                    onResetSearch()
                    searching = true
                }
                if (!feedOverlay && mode != HomeMode.GRID) Spacer(Modifier.size(8.dp))
                if (!feedOverlay && mode != HomeMode.GRID) GlassIconButton(
                    LvIcon.REFRESH, size = headerButtonSize,
                    contentDescription = "刷新",
                ) { onRefresh() }
            } else {
                // 496 手机页头同 iOS：榜单纯图标+站源纯图标与
                // 标题同排靠右悬浮玻璃同高；推荐流上方搜索
                // 换站源（搜索只留底栏圆钮）
                if (!feedOverlay && rankingBoards.isNotEmpty()) {
                    GlassIconButton(
                        LvIcon.RANKING, size = headerButtonSize,
                        contentDescription = "榜单",
                    ) {
                        homeInitialFocusGuard.consumed = true
                        showRankings = true
                        if (selectedRankingBoardId.isBlank()) {
                            onSelectRankingBoard(rankingBoards.first().id)
                        }
                    }
                    Spacer(Modifier.size(8.dp))
                }
                GlassIconButton(
                    LvIcon.SOURCE, size = headerButtonSize,
                    contentDescription = "站源",
                ) { onOpenResources() }
            }
        }
        }
        /**
         * 521 手机大类行（全部/电影/剧集/综艺/动漫/
         * 短剧，空大类已在 visibleMajors 隐藏）：点大类
         * 过滤子类行，当前子类不在该大类时切到该大类
         * 首个子类（模块 id 仍是选中键）；点「全部」
         * 只放开过滤不换子类。TV 不渲染。
         */
        @Composable
        fun HomeMajorChips(
            focusable: Boolean = true,
            inGlassBar: Boolean = false,
        ) {
            if (isTv || visibleMajors.size <= 1) return
            LazyRow(
                contentPadding = PaddingValues(
                    start = if (inGlassBar) 12.dp else 16.dp,
                    end = 16.dp,
                ),
                horizontalArrangement =
                    Arrangement.spacedBy(8.dp),
            ) {
                items(
                    visibleMajors,
                    key = { "major:" + it },
                ) { major ->
                    GlassChip(
                        major,
                        selected = !showRankings &&
                            major == selectedMajor,
                        dense = true,
                        emphasized = true,
                        modifier = Modifier.focusProperties {
                            canFocus = focusable
                        },
                    ) {
                        homeInitialFocusGuard.consumed = true
                        if (major != selectedMajor ||
                            showRankings
                        ) {
                            selectedMajor = major
                            showRankings = false
                            if (major != "全部") {
                                val inMajor = chipCategories
                                    .filter {
                                        homeMajorOf(it) == major
                                    }
                                if (inMajor.none {
                                        it.id == selectedCategoryId
                                    }
                                ) {
                                    inMajor.firstOrNull()?.let {
                                        onCategory(it)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        @Composable
        fun HomeChips(
            state: LazyListState = categoryListState,
            inGlassBar: Boolean = false,
            focusable: Boolean = true,
            showWarning: Boolean = true,
        ) {
        // 329 类别+榜单合并一行去重（表与行状态 354 上提至
        // HomeScreen 顶部，横滑切类共用同序同状态）。
        if (chipCategories.isNotEmpty() || chipBoards.isNotEmpty()) {
            // 521 推荐流等单行形态（非吸顶条内）手机也
            // 加大类行；吸顶条内由 StickyCategoryBar
            // 在子类行上方摆大类行，这里不重复
            if (!isTv && !inGlassBar &&
                visibleMajors.size > 1
            ) {
                HomeMajorChips(focusable = focusable)
                Spacer(Modifier.height(6.dp))
            }
            // 胶囊横排 spacing 8（iOS LazyHStack）。331 同 iOS：
            // 点选/首屏绝不自动滚到选中项，行首恒为「推荐
            // 发现 题材…」；354 唯一例外是内容区左右滑切类后
            // 把行滚到新选中项。类别异步上屏回行首、退 feed/
            // 搜索回行首的 effect 在 HomeScreen 顶部。
            // TV 分类行液态玻璃透明底：吸顶时滚动内容从
            // 玻璃下透出，胶囊本身仍是原 GlassChip
            Box(
                if (isTv && !inGlassBar) {
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 8.dp)
                        .glassSurface(
                            RoundedCornerShape(28.dp),
                            elevation = 2.dp, dense = true,
                        )
                        .padding(vertical = 4.dp)
                } else {
                    Modifier
                },
            ) {
            LazyRow(
                state = state,
                // TV 末尾留边距：最后一颗胶囊不贴边截断；
                // LazyRow 本身可横滚，焦点移动自动滚入
                contentPadding = PaddingValues(
                    start = if (inGlassBar) 12.dp
                    else if (isTv) 8.dp else 16.dp,
                    end = if (inGlassBar) 16.dp
                    else if (isTv) 32.dp else 16.dp,
                ),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                // GlassChip 已内置焦点环（线3），外层不再包
                // tvFocusHighlight，免双环双放大
                // 521 手机子类行按大类过滤（TV 原样全量）；
                // 榜单胶囊恒跟在子类后，不随大类丢弃
                items(majorCategories, key = { "cat:" + it.id }) { c ->
                    GlassChip(
                        c.name,
                        selected = !showRankings &&
                            c.id == selectedCategoryId,
                        dense = true,
                        emphasized = !isTv,
                        modifier = Modifier.focusProperties {
                            canFocus = focusable
                        },
                    ) {
                        // 用户已用遥控点分类，焦点归用户：
                        // 消费初始守卫，新分类首卡挂载不抢胶囊
                        homeInitialFocusGuard.consumed = true
                        // TV 点分类进网格浏览形态
                        if (!showRankings && c.id == selectedCategoryId) onRefresh()
                        else { showRankings = false; onCategory(c) }
                    }
                }
                items(chipBoards, key = { "board:" + it.id }) { b ->
                    GlassChip(
                        b.name,
                        selected = showRankings &&
                            b.id == selectedRankingBoardId,
                        dense = true,
                        emphasized = !isTv,
                        modifier = Modifier.focusProperties {
                            canFocus = focusable
                        },
                    ) {
                        // 同分类胶囊：点榜单后榜单首卡/空态
                        // 挂载不抢胶囊焦点
                        homeInitialFocusGuard.consumed = true
                        showRankings = true
                        onSelectRankingBoard(b.id)
                    }
                }
            }
            }
            if (!inGlassBar) {
                Spacer(Modifier.height(if (isTv) 4.dp else 8.dp))
            }
        }
        // TV 加载更多失败不压类别行，改底部小条（见下）
        if (showWarning && warning.isNotBlank() &&
            !(isTv && warning.startsWith("加载更多失败"))
        ) {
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
        /**
         * 519/10129 分类吸顶条：液态玻璃透明底容器。
         * 521 手机三行：大类→子类/榜单→排序筛选
         * （最热/最新/高分/完结，真排序过滤）；TV 仍
         * 原两行（子类/榜单+排序）。网格内
         * 与吸顶悬浮共用同一组件；悬浮时网格内一份
         * focusable=false 防双焦点位。
         */
        @Composable
        fun StickyCategoryBar(
            state: LazyListState,
            focusable: Boolean = true,
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .then(
                        if (isTv) {
                            // 10130 TV 吸顶条实体底：半透玻璃
                            // 压滚动海报逐帧混合是卡顿源，
                            // 改近实体+细边，液态感保留圆角
                            Modifier.background(
                                MaterialTheme.colorScheme.background
                                    .copy(alpha = 0.94f),
                                RoundedCornerShape(28.dp),
                            ).border(
                                1.dp,
                                Color.White.copy(alpha = 0.18f),
                                RoundedCornerShape(28.dp),
                            )
                        } else {
                            // 521 手机吸顶底 alpha 0.62：
                            // 压海报滚动时分类字读得清
                            Modifier.background(
                                MaterialTheme.colorScheme.background
                                    .copy(alpha = 0.62f),
                                RoundedCornerShape(28.dp),
                            ).glassSurface(
                                RoundedCornerShape(28.dp),
                                elevation = 4.dp, dense = true,
                            )
                        },
                    )
                    .padding(vertical = 6.dp),
            ) {
                if (!isTv && visibleMajors.size > 1) {
                    HomeMajorChips(
                        focusable = focusable,
                        inGlassBar = true,
                    )
                    return@Column
                }
                HomeChips(
                    state = state, inGlassBar = true,
                    focusable = focusable, showWarning = false,
                )
                Spacer(Modifier.height(6.dp))
                LazyRow(
                    contentPadding = PaddingValues(
                        start = 12.dp, end = 16.dp,
                    ),
                    horizontalArrangement =
                        Arrangement.spacedBy(8.dp),
                ) {
                    items(
                        listOf(
                            "hot" to "最热",
                            "new" to "最新",
                            "score" to "高分",
                            "finished" to "完结",
                        ),
                        key = { "sub:" + it.first },
                    ) { (key, label) ->
                        GlassChip(
                            label,
                            selected = subFilter == key,
                            small = true, dense = true,
                            emphasized = !isTv,
                            modifier = Modifier.focusProperties {
                                canFocus = focusable
                            },
                        ) {
                            homeInitialFocusGuard.consumed = true
                            subFilter = key
                        }
                    }
                }
            }
        }
        /**
         * 519/10129 全部分类拼图区：每分类一张海报拼图
         * 卡（该分类已加载前几条海报拼图+分类名），
         * 点选切分类；未加载过的分类数据不够退化
         * 玻璃胶囊卡，不为拼图额外打源。
         */
        @Composable
        fun CategoryMosaicSection() {
            if (chipCategories.isEmpty()) return
            Column {
                Text(
                    "全部分类",
                    fontSize = if (isTv) 22.sp else 20.sp,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.padding(
                        start = 16.dp, top = 10.dp, bottom = 8.dp,
                    ),
                )
                LazyRow(
                    contentPadding = PaddingValues(
                        horizontal = if (isTv) 11.dp else 16.dp,
                        vertical = 4.dp,
                    ),
                    horizontalArrangement =
                        Arrangement.spacedBy(10.dp),
                ) {
                    items(
                        chipCategories,
                        key = { "mosaic:" + it.id },
                    ) { c ->
                        val posters = categoryPosters[c.id]
                            .orEmpty()
                        val selected = !showRankings &&
                            c.id == selectedCategoryId
                        Column(
                            Modifier.width(
                                if (isTv) 186.dp else 132.dp,
                            ).then(
                                if (isTv) {
                                    Modifier.padding(
                                        horizontal = 5.dp,
                                        vertical = 4.dp,
                                    )
                                } else {
                                    Modifier
                                },
                            ),
                        ) {
                            Box(
                                Modifier.fillMaxWidth()
                                    .aspectRatio(4f / 3f)
                                    .tvFocusHighlight(
                                        RoundedCornerShape(16.dp),
                                    )
                                    .clip(RoundedCornerShape(16.dp))
                                    .then(
                                        if (selected) {
                                            Modifier.border(
                                                2.dp,
                                                MaterialTheme
                                                    .colorScheme
                                                    .onSurface,
                                                RoundedCornerShape(16.dp),
                                            )
                                        } else {
                                            Modifier
                                        },
                                    )
                                    .clickable {
                                        homeInitialFocusGuard
                                            .consumed = true
                                        if (selected) {
                                            onRefresh()
                                        } else {
                                            showRankings = false
                                            onCategory(c)
                                        }
                                    },
                            ) {
                                when {
                                    posters.size >= 4 -> Column(
                                        Modifier.fillMaxSize(),
                                    ) {
                                        Row(
                                            Modifier.weight(1f)
                                                .fillMaxWidth(),
                                        ) {
                                            CoverImage(
                                                posters[0], c.name,
                                                Modifier.weight(1f)
                                                    .fillMaxHeight(),
                                                maxPixelSize = 256,
                                            )
                                            CoverImage(
                                                posters[1], c.name,
                                                Modifier.weight(1f)
                                                    .fillMaxHeight(),
                                                maxPixelSize = 256,
                                            )
                                        }
                                        Row(
                                            Modifier.weight(1f)
                                                .fillMaxWidth(),
                                        ) {
                                            CoverImage(
                                                posters[2], c.name,
                                                Modifier.weight(1f)
                                                    .fillMaxHeight(),
                                                maxPixelSize = 256,
                                            )
                                            CoverImage(
                                                posters[3], c.name,
                                                Modifier.weight(1f)
                                                    .fillMaxHeight(),
                                                maxPixelSize = 256,
                                            )
                                        }
                                    }
                                    posters.isNotEmpty() -> Row(
                                        Modifier.fillMaxSize(),
                                    ) {
                                        posters.take(3)
                                            .forEach { url ->
                                                CoverImage(
                                                    url, c.name,
                                                    Modifier
                                                        .weight(1f)
                                                        .fillMaxHeight(),
                                                    maxPixelSize = 256,
                                                )
                                            }
                                    }
                                    else -> Box(
                                        Modifier.fillMaxSize()
                                            .glassSurface(
                                                RoundedCornerShape(16.dp),
                                                elevation = 2.dp,
                                                dense = true,
                                            ),
                                        contentAlignment =
                                            Alignment.Center,
                                    ) {
                                        Text(
                                            c.name,
                                            fontSize = 16.sp,
                                            fontWeight =
                                                FontWeight.SemiBold,
                                            color = MaterialTheme
                                                .colorScheme
                                                .onSurface,
                                            maxLines = 1,
                                            overflow =
                                                TextOverflow.Ellipsis,
                                            modifier = Modifier
                                                .padding(
                                                    horizontal = 10.dp,
                                                ),
                                        )
                                    }
                                }
                                if (posters.isNotEmpty()) {
                                    Box(
                                        Modifier.align(
                                            Alignment.BottomStart,
                                        ).fillMaxWidth()
                                            .background(
                                                Brush.verticalGradient(
                                                    listOf(
                                                        Color.Transparent,
                                                        Color.Black
                                                            .copy(
                                                                alpha = 0.72f,
                                                            ),
                                                    ),
                                                ),
                                            )
                                            .padding(
                                                start = 10.dp,
                                                end = 10.dp,
                                                top = 18.dp,
                                                bottom = 8.dp,
                                            ),
                                    ) {
                                        Text(
                                            c.name,
                                            fontSize = 15.sp,
                                            fontWeight =
                                                FontWeight.Bold,
                                            color = Color.White,
                                            maxLines = 1,
                                            overflow =
                                                TextOverflow.Ellipsis,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        @Composable
        fun TvHomeHeader() {
                // TV 减负（老板批准预览）：无导航栏直达首页；
                // 左标题，右上角源图标（移动端同款站源叠片
                // 玻璃圆钮，点开换源）+ 齿轮设置；搜索保留
                Row(
                    Modifier.fillMaxWidth()
                        .padding(start = 8.dp, end = 8.dp, top = 0.dp, bottom = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // 10129 左上源胶囊（源名 · 分类，同手机
                    // 预览）；右上搜/源/设圆钮不变
                    Box(
                        Modifier.height(40.dp)
                            .glassSurface(
                                RoundedCornerShape(50),
                                elevation = 2.dp, dense = true,
                            )
                            .padding(horizontal = 16.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            sourceName.ifBlank { "绿果视频" } +
                                " · " + selectedCategoryName
                                    .ifBlank { "首页" },
                            fontSize = 17.sp, maxLines = 1,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                    Spacer(Modifier.weight(1f))
                    GlassIconButton(
                        LvIcon.SEARCH, size = 38.dp,
                        contentDescription = "搜索",
                    ) {
                        query = ""
                        tvSearchKeyboardOpen = true
                        onResetSearch()
                        searching = true
                    }
                    Spacer(Modifier.size(8.dp))
                    GlassIconButton(
                        LvIcon.SOURCE, size = 38.dp,
                        contentDescription = "换源",
                    ) { onOpenResources() }
                    Spacer(Modifier.size(8.dp))
                    GlassIconButton(
                        LvIcon.GEAR, size = 38.dp,
                        contentDescription = "设置",
                    ) { onOpenSettings() }
                }
        }
        /**
         * 519/10129 历史观看行（手机+TV 通用）：横排
         * 横版卡，百分比+进度条+集号；TV 焦点放大
         * 邻居避让同网格口径。无历史不占位。
         */
        @Composable
        fun ContinueRow(initialFocus: Boolean = true) {
            if (shortVideoMode || continueItems.isEmpty()) return
            Column(
                Modifier.onFocusChanged {
                    if (isTv && it.hasFocus) {
                        tvGridCardFocused = false
                    }
                },
            ) {
                Text(
                    "历史观看",
                    fontSize = if (isTv) 20.sp else 20.sp,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.padding(
                        start = if (isTv) 8.dp else 16.dp,
                        top = if (isTv) 6.dp else 10.dp,
                    ),
                )
                LazyRow(
                    contentPadding = PaddingValues(
                        horizontal = if (isTv) 5.dp else 16.dp,
                        vertical = 6.dp,
                    ),
                    horizontalArrangement =
                        Arrangement.spacedBy(10.dp),
                ) {
                    lazyItemsIndexed(
                        continueItems,
                        key = { _, it -> "continue:" + it.drama.id },
                    ) { index, item ->
                        val screenW =
                            LocalConfiguration.current.screenWidthDp
                        val cardW = if (isTv) {
                            ((screenW - 32 - 36) / 4)
                                .coerceIn(180, 420).dp
                        } else {
                            (screenW * 0.62f).toInt()
                                .coerceIn(200, 320).dp
                        }
                        val ep0 = if (item.episodeNumber > 0) {
                            item.episodeNumber
                        } else {
                            item.chapterIndex + 1
                        }
                        val progress = if (item.durationMs > 0) {
                            item.positionMs.toFloat() /
                                item.durationMs
                        } else {
                            0f
                        }
                        val percent = (progress * 100).toInt()
                            .coerceIn(0, 100)
                        Column(Modifier.width(cardW)) {
                            DramaCard(
                                item.drama,
                                progress = progress,
                                progressLabel = if (percent > 0) {
                                    "$percent%"
                                } else {
                                    ""
                                },
                                blurCover = blurCovers,
                                wide = !isTv,
                                tvLandscape = isTv,
                                subOverride = if (isTv) {
                                    ""
                                } else {
                                    "继续看 · 第${ep0}集"
                                },
                                tvOverlaySub = run {
                                    val remainMin =
                                        if (item.durationMs >
                                            item.positionMs
                                        ) {
                                            ((item.durationMs -
                                                item.positionMs) /
                                                60000)
                                                .coerceAtLeast(1)
                                        } else {
                                            0L
                                        }
                                    if (remainMin > 0) {
                                        "第${ep0}集 · 剩${remainMin}分钟"
                                    } else {
                                        "第${ep0}集"
                                    }
                                },
                                modifier = when {
                                    item.drama.id ==
                                        restoreFocusId ->
                                        Modifier.tvInitialFocusOnce(
                                            restoreFocusGuard,
                                        )
                                    isTv && initialFocus &&
                                        index == 0 &&
                                        restoreFocusId.isEmpty() ->
                                        Modifier.tvInitialFocusOnce(
                                            homeInitialFocusGuard,
                                        )
                                    else -> Modifier
                                },
                            ) {
                                HomeGridStateCache.lastOpenedId =
                                    item.drama.id
                                HomeGridStateCache.restorePending =
                                    true
                                onContinueDrama(item)
                            }
                        }
                    }
                }
            }
        }
        @Composable
        fun TvLatestTitle() {
                if (!shortVideoMode && items.isNotEmpty()) {
                    Row(
                        Modifier.padding(start = 16.dp, top = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "最新推荐", fontSize = 22.sp,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        Spacer(Modifier.size(12.dp))
                        Text(
                            "最新优先", fontSize = 14.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
        }
        @Composable
        fun RankingsContent() {
        // 榜单内容抽本地函数：
        // 网格/行式形态共用同一份，不复制两套榜单逻辑
        when {
            rankingLoading && rankingItems.isEmpty() -> Column(
                Modifier.fillMaxSize(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                if (!pullSpinnerVisible) {
                    CircularProgressIndicator()
                    Spacer(Modifier.height(12.dp))
                }
                Text("正在加载榜单…", fontSize = 14.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            // 榜单空态动作钮带首页初始守卫：作第一
            // 形态上屏时落焦，点胶囊切进来时守卫已
            // 消费不抢胶囊。点重试/刷新重开守卫，
            // 加载完首卡（或仍空态钮）接回焦点，
            // 不丢在骨架/转圈卸载处
            rankingError.isNotBlank() && rankingItems.isEmpty() ->
                EmptyState(rankingError, "重试", {
                    homeInitialFocusGuard.consumed = false
                    onSelectRankingBoard(selectedRankingBoardId)
                }, actionModifier = Modifier
                    .tvInitialFocusOnce(homeInitialFocusGuard))
            rankingItems.isEmpty() -> EmptyState(
                "这个榜单暂时没有内容", "刷新", {
                    homeInitialFocusGuard.consumed = false
                    onSelectRankingBoard(selectedRankingBoardId)
                }, actionModifier = Modifier
                    .tvInitialFocusOnce(homeInitialFocusGuard))
            else -> LazyVerticalStaggeredGrid(
                StaggeredGridCells.Fixed(columns), Modifier.fillMaxSize(),
                state = rankingGridState,
                contentPadding = PaddingValues(
                    start = if (isTv) 8.dp else 16.dp,
                    end = if (isTv) 8.dp else 16.dp,
                    top = if (isTv) 6.dp else 12.dp,
                    bottom = if (isTv) 24.dp else 96.dp,
                ),
                horizontalArrangement = Arrangement.spacedBy(
                    if (isTv) 10.dp else 12.dp,
                ),
                verticalItemSpacing = if (isTv) 12.dp else 18.dp) {
                if (isTv && !shortVideoMode &&
                    continueItems.isNotEmpty()
                ) {
                    item(span = StaggeredGridItemSpan.FullLine) {
                        ContinueRow()
                    }
                }
                staggeredItemsIndexed(rankingItems, key = { _, it -> it.drama.id }) { index, item ->
                    LaunchedEffect(index, rankingItems.size, rankingHasMore, rankingLoading) {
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
                        DramaCard(
                            item.drama, blurCover = blurCovers,
                            variableRatio = true,
                            // 榜单首卡带首页初始守卫（与
                            // 网格/行式共用一只）：点榜单
                            // 胶囊切进来不抢胶囊，恢复
                            // 原卡优先且守卫已预消费
                            modifier = when {
                                item.drama.id == restoreFocusId ->
                                    Modifier.tvInitialFocusOnce(
                                        restoreFocusGuard,
                                    )
                                isTv && index == 0 ->
                                    Modifier.tvInitialFocusOnce(
                                        homeInitialFocusGuard,
                                    )
                                else -> Modifier
                            },
                        ) { openFromHome(item.drama) }
                    }
                }
            }
        }
        }
    Box(Modifier.fillMaxSize()) {
    Column(Modifier.fillMaxSize()) {
        if (!searching && !feedOverlay && !wholeScroll) {
            if (isTv) {
                // 榜单等非整体滚动形态只固定页头+分类，
                // 历史行进榜单网格顶部
                TvHomeHeader()
                if (!shortVideoMode) HomeChips()
                if (!showRankings) {
                    ContinueRow()
                    TvLatestTitle()
                }
            } else {
                HomeHeader()
            }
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
                    onSearchClosed()
                }
                Spacer(Modifier.size(10.dp))
                Text(
                    if (sourceName.isNotBlank()) "在 $sourceName 中搜索" else "搜索",
                    fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            }
            if (isTv) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                    Spacer(Modifier.weight(1f))
                    Box(
                        Modifier.heightIn(min = 44.dp)
                            .tvFocusHighlight(RoundedCornerShape(50))
                            .glassSurface(RoundedCornerShape(50), elevation = 2.dp, dense = true)
                            .semantics { role = Role.Button; contentDescription = "语音搜索" }
                            .clickable {
                                runCatching {
                                    voiceSearchLauncher.launch(
                                        android.content.Intent(
                                            android.speech.RecognizerIntent.ACTION_RECOGNIZE_SPEECH,
                                        ).putExtra(
                                            android.speech.RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                                            android.speech.RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                                        ).putExtra(
                                            android.speech.RecognizerIntent.EXTRA_LANGUAGE, "zh-CN",
                                        ).putExtra(
                                            android.speech.RecognizerIntent.EXTRA_PROMPT, "说出剧名",
                                        ),
                                    )
                                }
                            }
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                        contentAlignment = Alignment.Center,
                    ) { Text("语音搜索", fontSize = 14.sp, maxLines = 1) }
                }
            }
            if (isTv) {
                // TV 搜索（11.7）：查询行 + 遥控字母键盘，不弹
                // 系统键盘。键盘输出大写字母，这里小写归一化
                // 再喂联想/搜索（拼音首字母口径）；搜后收键盘，
                // 结果网格占满屏高，点查询行/改词钮再展开
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp)
                        .tvFocusHighlight(RoundedCornerShape(16.dp))
                        .glassSurface(
                            RoundedCornerShape(16.dp),
                            elevation = 3.dp, dense = true,
                        )
                        .clickable { tvSearchKeyboardOpen = true }
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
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
                        modifier = Modifier.weight(1f),
                    )
                    if (!tvSearchKeyboardOpen) {
                        Text(
                            "修改关键词", fontSize = 14.sp,
                            color = MaterialTheme.colorScheme.primary,
                        )
                    }
                }
                if (tvSearchKeyboardOpen) {
                    Spacer(Modifier.height(12.dp))
                    // 清除历史后清除钮/历史胶囊卸载、焦点
                    // 无处落：以历史有无为 key 重挂载键盘，
                    // 首键初始焦点把焦点接回。键盘无内部
                    // 状态、query 外部持有，重挂载无副作用
                    key(searchHistory.isEmpty()) {
                    TvLetterKeyboard(
                        query = query,
                        onQueryChange = {
                            val q = it.lowercase()
                            query = q
                            onQueryChange(q)
                        },
                        onSearch = {
                            tvSearchKeyboardOpen = false
                            onSearch(query.trim().lowercase())
                        },
                        modifier = Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp),
                    )
                    }
                }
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
                        GlassChip(s, dense = true) {
                            query = s
                            tvSearchKeyboardOpen = false
                            onSearch(s)
                        }
                    }
                }
            }
            when {
                !hasModule -> EmptyState(
                    "还没有可用的站源模块，先去「资源」页安装。",
                    "去资源页", onOpenResources,
                    actionModifier = Modifier
                        .tvInitialFocusOnce(searchEntryFocusGuard),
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
                                    .tvFocusHighlight(RoundedCornerShape(50))
                                    // 键盘开着时初始焦点归键盘
                                    // 首键，清除钮不抢（防误清）；
                                    // 键盘收起且历史区上屏时才
                                    // 落清除钮，一次性守卫防
                                    // 重挂载回抢
                                    .then(
                                        if (isTv &&
                                            !tvSearchKeyboardOpen
                                        ) {
                                            Modifier.tvInitialFocusOnce(
                                                searchEntryFocusGuard,
                                            )
                                        } else {
                                            Modifier
                                        },
                                    ),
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
                                            query = h
                                            tvSearchKeyboardOpen = false
                                            onSearch(h)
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
                    // 榜单热词：标题全来自模块 rankings 数据，
                    // 宿主不合成；TV 上点热词比逐字母打字快
                    val hotTitles = rankingItems
                        .map { it.drama.title.trim() }
                        .filter { it.isNotBlank() }
                        .distinct().take(12)
                    if (hotTitles.isNotEmpty()) {
                        Spacer(Modifier.height(16.dp))
                        Text(
                            "榜单热门", fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.padding(horizontal = 16.dp),
                        )
                        Spacer(Modifier.height(8.dp))
                        FlowRow(
                            Modifier.fillMaxWidth()
                                .padding(horizontal = 16.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            hotTitles.forEach { h ->
                                GlassChip(h, dense = true) {
                                    query = h
                                    tvSearchKeyboardOpen = false
                                    onSearch(h)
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
                    // 搜后键盘收起、转圈期无焦点：失败
                    // 重试上屏即落焦可直接确认重试；key
                    // 只认查询词，错误文案更新不重抢。
                    // 每次失败重试钮都是新挂载（转圈期
                    // 卸载），故不用一次性守卫
                    Box(Modifier.heightIn(min = 44.dp)
                        .tvFocusHighlight(RoundedCornerShape(50))
                        .tvInitialFocus(searchQuery)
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
                    // TV 空态给可聚焦动作并落初始焦点，
                    // 不让焦点丢在转圈卸载处；点开键盘
                    // 首键接焦。手机保持纯文案不变
                    if (isTv) "重新搜索" else null,
                    // 手机 actionLabel 为 null 动作钮不渲染，
                    // 此 lambda 不会被点到
                    { if (isTv) tvSearchKeyboardOpen = true },
                    description = "换个关键词试试。",
                    actionModifier = Modifier
                        .tvInitialFocus(searchQuery),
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
                    state = searchGridState,
                    contentPadding = PaddingValues(
                        start = if (isTv) 8.dp else 16.dp,
                        end = if (isTv) 8.dp else 16.dp,
                        top = if (isTv) 8.dp else 16.dp,
                        bottom = if (isTv) 24.dp else 96.dp,
                    ),
                    horizontalArrangement = Arrangement.spacedBy(
                        if (isTv) 10.dp else 12.dp,
                    ),
                    verticalArrangement = Arrangement.spacedBy(
                        if (isTv) 12.dp else 14.dp,
                    ),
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
                    itemsIndexed(searchResults, key = { _, it -> it.id }) {
                        index, drama ->
                        DramaCard(
                            drama, blurCover = blurCovers,
                            modifier = when {
                                // 搜后收键盘，焦点落首卡直接选片；
                                // 返回详情落回原卡。首卡走按
                                // 查询词的一次性守卫：恢复时
                                // 预消费，恢复标记清空后
                                // modifier 切换不抢原卡；结果
                                // 重挂载（滚出滚回）不回抢
                                drama.id == restoreFocusId ->
                                    Modifier.tvInitialFocusOnce(
                                        restoreFocusGuard,
                                    )
                                isTv && index == 0 ->
                                    Modifier.tvInitialFocusOnce(
                                        searchInitialFocusGuard,
                                    )
                                else -> Modifier
                            },
                        ) { openFromHome(drama) }
                    }
                    if (searchHasMore) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            Box(Modifier.fillMaxWidth(), Alignment.Center) {
                                if (searchLoadingMore && !isTv) {
                                    CircularProgressIndicator()
                                } else {
                                    // iOS 加载更多：minH 44、primary .06
                                    // 胶囊、subheadline 15。TV 按钮
                                    // 常驻：转圈替换按钮会卸载焦点
                                    // 节点丢焦，改内嵌转圈+点击
                                    // 无-op（不用 clickable
                                    // enabled=false，那同样摘焦点），
                                    // 焦点全程不丢；手机保持原样
                                    Box(Modifier.fillMaxWidth()
                                        .heightIn(min = 44.dp)
                                        .tvFocusHighlight(RoundedCornerShape(50))
                                        .clip(RoundedCornerShape(50))
                                        .background(
                                            MaterialTheme.colorScheme.primary
                                                .copy(alpha = 0.06f),
                                            RoundedCornerShape(50),
                                        )
                                        .clickable {
                                            if (!searchLoadingMore) {
                                                onLoadMoreSearch()
                                            }
                                        },
                                        contentAlignment = Alignment.Center) {
                                        if (searchLoadingMore) {
                                            Row(
                                                verticalAlignment =
                                                    Alignment
                                                        .CenterVertically,
                                                horizontalArrangement =
                                                    Arrangement
                                                        .spacedBy(8.dp),
                                            ) {
                                                CircularProgressIndicator(
                                                    Modifier.size(18.dp),
                                                    strokeWidth = 2.dp,
                                                )
                                                Text(
                                                    "加载更多",
                                                    fontSize = 15.sp,
                                                )
                                            }
                                        } else {
                                            Text(
                                                "加载更多",
                                                fontSize = 15.sp,
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return@Column
        }
        // TV 分类已并入页头行，这里只剩手机
        if (!feedOverlay && !isTv && !wholeScroll) {
            if (!shortVideoMode) HomeChips()
        }
        // 354 手势容器：只包内容区（胶囊行/页头在外，横滑
        // 胶囊行与内容区横滑切类互不抢；纵向网格滚动照常，
        // 只有滚到顶的向下 overscroll 进下拉刷新）。推荐流
        // pager 上屏时 homeGesturesEnabled=false，整套修饰符
        // 不挂，上下滑切视频零干扰。
        val homeGestureModifier = if (!homeGesturesEnabled) {
            Modifier
        } else {
            Modifier
                .nestedScroll(pullConnection)
                // 抬手监听（Initial 遍只看不消费）：慢松手无
                // fling 时 nestedScroll 不结算，靠这里松手
                // 结算下拉；与 onPreFling 两路幂等只触发一次
                .pointerInput(Unit) {
                    awaitPointerEventScope {
                        while (true) {
                            val event = awaitPointerEvent(
                                PointerEventPass.Initial,
                            )
                            if (pullOffsetPx > 0f &&
                                event.changes.none { it.pressed }
                            ) {
                                settlePullState.value(
                                    event.type ==
                                        PointerEventType.Release,
                                )
                            }
                        }
                    }
                }
                // 左右滑切类别：横向过系统 slop 才起拖（纵滑
                // 先被网格消费时本检测自动取消），松手按
                // 72dp + 横纵比 1.8 判定，左滑下一类、
                // 右滑上一类。起拖后消费事件，卡片点按与
                // 网格纵滚不再跟随这一次横滑
                .pointerInput(Unit) {
                    var totalX = 0f
                    var totalY = 0f
                    detectHorizontalDragGestures(
                        onDragStart = { totalX = 0f; totalY = 0f },
                        onHorizontalDrag = { change, dragAmount ->
                            totalX += dragAmount
                            totalY += change.positionChange().y
                            change.consume()
                        },
                        onDragEnd = {
                            val dx = totalX
                            val dy = totalY
                            totalX = 0f
                            totalY = 0f
                            if (kotlin.math.abs(dx) >=
                                swipeThresholdPxState.value &&
                                kotlin.math.abs(dx) >=
                                kotlin.math.abs(dy) * 1.8f
                            ) {
                                switchBySwipeState.value(
                                    if (dx < 0f) 1 else -1,
                                )
                            }
                        },
                        onDragCancel = { totalX = 0f; totalY = 0f },
                    )
                }
                .then(
                    if (homeContentScrollable) {
                        Modifier
                    } else {
                        // 空态/骨架无滚动子项：竖拖兜底下拉，
                        // 阻尼/阈值/结算与网格 overscroll 同口径
                        Modifier.pointerInput(Unit) {
                            detectVerticalDragGestures(
                                onDragEnd = {
                                    settlePullState.value(true)
                                },
                                onDragCancel = {
                                    settlePullState.value(false)
                                },
                            ) { change, dragAmount ->
                                if (!pullRefreshing) {
                                    pullOffsetPx = if (dragAmount > 0f) {
                                        (pullOffsetPx +
                                            dragAmount * 0.5f)
                                            .coerceAtMost(
                                                pullMaxPxState.value,
                                            )
                                    } else {
                                        (pullOffsetPx + dragAmount)
                                            .coerceAtLeast(0f)
                                    }
                                }
                                change.consume()
                            }
                        }
                    },
                )
        }
        Box(
            Modifier.weight(1f).fillMaxWidth()
                .then(homeGestureModifier),
        ) {
        // 分页触发单收集器：旧版每格一个 LaunchedEffect，
        // loading/items.size 翻转几十格 effect 全重跑。
        // snapshotFlow 只看末位可见 index，TV 提前 2 行。
        // 本地修复（未发版）：旧守卫 items.size>提前量 让
        // 首屏只有 3 条时永不自动续拉、只剩手动「加载
        // 更多」按钮+大片空白（2026-12-29 真机照片）。
        // 现去掉条数下限：末位可见已进尾部提前量就续拉，
        // 条数少时阈值为负、首帧即触发，连拉到填满一屏
        // 以上或 hasMore=false 为止；空页/全重复页数据层
        // 置 hasMore=false、失败置 warning 停自动触发、
        // 在途/冷却/退避由 loadMoreHome 守卫，不会无限打源。
        // TV 同一收集器顺带预取下 2 行封面（320 与网格
        // 解码同档）：旧版新行现组合现解码，焦点下移一格
        // 新行白格+解码抢帧；预取走 CoverLoader 全局去重/
        // 并发封顶，连按时重复调用只剩已缓存过滤。items
        // 经 UpdatedState 取最新表（分页回填不重启收集器）
        val itemsState = rememberUpdatedState(items)
        // 498 首页网格刷新同 iOS build251：名称先显、骨架只占封面，
        // 新表一到先预取前 36 张封面（缓存秒显），滚动再预取下一屏 36
        LaunchedEffect(items) {
            if (!isTv && items.isNotEmpty()) {
                // 手机宽卡 backdrop 优先 720 档，预取同图同档
                CoverLoader.prefetch(
                    items.take(36).map {
                        it.backdropUrl.ifBlank { it.coverUrl }
                    },
                    maxPixelSize = 720,
                )
            }
        }
        LaunchedEffect(items.size, hasMore, loading, warning, isTv, columns) {
            val prefetchAhead = if (isTv) columns * 2 else 6
            fun nearEnd(lastVisible: Int): Boolean =
                hasMore && !loading && items.isNotEmpty() &&
                    !warning.startsWith("加载更多失败") &&
                    lastVisible >= items.size - prefetchAhead
            // 缓存秒显少量条目时第一页刷新在途会挡住
            // loadMore（homeFirstPageGen 守卫），刷新完条数
            // 不变则 snapshotFlow 不再发新值、无人重试。
            // 限次周期复查兜底：每 900ms 看一次末位可见，
            // 还在尾部就再触发（数据层守卫防重入/退避/
            // 冷却/TV 节流），30 次封顶不常驻空转；填满后
            // nearEnd 为假只剩空转检查到封顶，滚动近尾
            // 仍由下方 snapshotFlow 即时触发。
            launch {
                repeat(30) {
                    delay(900L)
                    val lastVisible = homeGridState.layoutInfo
                        .visibleItemsInfo.lastOrNull()?.index ?: -1
                    if (nearEnd(lastVisible)) onLoadMore()
                }
            }
            snapshotFlow {
                homeGridState.layoutInfo.visibleItemsInfo
                    .lastOrNull()?.index ?: -1
            }.collect { lastVisible ->
                if (lastVisible >= 0) {
                    // 496 手机网格预取下一屏封面 36 张（同 iOS
                    // build251），名称先显、缓存秒显；TV 原 2 行
                    val itemsNow = itemsState.value
                    val from = lastVisible + 1
                    val to = minOf(
                        itemsNow.size,
                        from + if (isTv) columns * 2 else 36,
                    )
                    if (from < to) {
                        // 预取与卡片同图同档：横版位
                        // backdrop 优先 720，旧版 TV 预取
                        // 竖封面 320、卡片却用横图 1080，
                        // 预取全白做、卡片现下现解
                        CoverLoader.prefetch(
                            itemsNow.subList(from, to).map {
                                // 10130 TV 子网格竖卡预取竖封面
                                if (isTv) {
                                    it.coverUrl
                                } else {
                                    it.backdropUrl.ifBlank { it.coverUrl }
                                }
                            },
                            maxPixelSize = if (isTv) 384 else 720,
                        )
                    }
                }
                if (nearEnd(lastVisible)) {
                    onLoadMore()
                }
            }
        }
        if (showRankings) {
            RankingsContent()
        } else when {
            !hasModule && items.isEmpty() && !loading &&
                !wholeScroll -> EmptyState(
                "还没有可用的站源模块",
                "去资源页", onOpenResources,
                // 空态动作钮带首页初始守卫落焦，
                // 遥控进首页即可确认去资源页
                actionModifier = Modifier
                    .tvInitialFocusOnce(homeInitialFocusGuard),
                // 379 TV 资源页无「从 URL 安装/内置示例模块」
                // 入口，文案按 isTv 分开不指向不存在入口
                description = if (isTv) {
                    "去「资源」页安装一个模块。"
                } else {
                    "去「资源」页从 URL 安装一个模块，或先装内置示例模块验证链路。"
                },
            )
            loading && items.isEmpty() && !wholeScroll ->
                HomeSkeletonGrid(columns, 8.dp)
            items.isEmpty() && !wholeScroll -> EmptyState(
                "这个分类暂时没有内容",
                // 点刷新重开初始守卫：加载完首卡（或
                // 仍空态钮）接回焦点，不丢在骨架卸载处；
                // 点分类胶囊切到空分类时守卫已消费，
                // 空态钮挂载不抢胶囊
                "刷新", {
                    homeInitialFocusGuard.consumed = false
                    onRefresh()
                },
                description = "换个分类看看。",
                actionModifier = Modifier
                    .tvInitialFocusOnce(homeInitialFocusGuard),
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
                    val onLoadFeedDanmakuState =
                        rememberUpdatedState(onLoadFeedDanmaku)
                    val stableOnLoadFeedDanmaku = remember {
                        { drama: UiDrama,
                          cb: (List<DanmakuItem>) -> Unit ->
                            onLoadFeedDanmakuState.value(drama, cb)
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
                            Box(Modifier.fillMaxSize()) {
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
                                shortVideoMode = shortVideoMode,
                                longPressSpeed = longPressSpeed,
                                longPressBoostEnabled =
                                    longPressBoostEnabled,
                                backgroundPlay = backgroundPlay,
                                defaultSpeed = defaultSpeed,
                                skipIntroSec = skipIntroSec,
                                danmakuEnabled = danmakuEnabled,
                                danmakuPrefs = danmakuPrefs,
                                onLoadFeedDanmaku =
                                    stableOnLoadFeedDanmaku,
                            )
                            if (shortVideoMode) {
                                // 357 短视频新规：删红心/收藏/分享，
                                // 只留头像+关注+评论，与短剧严格区分
                                val followingNow = shortOverrides[drama.id]
                                    ?: drama.followingAuthor
                                ShortVideoOverlay(
                                    drama = drama,
                                    following = followingNow,
                                    commentCount = maxOf(
                                        drama.commentCount,
                                        commentTotals[drama.id] ?: 0L,
                                    ),
                                    // 359 导航消失（评论/个人页打开）
                                    // 时文案/评论/头像随之下沉
                                    navHidden = commentDrama != null ||
                                        profileDrama != null,
                                    onComment = { commentDrama = drama },
                                    onProfile = { profileDrama = drama },
                                    onFollowAuthor = {
                                        val next = !followingNow
                                        shortOverrides = shortOverrides +
                                            (drama.id to next)
                                        onShortVideoAction(
                                            drama, "followAuthor",
                                            "{\"follow\":" + next + "}",
                                        ) {}
                                    },
                                )
                            }
                            }
                        }
                        } // CompositionLocalProvider（285 touchSlop）
                    }
                }
            }
            // 459 主人参考图：手机首页两列横版大卡（原三列
            // 竖版小卡太小）；TV/平板保留原固定列数与竖卡
            else -> {
                // 519 子网格条目：豆瓣匹配序/子分类筛选
                // 已在上方算好（distinctItems 去重口径不变）
                val gridItems = gridItemsOrdered
                // 手机网格密度：紧凑 3 列竖卡 / 标准 2 列横卡 /
                // 大卡 1 列横卡（设置 gridDensity 真生效）
                val phoneGridDensity = LocalGridDensity.current
                LazyVerticalGrid(
                if (isTv) {
                    // 10130 TV 子网格竖版海报（老板定，
                    // 横卡裁切标题压图被否）：gridColumns
                    // 960dp 标准 6 列，密度档偏移照常
                    GridCells.Fixed(columns)
                } else if (LocalIsPad.current) {
                    GridCells.Fixed(columns)
                } else {
                    GridCells.Fixed(
                        when (phoneGridDensity) {
                            "compact" -> 3
                            "large" -> 1
                            else -> 2
                        },
                    )
                },
                Modifier.fillMaxSize(),
                state = homeGridState,
                contentPadding = PaddingValues(
                    start = if (isTv) 4.dp else 16.dp,
                    end = if (isTv) 4.dp else 16.dp,
                    top = if (isTv) 2.dp else 8.dp,
                    bottom = if (isTv) 16.dp else 96.dp,
                ),
                horizontalArrangement = Arrangement.spacedBy(
                    if (isTv) 6.dp else 12.dp,
                ),
                verticalArrangement = Arrangement.spacedBy(
                    if (isTv) 12.dp else 18.dp,
                ),
            ) {
                if (wholeScroll) {
                    // 519/10129 整体滚动顺序：页头源胶囊→
                    // 大图→历史观看→全部分类拼图→分类条
                    // （吸顶）→子网格标题→子网格。下滑
                    // 大图/历史/拼图滚走，分类条悬浮吸顶。
                    item(
                        span = { GridItemSpan(maxLineSpan) },
                        key = "home-header",
                    ) {
                        if (isTv) TvHomeHeader() else HomeHeader()
                    }
                    if (showHero) {
                        item(
                            span = { GridItemSpan(maxLineSpan) },
                            key = "home-hero",
                        ) {
                            Box(
                                Modifier.onFocusChanged {
                                    if (isTv && it.hasFocus) {
                                        tvGridCardFocused = false
                                    }
                                },
                            ) {
                            HeroCarousel(
                                heroItems, sourceName,
                                doubanScores = doubanScores,
                                initialFocusModifier =
                                    if (isTv &&
                                        restoreFocusId.isEmpty()
                                    ) {
                                        Modifier.tvInitialFocusOnce(
                                            homeInitialFocusGuard,
                                        )
                                    } else {
                                        Modifier
                                    },
                                onCurrentChange = {
                                    currentHero = it
                                },
                            ) { d, _ -> openFromHome(d) }
                            }
                        }
                    }
                    if (showHistory) {
                        item(
                            span = { GridItemSpan(maxLineSpan) },
                            key = "home-history",
                        ) {
                            ContinueRow(initialFocus = !showHero)
                        }
                    }
                    if (showCategorySection) {
                        item(
                            span = { GridItemSpan(maxLineSpan) },
                            key = "home-categories",
                        ) { CategoryMosaicSection() }
                    }
                    // 10131 分类固定在历史与下方网格中间
                    // （TV+手机同位），TV 焦点能上选
                    if (showStickyBar) {
                        item(
                            span = { GridItemSpan(maxLineSpan) },
                            key = "home-sticky",
                        ) {
                            // 吸顶悬浮条出现时网格内一份
                            // 不可聚焦，防 TV 双焦点位
                            StickyCategoryBar(
                                state = categoryListState,
                                focusable = !stickyPinned,
                            )
                        }
                    }
                    if (warning.isNotBlank() &&
                        !(isTv &&
                            warning.startsWith("加载更多失败"))
                    ) {
                        item(
                            span = { GridItemSpan(maxLineSpan) },
                            key = "home-warning",
                        ) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .glassSurface(
                                        RoundedCornerShape(16.dp),
                                        elevation = 2.dp,
                                        dense = true,
                                    )
                                    .background(
                                        MaterialTheme.colorScheme
                                            .error
                                            .copy(alpha = 0.14f),
                                        RoundedCornerShape(16.dp),
                                    )
                                    .padding(12.dp),
                                verticalAlignment =
                                    Alignment.CenterVertically,
                            ) {
                                Text(
                                    warning, fontSize = 13.sp,
                                    color = MaterialTheme
                                        .colorScheme.error,
                                    modifier = Modifier.weight(1f),
                                )
                                TextButton(
                                    onClick = onRefresh,
                                    modifier = Modifier
                                        .tvFocusHighlight(
                                            RoundedCornerShape(50),
                                        ),
                                ) { Text("重试") }
                            }
                        }
                    }
                    // 10131 TV 分类上移后只显分类+网格，不再加标题行
                    if (!isTv && gridItems.isNotEmpty()) {
                        item(
                            span = { GridItemSpan(maxLineSpan) },
                            key = "home-subgrid-title",
                        ) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .padding(start = if (isTv) 8.dp else 0.dp, top = 6.dp),
                                verticalAlignment =
                                    Alignment.CenterVertically,
                            ) {
                                Text(
                                    selectedCategoryName
                                        .ifBlank { "推荐" },
                                    fontSize = if (isTv) {
                                        22.sp
                                    } else {
                                        20.sp
                                    },
                                    fontWeight = FontWeight.Bold,
                                    color = MaterialTheme
                                        .colorScheme.onSurface,
                                    modifier = Modifier.weight(1f),
                                )
                                Text(
                                    "共 ${gridItems.size} 部" +
                                        if (hasMore) "+" else "",
                                    fontSize = 13.sp,
                                    color = MaterialTheme
                                        .colorScheme
                                        .onSurfaceVariant,
                                )
                            }
                        }
                    }
                    if (items.isEmpty() ||
                        (gridItems.isEmpty() &&
                            subFilter == "finished")
                    ) {
                        item(
                            span = { GridItemSpan(maxLineSpan) },
                            key = "home-empty",
                        ) {
                            Column(
                                Modifier.fillMaxWidth()
                                    .padding(vertical = 48.dp),
                                horizontalAlignment =
                                    Alignment.CenterHorizontally,
                            ) {
                                when {
                                    loading -> {
                                        CircularProgressIndicator()
                                        Spacer(
                                            Modifier.height(12.dp),
                                        )
                                        Text(
                                            "正在加载…",
                                            fontSize = 15.sp,
                                            color = MaterialTheme
                                                .colorScheme
                                                .onSurfaceVariant,
                                        )
                                    }
                                    !hasModule -> {
                                        Text(
                                            "还没有可用的站源模块",
                                            fontSize = 16.sp,
                                            fontWeight =
                                                FontWeight.Bold,
                                            color = MaterialTheme
                                                .colorScheme
                                                .onSurface,
                                        )
                                        Spacer(
                                            Modifier.height(8.dp),
                                        )
                                        Text(
                                            "去「资源」页安装一个模块。",
                                            fontSize = 14.sp,
                                            color = MaterialTheme
                                                .colorScheme
                                                .onSurfaceVariant,
                                        )
                                        Spacer(
                                            Modifier.height(16.dp),
                                        )
                                        Box(
                                            Modifier
                                                .tvInitialFocusOnce(
                                                    homeInitialFocusGuard,
                                                )
                                                .tvFocusHighlight(
                                                    RoundedCornerShape(50),
                                                )
                                                .glassSurface(
                                                    RoundedCornerShape(50),
                                                    elevation = 2.dp,
                                                    dense = true,
                                                )
                                                .clickable {
                                                    onOpenResources()
                                                }
                                                .padding(
                                                    horizontal = 20.dp,
                                                    vertical = 12.dp,
                                                ),
                                        ) {
                                            Text(
                                                "去资源页",
                                                fontSize = 15.sp,
                                            )
                                        }
                                    }
                                    subFilter == "finished" &&
                                        items.isNotEmpty() -> Text(
                                        "已加载里暂无完结，" +
                                            "加载更多再看看",
                                        fontSize = 15.sp,
                                        color = MaterialTheme
                                            .colorScheme
                                            .onSurfaceVariant,
                                    )
                                    else -> {
                                        Text(
                                            "这个分类暂时没有内容",
                                            fontSize = 16.sp,
                                            fontWeight =
                                                FontWeight.Bold,
                                            color = MaterialTheme
                                                .colorScheme
                                                .onSurface,
                                        )
                                        Spacer(
                                            Modifier.height(16.dp),
                                        )
                                        Box(
                                            Modifier
                                                .tvFocusHighlight(
                                                    RoundedCornerShape(50),
                                                )
                                                .glassSurface(
                                                    RoundedCornerShape(50),
                                                    elevation = 2.dp,
                                                    dense = true,
                                                )
                                                .clickable {
                                                    onRefresh()
                                                }
                                                .padding(
                                                    horizontal = 20.dp,
                                                    vertical = 12.dp,
                                                ),
                                        ) {
                                            Text(
                                                "刷新",
                                                fontSize = 15.sp,
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                itemsIndexed(
                    // 498 刷新后同 id 重复条目去重，网格显示齐全不丢格/不崩
                    gridItems, key = { _, it -> it.id },
                    contentType = { _, _ -> "drama" },
                ) { index, drama ->
                    DramaCard(
                        drama, blurCover = blurCovers,
                        wide = !isTv && !LocalIsPad.current &&
                            phoneGridDensity != "compact",
                        // 10130 TV 子网格竖版海报标题卡下
                        tvLandscape = false,
                        // 集数口径：完结「已完结 · 全N集」、
                        // 未完结源 remark/更新至N集，与评分
                        // 年份同行；旧版恒「更新至」且新集
                        // 徽标按年份猜，完结剧也挂新集
                        tvOverlaySub = if (isTv) "" else listOf(
                            com.lvguo.video.data.DetailText
                                .episodeBadge(
                                    drama.finished, drama.remark,
                                    drama.totalEpisodes,
                                ),
                            drama.score.takeIf { it.isNotBlank() }
                                ?.let { "★ $it" } ?: "",
                            drama.year,
                        ).filter { it.isNotBlank() }
                            .joinToString(" · "),
                        tvNewBadge = isTv && !drama.finished &&
                            drama.remark.contains("新"),
                        doubanScore = doubanScores[drama.id] ?: "",
                        modifier = Modifier.onFocusChanged {
                            if (isTv && it.hasFocus) {
                                tvGridCardFocused = true
                            }
                        }.then(when {
                            drama.id == restoreFocusId ->
                                Modifier.tvInitialFocusOnce(
                                    restoreFocusGuard,
                                )
                            // 初始焦点优先 hero/历史行，
                            // 都没有才落网格首卡；一次性
                            // 守卫防切分类重挂载抢胶囊，
                            // 恢复原卡时不抢
                            isTv && index == 0 && !showHero &&
                                continueItems.isEmpty() &&
                                restoreFocusId.isEmpty() ->
                                Modifier.tvInitialFocusOnce(
                                    homeInitialFocusGuard,
                                )
                            else -> Modifier
                        }),
                    ) { openCard(drama, index) }
                }
                if (hasMore) item(span = { GridItemSpan(maxLineSpan) }) {
                    Box(Modifier.fillMaxWidth(), Alignment.Center) {
                        if (loading && !isTv) {
                            if (!pullSpinnerVisible) {
                                CircularProgressIndicator()
                            }
                        }
                        // TV 按钮常驻：转圈替换按钮会卸载
                        // 焦点节点丢焦，改内嵌转圈+点击
                        // 无-op（不用 clickable
                        // enabled=false，那同样摘焦点），
                        // 加载全程焦点不丢；手机保持原样
                        else Box(Modifier.fillMaxWidth()
                            .heightIn(min = 44.dp)
                            .tvFocusHighlight(RoundedCornerShape(50))
                            .clip(RoundedCornerShape(50))
                            .background(
                                MaterialTheme.colorScheme.primary
                                    .copy(alpha = 0.06f),
                                RoundedCornerShape(50),
                            )
                            .clickable {
                                if (!loading) onLoadMore()
                            },
                            contentAlignment = Alignment.Center) {
                            // 340 失败后按钮变重试入口（自动
                            // 触发已停，手动点这里再拉）
                            if (loading && !pullSpinnerVisible) {
                                Row(
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                    horizontalArrangement =
                                        Arrangement.spacedBy(8.dp),
                                ) {
                                    CircularProgressIndicator(
                                        Modifier.size(18.dp),
                                        strokeWidth = 2.dp,
                                    )
                                    Text(
                                        "加载更多", fontSize = 15.sp,
                                    )
                                }
                            } else {
                                Text(
                                    if (warning.startsWith(
                                            "加载更多失败",
                                        )
                                    ) {
                                        "重试加载更多"
                                    } else {
                                        "加载更多"
                                    },
                                    fontSize = 15.sp,
                                )
                            }
                        }
                    }
                }
            }
                }
        }
        // TV 加载更多失败底部小条：不压类别行，可聚焦重试
        if (isTv && warning.startsWith("加载更多失败")) {
            Row(
                Modifier.align(Alignment.BottomCenter)
                    .padding(bottom = 20.dp)
                    .glassSurface(
                        RoundedCornerShape(50),
                        elevation = 4.dp, dense = true,
                    )
                    .padding(start = 20.dp, end = 8.dp,
                        top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "加载更多失败，网络或源超时",
                    fontSize = 14.sp,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Spacer(Modifier.width(12.dp))
                TextButton(
                    onClick = onLoadMore,
                    modifier = Modifier
                        .tvFocusHighlight(RoundedCornerShape(50)),
                ) { Text("重试") }
            }
        }
        // 354 下拉刷新指示悬浮内容区顶部（不占布局、不挡触摸）
        PullRefreshIndicator()
        // 519/10129 分类条真吸顶：网格内分类条滚出
        // 顶部后，同一条液态玻璃透明条悬浮钉在最上面
        // （子分类跟随），大图/历史/拼图已滚走消失，
        // 下面只看子网格。foundation 1.7.2 网格无
        // stickyHeader API，悬浮条即吸顶实现。
        if (stickyPinned) {
            Box(
                Modifier.align(Alignment.TopCenter)
                    .fillMaxWidth()
                    .padding(
                        start = if (isTv) 4.dp else 16.dp,
                        end = if (isTv) 4.dp else 16.dp,
                        top = if (isTv) 2.dp else 6.dp,
                    ),
            ) {
                StickyCategoryBar(
                    state = overlayCategoryListState,
                    focusable = true,
                )
            }
        }
        } // 354 手势容器 Box
    }
    commentDrama?.let { drama ->
        ShortCommentSheet(
            drama = drama,
            onDismiss = { commentDrama = null },
            onAction = onShortVideoAction,
            // 359 评论头像/昵称点进他人主页（评论区留在下层，
            // 关个人页回评论区；功能源 authorProfile 提供）
            onProfile = { profileDrama = it },
            onCommentTotal = { d, total ->
                if (total > (commentTotals[d.id] ?: 0L)) {
                    commentTotals = commentTotals + (d.id to total)
                }
            },
        )
    }
    profileDrama?.let { drama ->
        ShortProfileSheet(
            drama = drama,
            onDismiss = { profileDrama = null },
            onAction = onShortVideoAction,
            onOpenDrama = {
                profileDrama = null
                onOpenDrama(it)
            },
        )
    }
    // 498 回顶部对齐 iOS：滚动>600 显示、56 正圆与搜索同尺寸
    // 同列（右 16）紧贴其上方（底栏 56+底距 8+间距 12=76），
    // fade 0.22 + scale 0.8 显隐，点按 easeInOut 0.35 真滚回顶部
    val showBackTop = !isTv && !searching && mode == HomeMode.GRID &&
        (homeGridState.firstVisibleItemIndex > 0 &&
            homeGridState.firstVisibleItemScrollOffset > 600 ||
            homeGridState.firstVisibleItemIndex > 2)
    androidx.compose.animation.AnimatedVisibility(
        visible = showBackTop,
        modifier = Modifier.align(Alignment.BottomEnd)
            .padding(end = 16.dp, bottom = 76.dp),
        enter = androidx.compose.animation.fadeIn(
            tween(220, easing = LvMotion.standard),
        ) + androidx.compose.animation.scaleIn(
            tween(220, easing = LvMotion.standard),
            initialScale = 0.8f,
        ),
        exit = androidx.compose.animation.fadeOut(
            tween(220, easing = LvMotion.standard),
        ) + androidx.compose.animation.scaleOut(
            tween(220, easing = LvMotion.standard),
            targetScale = 0.8f,
        ),
    ) {
        Box(
            Modifier.size(56.dp)
                .shadow(12.dp, CircleShape, clip = false)
                .glassSurface(CircleShape, elevation = 4.dp, dense = true, specular = true)
                .semantics {
                    role = Role.Button
                    contentDescription = "回顶部"
                }
                .clickable {
                    gestureScope.launch {
                        homeGridState.animateScrollToItem(0)
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            LvIconView(
                LvIcon.ARROW_UP, size = 20.dp,
                tint = MaterialTheme.colorScheme.onSurface,
            )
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
 * 推荐流一页（学习 iOS 全套）：当前页自动播放第 1 集一遍，
 * 播完不循环不切下一条、自动进播放页续播同一集；下一页影子
 * 预备（prepare 但暂停静音，滑到即播）。播放器经 FeedShadowRegistry
 * 影子池借还（1.7）：滑走停回池中保留缓冲/进度，滑回直接复用；
 * 播放出错的播放器剔除释放、绝不回池。暂停仲裁（对齐 iOS gate）：
 * 只有 当前页 && feedActive（首页 tab 可见且无子页覆盖）&&
 * 非用户暂停 &&（前台 || 后台播放开）才出声播放——切 tab/进
 * 详情/进播放页立即暂停静音防双声；退后台/息屏与切 tab 区分：
 * 后台播放开时当前条继续播（Exo 挂 MediaSession 通知栏播控，
 * mpv 无 session 只续声，见下），手动暂停过的不自动续。
 * 点画面暂停/继续（短视频同），进播放页只走底部信息胶囊；
 * 长按 0.45s 倍速松手恢复；取流/播放失败显示封面 + 重试。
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
    /** 357 短视频模式：去掉最下面第几集块，不串短剧元素。 */
    shortVideoMode: Boolean = false,
    /** TV 短视频全屏：竖视频 pillarbox 居中 + 模糊衬底，
     *  FIT 不裁切不拉伸（手机竖滑流仍 ZOOM 填满不变）。 */
    tvPillarbox: Boolean = false,
    /** TV 确认键播停信号：计数变化即翻转暂停态。 */
    pauseToggleTick: Int = 0,
    /** 长按倍速档（设置 boostSpeed，默认 2x）。 */
    longPressSpeed: Float = 2f,
    longPressBoostEnabled: Boolean = true,
    /** 后台播放（设置 backgroundPlay，默认开；TV 不走）。 */
    backgroundPlay: Boolean = true,
    /** 默认倍速（设置 defaultSpeed）：流内原速，非长按档。 */
    defaultSpeed: Float = 1f,
    /** 跳过片头秒数（设置 skipIntroSec，短视频不套）。 */
    skipIntroSec: Int = 0,
    /** 流内弹幕开关/偏好（设置 danmakuEnabled/danmakuPrefs）。 */
    danmakuEnabled: Boolean = true,
    danmakuPrefs: DanmakuPrefs = DanmakuPrefs(),
    /** 拉本条第 1 集弹幕；关弹幕/非当前页绝不调用。 */
    onLoadFeedDanmaku: (UiDrama, (List<DanmakuItem>) -> Unit) -> Unit =
        { _, callback -> callback(emptyList()) },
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
    LaunchedEffect(pauseToggleTick) {
        if (pauseToggleTick > 0) userPaused = !userPaused
    }
    var lifecycleResumed by remember { mutableStateOf(true) }
    // 播完门闩：同集只自动进播放页一次（双核 ended 回调/
    // 回前台复查/重组都不重触发）；滑走变非当前页才复位，
    // 从播放页返回本条不重复跳页。长按倍速态与恢复闪
    // play 图标同理按条记、滑走复位
    var endedLatch by remember(drama.id) { mutableStateOf(false) }
    var boostActive by remember(drama.id) { mutableStateOf(false) }
    var playFlashTick by remember(drama.id) { mutableIntStateOf(0) }
    var showPlayFlash by remember(drama.id) { mutableStateOf(false) }
    LaunchedEffect(playFlashTick) {
        if (playFlashTick > 0) {
            showPlayFlash = true
            delay(450)
            showPlayFlash = false
        }
    }
    LaunchedEffect(isCurrent) {
        if (!isCurrent) {
            endedLatch = false
            boostActive = false
            showPlayFlash = false
        }
    }
    // 回调/监听器读最新值不抓旧快照（ended/通知栏播控/
    // 弹幕回调都晚于组合发生）
    val isCurrentState = rememberUpdatedState(isCurrent)
    val feedActiveState = rememberUpdatedState(feedActive)
    val lifecycleResumedState = rememberUpdatedState(lifecycleResumed)
    val onPlayFeedState = rememberUpdatedState(onPlayFeed)
    val dramaIdState = rememberUpdatedState(drama.id)
    // 流内弹幕：只当前页拉（下一页预载不拉，省流防串），
    // 关弹幕清空且绝不调用加载器（数据层 loadDanmaku
    // 再守一道 settings.danmakuEnabled）；切集/开关/
    // 屏蔽词/合并档变化重拉，旧回调按 dramaId 丢弃
    var danmakuItems by remember(drama.id) {
        mutableStateOf<List<DanmakuItem>>(emptyList())
    }
    LaunchedEffect(
        drama.id, isCurrent, danmakuEnabled,
        danmakuPrefs.words, danmakuPrefs.merge,
    ) {
        if (!danmakuEnabled) {
            danmakuItems = emptyList()
            return@LaunchedEffect
        }
        if (!isCurrent) return@LaunchedEffect
        val loadId = drama.id
        onLoadFeedDanmaku(drama) { items ->
            if (dramaIdState.value == loadId &&
                isCurrentState.value
            ) {
                danmakuItems = items
            }
        }
    }
    // 播完自动进播放页续播同一集（双核共用）：门闩防
    // ended 回调/复查重复触发；进度带到播放页（留
    // 0.5s 尾巴在播放页播完本集，不直接顶到片尾被
    // 播放页判播完跳集）；后台播完不自动跳页（后台
    // 拉起播放页会双声/抢前台），停在片尾+手动暂停
    // 态，回前台点胶囊进页或点画面重播本集
    fun onFeedEnded(posMs: Long, durMs: Long) {
        if (endedLatch || !isCurrentState.value ||
            !feedActiveState.value
        ) {
            return
        }
        endedLatch = true
        boostActive = false
        if (posMs > 0) onProgress(posMs, durMs)
        if (!lifecycleResumedState.value) {
            userPaused = true
            com.lvguo.video.data.DiaryStore.add(
                "推荐流后台播完：《${drama.title}》停片尾不自动跳页",
            )
            return
        }
        val resumePos = if (durMs > 1_000) {
            durMs - 500
        } else {
            posMs.coerceAtLeast(0L)
        }
        com.lvguo.video.data.DiaryStore.add(
            "推荐流播完进播放页续播：《${drama.title}》" +
                "进度 ${resumePos}ms",
        )
        onPlayFeedState.value(drama, resumePos)
    }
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
    // 后台与切 tab 区分：feedActive=false（切 tab/进
    // 详情/进播放页/小窗）恒暂停防双声；退后台/息屏
    // 只看后台播放设置，开则当前条继续播、关则暂停。
    // 手动暂停（userPaused，含通知栏暂停回写）恒不续
    val backgroundPlayEffective = backgroundPlay && !tvPillarbox
    val shouldPlay = isCurrent && feedActive && !userPaused &&
        (lifecycleResumed || backgroundPlayEffective)
    // 263 播放时不息屏：首页当前条前台在播即常亮，
    // 滑走/暂停/退后台释放（后台续播不攥常亮）
    val keepScreenOn = shouldPlay && lifecycleResumed
    val feedActivity = (context as? android.app.Activity)
    DisposableEffect(keepScreenOn) {
        if (keepScreenOn) {
            feedActivity?.window?.addFlags(
                android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
            )
        }
        onDispose {
            if (keepScreenOn) {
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
                title = drama.title,
                coverUrl = drama.coverUrl,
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
                    // 368 日记#340：带上 errorCodeName，
                    // error.message 不含 parsing_container，
                    // advanceOrFail 的同主机跳过判定此前
                    // 永远命中不了，容器类错误逐条烧同形态线
                    val msg = error.errorCodeName + " " +
                        (error.message ?: "系统内核错误")
                    if (isCurrent) {
                        advanceOrFail(msg)
                    } else {
                        preloadError = msg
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
                override fun onPlaybackStateChanged(state: Int) {
                    // 只播当前集一遍（repeatMode 已关）：播完
                    // 进播放页续播同一集，不循环不切下一条；
                    // 预载页/非当前页 ended 不触发（门闩内守）
                    if (state == Player.STATE_ENDED) {
                        onFeedEnded(
                            player.currentPosition.coerceAtLeast(0),
                            player.duration.takeIf { it > 0 } ?: 0L,
                        )
                    }
                }
                override fun onPlayWhenReadyChanged(
                    playWhenReady: Boolean,
                    reason: Int,
                ) {
                    // 通知栏/锁屏播控（REMOTE）回写手动暂停
                    // 态：通知栏暂停后回前台不自动续、暂停
                    // 图标如实显；通知栏继续则解除手动暂停。
                    // 本页仲裁自己的 playWhenReady 写入是
                    // USER_REQUEST，不回写免自激振荡
                    if (reason ==
                        Player.PLAY_WHEN_READY_CHANGE_REASON_REMOTE &&
                        isCurrentState.value
                    ) {
                        userPaused = !playWhenReady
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
            // 跳过片头（同 iOS effectiveRequest）：进度在
            // 片头内直接 seek 到片头后，预载页同样先跳好
            // 滑到即播正片；短视频不套。只在借出时判一次，
            // 用户拖回片头内不反复跳
            if (!shortVideoMode && skipIntroSec > 0 &&
                player.currentPosition < skipIntroSec * 1_000L
            ) {
                player.seekTo(skipIntroSec * 1_000L)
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
        LaunchedEffect(
            player, isCurrent, variant.url, shouldPlay,
            lifecycleResumed,
        ) {
            // 后台续播无 surface 首帧判据不成立，不判超时
            // 换源；回前台按 lifecycleResumed 重计一轮
            if (!isCurrent || !shouldPlay ||
                !lifecycleResumed
            ) {
                return@LaunchedEffect
            }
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
        // 本地修复（未发版）：首页保活不销毁，切历史 tab
        // 不走 onDispose，旧版进度只在 dispose 记，首页
        // 播了历史不显示。现暂停/切 tab/滑走即记，播放中
        // 每 5 秒记一轮（recordProgress 内 600ms 防抖发布）。
        LaunchedEffect(player, shouldPlay) {
            // 解静音唯一出口：预热静音不污染当前条、
            // 切集/切 tab/进详情复位静音暂停都在这里
            FeedShadowRegistry.setActivated(player, shouldPlay)
            if (!shouldPlay) {
                val pos = player.currentPosition.coerceAtLeast(0)
                if (isCurrent && pos > 0) {
                    onProgress(
                        pos,
                        player.duration.takeIf { it > 0 } ?: 0L,
                    )
                }
            } else {
                while (true) {
                    delay(5_000)
                    val pos = player.currentPosition
                        .coerceAtLeast(0)
                    if (pos > 0) {
                        onProgress(
                            pos,
                            player.duration
                                .takeIf { it > 0 } ?: 0L,
                        )
                    }
                }
            }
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

    // 后台播放媒体控制（Exo 当前条）：挂 PlaybackService
    // MediaSession + 绑 controller 拉起前台服务，退后台/
    // 息屏通知栏/锁屏可播控、回前台同一播放器接续不
    // 重播不双声。切集/切 tab/进详情/进播放页（feedActive
    // 或 isCurrent 变 false）即摘下指回持有播放器。
    // 不在此请求通知权限（首页一开就弹权限太突兀；播放页
    // 已有请求，未授权时通知可能不显但续播不受影响）。
    // mpv 条目不挂 session（引擎归本页、无 MediaSession
    // 适配）：后台靠不暂停续声，无通知栏播控，已知边界
    DisposableEffect(
        player, isCurrent, feedActive, backgroundPlayEffective,
    ) {
        if (player != null && isCurrent && feedActive &&
            backgroundPlayEffective
        ) {
            PlaybackHolder.attachFeedPlayer(player)
            val future = MediaController.Builder(
                context,
                SessionToken(
                    context,
                    android.content.ComponentName(
                        context, PlaybackService::class.java,
                    ),
                ),
            ).buildAsync()
            onDispose {
                PlaybackHolder.detachFeedPlayer(player)
                MediaController.releaseFuture(future)
            }
        } else {
            onDispose { }
        }
    }
    // ended 复查：ended 时 feedActive 恰为 false（进详情
    // 瞬间播完）回调被门闩守掉、回首页 STATE_ENDED 不
    // 再发，靠这里补触发；门闩保证只跳一次
    LaunchedEffect(player, isCurrent, feedActive) {
        if (player != null && isCurrent && feedActive &&
            player.playbackState == Player.STATE_ENDED
        ) {
            onFeedEnded(
                player.currentPosition.coerceAtLeast(0),
                player.duration.takeIf { it > 0 } ?: 0L,
            )
        }
    }

    // 生命周期：ON_STOP=退后台/息屏（后台播放开则仲裁
    // 保持 shouldPlay 继续播，关则暂停）；ON_START 回
    // 前台按仲裁接续同一播放器不重播。双核共用恒注册
    // （旧版只在系统内核分支里，mpv 页会漏）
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
    val mpvEngine = if ((isCurrent || isNext) &&
        mpvVariant != null && playError.isEmpty()
    ) {
        remember(drama.id, mpvVariant.url, variantIndex, retryTick) {
            // onEnded 要读引擎实时进度，listener 先于引擎
            // 本体建好，经引用回填（池复用换 listener 同步换）
            var engineRef: MpvEngine? = null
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
                        // 只播一遍（loop 已关）：播完进播放页
                        // 续播同一集，门闩在 onFeedEnded 内
                        onFeedEnded(
                            engineRef?.positionMs()
                                ?: positionMs.longValue,
                            engineRef?.durationMs() ?: 0L,
                        )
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
                engineRef = engine
                engine.load(
                    url = mpvVariant.url,
                    headers = sanitizeHeaders(mpvVariant.headers),
                    keyHex = mpvKeyHex(mpvVariant) ?: "",
                    // 跳过片头同系统内核口径（短视频不套）
                    startMs = if (!shortVideoMode &&
                        skipIntroSec > 0
                    ) {
                        maxOf(
                            positionMs.longValue,
                            skipIntroSec * 1_000L,
                        )
                    } else {
                        positionMs.longValue
                    },
                    // 不循环第 1 集：播完 onEnded 进播放页
                    loop = false,
                    autoplay = isCurrent,
                    muted = !isCurrent,
                    preload = !isCurrent,
                    tlsInsecure = mpvVariant.tlsInsecure,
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
                // 倍速复位再停放回池，长按 2x 不带进下一条
                mpvEngine.setSpeed(1f)
                mpvEngine.release()
            }
        }
        // 暂停仲裁单一出口（同系统内核口径；本地修复
        // 未发版：暂停即记+播放中 5 秒一记，防首页保活
        // 切 tab 不 dispose 导致历史不显示）
        // 后台标记同步引擎（同播放页）：后台挂起载入
        // 不误判失败、回前台 attach 续播
        LaunchedEffect(mpvEngine, lifecycleResumed) {
            mpvEngine.appForeground = lifecycleResumed
        }
        LaunchedEffect(mpvEngine, shouldPlay) {
            // mpv 解静音唯一出口（预载 muted 不污染当前条）
            mpvEngine.setMuted(!shouldPlay)
            if (shouldPlay) {
                mpvEngine.play()
                while (true) {
                    delay(5_000)
                    val pos = mpvEngine.positionMs()
                    if (pos > 0) {
                        onProgress(pos, mpvEngine.durationMs())
                    }
                }
            } else {
                mpvEngine.pause()
                val pos = mpvEngine.positionMs()
                if (isCurrent && pos > 0) {
                    onProgress(pos, mpvEngine.durationMs())
                }
            }
        }
        // 首帧看门狗 6 秒：日记正常首帧<1s，12s干等太卡；
        // 后台续播无 surface 不判超时，回前台重计
        LaunchedEffect(mpvEngine, shouldPlay, lifecycleResumed) {
            if (!shouldPlay || !lifecycleResumed) {
                return@LaunchedEffect
            }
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
                // 真实视频帧信号才撤海报；纯音频 vo 为空
                // 不误撤（261 有声无画口径保留）。
                // 379 收紧：位置推进/video-params alone 不认
                // 首帧（纯音频位置照样推进，认假首帧撤海报
                // 露黑屏）；须 vo 出画或 hwdec 实际启用+尺寸
                // （hasRealVideoFrame，引擎 checkFirstFrame
                // 同口径）
                if (!firstFrameSeen &&
                    mpvEngine.bufferedMs() > 0 &&
                    mpvEngine.checkFirstFrame(
                        if (isNext) "285预载轮询" else "285当前轮询",
                    )
                ) {
                    firstFrameSeen = true
                } else if (!firstFrameSeen && isCurrent &&
                    mpvEngine.hasRealVideoFrame() &&
                    (mpvEngine.isPlaying ||
                        positionMs.longValue > 0)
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

    // 学习 iOS 全套手势分工：点画面只暂停/继续（短剧
    // 与短视频同口径），进播放页只走底部信息胶囊
    // （handleCapsuleTap 带实时进度，取流未就绪也直进
    // 不吞点按）；长按 0.45s 倍速松手恢复原速（流内
    // 原速=默认倍速，倍速档走设置 longPressSpeed）。失败
    // 态点按/点胶囊都先重试。
    // 363 失败重试完整动作（与重试按钮共用）：只调
    // onRetry 清不掉 playError，新变体回来也建不了
    // 播放器（showPlayer 要求 playError 空），点多少
    // 次都死循环；必须 evict 影子池+清错误+归零变体
    fun retryFromError() {
        variant?.let {
            FeedShadowRegistry.evict(drama.id, it.url)
        }
        playError = ""
        variantIndex = 0
        retryTick++
        onRetry()
    }

    fun currentPosMs(): Long = when {
        player != null -> player.currentPosition
        mpvEngine != null -> mpvEngine.positionMs()
        else -> positionMs.longValue
    }.coerceAtLeast(0L)

    // 点画面暂停/继续：不进播放页；播完停片尾时点按
    // 回头重播本集（清门闩）；恢复播放闪 play 图标
    fun handleSurfaceTap() {
        if (!isCurrent || !feedActive) return
        if (errorText.isNotEmpty()) {
            retryFromError()
            return
        }
        if (endedLatch) {
            endedLatch = false
            userPaused = false
            player?.seekTo(0L)
            mpvEngine?.seekTo(0L)
            positionMs.longValue = 0L
            playFlashTick++
            return
        }
        userPaused = !userPaused
        if (!userPaused) playFlashTick++
    }

    // 信息胶囊进播放页（唯一进页入口）：带实时进度
    // 续播同一集；失败态先重试不进页
    fun handleCapsuleTap() {
        if (!isCurrent) return
        if (errorText.isNotEmpty()) {
            retryFromError()
            return
        }
        com.lvguo.video.data.LvHaptics.tick()
        onPlayFeed(drama, currentPosMs())
    }

    // 长按倍速应用（双核）：boostActive 变化即套速，
    // 松手/滑走/播完复位回默认倍速（同 iOS 流内原速=
    // settings.speed，旧版恒 1x）；播放器换实例时按
    // 当前 boost 态重套，不把长按倍速带进下一条
    // （park/释放另有复位兜底，复位后本效应重套）
    LaunchedEffect(
        player, mpvEngine, boostActive, longPressSpeed,
        defaultSpeed,
    ) {
        val base = defaultSpeed.takeIf { it > 0f } ?: 1f
        val speed = if (boostActive) longPressSpeed else base
        player?.setPlaybackSpeed(speed)
        mpvEngine?.setSpeed(speed)
    }

    // 画面手势层：只认静止点按/长按，移动超 touchSlop
    // （pager 子树已压到 55%）即取消让给 VerticalPager
    // 上下滑切集——长按不吞滑动（263 教训），滑动也
    // 不误触暂停。长按门槛 0.45s 自写超时（系统默认
    // 400ms 不合规格）；长按触发后点按不再触发、松手
    // 只恢复原速，不误触暂停/切集
    val surfaceGesture = Modifier.pointerInput(
        drama.id, isCurrent, feedActive, player, mpvEngine,
        longPressBoostEnabled, longPressSpeed,
        errorText.isEmpty(),
    ) {
        awaitEachGesture {
            awaitFirstDown()
            // 450ms 内抬手=点按暂停/继续；移动超 touchSlop
            // 时 waitForUpOrCancellation 返回 null（滑动
            // 切集归 pager，不误触暂停）；静止满 450ms
            // 超时=长按倍速，松手只恢复原速不触发点按
            var longPressed = false
            try {
                val up = withTimeout(450L) {
                    waitForUpOrCancellation()
                }
                if (up != null) {
                    up.consume()
                    handleSurfaceTap()
                }
            } catch (e: PointerEventTimeoutCancellationException) {
                if (isCurrent && feedActive &&
                    longPressBoostEnabled &&
                    errorText.isEmpty() && !userPaused
                ) {
                    longPressed = true
                    boostActive = true
                    com.lvguo.video.data.LvHaptics.tick()
                }
                waitForUpOrCancellation()?.consume()
                if (longPressed) {
                    longPressed = false
                    boostActive = false
                }
            }
        }
    }
    Box(
        Modifier.fillMaxWidth().height(pageHeight)
            .background(Color.Black)
    ) {
        if (tvPillarbox) {
            // tvOS 式 pillarbox：封面模糊铺满 + 深色压暗作
            // 两侧衬底，竖视频 FIT 居中不拉伸不裁切
            CoverImage(
                drama.coverUrl, drama.title, Modifier.fillMaxSize(),
                blur = true, maxPixelSize = 512,
            )
            Box(
                Modifier.fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.55f)),
            )
        }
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
                    aspectMode = if (tvPillarbox || isLandscapeVideo) {
                        "fit"
                    } else {
                        "fill"
                    },
                    modifier = Modifier.fillMaxSize()
                        .then(surfaceGesture),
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
                            if (tvPillarbox || isLandscapeVideo) {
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
                        if (tvPillarbox || isLandscapeVideo) {
                            AspectRatioFrameLayout.RESIZE_MODE_FIT
                        } else {
                            AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                        },
                    )
                },
                modifier = Modifier.fillMaxSize()
                    .then(surfaceGesture),
            )
            }
            if (!firstFrameSeen && isCurrent) {
                // 首帧前海报覆盖层：挡住 surface 黑洞；点按同样
                // 暂停/继续，不吞手势。起播中叠转圈明示在加载，
                // 不是黑屏卡死
                Box(
                    Modifier.fillMaxSize().then(surfaceGesture),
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
            // 301 下一页不要封面,直接露首帧/黑底。无播放器/
            // 取流中点按同样暂停/继续（暂停图标常驻见下），
            // 进播放页走胶囊
            Box(
                Modifier.fillMaxSize().background(Color.Black)
                    .then(surfaceGesture),
            )
        }
        // 流内弹幕（短视频模式不串）：只当前页渲染，
        // 同屏上限 40 + 33ms 降频护滑动帧；不拦截触摸，
        // 暂停时位置冻结弹幕停住
        if (danmakuEnabled && !shortVideoMode && isCurrent &&
            danmakuItems.isNotEmpty()
        ) {
            DanmakuOverlay(
                items = danmakuItems,
                prefs = danmakuPrefs,
                positionMsProvider = { currentPosMs() },
                maxOnScreen = 40,
                frameIntervalMs = 33L,
            )
        }
        // 暂停键常驻：userPaused 时恒显（无播放器/首帧前
        // 也显），isCurrent&&feedActive 守门防相邻页/切
        // tab 后图标漏显；恢复播放闪 play 450ms
        if (isCurrent && feedActive && errorText.isEmpty() &&
            (userPaused || showPlayFlash)
        ) {
            // iOS flashSymbol：40 semibold、white .95、padding 20、
            // black .35 圆底（直径 80）
            Box(Modifier.align(Alignment.Center).size(80.dp)
                .background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(50)), // 304 暂停圆底加实
                contentAlignment = Alignment.Center) {
                LvIconView(
                    if (userPaused) LvIcon.PAUSE else LvIcon.PLAY,
                    size = 40.dp,
                    tint = Color.White.copy(alpha = 0.95f),
                )
            }
        }
        // 长按倍速指示：顶部胶囊明示倍速中，松手即撤
        if (boostActive && isCurrent && feedActive) {
            Box(
                Modifier.align(Alignment.TopCenter)
                    .statusBarsPadding()
                    .padding(top = 72.dp)
                    .background(
                        Color.Black.copy(alpha = 0.55f),
                        RoundedCornerShape(50),
                    )
                    .padding(horizontal = 14.dp, vertical = 6.dp),
            ) {
                Text(
                    "${longPressSpeed}x 倍速中",
                    color = Color.White, fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                )
            }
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
                    onClick = { retryFromError() },
                ) { Text("重试") }
            }
            // 374 双圈：取流中心圈删掉，首帧前覆盖层中心圈已覆盖
            // 全部取流/缓冲态；暂停时只显暂停图标，不再同心双圈
        }
        // 底部渐变罩（iOS FeedCellView）：高 160、clear→black .65
        Box(
            Modifier.align(Alignment.BottomStart).fillMaxWidth()
                .height(160.dp)
                .drawWithCache {
                    // 有限 endY + 按尺寸缓存 Brush（260 玻璃/
                    // 渐变口径：绝不无穷坐标、不逐帧分配）
                    val brush = androidx.compose.ui.graphics.Brush.verticalGradient(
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
        if (!shortVideoMode) Row(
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
                        // 胶囊是唯一进播放页入口（与点画面
                        // 暂停拆 handler）：失败重试完整动作、
                        // 进度取实时值（iOS handleInfoTap）
                        handleCapsuleTap()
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
                // 374 双圈：中心圈在（首帧前）胶囊不转，相邻页不漏圈；
                // 首帧后重取流才显胶囊小圈
                if (resolving && isCurrent && firstFrameSeen) {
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


private fun formatCount(n: Long): String = when {
    n >= 100_000_000 -> String.format("%.1f亿", n / 100_000_000.0)
    n >= 10_000 -> String.format("%.1f万", n / 10_000.0)
    n > 0 -> n.toString()
    else -> ""
}

@Composable
private fun ShortRailButton(
    label: String, count: Long, active: Boolean, onClick: () -> Unit,
) {
    val scale by animateFloatAsState(
        targetValue = if (active) 1.14f else 1f,
        animationSpec = tween(180), label = "shortRailScale",
    )
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.tvFocusHighlight(RoundedCornerShape(16.dp))
            .clickable { onClick() }.padding(vertical = 4.dp),
    ) {
        Box(
            Modifier.size(48.dp)
                .graphicsLayer { scaleX = scale; scaleY = scale }
                .clip(RoundedCornerShape(50))
                .background(Color.Black.copy(alpha = 0.35f)),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                label, color = if (active) Color(0xFFFE2C55) else Color.White,
                fontSize = 22.sp, fontWeight = FontWeight.Bold,
            )
        }
        if (count > 0) {
            Text(
                formatCount(count), color = Color.White, fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
            )
        }
    }
}

@Composable
private fun ShortVideoOverlay(
    drama: UiDrama, following: Boolean,
    onComment: () -> Unit, onProfile: () -> Unit,
    onFollowAuthor: () -> Unit,
    // 359 下方导航已消失（点开评论/个人页）
    navHidden: Boolean = false,
    // 362 评论数以接口 total 回填为准（条目数会假 0）
    commentCount: Long = drama.commentCount,
    /** TV 全屏形态：无底栏下沉、边距/字号放大、焦点可达。 */
    tvMode: Boolean = false,
) {
    // 357：删红心/收藏/分享；头像放左下作者行（点进个人页），
    // 关注胶囊紧跟作者名保留，右侧只留评论。
    // 359 文案/评论/头像随导航消失而下沉：进短视频模式导航
    // 700ms 渐渐透明，覆盖层同步下沉 36dp（文案底距 96->60、
    // 评论 110->74）；点开评论/个人页导航整条消失，再下沉到
    // 76dp（文案->20、评论->34，贴近底部安全区），关闭随导航
    // 回来平滑升回。entered 初值 false 保证入场真有下沉动画，
    // 不是一上来就停在沉底位置。
    var entered by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { entered = true }
    val sink by animateDpAsState(
        targetValue = when {
            tvMode -> 0.dp
            navHidden -> 76.dp
            entered -> 36.dp
            else -> 0.dp
        },
        animationSpec = tween(600),
        label = "shortOverlaySink",
    )
    Box(Modifier.fillMaxSize()) {
        Column(
            Modifier.align(Alignment.BottomEnd)
                .navigationBarsPadding()
                .padding(
                    end = if (tvMode) 40.dp else 10.dp,
                    bottom = if (tvMode) 64.dp else 110.dp - sink,
                ),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            ShortRailButton("💬", commentCount, false, onComment)
        }
        Column(
            Modifier.align(Alignment.BottomStart)
                .navigationBarsPadding()
                .padding(
                    start = if (tvMode) 48.dp else 16.dp,
                    end = if (tvMode) 160.dp else 84.dp,
                    bottom = if (tvMode) 48.dp else 96.dp - sink,
                ),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(
                    Modifier.size(if (tvMode) 52.dp else 44.dp)
                        .tvFocusHighlight(RoundedCornerShape(50))
                        .clip(RoundedCornerShape(50))
                        .border(2.dp, Color.White, RoundedCornerShape(50))
                        .clickable { onProfile() },
                ) {
                    CoverImage(
                        drama.authorAvatar.ifEmpty { drama.coverUrl },
                        drama.author, Modifier.fillMaxSize(),
                        // 44-52dp 头像按 512 解码纯浪费
                        maxPixelSize = 160,
                    )
                }
                if (drama.author.isNotBlank()) {
                    Text(
                        "@" + drama.author, color = Color.White,
                        fontSize = if (tvMode) 19.sp else 17.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false)
                            .tvFocusHighlight(RoundedCornerShape(8.dp))
                            .clickable { onProfile() },
                    )
                }
                Box(
                    Modifier.tvFocusHighlight(RoundedCornerShape(50))
                        .clip(RoundedCornerShape(50))
                        .background(
                            if (following) {
                                Color.White.copy(alpha = 0.25f)
                            } else {
                                Color(0xFFFE2C55)
                            },
                        )
                        .clickable { onFollowAuthor() }
                        .padding(
                            horizontal = if (tvMode) 20.dp else 14.dp,
                            vertical = if (tvMode) 9.dp else 6.dp,
                        ),
                ) {
                    Text(
                        if (following) "已关注" else "关注",
                        color = Color.White,
                        fontSize = if (tvMode) 15.sp else 13.sp,
                        fontWeight = FontWeight.SemiBold, maxLines = 1,
                    )
                }
            }
            val caption = drama.desc.ifBlank { drama.title }
            if (caption.isNotBlank()) {
                Text(
                    caption, color = Color.White,
                    fontSize = if (tvMode) 17.sp else 15.sp,
                    lineHeight = if (tvMode) 24.sp else 20.sp,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun ShortSheetShell(
    title: String, onDismiss: () -> Unit,
    // 357 详情全屏：个人页全屏，评论仍半屏
    fullScreen: Boolean = false,
    content: @Composable ColumnScope.() -> Unit,
) {
    var visible by remember { mutableStateOf(true) }
    val scope = rememberCoroutineScope()
    val isTv = LocalIsTv.current
    fun close() {
        if (!visible) return
        visible = false
        scope.launch { delay(220); onDismiss() }
    }
    BackHandler { close() }
    AnimatedVisibility(
        visible = visible,
        enter = fadeIn(tween(180)),
        exit = fadeOut(tween(200)),
    ) {
    // 遮罩与 sheet 拆兄弟：旧版遮罩 canFocus=false
    // 包住 sheet，canFocus=false 封整棵子树，评论/
    // 关闭钮遥控焦点全死。外层只定位，不挂焦点/点击
    Box(Modifier.fillMaxSize()) {
        // 遮罩兄弟层（在 sheet 之下）：只吃触摸关闭，
        // 不抢遥控焦点，方向键归 sheet 内容
        Box(
            Modifier.fillMaxSize()
                .background(Color.Black.copy(alpha = 0.35f))
                .focusProperties { canFocus = false }
                .clickable { close() },
        )
        AnimatedVisibility(
            visible = visible,
            modifier = Modifier.align(Alignment.BottomCenter),
            enter = slideInVertically(tween(280)) { it } + fadeIn(tween(200)),
            exit = slideOutVertically(tween(220)) { it } + fadeOut(tween(180)),
        ) {
        Column(
            Modifier
                .fillMaxWidth(if (isTv && !fullScreen) 0.62f else 1f)
                .fillMaxHeight(
                    when {
                        fullScreen -> 1f
                        isTv -> 0.86f
                        else -> 0.62f
                    },
                )
                .then(
                    if (fullScreen) Modifier.statusBarsPadding()
                    else Modifier,
                )
                .clip(
                    if (fullScreen) RoundedCornerShape(0.dp)
                    else RoundedCornerShape(
                        topStart = 20.dp, topEnd = 20.dp,
                    ),
                )
                .background(MaterialTheme.colorScheme.surface)
                // 只吃点按防穿透遮罩误关：手势消费
                // 不建焦点节点（旧 clickable(enabled=
                // false) 不消费点按，拆兄弟后会穿透）
                .pointerInput(Unit) {
                    detectTapGestures {}
                }
                .navigationBarsPadding()
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    title, fontSize = 16.sp, fontWeight = FontWeight.Bold,
                    modifier = Modifier.weight(1f),
                )
                TextButton(
                    onClick = { close() },
                    modifier = Modifier
                        .tvFocusHighlight(RoundedCornerShape(50))
                        // key 用 Unit 不认 title：评论总数
                        // 异步回填改标题（评论→评论 N）/
                        // 个人页作者名到位都会改 title，
                        // 以 title 为 key 会重跑请求把焦点
                        // 从评论行拽回关闭钮。只在 sheet
                        // 挂载时落一次焦
                        .tvInitialFocus(),
                ) { Text("关闭") }
            }
            content()
        }
        }
    }
    }
}

@Composable
private fun ShortCommentSheet(
    drama: UiDrama, onDismiss: () -> Unit,
    onAction: (UiDrama, String, String, (String) -> Unit) -> Unit,
    // 359 评论头像/昵称点进他人主页
    onProfile: (UiDrama) -> Unit = {},
    // 362 评论接口 total 回填右侧评论数（条目数会假 0）
    onCommentTotal: (UiDrama, Long) -> Unit = { _, _ -> },
) {
    var items by remember(drama.id) {
        mutableStateOf<List<org.json.JSONObject>>(emptyList())
    }
    var loading by remember(drama.id) { mutableStateOf(true) }
    var loadingMore by remember(drama.id) { mutableStateOf(false) }
    var notice by remember(drama.id) { mutableStateOf("") }
    var draft by remember(drama.id) { mutableStateOf("") }
    var posting by remember(drama.id) { mutableStateOf(false) }
    // 362 总数以评论接口 total 为准回填标题；官方没给
    // total 时源回本页条数，故只认比现值大的（下限口径，
    // 不把 drama.commentCount 的真值改小、也不假 0）
    var total by remember(drama.id) {
        mutableLongStateOf(drama.commentCount)
    }
    var cursor by remember(drama.id) { mutableLongStateOf(0L) }
    var hasMore by remember(drama.id) { mutableStateOf(false) }
    // 362 回复目标（楼中楼）：id + 昵称，发表带 replyId
    var replyToId by remember(drama.id) { mutableStateOf("") }
    var replyToName by remember(drama.id) { mutableStateOf("") }
    val listState = rememberLazyListState()
    val isTv = LocalIsTv.current

    fun retryHint(obj: org.json.JSONObject): String {
        val retryMs = obj.optLong("retryAfterMs")
        val base = obj.optString("message").ifEmpty {
            when {
                obj.optBoolean("needLogin") -> "请先登录抖音"
                obj.optBoolean("needVerify") ->
                    "抖音要求验证，评论暂停加载，请稍后再试"
                else -> "评论加载失败，请稍后重试"
            }
        }
        if (retryMs <= 0) return base
        val seconds = (retryMs + 999) / 1000
        val wait = if (seconds >= 60) {
            "${(seconds + 59) / 60}分钟"
        } else {
            "${seconds}秒"
        }
        return "$base（约${wait}后可重试）"
    }

    fun loadPage(nextCursor: Long, append: Boolean) {
        if (append) {
            if (loadingMore || !hasMore) return
            loadingMore = true
        } else {
            loading = true
        }
        val payload = org.json.JSONObject()
            .put("cursor", nextCursor)
            .put("count", 20)
        onAction(drama, "shortComments", payload.toString()) { text ->
            loading = false
            loadingMore = false
            val obj = runCatching { org.json.JSONObject(text) }
                .getOrNull()
            if (obj == null) {
                if (!append) notice = "评论加载失败，请稍后重试"
                return@onAction
            }
            val arr = obj.optJSONArray("items")
                ?: obj.optJSONArray("comments")
            val pageItems = mutableListOf<org.json.JSONObject>()
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    arr.optJSONObject(i)?.let { pageItems.add(it) }
                }
            }
            val ok = obj.optBoolean("ok", pageItems.isNotEmpty())
            if (!ok && pageItems.isEmpty()) {
                // needVerify/needLogin/频控：按源文案提示，
                // 不自动重试，用户点重试才再拉
                if (!append) notice = retryHint(obj)
                hasMore = false
                return@onAction
            }
            notice = if (obj.optLong("retryAfterMs") > 0 &&
                obj.optBoolean("stale")
            ) {
                retryHint(obj)
            } else {
                ""
            }
            val merged = if (append) {
                val seenIds = items.mapTo(HashSet()) {
                    it.optString("id").ifEmpty {
                        it.optString("commentId")
                    }
                }
                items + pageItems.filter {
                    val id = it.optString("id").ifEmpty {
                        it.optString("commentId")
                    }
                    id.isEmpty() || seenIds.add(id)
                }
            } else {
                pageItems
            }
            items = merged
            val newTotal = obj.optLong("total")
            if (newTotal > total) {
                total = newTotal
                onCommentTotal(drama, newTotal)
            }
            cursor = obj.optLong("cursor")
            hasMore = obj.optBoolean("hasMore") &&
                pageItems.isNotEmpty() && cursor > nextCursor
            if (merged.isEmpty() && notice.isEmpty()) {
                notice = obj.optString("message")
                    .ifEmpty { "暂无评论，来抢沙发吧" }
            }
        }
    }

    LaunchedEffect(drama.id) { loadPage(0L, append = false) }
    // 362 分页：滚到距尾 3 条内续拉下一页（cursor 数字）
    LaunchedEffect(listState, items.size, hasMore) {
        snapshotFlow {
            listState.layoutInfo.visibleItemsInfo
                .lastOrNull()?.index ?: -1
        }.collect { lastVisible ->
            if (hasMore && !loading && !loadingMore &&
                items.isNotEmpty() &&
                lastVisible >= items.size - 3
            ) {
                loadPage(cursor, append = true)
            }
        }
    }

    ShortSheetShell(
        if (total > 0) "评论 " + formatCount(total) else "评论",
        onDismiss,
    ) {
        if (notice.isNotBlank()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    notice, fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
                if (items.isEmpty() && !loading) {
                    TextButton(
                        onClick = { loadPage(0L, append = false) },
                        // TV 焦点环：与关闭钮同口径，
                        // 遥控移焦到重试看得见落点
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) { Text("重试") }
                }
            }
        }
        if (loading && items.isEmpty()) {
            Box(Modifier.fillMaxWidth().padding(24.dp), Alignment.Center) {
                CircularProgressIndicator()
            }
        }
        LazyColumn(
            state = listState,
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            items(
                items,
                key = { c ->
                    c.optString("id").ifEmpty {
                        c.optString("commentId")
                    }.ifEmpty { c.hashCode().toString() }
                },
            ) { c ->
                ShortCommentRow(
                    drama = drama, comment = c, depth = 0,
                    onProfile = onProfile,
                    onReply = { id, name ->
                        replyToId = id
                        replyToName = name
                    },
                )
            }
            if (loadingMore) {
                item {
                    Box(
                        Modifier.fillMaxWidth().padding(12.dp),
                        Alignment.Center,
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(20.dp),
                            strokeWidth = 2.dp,
                        )
                    }
                }
            }
        }
        // TV 回复钮已隐藏（见 ShortCommentRow），回复目标行
        // 同步不摆，免得只剩取消钮的死胡同；手机不变
        if (!isTv && replyToId.isNotBlank()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    "回复 @$replyToName", fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
                TextButton(onClick = {
                    replyToId = ""
                    replyToName = ""
                }) { Text("取消") }
            }
        }
        // TV 无系统 IME 可靠通路：评论只读，发表输入行与
        // 回复钮一并隐藏（手机端不变），焦点不陷进文本框、
        // 也不落到点了没下文的回复钮上
        if (!isTv) Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedTextField(
                value = draft, onValueChange = { draft = it },
                placeholder = {
                    Text(
                        if (replyToId.isNotBlank()) {
                            "回复 @$replyToName"
                        } else {
                            "爱评论的人，运气不会差"
                        },
                    )
                },
                modifier = Modifier.weight(1f), singleLine = true,
                shape = RoundedCornerShape(50),
            )
            TextButton(
                enabled = draft.isNotBlank() && !posting,
                onClick = {
                    val text = draft.trim()
                    val replyId = replyToId
                    posting = true
                    // 362 草稿等结果回来再清：失败保留草稿+
                    // 提示，不自动重发防重复；短视频流
                    // enterFrom 必须 recommend
                    val payload = org.json.JSONObject()
                        .put("text", text)
                        .put("enterFrom", "recommend")
                    if (replyId.isNotBlank()) {
                        payload.put("replyId", replyId)
                    }
                    onAction(
                        drama, "shortCommentPost", payload.toString(),
                    ) { resultText ->
                        posting = false
                        val obj = runCatching {
                            org.json.JSONObject(resultText)
                        }.getOrNull()
                        if (obj == null ||
                            !obj.optBoolean("ok", false)
                        ) {
                            notice = if (obj != null) {
                                retryHint(obj)
                            } else {
                                "评论未发送，请稍后重试"
                            }
                            return@onAction
                        }
                        draft = ""
                        notice = ""
                        // 成功回正式评论 item 直接上屏（可为
                        // null，判空；null 时靠下次打开拉取）
                        val item = obj.optJSONObject("item")
                            ?: obj.optJSONObject("comment")
                        if (item != null) {
                            items = if (replyId.isBlank()) {
                                listOf(item) + items
                            } else {
                                items.map { parent ->
                                    val parentId = parent
                                        .optString("id")
                                        .ifEmpty {
                                            parent.optString(
                                                "commentId",
                                            )
                                        }
                                    if (parentId != replyId) {
                                        parent
                                    } else {
                                        val copy = org.json
                                            .JSONObject(parent.toString())
                                        val replies = copy
                                            .optJSONArray(
                                                "pinnedReplies",
                                            )
                                            ?: org.json.JSONArray()
                                        replies.put(item)
                                        copy.put(
                                            "pinnedReplies", replies,
                                        )
                                        copy.put(
                                            "replyCount",
                                            copy.optLong("replyCount") + 1,
                                        )
                                        copy
                                    }
                                }
                            }
                        }
                        replyToId = ""
                        replyToName = ""
                        total += 1
                        onCommentTotal(drama, total)
                    }
                },
            ) { Text(if (posting) "发送中" else "发送") }
        }
    }
}

@Composable
private fun ShortCommentRow(
    drama: UiDrama,
    comment: org.json.JSONObject,
    depth: Int,
    onProfile: (UiDrama) -> Unit,
    onReply: (String, String) -> Unit,
) {
    val c = comment
    // TV 评论只读：发表行已隐藏，回复钮同步藏（点了只会
    // 设回复目标、无处发表，纯死胡同）；手机不变
    val isTv = LocalIsTv.current
    // 359 评论头像保留且可点：进评论者个人页
    val commenterSec = c.optString("authorSecUid")
        .ifEmpty { c.optString("authorId") }
    val openCommenter = {
        if (commenterSec.isNotBlank()) {
            onProfile(
                drama.copy(
                    id = "comment-author-" + commenterSec,
                    title = c.optString("nickname"),
                    author = c.optString("nickname"),
                    authorId = commenterSec,
                    authorAvatar = c.optString("avatar")
                        .ifEmpty { c.optString("authorAvatar") },
                ),
            )
        }
    }
    Column(
        modifier = Modifier.padding(start = (depth * 46).dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(
                Modifier.size(36.dp)
                    .tvFocusHighlight(RoundedCornerShape(50))
                    .clip(RoundedCornerShape(50))
                    .clickable { openCommenter() },
            ) {
                CoverImage(
                    c.optString("avatar")
                        .ifEmpty { c.optString("authorAvatar") },
                    c.optString("nickname"),
                    Modifier.fillMaxSize(),
                    // 36dp 评论头像
                    maxPixelSize = 128,
                )
            }
            Column(Modifier.weight(1f)) {
                Text(
                    c.optString("nickname").ifEmpty { "抖音用户" },
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier
                        .tvFocusHighlight(RoundedCornerShape(6.dp))
                        .clickable { openCommenter() },
                )
                if (c.optString("text").isNotBlank()) {
                    Text(c.optString("text"), fontSize = 15.sp)
                }
                // 362 贴纸/图片（sticker{thumb,full}、
                // images[{thumb,full}]）
                val stickerUrl = c.optJSONObject("sticker")
                    ?.let {
                        it.optString("thumb")
                            .ifEmpty { it.optString("full") }
                    } ?: ""
                if (stickerUrl.isNotBlank()) {
                    Box(
                        Modifier.size(72.dp)
                            .clip(RoundedCornerShape(8.dp)),
                    ) {
                        CoverImage(
                            stickerUrl, "贴纸", Modifier.fillMaxSize(),
                            // 72dp 贴纸小图
                            maxPixelSize = 160,
                        )
                    }
                }
                val images = c.optJSONArray("images")
                if (images != null && images.length() > 0) {
                    Row(
                        horizontalArrangement =
                            Arrangement.spacedBy(6.dp),
                    ) {
                        for (i in 0 until minOf(images.length(), 3)) {
                            val url = images.optJSONObject(i)?.let {
                                it.optString("thumb")
                                    .ifEmpty { it.optString("full") }
                            } ?: ""
                            if (url.isNotBlank()) {
                                Box(
                                    Modifier.size(72.dp)
                                        .clip(RoundedCornerShape(8.dp)),
                                ) {
                                    CoverImage(
                                        url, "评论图片",
                                        Modifier.fillMaxSize(),
                                        // 72dp 评论小图
                                        maxPixelSize = 160,
                                    )
                                }
                            }
                        }
                    }
                }
                // 362 meta 认 timeText（回落 time）+ IP
                val meta = listOf(
                    c.optString("timeText")
                        .ifEmpty { c.optString("time") },
                    c.optString("ip")
                        .ifEmpty { c.optString("ipLabel") },
                ).filter { it.isNotBlank() }.joinToString(" · ")
                Row(
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (meta.isNotBlank()) {
                        Text(
                            meta, fontSize = 12.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                    if (depth == 0 && !isTv) {
                        val commentId = c.optString("id")
                            .ifEmpty { c.optString("commentId") }
                        Text(
                            "回复", fontSize = 12.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                            modifier = Modifier
                                .tvFocusHighlight(RoundedCornerShape(6.dp))
                                .clickable {
                                if (commentId.isNotBlank()) {
                                    onReply(
                                        commentId,
                                        c.optString("nickname"),
                                    )
                                }
                            },
                        )
                    }
                    val replyCount = c.optLong("replyCount")
                    if (replyCount > 0) {
                        Text(
                            "${formatCount(replyCount)}条回复",
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                }
            }
            // 362 点赞数+已赞态（liked 红心）
            val likes = c.optLong("likeCount")
            if (likes > 0 || c.optBoolean("liked")) {
                Text(
                    "♥ " + formatCount(likes),
                    fontSize = 12.sp,
                    color = if (c.optBoolean("liked")) {
                        Color(0xFFFE2C55)
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    },
                )
            }
        }
        // 362 嵌套回复（pinnedReplies，无置顶标记不渲染
        // 「置顶」字样）缩进一层
        val pinned = c.optJSONArray("pinnedReplies")
            ?: c.optJSONArray("replies")
        if (depth == 0 && pinned != null) {
            for (i in 0 until pinned.length()) {
                pinned.optJSONObject(i)?.let { reply ->
                    ShortCommentRow(
                        drama = drama, comment = reply, depth = 1,
                        onProfile = onProfile, onReply = onReply,
                    )
                }
            }
        }
    }
}

@Composable
private fun ShortProfileSheet(
    drama: UiDrama, onDismiss: () -> Unit,
    onAction: (UiDrama, String, String, (String) -> Unit) -> Unit,
    onOpenDrama: (UiDrama) -> Unit,
) {
    var profile by remember(drama.id) {
        mutableStateOf<org.json.JSONObject?>(null)
    }
    var works by remember(drama.id) {
        mutableStateOf<List<UiDrama>>(emptyList())
    }
    LaunchedEffect(drama.id) {
        onAction(drama, "authorProfile", "{}") { text ->
            runCatching {
                val obj = org.json.JSONObject(text)
                profile = obj
                val arr = obj.optJSONArray("works")
                    ?: obj.optJSONArray("items")
                val list = mutableListOf<UiDrama>()
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        val w = arr.optJSONObject(i) ?: continue
                        list.add(
                            UiDrama(
                                id = w.optString("id"),
                                source = drama.source,
                                sourceId = w.optString("sourceId"),
                                title = w.optString("title"),
                                coverUrl = w.optString("cover")
                                    .ifEmpty { w.optString("coverUrl") },
                                author = drama.author,
                                authorId = drama.authorId,
                                authorAvatar = drama.authorAvatar,
                            ),
                        )
                    }
                }
                works = list
            }
        }
    }
    val p = profile
    ShortSheetShell(
        p?.optString("nickname")?.ifEmpty { drama.author }
            ?: drama.author.ifEmpty { "个人主页" },
        onDismiss,
        fullScreen = true,
    ) {
        val cover = p?.optString("cover")?.ifEmpty {
            p.optString("coverUrl")
        }?.ifEmpty { p.optString("background") } ?: ""
        if (cover.isNotBlank()) {
            Box(
                Modifier.fillMaxWidth().height(110.dp)
                    .clip(RoundedCornerShape(14.dp)),
            ) {
                // 主页背景全宽图，512 档不降
                CoverImage(
                    cover, drama.author, Modifier.fillMaxSize(),
                    maxPixelSize = 512,
                )
            }
            Spacer(Modifier.height(10.dp))
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(Modifier.size(64.dp).clip(RoundedCornerShape(50))) {
                CoverImage(
                    p?.optString("avatar")?.ifEmpty { drama.authorAvatar }
                        ?: drama.authorAvatar,
                    drama.author, Modifier.fillMaxSize(),
                    // 64dp 主页头像
                    maxPixelSize = 160,
                )
            }
            Column(Modifier.weight(1f)) {
                Text(
                    p?.optString("nickname")?.ifEmpty { drama.author }
                        ?: drama.author,
                    fontSize = 18.sp, fontWeight = FontWeight.Bold,
                )
                val stats = listOf(
                    formatCount(p?.optLong("likeCount") ?: 0) + " 获赞",
                    formatCount(p?.optLong("followingCount") ?: 0) + " 关注",
                    formatCount(p?.optLong("followerCount") ?: 0) + " 粉丝",
                ).joinToString("  ")
                val dyId = p?.optString("douyinId") ?: ""
                if (dyId.isNotBlank()) {
                    Text(
                        "抖音号：" + dyId, fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Text(stats, fontSize = 13.sp)
            }
        }
        val bio = p?.optString("bio") ?: ""
        if (bio.isNotBlank()) {
            Spacer(Modifier.height(8.dp))
            Text(bio, fontSize = 14.sp, maxLines = 3)
        }
        Spacer(Modifier.height(10.dp))
        Text(
            "作品 " + (p?.optInt("workCount")?.takeIf { it > 0 }
                ?: works.size),
            fontSize = 15.sp, fontWeight = FontWeight.Bold,
        )
        LazyVerticalGrid(
            GridCells.Fixed(if (LocalIsTv.current) gridColumns() else 3),
            Modifier.weight(1f),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
            contentPadding = PaddingValues(top = 8.dp, bottom = 16.dp),
        ) {
            items(works, key = { it.id.ifEmpty { it.sourceId } }) { work ->
                Box(
                    Modifier.aspectRatio(0.75f)
                        .tvFocusHighlight(RoundedCornerShape(6.dp))
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { onOpenDrama(work) },
                ) {
                    CoverImage(
                        work.coverUrl, work.title, Modifier.fillMaxSize(),
                        // 主页作品小格海报，同历史/收藏档
                        maxPixelSize = 320,
                    )
                }
            }
        }
    }
}
