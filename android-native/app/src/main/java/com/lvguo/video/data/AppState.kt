package com.lvguo.video.data

import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.lvguo.video.BuildConfig
import com.lvguo.video.module.ChapterItem
import com.lvguo.video.module.DramaItem
import com.lvguo.video.module.ModuleEngine
import com.lvguo.video.module.ModuleException
import com.lvguo.video.module.ModuleStore
import com.lvguo.video.ui.HomeMode
import com.lvguo.video.ui.PlayRequest
import com.lvguo.video.ui.UiCategory
import com.lvguo.video.ui.UiChapter
import com.lvguo.video.ui.UiDownloadItem
import com.lvguo.video.ui.UiDrama
import com.lvguo.video.ui.UiHistoryItem
import com.lvguo.video.ui.UiModuleItem
import com.lvguo.video.ui.UiSettings
import com.lvguo.video.ui.UiVariant
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 数据层：接 ModuleStore / HistoryStore / SettingsStore，把模块 Models
 * 映射成 UI 的 Ui* 模型并持有全部界面状态（Compose snapshot state，
 * 主线程发布）。ModuleEngine 全部同步阻塞，一律在 Dispatchers.IO 调用；
 * 同一剧同一集的 resolveMedia 用 in-flight 表去重，推荐流预取与
 * 全屏播放共用同一份变体缓存。
 */
class AppState(context: Context) {
    private val appContext = context.applicationContext
    private val moduleStore = ModuleStore(appContext)
    private val historyStore = HistoryStore(appContext)
    private val settingsStore = SettingsStore(appContext)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    // MARK: - 界面状态（主线程读写）
    var modules by mutableStateOf<List<UiModuleItem>>(emptyList())
        private set
    var categories by mutableStateOf<List<UiCategory>>(emptyList())
        private set
    var selectedCategoryId by mutableStateOf("")
        private set
    var homeItems by mutableStateOf<List<UiDrama>>(emptyList())
        private set
    var homeLoading by mutableStateOf(false)
        private set
    var homeHasMore by mutableStateOf(false)
        private set
    var homeWarning by mutableStateOf("")
        private set
    var homeMode by mutableStateOf(HomeMode.FEED)
        private set
    var searchResults by mutableStateOf<List<UiDrama>>(emptyList())
        private set
    var searchLoading by mutableStateOf(false)
        private set
    var searchHistory by mutableStateOf<List<String>>(emptyList())
        private set
    var historyItems by mutableStateOf<List<UiHistoryItem>>(emptyList())
        private set
    var favorites by mutableStateOf<List<UiDrama>>(emptyList())
        private set
    var downloads by mutableStateOf<List<UiDownloadItem>>(emptyList())
        private set
    var settings by mutableStateOf(UiSettings(versionText = APP_VERSION))
        private set
    var detailDrama by mutableStateOf<UiDrama?>(null)
        private set
    var detailChapters by mutableStateOf<List<UiChapter>>(emptyList())
        private set
    var detailLoading by mutableStateOf(false)
        private set
    /** 全屏播放页当前变体；playVariantsChapter 指明它们属于哪一集，防切集串流。 */
    var playDramaId by mutableStateOf("")
        private set
    var playVariants by mutableStateOf<List<UiVariant>>(emptyList())
        private set
    var playVariantsChapter by mutableStateOf(-1)
        private set
    /** 推荐流已 resolve 的变体（dramaId -> 第 1 集变体），失败记 feedErrors。 */
    var feedVariants by mutableStateOf<Map<String, List<UiVariant>>>(emptyMap())
        private set
    var feedErrors by mutableStateOf<Map<String, String>>(emptyMap())
        private set
    var feedLoadingIds by mutableStateOf<Set<String>>(emptySet())
        private set
    /** 一次性提示（安装结果/错误/未接入功能），MainActivity 展示后 clearMessage。 */
    var message by mutableStateOf<String?>(null)
        private set

    val currentSourceName: String
        get() = modules.firstOrNull { it.isCurrent }?.name ?: ""

    // MARK: - 内部缓存（原始模型，resolveMedia 需要 ChapterItem.raw 原样回传）
    private val dramaRaw = HashMap<String, DramaItem>()
    private val chaptersRaw = HashMap<String, List<ChapterItem>>()
    private val variantCache = HashMap<String, List<UiVariant>>() // "dramaId#chapter"
    private val inFlight = HashMap<String, Deferred<List<UiVariant>>>()
    private var loaded = false
    private var homePage = 0
    private var homeGeneration = 0
    private var searchGeneration = 0
    private var detailRequestId = ""

    fun close() = scope.cancel()

    fun clearMessage() { message = null }

    fun showMessage(text: String) { message = text }

    // MARK: - 启动

    fun load() {
        if (loaded) return
        loaded = true
        settings = readSettings()
        homeMode = if (settingsStore.getString("homeMode", "feed") == "grid") {
            HomeMode.GRID
        } else {
            HomeMode.FEED
        }
        searchHistory = readSearchHistory()
        publishHistory()
        scope.launch {
            withContext(Dispatchers.IO) {
                moduleStore.reload()
                ensureCurrentModule()
            }
            publishModules()
            refreshHome()
        }
    }

    /** 当前源为空/被停用/不可用时，自动选第一个可用已启用模块为当前源。 */
    private fun ensureCurrentModule() {
        if (moduleStore.currentModule != null) return
        val first = moduleStore.modules.firstOrNull { it.enabled && it.isUsable }
        if (first != null) moduleStore.setCurrent(first.id)
    }

    private fun publishModules() {
        modules = moduleStore.modules.map { m ->
            UiModuleItem(
                id = m.id,
                name = m.name,
                version = m.manifest?.version ?: "",
                desc = m.manifest?.description?.ifEmpty { m.loadError } ?: m.loadError,
                enabled = m.enabled,
                isCurrent = m.id == moduleStore.currentSourceId,
                homeModeText = if (m.id == moduleStore.currentSourceId) {
                    if (homeMode == HomeMode.FEED) "推荐流" else "网格"
                } else {
                    ""
                },
                hasLogin = m.manifest?.hasLoginEntry == true ||
                    m.manifest?.hasHistorySyncEntry == true,
            )
        }
    }

    // MARK: - 首页 / 分类 / 分页

    fun refreshHome() {
        val generation = ++homeGeneration
        val wantedCategoryId = selectedCategoryId
        homeLoading = true
        homeWarning = ""
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    val engine = moduleStore.currentEngine()
                        ?: throw ModuleException("还没有可用源模块，去「我的 → 资源模块管理」安装")
                    val cats = runCatching { engine.categories() }.getOrDefault(emptyList())
                    val categoryId = when {
                        cats.any { it.id == wantedCategoryId } -> wantedCategoryId
                        cats.isNotEmpty() -> cats.first().id
                        else -> ""
                    }
                    Triple(cats, categoryId, engine.catalogPage(1, categoryId))
                }
                if (generation != homeGeneration) return@launch
                categories = result.first.map { UiCategory(it.id, it.name) }
                selectedCategoryId = result.second
                homePage = 1
                homeItems = result.third.items.map { cacheAndMap(it) }
                homeHasMore = result.third.hasMore
                homeWarning = result.third.warning
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation != homeGeneration) return@launch
                homeItems = emptyList()
                homeHasMore = false
                homeWarning = e.message ?: "首页加载失败"
            } finally {
                if (generation == homeGeneration) homeLoading = false
            }
        }
    }

    fun selectCategory(category: UiCategory) {
        if (category.id == selectedCategoryId) return
        selectedCategoryId = category.id
        refreshHomeKeepingCategory()
    }

    /** 切分类只重拉目录页，不再拉 categories（refreshHome 会把选中项校正回首个）。 */
    private fun refreshHomeKeepingCategory() {
        val generation = ++homeGeneration
        val categoryId = selectedCategoryId
        homeLoading = true
        homeWarning = ""
        scope.launch {
            try {
                val page = withContext(Dispatchers.IO) {
                    val engine = moduleStore.currentEngine()
                        ?: throw ModuleException("还没有可用源模块")
                    engine.catalogPage(1, categoryId)
                }
                if (generation != homeGeneration) return@launch
                homePage = 1
                homeItems = page.items.map { cacheAndMap(it) }
                homeHasMore = page.hasMore
                homeWarning = page.warning
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation != homeGeneration) return@launch
                homeItems = emptyList()
                homeHasMore = false
                homeWarning = e.message ?: "加载失败"
            } finally {
                if (generation == homeGeneration) homeLoading = false
            }
        }
    }

    fun loadMoreHome() {
        if (homeLoading || !homeHasMore) return
        val generation = homeGeneration
        val nextPage = homePage + 1
        val categoryId = selectedCategoryId
        homeLoading = true
        scope.launch {
            try {
                val page = withContext(Dispatchers.IO) {
                    val engine = moduleStore.currentEngine()
                        ?: throw ModuleException("还没有可用源模块")
                    engine.catalogPage(nextPage, categoryId)
                }
                if (generation != homeGeneration) return@launch
                homePage = nextPage
                val known = homeItems.map { it.id }.toSet()
                homeItems = homeItems + page.items.map { cacheAndMap(it) }
                    .filter { it.id !in known }
                homeHasMore = page.hasMore
                if (page.warning.isNotEmpty()) homeWarning = page.warning
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation == homeGeneration) {
                    homeWarning = e.message ?: "加载更多失败"
                }
            } finally {
                if (generation == homeGeneration) homeLoading = false
            }
        }
    }

    fun updateHomeMode(mode: HomeMode) {
        homeMode = mode
        settingsStore.put("homeMode", if (mode == HomeMode.FEED) "feed" else "grid")
        publishModules()
    }

    // MARK: - 搜索

    fun search(query: String) {
        val q = query.trim()
        if (q.isEmpty()) return
        searchHistory = (listOf(q) + searchHistory.filter { it != q }).take(20)
        settingsStore.put("searchHistory", JSONArray(searchHistory).toString())
        val generation = ++searchGeneration
        searchLoading = true
        scope.launch {
            try {
                val page = withContext(Dispatchers.IO) {
                    val engine = moduleStore.currentEngine()
                        ?: throw ModuleException("还没有可用源模块")
                    engine.search(1, q)
                }
                if (generation != searchGeneration) return@launch
                searchResults = page.items.map { cacheAndMap(it) }
                if (page.warning.isNotEmpty()) message = page.warning
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation == searchGeneration) {
                    searchResults = emptyList()
                    message = e.message ?: "搜索失败"
                }
            } finally {
                if (generation == searchGeneration) searchLoading = false
            }
        }
    }

    private fun readSearchHistory(): List<String> {
        val text = settingsStore.getString("searchHistory", "")
        if (text.isEmpty()) return emptyList()
        return runCatching {
            val array = JSONArray(text)
            (0 until array.length()).mapNotNull { array.optString(it).ifEmpty { null } }
        }.getOrDefault(emptyList())
    }

    // MARK: - 详情 / 章节

    fun openDrama(drama: UiDrama) {
        detailRequestId = drama.id
        detailDrama = drama
        detailChapters = chaptersRaw[drama.id]?.map { it.toUi() } ?: emptyList()
        detailLoading = true
        scope.launch {
            try {
                val detail = withContext(Dispatchers.IO) { fetchDetail(drama) }
                if (detailRequestId != drama.id) return@launch
                detailDrama = cacheAndMap(detail.first)
                detailChapters = detail.second.map { it.toUi() }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (detailRequestId == drama.id) {
                    message = e.message ?: "详情加载失败"
                }
            } finally {
                if (detailRequestId == drama.id) detailLoading = false
            }
        }
    }

    /** 后台线程调用：detail 并缓存原始 drama/chapters。 */
    private fun fetchDetail(drama: UiDrama): Pair<DramaItem, List<ChapterItem>> {
        val engine = engineFor(drama)
            ?: throw ModuleException("该剧所属模块不可用（未安装或已停用）")
        val detail = engine.detail(sourceIdOf(drama))
        val merged = detail.drama.copy(
            id = detail.drama.id.ifEmpty { drama.id },
            source = detail.drama.source.ifEmpty { drama.source },
            sourceId = detail.drama.sourceId.ifEmpty { sourceIdOf(drama) },
            title = detail.drama.title.ifEmpty { drama.title },
            desc = detail.drama.desc.ifEmpty { drama.desc },
            coverURL = detail.drama.coverURL.ifEmpty { drama.coverUrl },
            totalEpisodes = if (detail.drama.totalEpisodes > 0) {
                detail.drama.totalEpisodes
            } else {
                detail.chapters.size
            },
        )
        dramaRaw[drama.id] = merged
        if (merged.id != drama.id) dramaRaw[merged.id] = merged
        chaptersRaw[drama.id] = detail.chapters
        return merged to detail.chapters
    }

    // MARK: - resolveMedia（变体，含 headers）

    /**
     * 取某集变体：缓存命中直接回；force 时绕过缓存重取（播放失败重试，
     * 地址可能已过期）。同 key 并发调用共用一个 in-flight 请求。
     */
    private suspend fun resolveVariants(
        drama: UiDrama,
        chapterIndex: Int,
        force: Boolean = false,
    ): List<UiVariant> {
        val key = "${drama.id}#$chapterIndex"
        if (!force) variantCache[key]?.let { return it }
        val deferred = synchronized(inFlight) {
            inFlight[key] ?: scope.async(Dispatchers.IO) {
                resolveVariantsBlocking(drama, chapterIndex)
            }.also { d ->
                inFlight[key] = d
                d.invokeOnCompletion {
                    synchronized(inFlight) { if (inFlight[key] === d) inFlight.remove(key) }
                }
            }
        }
        val variants = deferred.await()
        variantCache[key] = variants
        return variants
    }

    /** 后台线程调用：必要时先 detail 拿章节，再 resolveMedia。 */
    private fun resolveVariantsBlocking(drama: UiDrama, chapterIndex: Int): List<UiVariant> {
        val chapters = chaptersRaw[drama.id] ?: fetchDetail(drama).second
        val chapter = chapters.getOrNull(chapterIndex)
            ?: throw ModuleException("这一集不存在")
        val engine = engineFor(drama)
            ?: throw ModuleException("该剧所属模块不可用（未安装或已停用）")
        val raw = dramaRaw[drama.id] ?: DramaItem(
            id = drama.id, source = drama.source, sourceId = sourceIdOf(drama),
            title = drama.title, desc = drama.desc, coverURL = drama.coverUrl,
            totalEpisodes = drama.totalEpisodes,
        )
        val plan = engine.resolveMedia(raw, chapter, chapterIndex, chapters.size)
        val playable = plan.variants.filter { it.url.isNotEmpty() }
        if (playable.isEmpty()) {
            // 只有内嵌 playlistText 的变体暂无播放通道（ExoPlayer 需 URL）
            throw ModuleException("模块未返回可播放地址")
        }
        var defaultMarked = false
        return playable.mapIndexed { index, variant ->
            val isDefault = !defaultMarked && variant.url == plan.url &&
                variant.quality == plan.quality
            if (isDefault) defaultMarked = true
            UiVariant(
                id = "${variant.quality}#$index",
                label = if (variant.quality > 0) "${variant.quality}P" else "线路${index + 1}",
                url = variant.url,
                headers = variant.headers,
                isDefault = isDefault,
            )
        }.let { list ->
            if (list.any { it.isDefault }) list
            else list.mapIndexed { i, v -> if (i == 0) v.copy(isDefault = true) else v }
        }
    }

    // MARK: - 全屏播放

    /** 进入全屏播放：先用缓存变体（推荐流预取的直接续播），没有再 resolve。 */
    fun beginPlay(drama: UiDrama, chapterIndex: Int) {
        playDramaId = drama.id
        val cached = variantCache["${drama.id}#$chapterIndex"]
        if (cached != null) {
            playVariants = cached
            playVariantsChapter = chapterIndex
        } else {
            playVariants = emptyList()
            playVariantsChapter = -1
            resolveForPlayer(drama, chapterIndex)
        }
    }

    /**
     * PlayerScreen 回调：变体缺失时取；已有同集变体时再被调用即播放失败
     * 重试，强制重取新地址。
     */
    fun resolveForPlayer(drama: UiDrama, chapterIndex: Int) {
        if (playDramaId != drama.id) playDramaId = drama.id
        val force = playVariantsChapter == chapterIndex && playVariants.isNotEmpty()
        scope.launch {
            try {
                val variants = resolveVariants(drama, chapterIndex, force)
                if (playDramaId == drama.id) {
                    playVariants = variants
                    playVariantsChapter = chapterIndex
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (playDramaId == drama.id) {
                    message = e.message ?: "取播放地址失败"
                }
            }
        }
    }

    /** 推荐流点「播放」进全屏：带上已 resolve 的变体与当前进度续播。 */
    fun feedPlayRequest(drama: UiDrama, positionMs: Long): PlayRequest {
        beginPlay(drama, 0)
        return PlayRequest(
            drama = drama,
            chapters = chaptersRaw[drama.id]?.map { it.toUi() } ?: emptyList(),
            chapterIndex = 0,
            variants = playVariants,
            variantsChapterIndex = playVariantsChapter,
            startPositionMs = positionMs,
        )
    }

    // MARK: - 推荐流自动播放（当前页 resolve + 预取下一条）

    fun onFeedPageChanged(index: Int) {
        val items = homeItems
        if (index !in items.indices) return
        resolveFeed(items[index])
        items.getOrNull(index + 1)?.let { resolveFeed(it) } // 预取下一条
        if (index >= items.size - 3) loadMoreHome()
    }

    fun retryFeed(drama: UiDrama) {
        variantCache.remove("${drama.id}#0")
        feedVariants = feedVariants - drama.id
        feedErrors = feedErrors - drama.id
        resolveFeed(drama, force = true)
    }

    private fun resolveFeed(drama: UiDrama, force: Boolean = false) {
        if (!force && feedVariants.containsKey(drama.id)) return
        if (drama.id in feedLoadingIds) return
        feedLoadingIds = feedLoadingIds + drama.id
        scope.launch {
            try {
                val variants = resolveVariants(drama, 0, force)
                feedVariants = feedVariants + (drama.id to variants)
                feedErrors = feedErrors - drama.id
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                feedErrors = feedErrors + (drama.id to (e.message ?: "取流失败"))
            } finally {
                feedLoadingIds = feedLoadingIds - drama.id
            }
        }
    }

    // MARK: - 历史 / 收藏

    fun recordProgress(
        drama: UiDrama,
        chapterIndex: Int,
        positionMs: Long,
        durationMs: Long,
    ) {
        if (positionMs <= 0) return
        val label = chaptersRaw[drama.id]?.getOrNull(chapterIndex)?.episodeLabel
            ?: (chapterIndex + 1).toString()
        historyStore.record(
            HistoryEntry(
                dramaId = drama.id,
                source = drama.source,
                sourceId = sourceIdOf(drama),
                title = drama.title,
                coverURL = drama.coverUrl,
                totalEpisodes = drama.totalEpisodes,
                episodeIndex = chapterIndex,
                episodeLabel = label,
                position = positionMs / 1000.0,
                duration = durationMs / 1000.0,
                updatedAt = System.currentTimeMillis(),
            )
        )
        publishHistory()
        // 首页/搜索列表的「看过」标记即时跟上，不等下次刷新
        if (homeItems.any { it.id == drama.id && !it.watched }) {
            homeItems = homeItems.map {
                if (it.id == drama.id) it.copy(watched = true) else it
            }
        }
        if (searchResults.any { it.id == drama.id && !it.watched }) {
            searchResults = searchResults.map {
                if (it.id == drama.id) it.copy(watched = true) else it
            }
        }
    }

    /** 已缓存的章节（推荐流 resolve 时顺带 detail 拿到的），供全屏选集补齐。 */
    fun chaptersFor(dramaId: String): List<UiChapter> =
        chaptersRaw[dramaId]?.map { it.toUi() } ?: emptyList()

    fun toggleFavorite(drama: UiDrama) {
        if (historyStore.isFavorite(drama.id)) {
            historyStore.setFavorite(drama.id, false)
        } else {
            historyStore.favoriteEntry(
                HistoryEntry(
                    dramaId = drama.id,
                    source = drama.source,
                    sourceId = sourceIdOf(drama),
                    title = drama.title,
                    coverURL = drama.coverUrl,
                    totalEpisodes = drama.totalEpisodes,
                    updatedAt = System.currentTimeMillis(),
                )
            )
        }
        publishHistory()
    }

    fun isFavorite(dramaId: String): Boolean = historyStore.isFavorite(dramaId)

    fun deleteHistory(item: UiHistoryItem) {
        historyStore.remove(item.drama.id)
        publishHistory()
    }

    fun clearHistory() {
        historyStore.clear()
        publishHistory()
    }

    /** 清空收藏只摘收藏标记，不删观看进度。 */
    fun clearFavorites() {
        historyStore.favorites.forEach { historyStore.setFavorite(it.dramaId, false) }
        publishHistory()
    }

    private fun publishHistory() {
        val format = SimpleDateFormat("MM-dd HH:mm", Locale.getDefault())
        historyItems = historyStore.entries.map { entry ->
            UiHistoryItem(
                drama = entry.toDramaItem().toUi(),
                chapterTitle = if (entry.episodeLabel.isNotEmpty()) {
                    "第 ${entry.episodeLabel} 集"
                } else {
                    ""
                },
                chapterIndex = entry.episodeIndex,
                positionMs = (entry.position * 1000).toLong(),
                durationMs = (entry.duration * 1000).toLong(),
                updatedAtText = if (entry.updatedAt > 0) {
                    format.format(Date(entry.updatedAt))
                } else {
                    ""
                },
            )
        }
        favorites = historyStore.favorites.map { it.toDramaItem().toUi() }
    }

    // MARK: - 设置持久化

    fun updateSettings(next: UiSettings) {
        settings = next.copy(versionText = APP_VERSION)
        settingsStore.backgroundPlay = next.backgroundPlay
        settingsStore.autoPip = next.autoPip
        settingsStore.themeMode = when (next.appearance) {
            "浅色" -> "light"
            "深色" -> "dark"
            else -> "system"
        }
        settingsStore.put("defaultSpeed", next.defaultSpeed.toString())
        settingsStore.put("longPressSpeed", next.longPressSpeed.toString())
        settingsStore.put("skipIntroSec", next.skipIntroSec)
        settingsStore.put("skipOutroSec", next.skipOutroSec)
        settingsStore.put("showClock", next.showClock)
        settingsStore.put("showSpeedMeter", next.showSpeedMeter)
        settingsStore.put("danmakuEnabled", next.danmakuEnabled)
        settingsStore.put("proxyEnabled", next.proxyEnabled)
        settingsStore.put("proxyAddress", next.proxyAddress)
        settingsStore.put("downloadWifiOnly", next.downloadWifiOnly)
    }

    private fun readSettings(): UiSettings = UiSettings(
        backgroundPlay = settingsStore.backgroundPlay,
        autoPip = settingsStore.autoPip,
        defaultSpeed = settingsStore.getString("defaultSpeed", "1.0").toFloatOrNull() ?: 1f,
        longPressSpeed = settingsStore.getString("longPressSpeed", "2.0").toFloatOrNull() ?: 2f,
        skipIntroSec = settingsStore.getInt("skipIntroSec", 0),
        skipOutroSec = settingsStore.getInt("skipOutroSec", 0),
        showClock = settingsStore.getBoolean("showClock"),
        showSpeedMeter = settingsStore.getBoolean("showSpeedMeter"),
        danmakuEnabled = settingsStore.getBoolean("danmakuEnabled", true),
        appearance = when (settingsStore.themeMode) {
            "light" -> "浅色"
            "dark" -> "深色"
            else -> "跟随系统"
        },
        proxyEnabled = settingsStore.getBoolean("proxyEnabled"),
        proxyAddress = settingsStore.getString("proxyAddress", ""),
        downloadWifiOnly = settingsStore.getBoolean("downloadWifiOnly", true),
        versionText = APP_VERSION,
    )

    // MARK: - 模块管理（安装 URL/文件、启停、设当前、删除）

    fun setCurrentModule(module: UiModuleItem) {
        scope.launch {
            withContext(Dispatchers.IO) { moduleStore.setCurrent(module.id) }
            publishModules()
            clearHomeCaches()
            refreshHome()
        }
    }

    fun setModuleEnabled(module: UiModuleItem, enabled: Boolean) {
        scope.launch {
            val wasCurrent = module.isCurrent
            withContext(Dispatchers.IO) {
                moduleStore.setEnabled(module.id, enabled)
                ensureCurrentModule()
            }
            publishModules()
            if (wasCurrent && !enabled) {
                clearHomeCaches()
                refreshHome()
            }
        }
    }

    fun removeModule(module: UiModuleItem) {
        scope.launch {
            val wasCurrent = module.isCurrent
            withContext(Dispatchers.IO) {
                moduleStore.uninstall(module.id)
                ensureCurrentModule()
            }
            publishModules()
            message = "已删除模块「${module.name}」"
            if (wasCurrent) {
                clearHomeCaches()
                refreshHome()
            }
        }
    }

    fun installFromUrl(url: String) {
        val target = url.trim()
        if (target.isEmpty()) return
        message = "正在下载模块包…"
        scope.launch {
            try {
                val manifest = withContext(Dispatchers.IO) {
                    val bytes = downloadPackage(target)
                    moduleStore.installPackage(bytes)
                }
                afterInstall(manifest.id, manifest.name)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "安装失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun installFromUri(uri: Uri) {
        message = "正在安装模块包…"
        scope.launch {
            try {
                val manifest = withContext(Dispatchers.IO) {
                    val stream = appContext.contentResolver.openInputStream(uri)
                        ?: throw ModuleException("无法读取所选文件")
                    moduleStore.installPackage(stream)
                }
                afterInstall(manifest.id, manifest.name)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "安装失败：${e.message ?: "未知错误"}"
            }
        }
    }

    private suspend fun afterInstall(moduleId: String, moduleName: String) {
        val becameCurrent = withContext(Dispatchers.IO) {
            val hadCurrent = moduleStore.currentModule != null
            if (!hadCurrent) moduleStore.setCurrent(moduleId)
            !hadCurrent
        }
        publishModules()
        message = "已安装模块「$moduleName」" + if (becameCurrent) "，已设为当前源" else ""
        if (becameCurrent) {
            clearHomeCaches()
            refreshHome()
        }
    }

    /** 后台线程调用：下载模块 zip，上限与 ModuleStore.PACKAGE_LIMIT 一致。 */
    private fun downloadPackage(url: String): ByteArray {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 15_000
        conn.readTimeout = 30_000
        conn.instanceFollowRedirects = true
        conn.setRequestProperty("User-Agent", "LvguoVideo/$APP_VERSION Android")
        try {
            if (conn.responseCode !in 200..299) {
                throw ModuleException("下载失败（HTTP ${conn.responseCode}）")
            }
            return conn.inputStream.use { stream ->
                val out = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() > ModuleStore.PACKAGE_LIMIT) {
                        throw ModuleException("安装包超过 8 MB")
                    }
                }
                out.toByteArray()
            }
        } finally {
            conn.disconnect()
        }
    }

    fun cycleHomeMode() {
        updateHomeMode(if (homeMode == HomeMode.FEED) HomeMode.GRID else HomeMode.FEED)
    }

    /** 登录/历史同步归模块自身流程，宿主只预留入口（同 iOS 口径），暂未接登录页。 */
    fun moduleAccountAction(module: UiModuleItem?) {
        message = "「${module?.name ?: "模块"}」登录/同步需模块登录页，安卓版暂未接入"
    }

    private fun clearHomeCaches() {
        homeGeneration++
        categories = emptyList()
        selectedCategoryId = ""
        homeItems = emptyList()
        homeHasMore = false
        homeWarning = ""
        searchResults = emptyList()
        feedVariants = emptyMap()
        feedErrors = emptyMap()
        variantCache.clear()
        chaptersRaw.clear()
    }

    // MARK: - 映射

    private fun engineFor(drama: UiDrama): ModuleEngine? =
        drama.source.ifEmpty { moduleStore.currentSourceId }
            .takeIf { it.isNotEmpty() }
            ?.let { moduleStore.engineFor(it) }
            ?: moduleStore.currentEngine()

    private fun sourceIdOf(drama: UiDrama): String =
        drama.sourceId.ifEmpty {
            val colon = drama.id.indexOf(':')
            if (colon < 0) drama.id else drama.id.substring(colon + 1)
        }

    private fun cacheAndMap(item: DramaItem): UiDrama {
        dramaRaw[item.id] = item
        return item.toUi()
    }

    private fun DramaItem.toUi(): UiDrama = UiDrama(
        id = id,
        source = source,
        sourceId = sourceId,
        title = title,
        desc = desc,
        coverUrl = coverURL,
        totalEpisodes = totalEpisodes,
        watched = historyStore.entryFor(id) != null,
    )

    private fun ChapterItem.toUi(): UiChapter = UiChapter(
        id = id,
        title = title,
        episodeLabel = episodeLabel,
        referer = referer,
        mediaType = mediaType,
        rawJson = raw.toString(),
    )

    companion object {
        val APP_VERSION: String = BuildConfig.VERSION_NAME
    }
}
