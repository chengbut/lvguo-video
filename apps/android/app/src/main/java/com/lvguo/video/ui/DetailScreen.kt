package com.lvguo.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.nativeKeyCode
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import kotlinx.coroutines.delay
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.layout.heightIn
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import com.lvguo.video.data.DetailActor
import com.lvguo.video.data.DetailText
import com.lvguo.video.data.UiSeasonEntry
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * 详情页：头部玻璃卡紧凑排布（286：小封面+标题/收藏、集数与追剧同行、
 * 简介全宽两行+展开同行，不再挤右栏；导航行不重复「详情」标题）、
 * 跨条目选季行（seasons() / 标题搜索合季，点季在本页换条目重拉）、
 * 章节 season 分组胶囊、错误卡（摘要折叠+分类提示+重试）、
 * 选集网格（最小宽76、间距10、格高约38圆角12、正倒序、长按单集下载、
 * 下载选集模式点集入队，下载图标在选集标题行）、底部悬浮单胶囊
 * （PLAY 图标 + 继续播放，完整标题进 semantics）。
 *
 * 合季查找经 [onLookupSeasons] 注入（引擎在 AppState 内，查找状态机
 * 见 data/DetailSeasons.lookup）；切季经 [onSwitchSeason] 换条目，
 * 本页状态（选季列表/查找已做标记）跨切季保留，只查一次（同 iOS）。
 * 首集/续播集预热经 [onWarmStart] 在详情确定后触发，同键去重。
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
    lastDurationMs: Long = 0L,
    /** 历史集号标签（如 "3"）；空时按 [lastChapterIndex] 对应集推导。 */
    lastEpisodeLabel: String = "",
    errorText: String? = null,
    noticeText: String? = null,
    onBack: () -> Unit = {},
    onPlay: (chapterIndex: Int) -> Unit = {},
    /** 带续播点的播放（详情页按历史算好起始位置）；默认回落 [onPlay]。 */
    onPlayAt: (chapterIndex: Int, startPositionMs: Long) -> Unit =
        { index, _ -> onPlay(index) },
    onToggleFavorite: () -> Unit = {},
    onDownloadAll: () -> Unit = {},
    onDownloadChapter: (Int) -> Unit = {},
    onShare: () -> Unit = {},
    /** 跨条目各季查找（挂起，内部切后台线程）；null = 不查（选季行不出现）。 */
    onLookupSeasons: (suspend (UiDrama) -> List<UiSeasonEntry>)? = null,
    /** 切季：换条目并重拉详情（调用方走 openDrama）。 */
    onSwitchSeason: (UiDrama) -> Unit = {},
    /** 首集/续播集预解析预热（去重在本页按 条目id|集下标 做）。 */
    onWarmStart: (chapterIndex: Int) -> Unit = {},
    /** 详情加载失败重试（错误卡按钮）。 */
    onRetryDetail: () -> Unit = {},
    /** 下载选集是否默认包含 VIP 集（iOS 下载偏好；Android 暂无此设置，默认不含）。 */
    includeVipDownloads: Boolean = false,
    /** 详情封面模糊（非探索面判定，1.11）。 */
    blurCover: Boolean = false,
    /**
     * 续播校验（6.7，对齐 iOS HistoryView.resumeStation）：
     * [sourceInstalled] false = 所属源模块未安装/已停用，页内明示
     * 且不许播；[requestedSourceId] = 用户点开时条目的源内 id，
     * 详情返回的 drama.sourceId 与之对不上则取消续播（宁可拦下，
     * 不默默播成别的剧）。空 = 无从核对，不拦。
     */
    sourceInstalled: Boolean = true,
    sourceName: String = "",
    requestedSourceId: String = "",
    requestedDramaId: String = "",
    /** 追剧（6.8）：关注状态与切换。 */
    isFollowing: Boolean = false,
    onToggleFollow: () -> Unit = {},
    /** TV 详情预览：相关推荐（最新优先）+ 顶行搜索/换源/设置。 */
    related: List<UiDrama> = emptyList(),
    onOpenRelated: (UiDrama) -> Unit = {},
    onOpenSearch: () -> Unit = {},
    onOpenResources: () -> Unit = {},
    onOpenSettings: () -> Unit = {},
    danmakuEnabled: Boolean = true,
    /**
     * 521 演职（手机详情演职行）：UiDrama 无演员字段，
     * 经此入参扩展由 AppState.detailActors 透传
     * （源给/补源/维基补图合并结果）；TV 不显。
     */
    actors: List<DetailActor> = emptyList(),
) {
    val isTv = LocalIsTv.current
    // TV 详情集 JSON 解析挪后台预计算：每集 rawJson 的
    // season/group/vip + 集名正则一次在 Default 线程算完，
    // 主线程组合只读结果。旧版 remember 里逐集 JSONObject
    // 解析，百集剧进详情/切倒序主线程卡帧。预计算未到时
    // 先用已映射字段（season 字段/平铺分组）渲染，到了
    // 再重组补齐；手机保持同步原路不动
    val chapterMeta by produceState<List<ChapterMeta>?>(
        null, chapters, drama.title, isTv,
    ) {
        value = if (isTv) {
            withContext(Dispatchers.Default) {
                chapters.map { chapterMetaOf(it, drama.title) }
            }
        } else {
            null
        }
    }
    // 章节 season 字段分组（3.4）：UiChapter.season 未被映射层填充时
    // 从 rawJson 兜底读模块原始 season 字段
    val chapterSeasons = remember(chapters, chapterMeta) {
        val meta = chapterMeta
        when {
            meta != null -> meta.map { it.season }
            isTv -> chapters.map { it.season }
            else -> chapters.map { chapterSeasonOf(it) }
        }.filter { it.isNotBlank() }.distinct()
    }
    var chapterSeason by remember(chapterSeasons) {
        mutableStateOf(chapterSeasons.firstOrNull() ?: "")
    }
    var expanded by remember { mutableStateOf(false) }
    var descending by remember { mutableStateOf(false) }
    var rangeIndex by remember(drama.id) { mutableStateOf(0) }
    // 选集分段定位标记：每剧/季/正倒序只自动定位一次到
    // 续播集所在段，用户手动切段后不抢回
    var rangeLocatedKey by remember(drama.id) {
        mutableStateOf("")
    }
    var downloadMode by remember { mutableStateOf(false) }
    var tvNumberBuffer by remember { mutableStateOf("") }
    var queuedIndices by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var localNotice by remember { mutableStateOf<String?>(null) }
    var errorExpanded by remember(errorText) { mutableStateOf(false) }
    // TV 错误卡「知道了」本地收起；新错误（errorText 变化）重新出现
    var errorDismissed by remember(errorText) { mutableStateOf(false) }
    // TV 初始焦点仲裁：错误卡可见时初始焦点只归重试，
    // 播放钮不挂 tvInitialFocus（防双初始竞态谁后跑谁赢）；
    // 错误卡被收起/重试成功移除后 tick 变化，焦点归还播放钮
    val tvErrorVisible = isTv && !errorText.isNullOrBlank() &&
        !errorDismissed
    var tvErrorWasVisible by remember(drama.id) {
        mutableStateOf(false)
    }
    var tvPlayReturnTick by remember(drama.id) {
        mutableIntStateOf(0)
    }
    LaunchedEffect(tvErrorVisible) {
        if (tvErrorVisible) {
            tvErrorWasVisible = true
        } else if (tvErrorWasVisible) {
            tvErrorWasVisible = false
            tvPlayReturnTick++
        }
    }
    // TV 选集为 0 先当加载中（ncat 等源详情回得慢，
    // loading 标志已落但集数未到时直显「选集（0）/暂无
    // 集数」误导）；无错误且空集持续 8s 才认暂无+重试
    var tvEmptyTimedOut by remember(drama.id) {
        mutableStateOf(false)
    }
    LaunchedEffect(isTv, chapters.isEmpty(), loading, errorText) {
        if (!isTv || chapters.isNotEmpty()) {
            tvEmptyTimedOut = false
        } else if (!loading && errorText.isNullOrBlank()) {
            kotlinx.coroutines.delay(8_000L)
            tvEmptyTimedOut = true
        }
    }
    // 跨条目合季（3.6）：选季列表与查找标记不随切季重置，只查一次；
    // 离开详情页后组合销毁，下次进入重新查（同 iOS seasonLookupDone）
    var crossSeasons by remember { mutableStateOf<List<UiSeasonEntry>>(emptyList()) }
    var seasonLookupDone by remember { mutableStateOf(false) }
    val initialDrama = remember { drama }
    // TV 双实例池：选季等选集加载完再查，详情未回时
    // 查选季占一实例、详情排队超时选集为 0（日记实证）
    LaunchedEffect(chapters.isNotEmpty()) {
        if (!seasonLookupDone && onLookupSeasons != null &&
            (!isTv || chapters.isNotEmpty())
        ) {
            seasonLookupDone = true
            // 271 选季查找延后：进详情先让 detail/续播预热
            // resolve 用池，seasons 低优先且不抢起播。
            // TV 延到 4s：单次查找最长占池 8s（引擎侧
            // 低优先单飞），起播/预热先走完再借池，
            // 选季行晚出现不堵首播（手机 700ms 不变）
            kotlinx.coroutines.delay(if (isTv) 4_000L else 700L)
            val found = try {
                onLookupSeasons.invoke(initialDrama)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                emptyList()
            }
            if (found.size >= 2) crossSeasons = found
        }
    }
    // 详情对号校验（6.7）：返回条目的源内 id 与点开的条目明确
    // 对不上（两边都有可核对 id 且不同）→ 取消续播定位与进度，
    // 选集本身仍可手动点（用户在详情页内是主动选择）
    // 双键任一对上即放行（同 iOS returnedKey 比 resolvedSourceId
    // 与 dramaId 两处），防模块 id 规范化误拦正常续播
    val detailMismatch = requestedSourceId.isNotBlank() &&
        drama.sourceId.isNotBlank() &&
        requestedSourceId != drama.sourceId &&
        requestedDramaId != drama.sourceId &&
        requestedDramaId != drama.id &&
        chapters.isNotEmpty()
    // 续播定位（3.3）：按历史集号在最新选集里匹配（iOS HistoryResume）
    val hasHistory = !detailMismatch &&
        (lastChapterIndex >= 0 || lastEpisodeLabel.isNotBlank())
    val historyEpisodeNumber = lastEpisodeLabel.trim().toIntOrNull()
        ?: chapters.getOrNull(lastChapterIndex)?.episodeLabel?.trim()?.toIntOrNull()
    val finished = DetailText.isFinished(lastPositionMs, lastDurationMs)
    val resumeIndex = if (chapters.isEmpty()) {
        -1
    } else if (detailMismatch) {
        0
    } else if (hasHistory && historyEpisodeNumber != null) {
        DetailText.resumeChapterIndex(
            chapters.map { it.episodeLabel }, historyEpisodeNumber, finished,
        )
    } else if (lastChapterIndex in chapters.indices) {
        lastChapterIndex
    } else {
        0
    }
    // 历史集本身下标（与续播目标分开）：看完一集时续播目标
    // 是下一集，进度/「继续看」状态只许挂历史集，绝不串到
    // 下一集；无历史/详情对不上为 -1，首集不冒充当前集
    val historyIndex = when {
        detailMismatch || !hasHistory -> -1
        historyEpisodeNumber != null -> chapters.indexOfFirst {
            it.episodeLabel.trim().toIntOrNull() ==
                historyEpisodeNumber
        }.takeIf { it >= 0 }
            ?: lastChapterIndex.takeIf { it in chapters.indices }
            ?: -1
        else -> lastChapterIndex.takeIf { it in chapters.indices }
            ?: -1
    }
    // 入口预热（3.7）：详情确定后后台预解析续播集，同键只热一次，
    // 切季换条目后键变化会对新续播集再热一次（同 iOS warmedStartKey）
    var warmedStartKey by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(drama.id, chapters.size, resumeIndex, loading) {
        if (!loading && resumeIndex in chapters.indices) {
            val key = "${drama.id}|$resumeIndex"
            if (warmedStartKey != key) {
                warmedStartKey = key
                onWarmStart(resumeIndex)
            }
        }
    }
    // 首播已推出标记（3.8）：点按即推播放页、取址在播放页内做，
    // 这里只防连点重复推页/重复 beginPlay；返回详情页时组合重建自动清零
    var playPushed by remember(drama.id) { mutableStateOf(false) }
    fun playAt(index: Int) {
        if (playPushed) return
        if (index !in chapters.indices) {
            localNotice = "选集加载中，稍后再点"
            return
        }
        if (!sourceInstalled) {
            localNotice = "源不可用，无法播放"
            return
        }
        // 续播点：只有正是历史里那一集（historyIndex 按集号
        // 对位、无集号时按历史下标）且没看完才带进度，其余
        // 从头播；详情对不上时一律从头。旧版只认集号标签，
        // 标签非数字的剧续播进度恒丢
        val start = if (!detailMismatch && !finished &&
            index == historyIndex
        ) {
            lastPositionMs
        } else {
            0L
        }
        playPushed = true
        onPlayAt(index, start)
    }
    fun enqueueDownload(index: Int) {
        val chapter = chapters.getOrNull(index) ?: return
        // VIP 集与「默认包含 VIP 集」偏好（iOS enqueueDownload 同语义）；
        // TV 读预计算 vip，预计算未到才现场解析这一集
        val isVip = chapterMeta?.getOrNull(index)?.vip
            ?: chapterIsVip(chapter)
        if (isVip && !includeVipDownloads) {
            localNotice = "第 ${chapter.episodeLabel} 集是 VIP 集，未加入下载"
            return
        }
        queuedIndices = queuedIndices + index
        onDownloadChapter(index)
    }
    // chapterSeasonOf 会解析每集 rawJson，必须缓存：旧版每次
    // 重组全量过滤+解析，集数多时展开简介/切倒序都卡一帧。
    // TV 读后台预计算的 season，不在主线程解析
    val visible = remember(
        chapters, chapterSeason, descending, chapterMeta,
    ) {
        val meta = chapterMeta
        chapters.withIndex()
            .filter {
                chapterSeason.isBlank() || when {
                    meta != null ->
                        meta.getOrNull(it.index)?.season ==
                            chapterSeason
                    isTv -> it.value.season == chapterSeason
                    else ->
                        chapterSeasonOf(it.value) == chapterSeason
                }
            }
            .let { if (descending) it.reversed() else it }
    }
    val primary = MaterialTheme.colorScheme.onSurface // 263 强调文字中性色，不用丑红橙
    val notice = localNotice ?: noticeText ?: when {
        detailMismatch -> "详情对不上，已取消续播"
        !sourceInstalled -> if (sourceName.isNotBlank()) {
            "源「$sourceName」不可用，装回后可继续看"
        } else {
            "源不可用，装回后可继续看"
        }
        else -> null
    }

    val fullPlayTitle = when {
        !sourceInstalled -> "源不可用"
        loading && chapters.isEmpty() -> "加载中…"
        chapters.isEmpty() -> "加载失败，点重试"
        // 看完历史集、续播目标是下一集：显「播放·下一集」，
        // 不拿「重播」串到没看过的集上
        finished && hasHistory && resumeIndex in chapters.indices &&
            resumeIndex != historyIndex ->
            "播放 · 第 " + chapters[resumeIndex].episodeLabel
                .ifBlank { "${resumeIndex + 1}" } + " 集（下一集）"
        resumeIndex in chapters.indices -> DetailText.mainPlayTitle(
            episodeLabel = chapters[resumeIndex].episodeLabel
                .ifBlank { "${resumeIndex + 1}" },
            hasHistory = hasHistory,
            finished = finished,
            positionMs = lastPositionMs,
            durationMs = lastDurationMs,
        )
        else -> "播放"
    }
    // TV 数字键选集：连按数字停 1.1s 直达该集播放（断点续播同 playAt）
    LaunchedEffect(tvNumberBuffer) {
        if (tvNumberBuffer.isEmpty()) return@LaunchedEffect
        delay(1100)
        val ep = tvNumberBuffer.toIntOrNull()
        tvNumberBuffer = ""
        if (ep != null) {
            val idx = chapters.indexOfFirst {
                it.episodeLabel.trim().toIntOrNull() == ep
            }.takeIf { it >= 0 } ?: (ep - 1)
            if (idx in chapters.indices) playAt(idx)
            else localNotice = "没有第 $ep 集"
        }
    }
    Box(
        Modifier.fillMaxSize().then(
            if (isTv) Modifier.onPreviewKeyEvent { ev ->
                if (ev.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                val code = ev.key.nativeKeyCode
                val digit = when (code) {
                    in android.view.KeyEvent.KEYCODE_0..android.view.KeyEvent.KEYCODE_9 ->
                        code - android.view.KeyEvent.KEYCODE_0
                    in android.view.KeyEvent.KEYCODE_NUMPAD_0..android.view.KeyEvent.KEYCODE_NUMPAD_9 ->
                        code - android.view.KeyEvent.KEYCODE_NUMPAD_0
                    else -> return@onPreviewKeyEvent false
                }
                tvNumberBuffer = (tvNumberBuffer + digit).takeLast(4)
                localNotice = "第 $tvNumberBuffer 集"
                true
            } else Modifier,
        ),
    ) {
      BoxWithConstraints(Modifier.fillMaxSize()) {
        // iOS LazyVGrid adaptive(minimum: 76) spacing 10：列数按
        // 可用宽算（TV 最小宽 108）。选集按行进 LazyColumn，
        // 百集剧不再一帧全量组合所有玻璃格（旧 FlowRow 在单个
        // item 内，滚动到选集区即全量 measure/draw）
        // iOS 截图：手机 4 列；按设备宽自适应（窄屏 3、平板 6、宽屏/TV 8）
        // TV 集名/分组：源有集名时宽卡两行（集数+集名），
        // 有正片/花絮/加更等分组时分段带组标题；都没有才数字平铺
        val hasEpisodeTitles = remember(
            chapters, drama.title, chapterMeta,
        ) {
            val meta = chapterMeta
            if (meta != null) {
                meta.any { it.episodeTitle.isNotBlank() }
            } else {
                chapters.any {
                    episodeTitleOf(it, drama.title).isNotBlank()
                }
            }
        }
        val tvHasEpisodeTitles = isTv && hasEpisodeTitles
        val episodeGroups = remember(visible, chapterMeta) {
            val meta = chapterMeta
            if (meta != null) {
                episodeGroupsOf(visible) {
                    meta.getOrNull(it.index)?.group ?: "正片"
                }
            } else if (isTv) {
                // 预计算未到先平铺，到了再分组，不在主线程解析
                listOf("" to visible)
            } else {
                episodeGroupsOf(visible)
            }
        }
        val tvEpisodeGroups = if (isTv) episodeGroups else emptyList()
        val tvGrouped = tvEpisodeGroups.size > 1
        val episodeColumns = when {
            isTv && tvHasEpisodeTitles -> 4
            isTv -> 8
            maxWidth >= 840.dp -> 8
            maxWidth >= 600.dp -> 6
            maxWidth >= 340.dp -> 4
            else -> 3
        }
        // 选集分段（iOS 1-30 / 31-60 …）：每段 30 集
        val ranges = remember(visible, isTv) {
            visible.chunked(if (isTv) 20 else 30)
        }
        // 选集定位续播段：详情集数到达后把分段切到续播集
        // 所在段（旧版恒停 1-30 段，看第 80 集也要手动翻段
        // 才找得到继续看的那集）；同键只定位一次
        LaunchedEffect(
            drama.id, visible.size, resumeIndex, descending,
            chapterSeason, isTv,
        ) {
            if (visible.isEmpty() || resumeIndex < 0) {
                return@LaunchedEffect
            }
            val pos = visible.indexOfFirst {
                it.index == resumeIndex
            }
            if (pos < 0) return@LaunchedEffect
            val key = drama.id + "|" + chapterSeason + "|" +
                descending
            if (rangeLocatedKey != key) {
                rangeLocatedKey = key
                rangeIndex = pos / if (isTv) 20 else 30
            }
        }
        val safeRange = rangeIndex.coerceIn(0, maxOf(0, ranges.lastIndex))
        val rangedVisible = ranges.getOrElse(safeRange) { emptyList() }
        val episodeRows = remember(rangedVisible, episodeColumns) {
            rangedVisible.chunked(episodeColumns)
        }
        // 响应式（256）：宽屏/横屏/平板内容限宽居中，不按
        // 固定数值拉满；窄屏占满。边距随宽度分档。
        // 266 设备自适应边距：窄屏 12 / 常规 16 / 宽屏 24，
        // 不再所有设备写死 16 挤成一团或空得过分
        val pagePad = when {
            // TV 在全局 overscan(48) 内再垫 32，海报/选集不贴边
            isTv -> 32.dp
            maxWidth >= 600.dp -> 24.dp
            maxWidth >= 360.dp -> 16.dp
            else -> 12.dp
        }
        val navBottom = with(LocalDensity.current) {
            WindowInsets.navigationBars.getBottom(this).toDp()
        }
        // 286 封面缩小（旧 0.24/84-120 占高挤选集），宽屏仍封顶
        val contentMax = when {
            // TV 大屏放宽到 1100：旧 760 在 960dp 宽电视上
            // 只用中间一截、选集格被挤小
            isTv -> minOf(maxWidth, 1100.dp)
            maxWidth >= 840.dp -> 760.dp
            maxWidth >= 600.dp -> 640.dp
            else -> maxWidth
        }
        // 整页背景模糊染色：backdrop 横图优先高清（960 档），
        // 无横图才用竖封面 256 档；静态解码不随焦点换图
        val bgUrl = drama.backdropUrl.ifBlank { drama.coverUrl }
        if (bgUrl.isNotBlank()) {
            CoverImage(
                bgUrl, drama.title,
                Modifier.fillMaxSize(), blur = true,
                maxPixelSize = if (drama.backdropUrl.isNotBlank()) {
                    960
                } else {
                    256
                },
            )
            Box(
                Modifier.fillMaxSize().background(
                    MaterialTheme.colorScheme.background
                        .copy(alpha = if (isTv) 0.78f else 0.82f),
                ),
            )
        }
        LazyColumn(
            // 272 widthIn 顺序：先限宽再 fill，旧序 fillMaxSize
            // 先占满整屏、widthIn 在后不起作用，宽屏内容拉满
            Modifier.align(Alignment.TopCenter)
                .widthIn(max = contentMax).fillMaxSize()
        ) {
            item {
                if (isTv) {
                    // 电视详情（11.5）：大图背景头图 + 大号遥控钮，
                    // 选季/错误卡/选集与手机共用下方逻辑（格子放大）
                    Box(Modifier.padding(horizontal = pagePad, vertical = 12.dp)) {
                        TvDetailHeader(
                            drama = drama,
                            playTitle = fullPlayTitle,
                            totalChapters = chapters.size,
                            sourceName = sourceName,
                            danmakuEnabled = danmakuEnabled,
                            onPlay = {
                                when {
                                    !sourceInstalled -> playAt(resumeIndex)
                                    resumeIndex in chapters.indices ->
                                        playAt(resumeIndex)
                                    !loading -> onRetryDetail()
                                }
                            },
                            onPlayFromStart = {
                                if (chapters.isNotEmpty()) {
                                    onPlayAt(0, 0L)
                                }
                            },
                            onBack = onBack,
                            onOpenSearch = onOpenSearch,
                            onOpenResources = onOpenResources,
                            onOpenSettings = onOpenSettings,
                            playInitialFocus = !tvErrorVisible,
                            playFocusKey = drama.id to tvPlayReturnTick,
                        )
                    }
                } else {
                // 521 手机详情整宽竖版海报贴顶：coverUrl
                // 优先、backdrop 兜底，约 340dp；返回/分享
                // 悬浮海报上（带状态栏内边距，MainActivity
                // 详情分支已去状态栏垫），标题/元信息压
                // 图底渐变，收藏随标题行。TV 头部不变。
                val statusTop = with(LocalDensity.current) {
                    WindowInsets.statusBars
                        .getTop(this).toDp()
                }
                Box(
                    Modifier.fillMaxWidth().height(340.dp),
                ) {
                    CoverImage(
                        drama.coverUrl.ifBlank {
                            drama.backdropUrl
                        },
                        drama.title,
                        Modifier.fillMaxSize(),
                        blur = blurCover,
                        maxPixelSize = 720,
                        alignment = Alignment.TopCenter,
                    )
                    // 顶渐变衬悬浮钮/状态栏图标可读
                    Box(
                        Modifier.fillMaxWidth()
                            .height(110.dp)
                            .background(
                                Brush.verticalGradient(
                                    listOf(
                                        Color.Black.copy(
                                            alpha = 0.38f,
                                        ),
                                        Color.Transparent,
                                    ),
                                ),
                            ),
                    )
                    // 图底渐变衬标题/元信息
                    Box(
                        Modifier.align(Alignment.BottomCenter)
                            .fillMaxWidth().height(190.dp)
                            .background(
                                Brush.verticalGradient(
                                    listOf(
                                        Color.Transparent,
                                        Color.Black.copy(
                                            alpha = 0.82f,
                                        ),
                                    ),
                                ),
                            ),
                    )
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(
                                start = pagePad, end = pagePad,
                                top = statusTop + 8.dp,
                            ),
                        verticalAlignment =
                            Alignment.CenterVertically,
                    ) {
                        Box(
                            Modifier.size(44.dp)
                                .glassSurface(
                                    RoundedCornerShape(50),
                                    elevation = 2.dp,
                                )
                                .semantics {
                                    role = Role.Button
                                    contentDescription = "返回"
                                }
                                .clickable { onBack() },
                            contentAlignment = Alignment.Center,
                        ) {
                            LvIconView(
                                LvIcon.CHEVRON_LEFT,
                                size = 18.dp,
                                tint = Color.White,
                            )
                        }
                        Spacer(Modifier.weight(1f))
                        Box(
                            Modifier.size(44.dp)
                                .glassSurface(
                                    RoundedCornerShape(50),
                                    elevation = 2.dp,
                                )
                                .semantics {
                                    role = Role.Button
                                    contentDescription = "分享"
                                }
                                .clickable { onShare() },
                            contentAlignment = Alignment.Center,
                        ) {
                            LvIconView(
                                LvIcon.SHARE, size = 18.dp,
                                tint = Color.White,
                            )
                        }
                    }
                    Column(
                        Modifier.align(Alignment.BottomStart)
                            .fillMaxWidth()
                            .padding(
                                start = pagePad, end = pagePad,
                                bottom = 14.dp,
                            ),
                    ) {
                        Row(
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            Text(
                                drama.title.ifBlank { "短剧" },
                                fontSize = 24.sp,
                                lineHeight = 30.sp,
                                fontWeight = FontWeight.Bold,
                                color = Color.White,
                                maxLines = 2,
                                overflow =
                                    TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            Spacer(Modifier.width(4.dp))
                            Box(
                                Modifier.size(44.dp)
                                    .semantics {
                                        role = Role.Button
                                        contentDescription =
                                            if (isFavorite) {
                                                "取消收藏"
                                            } else {
                                                "收藏"
                                            }
                                        selected = isFavorite
                                    }
                                    .clickable {
                                        onToggleFavorite()
                                    },
                                contentAlignment =
                                    Alignment.Center,
                            ) {
                                LvIconView(
                                    if (isFavorite) {
                                        LvIcon.STAR_FILL
                                    } else {
                                        LvIcon.STAR
                                    },
                                    size = 20.dp,
                                    tint = Color.White,
                                )
                            }
                        }
                        val meta = listOf(
                            drama.score.takeIf {
                                it.isNotBlank()
                            }?.let { "★ $it" } ?: "",
                            drama.year,
                            DetailText.episodeBadge(
                                drama.finished, drama.remark,
                                maxOf(
                                    drama.totalEpisodes,
                                    chapters.size,
                                ),
                            ),
                        ).filter { it.isNotBlank() }
                            .joinToString(" · ")
                        if (meta.isNotBlank()) {
                            Spacer(Modifier.height(4.dp))
                            Text(
                                meta, fontSize = 13.sp,
                                color = Color.White.copy(
                                    alpha = 0.85f,
                                ),
                                maxLines = 1,
                                overflow =
                                    TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
                if (drama.desc.isNotBlank()) {
                    Spacer(Modifier.height(10.dp))
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(horizontal = pagePad),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Text(
                            drama.desc, fontSize = 13.sp,
                            lineHeight = 18.sp,
                            color = MaterialTheme
                                .colorScheme.onSurfaceVariant,
                            maxLines = if (expanded) {
                                Int.MAX_VALUE
                            } else {
                                2
                            },
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        if (expanded ||
                            drama.desc.length > 36
                        ) {
                            Text(
                                if (expanded) "收起" else "展开",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                color = primary,
                                modifier = Modifier
                                    .heightIn(min = 44.dp)
                                    .clickable {
                                        expanded = !expanded
                                    }
                                    .padding(
                                        start = 8.dp, end = 4.dp,
                                        top = 2.dp, bottom = 8.dp,
                                    ),
                            )
                        }
                    }
                }
                }
                Spacer(Modifier.height(8.dp))
                // 330 选季整合一行：跨条目各季（点季换条目重拉）
                // 与单条目内章节 season 分组（点季筛集）合并到
                // 同一个「选季」一行，不再上下两行重复；同名季
                // 只留跨条目那个（章节分组同名项去重）。
                val crossLabels = crossSeasons
                    .map { it.label.trim() }.toSet()
                val extraChapterSeasons = if (chapterSeasons.size > 1) {
                    chapterSeasons.filter { it.trim() !in crossLabels }
                } else {
                    emptyList()
                }
                if (crossSeasons.size >= 2 ||
                    chapterSeasons.size > 1
                ) {
                    Column(Modifier.padding(horizontal = pagePad)) {
                        Text("选季", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.height(8.dp))
                        LazyRow(
                            Modifier.padding(vertical = 2.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            items(crossSeasons, key = { "cross:" + it.season }) { entry ->
                                GlassChip(
                                    entry.label,
                                    selected = entry.drama.id == drama.id, small = true,
                                ) {
                                    if (entry.drama.id != drama.id) {
                                        // 切季清上一季的页内状态（iOS switchSeason）
                                        downloadMode = false
                                        queuedIndices = emptySet()
                                        localNotice = null
                                        descending = false
                                        onSwitchSeason(entry.drama)
                                    }
                                }
                            }
                            items(extraChapterSeasons, key = { "chapter:$it" }) { s ->
                                GlassChip(s, selected = s == chapterSeason, small = true) {
                                    chapterSeason = s
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                }
                // 错误卡（3.9）：摘要折叠 + 分类提示 + 展开全文 + 重试，
                // 原文一字不删（iOS errorNotice）
                if (!errorText.isNullOrBlank() && !(isTv && errorDismissed)) {
                    val summary = DetailText.errorSummary(errorText)
                    val collapsible = summary != errorText
                    val hint = DetailText.classifyHint(errorText)
                    if (isTv) {
                        // TV 错误态紧凑卡：限宽 640 不再整屏粉卡，
                        // 实体深色底（恒深色，不跟浅色主题走），
                        // 红字标题小一号；重试白胶囊带焦点环且
                        // 出错时初始焦点落重试，「知道了」并排收起
                        Box(
                            Modifier.fillMaxWidth().padding(horizontal = pagePad),
                        ) {
                            Column(
                                Modifier.widthIn(max = 640.dp).fillMaxWidth()
                                    .background(
                                        Color(0xFF2B2126),
                                        RoundedCornerShape(14.dp),
                                    )
                                    .padding(horizontal = 16.dp, vertical = 12.dp),
                            ) {
                                Text(
                                    if (errorExpanded || !collapsible) {
                                        errorText
                                    } else {
                                        summary
                                    },
                                    fontSize = 13.sp, lineHeight = 17.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = Color(0xFFFF8A80),
                                )
                                if (hint != null) {
                                    Spacer(Modifier.height(4.dp))
                                    Text(
                                        hint, fontSize = 12.sp, lineHeight = 16.sp,
                                        color = Color.White.copy(alpha = 0.65f),
                                    )
                                }
                                Row(
                                    Modifier.padding(top = 10.dp),
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        "重试",
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = Color.Black,
                                        modifier = Modifier
                                            .tvInitialFocus(errorText)
                                            // 白底重试钮传黑框
                                            .tvFocusHighlight(
                                                RoundedCornerShape(50),
                                                focusedBorderColor =
                                                    Color.Black
                                                        .copy(alpha = 0.85f),
                                            )
                                            .background(Color.White, RoundedCornerShape(50))
                                            .semantics {
                                                role = Role.Button
                                                contentDescription = "重试加载详情"
                                            }
                                            .clickable { onRetryDetail() }
                                            .padding(horizontal = 22.dp, vertical = 9.dp),
                                    )
                                    Text(
                                        "知道了",
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = Color.White,
                                        modifier = Modifier
                                            .tvFocusHighlight(RoundedCornerShape(50))
                                            .background(
                                                Color.White.copy(alpha = 0.14f),
                                                RoundedCornerShape(50),
                                            )
                                            .semantics {
                                                role = Role.Button
                                                contentDescription = "知道了，收起错误提示"
                                            }
                                            .clickable { errorDismissed = true }
                                            .padding(horizontal = 22.dp, vertical = 9.dp),
                                    )
                                    if (collapsible) {
                                        Text(
                                            if (errorExpanded) "收起" else "展开全文",
                                            fontSize = 13.sp,
                                            fontWeight = FontWeight.Medium,
                                            color = Color(0xFFFF8A80).copy(alpha = 0.85f),
                                            modifier = Modifier
                                                .tvFocusHighlight(RoundedCornerShape(50))
                                                .semantics {
                                                    role = Role.Button
                                                    contentDescription =
                                                        if (errorExpanded) {
                                                            "收起错误全文"
                                                        } else {
                                                            "展开错误全文"
                                                        }
                                                }
                                                .clickable {
                                                    errorExpanded = !errorExpanded
                                                }
                                                .padding(horizontal = 14.dp, vertical = 9.dp),
                                        )
                                    }
                                }
                            }
                        }
                    } else Column(
                        Modifier.fillMaxWidth().padding(horizontal = pagePad)
                            .glassSurface(RoundedCornerShape(16.dp), elevation = 2.dp)
                            .background(
                                Color.Red.copy(alpha = 0.08f),
                                RoundedCornerShape(16.dp),
                            )
                            .padding(12.dp),
                    ) {
                        Text(
                            if (errorExpanded || !collapsible) errorText else summary,
                            fontSize = 13.sp, color = Color.Red,
                        )
                        if (hint != null) {
                            Spacer(Modifier.height(8.dp))
                            Text(
                                hint, fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Row(
                            Modifier.padding(top = 8.dp),
                            horizontalArrangement = Arrangement.spacedBy(16.dp),
                        ) {
                            if (collapsible) {
                                Text(
                                    if (errorExpanded) "收起" else "展开全文",
                                    fontSize = 12.sp, fontWeight = FontWeight.Medium,
                                    color = Color.Red.copy(alpha = 0.8f),
                                    modifier = Modifier
                                        .tvFocusHighlight(RoundedCornerShape(6.dp))
                                        .heightIn(min = 44.dp)
                                        .clickable { errorExpanded = !errorExpanded }
                                        .padding(horizontal = 4.dp, vertical = 8.dp),
                                )
                            }
                            Text(
                                "重试",
                                fontSize = 12.sp, fontWeight = FontWeight.Medium,
                                color = primary,
                                modifier = Modifier
                                    .tvFocusHighlight(RoundedCornerShape(6.dp))
                                    .heightIn(min = 44.dp)
                                    .clickable { onRetryDetail() }
                                    .padding(horizontal = 4.dp, vertical = 8.dp),
                            )
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                }
                if (!notice.isNullOrBlank()) {
                    Text(
                        notice, fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.fillMaxWidth().padding(horizontal = pagePad)
                            .glassSurface(RoundedCornerShape(16.dp), elevation = 2.dp)
                            .background(primary.copy(alpha = 0.08f), RoundedCornerShape(16.dp))
                            .padding(12.dp),
                    )
                    Spacer(Modifier.height(8.dp))
                }
                // 521 演职行（手机，选集上方）：有照片
                // 52 圆头像+名字，没照片只名字胶囊、
                // 不挂灰头像；无演职整行不出现。TV 不显。
                if (!isTv && actors.isNotEmpty()) {
                    Column(Modifier.padding(horizontal = pagePad)) {
                        Text(
                            "演职", fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme
                                .colorScheme.onSurface,
                        )
                        Spacer(Modifier.height(8.dp))
                        LazyRow(
                            horizontalArrangement =
                                Arrangement.spacedBy(12.dp),
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            itemsIndexed(
                                actors.take(20),
                                key = { index, actor ->
                                    "$index:" + actor.name
                                },
                            ) { _, actor ->
                                if (actor.photoUrl.isNotBlank()) {
                                    Column(
                                        Modifier.width(64.dp),
                                        horizontalAlignment =
                                            Alignment
                                                .CenterHorizontally,
                                    ) {
                                        CoverImage(
                                            actor.photoUrl,
                                            actor.name,
                                            Modifier.size(52.dp)
                                                .clip(
                                                    RoundedCornerShape(
                                                        50,
                                                    ),
                                                ),
                                            maxPixelSize = 160,
                                        )
                                        Spacer(
                                            Modifier.height(4.dp),
                                        )
                                        Text(
                                            actor.name,
                                            fontSize = 12.sp,
                                            maxLines = 1,
                                            overflow =
                                                TextOverflow
                                                    .Ellipsis,
                                        )
                                    }
                                } else {
                                    Box(
                                        Modifier
                                            .glassSurface(
                                                RoundedCornerShape(
                                                    50,
                                                ),
                                                elevation = 2.dp,
                                            )
                                            .padding(
                                                horizontal = 14.dp,
                                                vertical = 8.dp,
                                            ),
                                        contentAlignment =
                                            Alignment.Center,
                                    ) {
                                        Text(
                                            actor.name,
                                            fontSize = 13.sp,
                                            maxLines = 1,
                                        )
                                    }
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(14.dp))
                }
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = pagePad),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        when {
                            // TV 集数未到不直显 0：加载态文案，
                            // 超时认暂无后只显「选集」不带 0
                            isTv && chapters.isEmpty() &&
                                !tvEmptyTimedOut &&
                                errorText.isNullOrBlank() ->
                                "选集（加载中…）"
                            isTv -> "选集"
                            downloadMode ->
                                "下载选集（${chapters.size}）"
                            else -> "选集（${chapters.size}）"
                        },
                        fontSize = if (isTv) 19.sp else 17.sp, fontWeight = FontWeight.Bold,
                        // 收口 onSurface：TV 深色白字/浅色黑字随主题翻
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                    Spacer(Modifier.weight(1f))
                    // 275 下载入口从底部胶囊挪到选集标题行，
                    // 与正倒序并排：点按开关下载选集模式，
                    // 长按下载全集（既有能力保留）
                    if (!isTv && chapters.isNotEmpty()) {
                        Box(
                            Modifier.size(44.dp)
                                .tvFocusHighlight(RoundedCornerShape(50))
                                .semantics {
                                    role = Role.Button
                                    contentDescription = if (downloadMode) {
                                        "完成下载选集"
                                    } else {
                                        "下载选集，长按下载全集"
                                    }
                                    selected = downloadMode
                                }
                                .combinedClickable(
                                    onClick = {
                                        downloadMode = !downloadMode
                                        localNotice = if (downloadMode) {
                                            "点选集数下载"
                                        } else {
                                            null
                                        }
                                    },
                                    onLongClick = { onDownloadAll() },
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            LvIconView(
                                if (downloadMode) {
                                    LvIcon.CHECK
                                } else {
                                    LvIcon.DOWNLOAD
                                },
                                size = 19.dp,
                                // primary 即 onSurface，深浅自动翻
                                tint = primary,
                            )
                        }
                    }
                    // 下载全集可见入口：旧版只挂下载图标长按，
                    // 遥控长按确认触发不了，TV 上等于不存在。
                    // 下载模式内摆胶囊，点按即全集（手机长按保留）
                    if (!isTv && downloadMode && chapters.isNotEmpty()) {
                        Box(
                            Modifier.heightIn(min = 44.dp)
                                .tvFocusHighlight(RoundedCornerShape(50))
                                .glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                                .semantics {
                                    role = Role.Button
                                    contentDescription = "下载全集"
                                }
                                .clickable {
                                    localNotice = "已加入下载全集"
                                    onDownloadAll()
                                }
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                "下载全集", fontSize = 14.sp,
                                fontWeight = FontWeight.Medium, maxLines = 1,
                            )
                        }
                    }
                    // 正倒序整钮可聚焦：胶囊底+文字一体，焦点框
                    // 框整钮，不再像落在旁边下载小图标上
                    Box(
                        Modifier.heightIn(min = 44.dp)
                            .tvFocusHighlight(RoundedCornerShape(50))
                            .then(
                                if (isTv) {
                                    Modifier.background(
                                        MaterialTheme.colorScheme
                                            .onSurface
                                            .copy(alpha = 0.14f),
                                        RoundedCornerShape(50),
                                    )
                                } else {
                                    Modifier
                                }
                            )
                            .semantics {
                                role = Role.Button
                                contentDescription =
                                    if (descending) "倒序，点击切正序"
                                    else "正序，点击切倒序"
                            }
                            .clickable { descending = !descending; rangeIndex = 0 }
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            if (descending) "倒序" else "正序",
                            fontSize = if (isTv) 15.sp else 13.sp,
                            fontWeight = FontWeight.Medium,
                            color = primary,
                        )
                    }
                }
                if (ranges.size > 1 && !(isTv && (tvGrouped || tvHasEpisodeTitles))) {
                    // 272 分段横滑 LazyRow：集数多时不再多行
                    // FlowRow 占高挤选集
                    LazyRow(
                        Modifier.fillMaxWidth(),
                        contentPadding = androidx.compose.foundation.layout.PaddingValues(
                            horizontal = pagePad,
                        ),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        itemsIndexed(ranges) { i, range ->
                            val first = range.first().value.episodeLabel
                                .ifBlank { "${range.first().index + 1}" }
                            val last = range.last().value.episodeLabel
                                .ifBlank { "${range.last().index + 1}" }
                            Box(
                                Modifier.heightIn(min = 44.dp)
                                    .tvFocusHighlight(RoundedCornerShape(50))
                                    .glassSurface(RoundedCornerShape(50), elevation = 2.dp)
                                    .then(
                                        if (i == safeRange) Modifier.background(
                                            MaterialTheme.colorScheme.onSurface
                                                .copy(alpha = 0.10f),
                                            RoundedCornerShape(50),
                                        ) else Modifier
                                    )
                                    .semantics {
                                        role = Role.Button
                                        selected = i == safeRange
                                        contentDescription = "选集 $first 到 $last"
                                    }
                                    .clickable { rangeIndex = i }
                                    .padding(horizontal = 14.dp, vertical = 8.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    "$first-$last", fontSize = 14.sp,
                                    fontWeight = if (i == safeRange) {
                                        FontWeight.SemiBold
                                    } else FontWeight.Normal,
                                    maxLines = 1,
                                )
                            }
                        }
                    }
                    Spacer(Modifier.height(6.dp))
                } else {
                    Spacer(Modifier.height(6.dp))
                }
            }
            if ((loading || (isTv && errorText.isNullOrBlank() &&
                    !tvEmptyTimedOut)) && chapters.isEmpty()
            ) {
                item {
                    Column(
                        Modifier.fillMaxWidth()
                            .padding(horizontal = pagePad, vertical = 32.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        CircularProgressIndicator()
                        Spacer(Modifier.height(10.dp))
                        Text(
                            "加载中…", fontSize = 13.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                }
            } else if (chapters.isEmpty()) {
                // 1.1.4 chapters 空：明示不补假集，给重试
                // （源短缓存后重拉真实集数），TV 焦点可达
                item {
                    Column(
                        Modifier.fillMaxWidth().padding(
                            horizontal = pagePad, vertical = 24.dp,
                        ),
                        horizontalAlignment =
                            Alignment.CenterHorizontally,
                    ) {
                        Text(
                            "暂无集数",
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme
                                .onSurface,
                        )
                        Spacer(Modifier.height(6.dp))
                        Text(
                            "官方未返回真实集数，不补假集，可重试加载",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                        Spacer(Modifier.height(14.dp))
                        Text(
                            "重试加载选集",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Color.Black,
                            modifier = Modifier
                                .tvFocusHighlight(
                                    RoundedCornerShape(50),
                                    focusedBorderColor =
                                        Color.Black.copy(
                                            alpha = 0.85f,
                                        ),
                                )
                                .background(
                                    Color.White,
                                    RoundedCornerShape(50),
                                )
                                .semantics {
                                    role = Role.Button
                                    contentDescription =
                                        "重试加载选集"
                                }
                                .clickable { onRetryDetail() }
                                .padding(
                                    horizontal = 22.dp,
                                    vertical = 9.dp,
                                ),
                        )
                    }
                }
            } else {
                if (isTv && (tvGrouped || tvHasEpisodeTitles)) {
                    // TV 分组/集名形态：按组分段（组标题+宽卡行），
                    // 不走 30 集分段，整组懒加载行
                    tvEpisodeGroups.forEach { (groupName, groupItems) ->
                        if (tvGrouped) {
                            item(key = "epgroup:$groupName") {
                                Row(
                                    Modifier.fillMaxWidth()
                                        .padding(
                                            start = pagePad, end = pagePad,
                                            top = 14.dp, bottom = 8.dp,
                                        ),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        groupName,
                                        fontSize = 17.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = MaterialTheme
                                            .colorScheme.onSurface,
                                    )
                                    Spacer(Modifier.width(8.dp))
                                    Text(
                                        "${groupItems.size} 集",
                                        fontSize = 13.sp,
                                        color = MaterialTheme
                                            .colorScheme
                                            .onSurfaceVariant,
                                    )
                                }
                            }
                        }
                        itemsIndexed(
                            groupItems.chunked(episodeColumns),
                            key = { _, row -> "ep:${row.first().index}" },
                        ) { rowIndex, row ->
                            EpisodeCellRow(
                                row = row,
                                columns = episodeColumns,
                                isTv = true,
                                pagePad = pagePad,
                                topPad = if (rowIndex == 0) 0.dp else 8.dp,
                                resumeIndex = resumeIndex,
                                hasHistory = hasHistory,
                                historyIndex = historyIndex,
                                historyFinished = finished,
                                seriesFinished = drama.finished,
                                historyEpisodeNumber = historyEpisodeNumber,
                                downloadMode = downloadMode,
                                queuedIndices = queuedIndices,
                                hasTitles = tvHasEpisodeTitles,
                                dramaTitle = drama.title,
                                resumePositionMs = lastPositionMs,
                                resumeDurationMs = lastDurationMs,
                                totalChapters = chapters.size,
                                onEpisodeClick = { index ->
                                    if (downloadMode) {
                                        enqueueDownload(index)
                                    } else {
                                        playAt(index)
                                    }
                                },
                                onEpisodeLongClick = { enqueueDownload(it) },
                            )
                        }
                    }
                } else {
                itemsIndexed(
                    episodeRows,
                    key = { _, row -> row.first().index },
                ) { rowIndex, row ->
                    EpisodeCellRow(
                        row = row,
                        columns = episodeColumns,
                        isTv = isTv,
                        pagePad = pagePad,
                        topPad = if (rowIndex == 0) 0.dp
                            else if (isTv) 6.dp else 8.dp,
                        resumeIndex = resumeIndex,
                        hasHistory = hasHistory,
                        historyIndex = historyIndex,
                        historyFinished = finished,
                        seriesFinished = drama.finished,
                        historyEpisodeNumber = historyEpisodeNumber,
                        downloadMode = downloadMode,
                        queuedIndices = queuedIndices,
                        hasTitles = false,
                        dramaTitle = drama.title,
                        resumePositionMs = lastPositionMs,
                        resumeDurationMs = lastDurationMs,
                        totalChapters = chapters.size,
                        onEpisodeClick = { index ->
                            if (downloadMode) {
                                enqueueDownload(index)
                            } else {
                                playAt(index)
                            }
                        },
                        onEpisodeLongClick = { enqueueDownload(it) },
                    )
                }
                }
            }
            // 521 资料块（手机，选集下方）：格子与选集
            // 格同 glassSurface/同圆角 16/同高 48，
            // 不套白卡；字段年份/评分/集数/来源/标签，
            // 空值过滤，全空整块不出现。TV 不显。
            if (!isTv) {
                val episodeCount = maxOf(
                    drama.totalEpisodes, chapters.size,
                )
                val infoFields = listOf(
                    "年份" to drama.year,
                    "评分" to drama.score,
                    "集数" to if (episodeCount > 0) {
                        "${episodeCount}集"
                    } else {
                        ""
                    },
                    "来源" to sourceName,
                    "标签" to drama.tags
                        .filter { it.isNotBlank() }
                        .joinToString("、"),
                ).filter { it.second.isNotBlank() }
                if (infoFields.isNotEmpty()) {
                    item(key = "detail-info") {
                        Column(
                            Modifier.padding(
                                horizontal = pagePad,
                            ),
                        ) {
                            Spacer(Modifier.height(16.dp))
                            Text(
                                "资料", fontSize = 17.sp,
                                fontWeight = FontWeight.Bold,
                                color = MaterialTheme
                                    .colorScheme.onSurface,
                            )
                            Spacer(Modifier.height(8.dp))
                            infoFields.chunked(episodeColumns)
                                .forEachIndexed { rowIndex, row ->
                                    if (rowIndex > 0) {
                                        Spacer(
                                            Modifier.height(8.dp),
                                        )
                                    }
                                    Row(
                                        Modifier.fillMaxWidth(),
                                        horizontalArrangement =
                                            Arrangement
                                                .spacedBy(8.dp),
                                    ) {
                                        row.forEach { (label, value) ->
                                            Column(
                                                Modifier.weight(1f)
                                                    .height(48.dp)
                                                    .glassSurface(
                                                        RoundedCornerShape(
                                                            16.dp,
                                                        ),
                                                        elevation =
                                                            2.dp,
                                                    )
                                                    .padding(
                                                        horizontal =
                                                            8.dp,
                                                        vertical =
                                                            6.dp,
                                                    ),
                                                verticalArrangement =
                                                    Arrangement
                                                        .Center,
                                            ) {
                                                Text(
                                                    label,
                                                    fontSize = 10.sp,
                                                    lineHeight =
                                                        12.sp,
                                                    color = MaterialTheme
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                                    maxLines = 1,
                                                )
                                                Text(
                                                    value,
                                                    fontSize = 13.sp,
                                                    lineHeight =
                                                        16.sp,
                                                    fontWeight =
                                                        FontWeight
                                                            .SemiBold,
                                                    maxLines = 1,
                                                    overflow =
                                                        TextOverflow
                                                            .Ellipsis,
                                                )
                                            }
                                        }
                                        repeat(
                                            episodeColumns -
                                                row.size,
                                        ) {
                                            Spacer(
                                                Modifier.weight(1f),
                                            )
                                        }
                                    }
                                }
                        }
                    }
                }
            }
            if (isTv && related.isNotEmpty()) {
                item(key = "related") {
                    Column(Modifier.padding(horizontal = pagePad)) {
                        Spacer(Modifier.height(22.dp))
                        Text(
                            "相关推荐 · 最新优先",
                            fontSize = 18.sp, fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        Spacer(Modifier.height(10.dp))
                        LazyRow(
                            horizontalArrangement =
                                Arrangement.spacedBy(12.dp),
                            contentPadding =
                                androidx.compose.foundation.layout
                                    .PaddingValues(vertical = 6.dp),
                        ) {
                            items(related, key = { "rel:" + it.id }) { rel ->
                                Column(Modifier.width(180.dp)) {
                                    DramaCard(
                                        rel, tvLandscape = true,
                                        tvOverlaySub = listOf(
                                            DetailText.episodeBadge(
                                                rel.finished,
                                                rel.remark,
                                                rel.totalEpisodes,
                                            ),
                                            rel.score.takeIf {
                                                it.isNotBlank()
                                            }?.let { "★ $it" } ?: "",
                                            rel.year,
                                        ).filter { it.isNotBlank() }
                                            .joinToString(" · "),
                                    ) { onOpenRelated(rel) }
                                }
                            }
                        }
                    }
                }
            }
            item {
                // 266 底部避让按设备算：双胶囊高约 52 + 上下
                // 间距 16 + 导航栏 inset，末行选集不被遮挡，
                // 也不再写死 112 在手势条设备上空一大截
                // 521 最下空白收掉：手机只留继续播放
                // 胶囊本体高（约 60）+导航栏+4 间距，
                // 末行资料/选集不被遮也不空一大截
                Spacer(Modifier.height(if (isTv) 56.dp else 64.dp + navBottom))
            }
        }
      }
        // 275 底部只剩主播放胶囊：PLAY 图标 + 固定「继续播放」，
        // 下载入口已挪选集标题行。完整标题（集号/进度/状态）
        // 进 semantics，无障碍读全；点击逻辑不变（源不可用/
        // 续播集/失败重试三路照旧）
        // TV 播放钮在信息区，不再悬浮压选集（真机反馈）
        if (!isTv) Row(
            // 266 宽屏与内容同宽居中，不拉满整屏
            Modifier.align(Alignment.BottomCenter).lvEntrance()
                .widthIn(max = if (isTv) 1100.dp else 760.dp).fillMaxWidth()
                .navigationBarsPadding()
                // 521 贴底：底距收到 6（导航栏垫在外）
                .padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 6.dp)
                .tvInitialFocus(drama.id)
                .tvFocusHighlight(RoundedCornerShape(50))
                // 521 clear 玻璃近似：去 solid，dense+
                // specular+主题 tint，透出底下内容
                .glassSurface(RoundedCornerShape(50), elevation = 8.dp, specular = true, dense = true)
                .background(
                    MaterialTheme.colorScheme.primary
                        .copy(alpha = 0.14f),
                    RoundedCornerShape(50),
                )
                .semantics {
                    role = Role.Button
                    contentDescription = fullPlayTitle
                }
                .clickable {
                    when {
                        !sourceInstalled -> playAt(resumeIndex)
                        resumeIndex in chapters.indices ->
                            playAt(resumeIndex)
                        !loading -> onRetryDetail()
                    }
                }
                .padding(vertical = 12.dp),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            LvIconView(
                LvIcon.PLAY, size = 15.dp,
                tint = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.width(6.dp))
            Text(
                "继续播放",
                fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** 章节季分组标记：优先 UiChapter.season，空时从模块原始 JSON 兜底。 */
private fun chapterSeasonOf(chapter: UiChapter): String {
    if (chapter.season.isNotBlank()) return chapter.season
    if (chapter.rawJson.isBlank()) return ""
    return runCatching {
        val value = JSONObject(chapter.rawJson).opt("season")
        when (value) {
            is String -> value.trim()
            is Number -> if (value.toDouble() % 1.0 == 0.0) {
                value.toLong().toString()
            } else {
                value.toString()
            }
            else -> ""
        }
    }.getOrDefault("")
}

/** 章节是否 VIP 集（模块原始 JSON vip 标记，同 iOS chapter.raw["vip"]）。 */
private fun chapterIsVip(chapter: UiChapter): Boolean {
    if (chapter.rawJson.isBlank()) return false
    return runCatching {
        JSONObject(chapter.rawJson).opt("vip") == true
    }.getOrDefault(false)
}

/**
 * 选集一行格子。TV：当前集（续播集）实心底反字高亮、已看集
 * 降透明度；源有集名时宽卡两行（第X集 + 集名省略），无集名
 * 只显数字。手机保持原玻璃格形态。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun EpisodeCellRow(
    row: List<IndexedValue<UiChapter>>,
    columns: Int,
    isTv: Boolean,
    pagePad: androidx.compose.ui.unit.Dp,
    topPad: androidx.compose.ui.unit.Dp,
    resumeIndex: Int,
    hasHistory: Boolean = false,
    historyIndex: Int = -1,
    historyFinished: Boolean = false,
    seriesFinished: Boolean = false,
    historyEpisodeNumber: Int?,
    downloadMode: Boolean,
    queuedIndices: Set<Int>,
    hasTitles: Boolean,
    dramaTitle: String,
    resumePositionMs: Long = 0L,
    resumeDurationMs: Long = 0L,
    totalChapters: Int = 0,
    onEpisodeClick: (Int) -> Unit,
    onEpisodeLongClick: (Int) -> Unit,
) {
    val primary = MaterialTheme.colorScheme.onSurface
    // 当前集实心底的反色（深色近黑/浅色白）：字与焦点框用
    val surface = MaterialTheme.colorScheme.surface
    Row(
        Modifier.fillMaxWidth()
            .padding(start = pagePad, end = pagePad, top = topPad),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        row.forEach { (index, chapter) ->
            // 状态不串集：当前集只在有历史时标续播目标；
            // 历史集本身认 historyIndex（手机高亮同口径，
            // 不再拿可能对不上的 lastChapterIndex 原样标）
            val isLast = index == historyIndex
            val isCurrent = isTv && hasHistory &&
                index == resumeIndex
            val episodeNumber = chapter.episodeLabel.trim().toIntOrNull()
            val watched = isTv && historyEpisodeNumber != null &&
                episodeNumber != null &&
                (episodeNumber < historyEpisodeNumber ||
                    (historyFinished && index == historyIndex))
            val queued = index in queuedIndices
            val shape = RoundedCornerShape(if (isTv) 10.dp else 16.dp)
            val episodeTitle = if (hasTitles) {
                episodeTitleOf(chapter, dramaTitle)
            } else {
                ""
            }
            Box(
                Modifier.weight(1f)
                    .height(
                        when {
                            // TV 详情一屏：集格压高，头部+选集
                            // 首行同屏可见，不滚屏才找得到集
                            isTv && hasTitles -> 60.dp
                            isTv -> 56.dp
                            else -> 48.dp
                        }
                    )
                    .tvFocusHighlight(
                        shape,
                        // 当前集实心底传反色框，其余传
                        // onSurface 框，深浅两档都拉开
                        focusedBorderColor = if (isCurrent) {
                            surface.copy(alpha = 0.85f)
                        } else {
                            primary.copy(alpha = 0.95f)
                        },
                        focusedScale = if (hasTitles) 1.04f else 1.06f,
                    )
                    .then(
                        when {
                            // 当前集实心底随深浅翻：深色白底
                            // 黑字、浅色黑底白字
                            isCurrent -> Modifier.clip(shape)
                                .background(
                                    androidx.compose.ui.graphics
                                        .Color(0xFF22C55E),
                                )
                            isTv -> Modifier.clip(shape)
                                .background(primary.copy(alpha = 0.10f))
                            isLast -> Modifier.clip(shape)
                                .background(primary.copy(alpha = 0.12f))
                            else -> Modifier.glassSurface(shape, elevation = 2.dp)
                        }
                    )
                    .semantics {
                        role = Role.Button
                        contentDescription = buildString {
                            append("第 ${chapter.episodeLabel.ifBlank { "${index + 1}" }} 集")
                            if (episodeTitle.isNotBlank()) append(" $episodeTitle")
                            if (isCurrent) append("，当前集")
                            if (watched) append("，已看")
                        }
                        selected = isCurrent || isLast
                    }
                    .combinedClickable(
                        onClick = { onEpisodeClick(index) },
                        // TV 下载已删：长按确认不许再触发下载
                        onLongClick = if (isTv) {
                            null
                        } else {
                            { onEpisodeLongClick(index) }
                        },
                    )
                    .padding(horizontal = if (hasTitles) 14.dp else 4.dp),
                contentAlignment = if (hasTitles) {
                    Alignment.CenterStart
                } else {
                    Alignment.Center
                },
            ) {
                val mainColor = when {
                    isCurrent -> androidx.compose.ui.graphics.Color.White
                    isTv && watched -> primary.copy(alpha = 0.45f)
                    else -> primary
                }
                if (hasTitles) {
                    Column {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                "第 ${chapter.episodeLabel.ifBlank { "${index + 1}" }} 集",
                                fontSize = 15.sp, maxLines = 1,
                                fontWeight = FontWeight.Bold,
                                color = mainColor,
                            )
                            if (isCurrent &&
                                index == historyIndex &&
                                !historyFinished
                            ) {
                                Text(
                                    "继续",
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = primary,
                                    modifier = Modifier
                                        .background(
                                            surface.copy(alpha = 0.75f),
                                            RoundedCornerShape(50),
                                        )
                                        .padding(horizontal = 6.dp, vertical = 1.dp),
                                )
                            } else if (watched) {
                                Text(
                                    "已看",
                                    fontSize = 11.sp,
                                    color = primary.copy(alpha = 0.45f),
                                )
                            }
                            if (downloadMode) {
                                LvIconView(
                                    if (queued) LvIcon.CHECK else LvIcon.DOWNLOAD,
                                    size = 12.dp,
                                    tint = mainColor,
                                )
                            }
                        }
                        if (episodeTitle.isNotBlank()) {
                            Spacer(Modifier.height(3.dp))
                            Text(
                                episodeTitle,
                                fontSize = 13.sp, maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                color = when {
                                    isCurrent -> surface.copy(alpha = 0.65f)
                                    watched -> primary.copy(alpha = 0.40f)
                                    else -> primary.copy(alpha = 0.72f)
                                },
                            )
                        }
                    }
                } else if (isTv) {
                    // TV 预览选集卡：第X集 + 状态（已看完/
                    // 继续看时间+进度条/新集）
                    Column(
                        horizontalAlignment =
                            Alignment.CenterHorizontally,
                    ) {
                        Text(
                            "第 ${chapter.episodeLabel.ifBlank { "${index + 1}" }} 集",
                            fontSize = 16.sp, maxLines = 1,
                            fontWeight = FontWeight.Bold,
                            color = mainColor,
                        )
                        val status = when {
                            // 继续看只挂历史集本身，看完后
                            // 下一集显「下一集」不串进度
                            index == historyIndex &&
                                !historyFinished &&
                                resumePositionMs > 0 ->
                                "继续看 %02d:%02d".format(
                                    resumePositionMs / 60000,
                                    (resumePositionMs / 1000) % 60,
                                )
                            watched -> "已看完"
                            isCurrent && historyFinished ->
                                "下一集"
                            // 完结剧最后一集不挂「新集」
                            index == totalChapters - 1 &&
                                totalChapters > 1 &&
                                !seriesFinished -> "新集"
                            else -> ""
                        }
                        if (status.isNotBlank()) {
                            Spacer(Modifier.height(3.dp))
                            Text(
                                status, fontSize = 12.sp, maxLines = 1,
                                color = mainColor.copy(alpha = 0.8f),
                            )
                        }
                        if (index == historyIndex &&
                            !historyFinished &&
                            resumeDurationMs > 0 &&
                            resumePositionMs > 0
                        ) {
                            Spacer(Modifier.height(5.dp))
                            Box(
                                Modifier.fillMaxWidth(0.8f)
                                    .height(4.dp)
                                    .clip(RoundedCornerShape(50))
                                    .background(
                                        mainColor.copy(alpha = 0.35f),
                                    ),
                            ) {
                                Box(
                                    Modifier.fillMaxWidth(
                                        (resumePositionMs.toFloat() /
                                            resumeDurationMs)
                                            .coerceIn(0f, 1f),
                                    ).height(4.dp)
                                        .background(mainColor),
                                )
                            }
                        }
                    }
                } else {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (downloadMode) {
                            LvIconView(
                                if (queued) LvIcon.CHECK else LvIcon.DOWNLOAD,
                                size = 11.dp,
                                tint = if (queued && !isTv) {
                                    primary
                                } else {
                                    mainColor
                                },
                            )
                        }
                        Text(
                            chapter.episodeLabel.ifBlank { "${index + 1}" },
                            fontSize = 15.sp, maxLines = 1,
                            fontWeight = if (isCurrent || isLast) {
                                FontWeight.Bold
                            } else {
                                FontWeight.Normal
                            },
                            color = mainColor,
                        )
                    }
                }
            }
        }
        repeat(columns - row.size) {
            Spacer(Modifier.weight(1f))
        }
    }
}

/**
 * 集名：源 title 去掉「第X集/EPx/纯数字」等集号前缀后剩下的
 * 才是真集名；只剩集号或与剧名相同视为无集名。
 */
private fun episodeTitleOf(chapter: UiChapter, dramaTitle: String): String {
    var title = chapter.title.trim()
    if (title.isBlank() || title == dramaTitle.trim()) return ""
    title = title
        .replace(Regex("^第\\s*\\d+\\s*[集期话回]\\s*[:：·\\-—_ ]*"), "")
        .replace(Regex("^(?i)EP\\s*\\d+\\s*[:：·\\-—_ ]*"), "")
        .replace(Regex("^\\d+\\s*[:：·\\-—_]\\s*"), "")
        .trim()
    if (title.isBlank()) return ""
    if (title == chapter.episodeLabel.trim()) return ""
    if (title.matches(Regex("^第?\\s*\\d+\\s*[集期话回]?$"))) return ""
    if (title == dramaTitle.trim()) return ""
    return title
}

/**
 * 选集分组（正片/花絮/加更…）：优先源原始 JSON 的分组/类型
 * 字段；无字段时按集名里的明确标记（花絮/加更/预告/特辑等）
 * 归组，其余正片。只有一个组时返回单组（调用方不显组标题，
 * 即平铺）。组序：正片在前，其余按首次出现序。
 */
private fun episodeGroupsOf(
    visible: List<IndexedValue<UiChapter>>,
    precomputedGroup: ((IndexedValue<UiChapter>) -> String)? = null,
): List<Pair<String, List<IndexedValue<UiChapter>>>> {
    if (visible.isEmpty()) return emptyList()
    if (precomputedGroup != null) {
        val grouped = LinkedHashMap<
            String, MutableList<IndexedValue<UiChapter>>>()
        for (item in visible) {
            grouped.getOrPut(precomputedGroup(item)) {
                mutableListOf()
            }.add(item)
        }
        if (grouped.size <= 1) return listOf("" to visible)
        val ordered = grouped.entries.sortedBy {
            if (it.key == "正片") 0 else 1
        }
        return ordered.map { it.key to it.value.toList() }
    }
    val markers = listOf(
        "花絮", "加更", "预告", "特辑", "幕后", "采访",
        "纯享", "衍生", "番外", "彩蛋", "直播",
    )
    fun groupOf(chapter: UiChapter): String {
        if (chapter.rawJson.isNotBlank()) {
            val raw = runCatching { JSONObject(chapter.rawJson) }.getOrNull()
            if (raw != null) {
                for (key in listOf(
                    "group", "groupName", "section", "tab",
                    "category", "episodeType", "videoType",
                    "contentType", "kind", "type",
                )) {
                    val value = raw.opt(key)
                    if (value is String) {
                        val text = value.trim()
                        // 只认描述性分组名，纯英文/数字类型码不猜
                        if (text.isNotBlank() &&
                            text.any { it.code > 127 }
                        ) {
                            return text
                        }
                    }
                }
            }
        }
        val title = chapter.title
        for (marker in markers) {
            if (title.contains(marker)) return marker
        }
        return "正片"
    }
    val grouped = LinkedHashMap<String, MutableList<IndexedValue<UiChapter>>>()
    for (item in visible) {
        grouped.getOrPut(groupOf(item.value)) { mutableListOf() }.add(item)
    }
    if (grouped.size <= 1) return listOf("" to visible)
    val ordered = grouped.entries.sortedBy { if (it.key == "正片") 0 else 1 }
    return ordered.map { it.key to it.value.toList() }
}

/** 详情集预计算元数据（TV 后台线程一次算完，主线程只读）。 */
private data class ChapterMeta(
    val season: String,
    val group: String,
    val vip: Boolean,
    val episodeTitle: String,
)

/**
 * 单集元数据：rawJson 只解析一次，season/group/vip 同读
 * （旧版三处各解析一遍）。分组口径与 episodeGroupsOf
 * 现场解析一致：描述性分组字段优先，其次集名标记。
 */
private fun chapterMetaOf(
    chapter: UiChapter,
    dramaTitle: String,
): ChapterMeta {
    val raw = if (chapter.rawJson.isBlank()) {
        null
    } else {
        runCatching { JSONObject(chapter.rawJson) }.getOrNull()
    }
    val season = if (chapter.season.isNotBlank()) {
        chapter.season
    } else {
        when (val value = raw?.opt("season")) {
            is String -> value.trim()
            is Number -> if (value.toDouble() % 1.0 == 0.0) {
                value.toLong().toString()
            } else {
                value.toString()
            }
            else -> ""
        }
    }
    var group = ""
    if (raw != null) {
        for (key in listOf(
            "group", "groupName", "section", "tab",
            "category", "episodeType", "videoType",
            "contentType", "kind", "type",
        )) {
            val value = raw.opt(key)
            if (value is String) {
                val text = value.trim()
                if (text.isNotBlank() &&
                    text.any { it.code > 127 }
                ) {
                    group = text
                    break
                }
            }
        }
    }
    if (group.isBlank()) {
        val markers = listOf(
            "花絮", "加更", "预告", "特辑", "幕后", "采访",
            "纯享", "衍生", "番外", "彩蛋", "直播",
        )
        group = markers.firstOrNull { chapter.title.contains(it) }
            ?: "正片"
    }
    return ChapterMeta(
        season = season,
        group = group,
        vip = raw?.opt("vip") == true,
        episodeTitle = episodeTitleOf(chapter, dramaTitle),
    )
}
