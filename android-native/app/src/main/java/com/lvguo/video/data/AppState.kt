package com.lvguo.video.data

import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.lvguo.video.BuildConfig
import com.lvguo.video.module.ChapterItem
import com.lvguo.video.module.DanmakuItem
import com.lvguo.video.module.DramaItem
import com.lvguo.video.module.ModuleEngine
import com.lvguo.video.module.ModuleException
import com.lvguo.video.module.ModuleJson
import com.lvguo.video.module.ModuleStore
import com.lvguo.video.ui.DanmakuPrefs
import com.lvguo.video.ui.HomeMode
import com.lvguo.video.ui.PlayRequest
import com.lvguo.video.ui.processDanmaku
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
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** 模块登录页请求（宿主只开 WebView，不读 cookie/令牌）。 */
data class LoginRequest(val moduleId: String, val moduleName: String, val url: String)

/** 模块账号展示资料（status 查询结果，只进界面不落盘）。 */
data class AccountProfile(
    val loggedIn: Boolean = false,
    val name: String = "",
    val avatarUrl: String = "",
)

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
    private val downloadStore = DownloadStore(appContext)
    private val fileSourceStore = FileSourceStore(appContext)
    private val accountProfiles = HashMap<String, AccountProfile>()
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
    var loginRequest by mutableStateOf<LoginRequest?>(null)
        private set
    var fileSources by mutableStateOf<List<FileSource>>(emptyList())
        private set
    var fileGroups by mutableStateOf<List<ScrapeGroup>>(emptyList())
        private set
    var fileSourceTitle by mutableStateOf("")
        private set
    var fileLoading by mutableStateOf(false)
        private set
    var diagnosticsText by mutableStateOf("")
        private set
    var backupFilePath by mutableStateOf("")
        private set
    // 日记自动上报（对齐 iOS MineView 状态行）
    var diaryTokenDraft by mutableStateOf("")
        private set
    var diaryTokenSaveFailed by mutableStateOf(false)
        private set
    var diaryConnStatusText by mutableStateOf("尚未检测")
        private set
    var diaryUploadStatusText by mutableStateOf<String?>(null)
        private set
    var diaryBusy by mutableStateOf(false)
        private set

    private val diaryUploader = DiaryUploader(
        context = appContext,
        versionName = APP_VERSION,
        versionCode = BuildConfig.VERSION_CODE,
        settingsProvider = {
            settings.diaryUploadEnabled to settings.diaryUploadRepo
        },
    )

    val currentSourceName: String
        get() = modules.firstOrNull { it.isCurrent }?.name ?: ""

    // MARK: - 内部缓存（原始模型，resolveMedia 需要 ChapterItem.raw 原样回传）
    private val dramaRaw = HashMap<String, DramaItem>()
    private val chaptersRaw = HashMap<String, List<ChapterItem>>()
    // "dramaId#chapter" -> (变体, 取址时刻)；新鲜度 300 秒（对齐 iOS episodeCache）
    private val variantCache = HashMap<String, Pair<List<UiVariant>, Long>>()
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
        DiaryStore.init(appContext)
        settings = readSettings()
        diaryTokenDraft = DiaryUploadTokenStore.readToken(appContext)
        refreshDiaryConnDisplay()
        DiaryStore.add("应用启动：绿果视频 $APP_VERSION（Android）")
        diaryUploader.bootstrap()
        if (settings.diaryUploadEnabled &&
            diaryTokenDraft.isNotEmpty() &&
            diaryUploader.lastConnectionCheck() == null
        ) {
            validateDiaryConnection()
        }
        homeMode = if (settingsStore.getString("homeMode", "feed") == "grid") {
            HomeMode.GRID
        } else {
            HomeMode.FEED
        }
        searchHistory = readSearchHistory()
        publishHistory()
        downloadStore.wifiOnly = settings.downloadWifiOnly
        downloadStore.onChange = { items ->
            scope.launch { downloads = items }
        }
        downloads = downloadStore.items()
        fileSources = fileSourceStore.sources
        scope.launch {
            withContext(Dispatchers.IO) {
                installBuiltinModules()
                moduleStore.reload()
                ensureCurrentModule()
            }
            publishModules()
            downloadStore.pump()
            refreshHome()
            refreshAccountStatuses()
            val storage = withContext(Dispatchers.IO) { storageSummary() }
            settings = settings.copy(storageText = storage)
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
                    m.manifest?.hasHistorySyncEntry == true ||
                    m.manifest?.capabilities?.any {
                        it == "history" || it == "login" || it == "account"
                    } == true,
                loginStateText = accountProfiles[m.id]?.let { profile ->
                    when {
                        profile.loggedIn && profile.name.isNotEmpty() ->
                            "已登录（${profile.name}）"
                        profile.loggedIn -> "已登录"
                        else -> "未登录"
                    }
                } ?: "",
                accountName = accountProfiles[m.id]?.name ?: "",
                accountAvatarUrl = accountProfiles[m.id]?.avatarUrl ?: "",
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
        if (!force) variantCache[key]?.let { (cached, storedAt) ->
            if (System.currentTimeMillis() - storedAt < 300_000L) return cached
        }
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
        variantCache[key] = variants to System.currentTimeMillis()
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
                decryptionKeyHex = variant.decryptionKeyHex,
                quality = variant.quality,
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
            ?.takeIf { System.currentTimeMillis() - it.second < 300_000L }?.first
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
        // 切集先发布新鲜缓存（300 秒内），不打穿预解析；强制重取走恢复链
        val cached = variantCache["${drama.id}#$chapterIndex"]
            ?.takeIf { System.currentTimeMillis() - it.second < 300_000L }?.first
        if (cached != null) {
            playVariants = cached
            playVariantsChapter = chapterIndex
            return
        }
        val force = false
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

    /**
     * 恢复链专用取址：force 重取、20 秒硬超时由调用侧 withTimeout 包裹；
     * 成功后发布到播放页状态。失败抛异常给恢复链消耗 attempt。
     */
    suspend fun resolveForRecovery(drama: UiDrama, chapterIndex: Int): List<UiVariant> {
        val variants = resolveVariants(drama, chapterIndex, force = true)
        if (playDramaId == drama.id) {
            playVariants = variants
            playVariantsChapter = chapterIndex
        }
        return variants
    }

    /**
     * 相邻集预解析（对齐 iOS：当前集 ready 后顺序预解析下一集再上一集，
     * 只写缓存不写播放状态，失败静默，新鲜命中不重复）。
     */
    fun prefetchNeighbors(drama: UiDrama, chapterIndex: Int, total: Int) {
        scope.launch {
            for (target in listOf(chapterIndex + 1, chapterIndex - 1)) {
                if (target !in 0 until total) continue
                val cachedAt = variantCache["${drama.id}#$target"]?.second ?: 0L
                if (System.currentTimeMillis() - cachedAt < 300_000L) continue
                runCatching { resolveVariants(drama, target, force = false) }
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
        if (!settings.recordHistory) return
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
        settingsStore.put("swipeLevels", next.swipeLevels)
        // iOS 键名对位（备份/跨端对齐）+ 新播放设置
        settingsStore.put("speed", next.defaultSpeed.toDouble())
        settingsStore.put("boostSpeed", next.longPressSpeed.toDouble())
        settingsStore.put("skipIntroSeconds", next.skipIntroSec)
        settingsStore.put("skipOutroSeconds", next.skipOutroSec)
        settingsStore.put("backgroundPlaybackEnabled", next.backgroundPlay)
        settingsStore.put("autoPictureInPicture", next.autoPip)
        settingsStore.put("showNetworkSpeed", next.showSpeedMeter)
        settingsStore.put("startMuted", next.startMuted)
        settingsStore.put("keepScreenAwake", next.keepScreenAwake)
        settingsStore.put("recordHistory", next.recordHistory)
        settingsStore.put("doubleTapSeek", next.doubleTapSeek)
        settingsStore.put("swipeEpisodes", next.swipeEpisodes)
        settingsStore.put("longPressBoostEnabled", next.longPressBoostEnabled)
        settingsStore.put("boostZone", next.boostZone)
        settingsStore.put("boostZoneWidth", next.boostZoneWidth.toDouble())
        settingsStore.put("videoFit", next.videoFit)
        settingsStore.put("autoAdvance", next.autoAdvance)
        settingsStore.put("diaryUploadEnabled", next.diaryUploadEnabled)
        settingsStore.put("diaryUploadRepo", next.diaryUploadRepo)
        settingsStore.put("danmakuEnabled", next.danmakuEnabled)
        val danmaku = next.danmakuPrefs
        settingsStore.put("danmakuScale", danmaku.scale.toDouble())
        settingsStore.put("danmakuColor", danmaku.colorValue)
        settingsStore.put("danmakuOpacity", danmaku.opacity.toDouble())
        settingsStore.put("danmakuBold", danmaku.bold)
        settingsStore.put("danmakuStroke", danmaku.stroke.toDouble())
        settingsStore.put("danmakuShadow", danmaku.shadow.toDouble())
        settingsStore.put("danmakuCoverage", danmaku.coverage)
        settingsStore.put("danmakuSpeed", danmaku.speed.toDouble())
        settingsStore.put("danmakuMerge", danmaku.merge)
        settingsStore.put(
            "danmakuWords",
            JSONArray(danmaku.words.take(60)).toString(),
        )
        refreshDiaryConnDisplay()
        settingsStore.put("proxyEnabled", next.proxyEnabled)
        settingsStore.put("proxyAddress", next.proxyAddress)
        settingsStore.put("downloadWifiOnly", next.downloadWifiOnly)
        settingsStore.pureBlack = next.pureBlack
        settingsStore.themeColorName = next.themeColor
        settingsStore.blurAllCovers = next.blurCovers
        downloadStore.wifiOnly = next.downloadWifiOnly
        if (!next.downloadWifiOnly) downloadStore.pump()
    }

    private fun readSettings(): UiSettings = UiSettings(
        backgroundPlay = settingsStore.backgroundPlay,
        autoPip = settingsStore.autoPip,
        defaultSpeed = settingsStore.getString("defaultSpeed", "1.0").toFloatOrNull() ?: 1f,
        longPressSpeed = settingsStore.getString("longPressSpeed", "2.0").toFloatOrNull() ?: 2f,
        skipIntroSec = settingsStore.getInt("skipIntroSec", 0),
        skipOutroSec = settingsStore.getInt("skipOutroSec", 0),
        showClock = settingsStore.getBoolean("showClock", true),
        showSpeedMeter = settingsStore.getBoolean(
            "showSpeedMeter", settingsStore.getBoolean("showNetworkSpeed", true),
        ),
        swipeLevels = settingsStore.getBoolean("swipeLevels", true),
        startMuted = settingsStore.getBoolean("startMuted"),
        keepScreenAwake = settingsStore.getBoolean("keepScreenAwake", true),
        recordHistory = settingsStore.getBoolean("recordHistory", true),
        doubleTapSeek = settingsStore.getBoolean("doubleTapSeek", true),
        swipeEpisodes = settingsStore.getBoolean("swipeEpisodes"),
        longPressBoostEnabled = settingsStore.getBoolean("longPressBoostEnabled", true),
        boostZone = settingsStore.getString("boostZone", "center")
            .takeIf { it == "sides" } ?: "center",
        boostZoneWidth = settingsStore.getDouble("boostZoneWidth", 0.34)
            .toFloat().coerceIn(0.2f, 0.6f),
        videoFit = settingsStore.getString("videoFit", "auto")
            .takeIf {
                it in listOf(
                    "auto", "stretch", "crop", "fitWidth", "fitHeight",
                    "original", "4:3", "16:9",
                )
            } ?: "auto",
        autoAdvance = settingsStore.getBoolean("autoAdvance", true),
        diaryUploadEnabled = settingsStore.getBoolean("diaryUploadEnabled"),
        diaryUploadRepo = settingsStore.getString("diaryUploadRepo", "")
            .trim().ifEmpty { "chengbut/lvguo-diary" },
        danmakuEnabled = settingsStore.getBoolean("danmakuEnabled", true),
        danmakuPrefs = DanmakuPrefs(
            scale = settingsStore.getDouble("danmakuScale", 1.0)
                .toFloat().coerceIn(0.6f, 2.0f),
            colorValue = if (settingsStore.getInt("danmakuColor", 0) != 0) {
                settingsStore.getInt("danmakuColor", 0)
            } else {
                0xFFFFFFFF.toInt()
            },
            opacity = settingsStore.getDouble("danmakuOpacity", 1.0)
                .toFloat().coerceIn(0.1f, 1.0f),
            bold = settingsStore.getBoolean("danmakuBold", true),
            stroke = settingsStore.getDouble("danmakuStroke", 0.0)
                .toFloat().coerceIn(0f, 6f),
            shadow = settingsStore.getDouble("danmakuShadow", 3.0)
                .toFloat().coerceIn(0f, 12f),
            coverage = settingsStore.getString("danmakuCoverage", "half")
                .takeIf { it in listOf("quarter", "half", "full") } ?: "half",
            speed = settingsStore.getDouble("danmakuSpeed", 1.0)
                .toFloat().coerceIn(0.5f, 2.0f),
            merge = settingsStore.getString("danmakuMerge", "ten")
                .takeIf { it in listOf("off", "ten", "twenty", "thirty") }
                ?: "ten",
            words = runCatching {
                val array = JSONArray(
                    settingsStore.getString("danmakuWords", "[]"),
                )
                (0 until array.length()).mapNotNull {
                    array.optString(it).takeIf { word -> word.isNotEmpty() }
                }.take(60)
            }.getOrDefault(emptyList()),
        ),
        appearance = when (settingsStore.themeMode) {
            "light" -> "浅色"
            "dark" -> "深色"
            else -> "跟随系统"
        },
        proxyEnabled = settingsStore.getBoolean("proxyEnabled"),
        proxyAddress = settingsStore.getString("proxyAddress", ""),
        downloadWifiOnly = settingsStore.getBoolean("downloadWifiOnly", true),
        pureBlack = settingsStore.pureBlack,
        themeColor = settingsStore.themeColorName,
        blurCovers = settingsStore.blurAllCovers,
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

    // MARK: - 内置模块（ai2048 / taiav，首次启动自动安装）

    /** 后台线程调用：assets 内置包只在首次启动装一次，已装不重复、删了不复活。 */
    private fun installBuiltinModules() {
        if (settingsStore.getBoolean("builtinModulesInstalled")) return
        val installedIds = moduleStore.modules.map { it.id }.toSet()
        for (moduleId in listOf("ai2048", "taiav")) {
            if (moduleId in installedIds) continue
            try {
                // 内置模块以文本资产存放，内存打包成 zip 再走统一安装
                val out = java.io.ByteArrayOutputStream()
                java.util.zip.ZipOutputStream(out).use { zip ->
                    for (name in listOf("manifest.json", "main.js")) {
                        zip.putNextEntry(java.util.zip.ZipEntry(name))
                        appContext.assets.open("modules/$moduleId/$name")
                            .use { it.copyTo(zip) }
                        zip.closeEntry()
                    }
                }
                moduleStore.installPackage(out.toByteArray())
            } catch (e: Exception) {
                // 内置包损坏不阻断启动
            }
        }
        settingsStore.put("builtinModulesInstalled", true)
    }

    // MARK: - 下载

    fun downloadChapter(drama: UiDrama, chapterIndex: Int) {
        message = "正在取下载地址…"
        scope.launch {
            try {
                val variants = resolveVariants(drama, chapterIndex)
                val variant = variants.firstOrNull { it.isDefault }
                    ?: variants.firstOrNull()
                    ?: throw ModuleException("模块未返回可下载地址")
                if (variant.decryptionKeyHex.isNotEmpty()) {
                    message = "该集为加密流（CENC），无法离线下载"
                    return@launch
                }
                val chapterTitle = chaptersRaw[drama.id]
                    ?.getOrNull(chapterIndex)?.title
                    ?: "第 ${chapterIndex + 1} 集"
                message = downloadStore.enqueue(
                    DownloadRecord(
                        id = "${drama.id}#$chapterIndex",
                        dramaId = drama.id,
                        source = drama.source,
                        sourceId = sourceIdOf(drama),
                        title = drama.title,
                        coverUrl = drama.coverUrl,
                        totalEpisodes = drama.totalEpisodes,
                        chapterIndex = chapterIndex,
                        chapterTitle = chapterTitle,
                        url = variant.url,
                        headers = variant.headers,
                    )
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "下载失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun downloadAll(drama: UiDrama) {
        message = "正在准备下载全集…"
        scope.launch {
            try {
                val total = withContext(Dispatchers.IO) {
                    (chaptersRaw[drama.id] ?: fetchDetail(drama).second).size
                }
                if (total == 0) {
                    message = "暂无剧集可下载"
                    return@launch
                }
                var queued = 0
                var skipped = 0
                for (index in 0 until total) {
                    try {
                        val variants = resolveVariants(drama, index)
                        val variant = variants.firstOrNull { it.isDefault }
                            ?: variants.firstOrNull() ?: continue
                        if (variant.decryptionKeyHex.isNotEmpty()) {
                            skipped++
                            continue
                        }
                        downloadStore.enqueue(
                            DownloadRecord(
                                id = "${drama.id}#$index",
                                dramaId = drama.id,
                                source = drama.source,
                                sourceId = sourceIdOf(drama),
                                title = drama.title,
                                coverUrl = drama.coverUrl,
                                totalEpisodes = drama.totalEpisodes,
                                chapterIndex = index,
                                chapterTitle = chaptersRaw[drama.id]
                                    ?.getOrNull(index)?.title
                                    ?: "第 ${index + 1} 集",
                                url = variant.url,
                                headers = variant.headers,
                            )
                        )
                        queued++
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        skipped++
                    }
                }
                message = "已加入下载 $queued 集" +
                    if (skipped > 0) "，跳过 $skipped 集（取流失败/加密）" else ""
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "下载全集失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun pauseResumeDownload(item: UiDownloadItem) =
        downloadStore.pauseResume(item.id)

    fun retryDownload(item: UiDownloadItem) = downloadStore.retry(item.id)

    fun deleteDownload(item: UiDownloadItem) = downloadStore.delete(item.id)

    fun clearDoneDownloads() {
        downloadStore.clearDone()
        message = "已清除已完成下载"
    }

    /** 已下载集的本地播放请求（file:// 直达，不走模块）。 */
    fun localPlayRequest(item: UiDownloadItem): PlayRequest? {
        if (item.localPath.isEmpty() || !File(item.localPath).isFile) {
            message = "下载文件不存在，可能已被清理"
            return null
        }
        val variant = UiVariant(
            id = "local", label = "本地", url = "file://${item.localPath}",
            isDefault = true,
        )
        return PlayRequest(
            drama = item.drama,
            chapters = listOf(
                UiChapter(
                    id = item.id, title = item.chapterTitle,
                    episodeLabel = (item.chapterIndex + 1).toString(),
                )
            ),
            chapterIndex = 0,
            variants = listOf(variant),
            variantsChapterIndex = 0,
            chapterVariants = listOf(variant),
        )
    }

    // MARK: - 登录 / 同步历史（模块 account / accountEntry 通道）

    /**
     * 登录入口：manifest.loginEntry 命令经 account 通道交给模块，
     * 返回 {url} 开 WebView 登录页（宿主不读 cookie/令牌）；
     * 无 loginEntry 时退化为同步历史。
     */
    fun moduleAccountAction(module: UiModuleItem?) {
        val target = module ?: modules.firstOrNull { it.hasLogin } ?: run {
            message = "没有带登录入口的模块"
            return
        }
        val manifest = moduleStore.modules
            .firstOrNull { it.id == target.id }?.manifest
        if (manifest == null || !manifest.hasLoginEntry) {
            syncHistory(target)
            return
        }
        message = "正在打开「${target.name}」登录…"
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    val engine = moduleStore.engineFor(target.id)
                        ?: throw ModuleException("模块不可用")
                    val raw = try {
                        engine.account(manifest.loginEntry, null)
                    } catch (e: Exception) {
                        engine.accountEntry(manifest.loginEntry)
                    }
                    unwrapAccountEnvelope(raw)
                }
                val dict = result as? JSONObject
                val url = ModuleJson.str(dict?.opt("url"))
                val text = ModuleJson.str(dict?.opt("message"))
                when {
                    url.startsWith("http://") || url.startsWith("https://") -> {
                        message = null
                        loginRequest = LoginRequest(target.id, target.name, url)
                    }
                    text.isNotEmpty() -> message = text
                    else -> {
                        message = "已唤起「${target.name}」登录流程"
                        refreshAccountStatus(target.id)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "登录入口失败：${e.message ?: "未知错误"}"
            }
        }
    }

    /** 登录页关闭：模块自取会话（pullSession），再查状态并同步历史。 */
    fun onLoginClosed() {
        val request = loginRequest ?: return
        loginRequest = null
        scope.launch {
            withContext(Dispatchers.IO) {
                val engine = moduleStore.engineFor(request.moduleId)
                if (engine != null) {
                    runCatching { engine.account("pullSession", null) }
                        .recoverCatching { engine.accountEntry("pullSession") }
                }
            }
            refreshAccountStatus(request.moduleId)
            modules.firstOrNull { it.id == request.moduleId }
                ?.let { syncHistory(it) }
        }
    }

    fun refreshAccountStatuses() {
        modules.filter { it.hasLogin }.forEach { refreshAccountStatus(it.id) }
    }

    private fun refreshAccountStatus(moduleId: String) {
        scope.launch {
            val profile = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = moduleStore.engineFor(moduleId)
                        ?: return@runCatching null
                    val raw = engine.accountEntry("status")
                    val data = unwrapAccountEnvelope(raw) as? JSONObject
                        ?: return@runCatching null
                    val avatar = listOf(
                        "avatar", "avatarUrl", "avatar_url", "headImg", "headimgurl",
                    ).firstNotNullOfOrNull { key ->
                        ModuleJson.str(data.opt(key)).ifEmpty { null }
                    } ?: ""
                    AccountProfile(
                        loggedIn = ModuleJson.bool(data.opt("loggedIn")),
                        name = ModuleJson.str(data.opt("name")),
                        avatarUrl = avatar,
                    )
                }.getOrNull()
            }
            if (profile != null) {
                accountProfiles[moduleId] = profile
                publishModules()
            }
        }
    }

    /** 同步历史：historySyncEntry 命令优先，否则 accountEntry("history")。 */
    fun syncHistory(module: UiModuleItem) {
        message = "正在同步「${module.name}」历史…"
        scope.launch {
            try {
                val count = withContext(Dispatchers.IO) {
                    val engine = moduleStore.engineFor(module.id)
                        ?: throw ModuleException("模块不可用")
                    val manifest = engine.manifest
                    val raw = when {
                        manifest.hasHistorySyncEntry ->
                            engine.account(manifest.historySyncEntry, null)
                        manifest.capabilities.contains("history") ->
                            engine.accountEntry("history")
                        else -> throw ModuleException("该模块未声明历史同步")
                    }
                    mergeSyncedHistory(unwrapAccountEnvelope(raw), module.id)
                }
                publishHistory()
                message = if (count > 0) {
                    "已同步 $count 条观看历史"
                } else {
                    "没有可同步的观看历史（可能未登录）"
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "同步历史失败：${e.message ?: "未知错误"}"
            }
        }
    }

    /** {ok, data, error} 信封解包（同 iOS unwrapAccountEnvelope）。 */
    private fun unwrapAccountEnvelope(raw: Any?): Any? {
        val dict = raw as? JSONObject ?: return raw
        if (!dict.has("ok") && !dict.has("data")) return raw
        if (dict.has("ok") && !ModuleJson.bool(dict.opt("ok"))) {
            return JSONObject().put(
                "message",
                ModuleJson.str(dict.opt("error")).ifEmpty { "模块账号入口返回失败" },
            )
        }
        val data = dict.opt("data")
        return if (data == null || data === JSONObject.NULL) dict else data
    }

    /** 模块历史数组 -> 本地历史合并（字段宽容读取，同 iOS ModuleHistorySync）。 */
    private fun mergeSyncedHistory(payload: Any?, moduleId: String): Int {
        val rows: JSONArray = when (payload) {
            is JSONArray -> payload
            is JSONObject -> payload.optJSONArray("items")
                ?: payload.optJSONArray("history")
                ?: return 0
            else -> return 0
        }
        var merged = 0
        for (i in 0 until rows.length()) {
            val dict = rows.optJSONObject(i) ?: continue
            val title = ModuleJson.str(dict.opt("title"))
            if (title.isEmpty()) continue
            var sourceId = ModuleJson.str(dict.opt("sourceId"))
            if (sourceId.isEmpty()) sourceId = ModuleJson.str(dict.opt("id"))
            if (sourceId.isEmpty()) sourceId = ModuleJson.str(dict.opt("dramaId"))
            sourceId = sourceId.removePrefix("$moduleId:")
            if (sourceId.isEmpty()) sourceId = "title:$title"
            val dramaId = "$moduleId:$sourceId"
            val label = ModuleJson.str(dict.opt("episodeLabel"))
            val number = ModuleJson.int(dict.opt("episodeIndex"))
            val episodeIndex: Int
            val episodeLabel: String
            if (label.isNotEmpty()) {
                episodeLabel = label
                episodeIndex = maxOf((label.toIntOrNull() ?: number) - 1, 0)
            } else if (number > 0) {
                episodeLabel = number.toString()
                episodeIndex = number - 1
            } else {
                episodeLabel = ""
                episodeIndex = 0
            }
            val updatedAt = syncedTimeMillis(dict)
            val existing = historyStore.entryFor(dramaId)
            // 本地更新的进度不被旧同步覆盖
            if (existing != null && updatedAt > 0 &&
                existing.updatedAt > updatedAt
            ) {
                continue
            }
            val favoriteValue = when {
                dict.has("favorite") && dict.opt("favorite") !== JSONObject.NULL ->
                    ModuleJson.bool(dict.opt("favorite"))
                dict.has("isFavorite") &&
                    dict.opt("isFavorite") !== JSONObject.NULL ->
                    ModuleJson.bool(dict.opt("isFavorite"))
                else -> existing?.favorite ?: false
            }
            historyStore.record(
                HistoryEntry(
                    dramaId = dramaId,
                    source = moduleId,
                    sourceId = sourceId,
                    title = title,
                    coverURL = ModuleJson.str(dict.opt("coverURL"))
                        .ifEmpty { ModuleJson.str(dict.opt("cover")) },
                    totalEpisodes = ModuleJson.int(dict.opt("totalEpisodes")),
                    episodeIndex = episodeIndex,
                    episodeLabel = episodeLabel,
                    position = doubleOf(
                        dict.opt("positionSeconds") ?: dict.opt("position")
                    ),
                    duration = doubleOf(
                        dict.opt("durationSeconds") ?: dict.opt("duration")
                    ),
                    updatedAt = if (updatedAt > 0) {
                        updatedAt
                    } else {
                        System.currentTimeMillis()
                    },
                    favorite = favoriteValue,
                )
            )
            // record 保留旧收藏标记；模块明确给了收藏状态时以模块为准
            if (dict.has("favorite") || dict.has("isFavorite")) {
                historyStore.setFavorite(dramaId, favoriteValue)
            }
            merged++
        }
        return merged
    }

    private fun doubleOf(value: Any?): Double = when (value) {
        is Number -> value.toDouble()
        is String -> value.toDoubleOrNull() ?: 0.0
        else -> 0.0
    }

    private fun syncedTimeMillis(dict: JSONObject): Long {
        HistoryEntry.parseIso(dict.opt("updatedAt"))?.let { return it }
        val timestamp = doubleOf(dict.opt("timestamp"))
        if (timestamp > 0) {
            return if (timestamp > 4_000_000_000.0) {
                timestamp.toLong()
            } else {
                (timestamp * 1000).toLong()
            }
        }
        return 0L
    }

    // MARK: - 备份 / 恢复 / 诊断

    /** 备份到应用外部文件目录 backup/，路径经 backupFilePath 供分享。 */
    fun exportBackup() {
        scope.launch {
            try {
                val file = withContext(Dispatchers.IO) {
                    val dir = File(
                        appContext.getExternalFilesDir(null)
                            ?: appContext.filesDir,
                        "backup",
                    ).apply { mkdirs() }
                    val stamp = SimpleDateFormat(
                        "yyyyMMdd-HHmmss", Locale.getDefault(),
                    ).format(Date())
                    val target = File(dir, "lvguo-backup-$stamp.json")
                    val historyArray = JSONArray()
                    historyStore.entries.forEach {
                        historyArray.put(it.toJSON())
                    }
                    val moduleArray = JSONArray()
                    moduleStore.modules.forEach { m ->
                        moduleArray.put(
                            JSONObject()
                                .put("id", m.id)
                                .put("name", m.name)
                                .put("version", m.manifest?.version ?: "")
                                .put("isCurrent", m.id == moduleStore.currentSourceId)
                        )
                    }
                    val root = JSONObject()
                        .put("app", "lvguo-video")
                        .put("version", APP_VERSION)
                        .put("exportedAt", System.currentTimeMillis())
                        .put("settings", settingsStore.exportJson())
                        .put("history", historyArray)
                        .put("modules", moduleArray)
                    target.writeText(root.toString(2))
                    target
                }
                backupFilePath = file.absolutePath
                message = "备份已导出：${file.absolutePath}"
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "备份失败：${e.message ?: "未知错误"}"
            }
        }
    }

    /** 从备份目录最新一份恢复（设置 + 历史/收藏）。 */
    fun restoreLatestBackup() {
        scope.launch {
            try {
                val file = withContext(Dispatchers.IO) {
                    val dir = File(
                        appContext.getExternalFilesDir(null)
                            ?: appContext.filesDir,
                        "backup",
                    )
                    dir.listFiles { f -> f.name.endsWith(".json") }
                        ?.maxByOrNull { it.lastModified() }
                        ?: throw ModuleException("备份目录里没有备份文件")
                }
                restoreFromText(withContext(Dispatchers.IO) { file.readText() })
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "恢复失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun hasBackup(): Boolean {
        val dir = File(
            appContext.getExternalFilesDir(null) ?: appContext.filesDir, "backup",
        )
        return dir.listFiles { f -> f.name.endsWith(".json") }
            ?.isNotEmpty() == true
    }

    fun restoreFromUri(uri: Uri) {
        scope.launch {
            try {
                val text = withContext(Dispatchers.IO) {
                    appContext.contentResolver.openInputStream(uri)
                        ?.use { it.readBytes().toString(Charsets.UTF_8) }
                        ?: throw ModuleException("无法读取所选文件")
                }
                restoreFromText(text)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "恢复失败：${e.message ?: "未知错误"}"
            }
        }
    }

    private fun restoreFromText(text: String) {
        val root = JSONObject(text)
        root.optJSONObject("settings")?.let { settingsStore.importJson(it) }
        val historyArray = root.optJSONArray("history")
        var count = 0
        if (historyArray != null) {
            val entries = ArrayList<HistoryEntry>()
            for (i in 0 until historyArray.length()) {
                historyArray.optJSONObject(i)
                    ?.let { HistoryEntry.fromJSON(it) }
                    ?.let { entries.add(it) }
            }
            historyStore.replaceAll(entries)
            count = entries.size
        }
        settings = readSettings()
        downloadStore.wifiOnly = settings.downloadWifiOnly
        publishHistory()
        message = "已恢复备份（历史/收藏 $count 条，设置已还原）"
    }

    // MARK: - 日记自动上报（对齐 iOS DiaryUploader + MineView）

    fun onForeground() = diaryUploader.noteForegroundActive()

    /** 播放失败落日记（触发自动上报钩子，与 iOS 同口径）。 */
    fun notePlaybackFailure(reason: String) {
        DiaryStore.add("播放失败：$reason")
    }

    fun updateDiaryToken(token: String) {
        diaryTokenDraft = token
        val ok = DiaryUploadTokenStore.writeToken(appContext, token)
        if (!ok && !diaryTokenSaveFailed) {
            DiaryStore.add("日记自动上报：令牌写入加密存储失败")
        }
        diaryTokenSaveFailed = !ok
        refreshDiaryConnDisplay()
    }

    fun validateDiaryConnection() {
        if (diaryBusy) return
        diaryBusy = true
        diaryConnStatusText = "检测中…"
        scope.launch {
            diaryUploader.validateConnection()
            refreshDiaryConnDisplay()
            diaryBusy = false
        }
    }

    fun manualDiaryUpload() {
        if (diaryBusy) return
        diaryBusy = true
        scope.launch {
            val outcome = diaryUploader.manualUpload()
            diaryUploadStatusText = outcome.label
            diaryBusy = false
        }
    }

    private fun refreshDiaryConnDisplay() {
        val record = diaryUploader.lastConnectionCheck()
        diaryConnStatusText = when {
            record == null -> "尚未检测"
            !diaryUploader.connectionCheckMatches(
                DiaryUploadTokenStore.readToken(appContext),
                settings.diaryUploadRepo,
            ) -> "令牌或仓库已变更，待重新检测"
            else -> {
                val (state, reason, at) = record
                val label = if (state == DiaryConnectionState.NETWORK_FAILED) {
                    "网络失败（$reason）"
                } else {
                    state.label
                }
                val time = SimpleDateFormat("HH:mm", Locale.getDefault())
                    .format(Date(at))
                "$label · $time"
            }
        }
    }

    // MARK: - 弹幕（对齐 iOS DanmakuController.load）

    /**
     * 加载某集弹幕：模块声明 danmaku 能力才取；danmakuIds 失败
     * 按无弹幕处理（回调空表），分页拉取至多 40 页/20000 条，
     * 屏蔽词过滤 + 重复合并后回调。本地/文件源不走这里。
     */
    fun loadDanmaku(
        drama: UiDrama, chapterIndex: Int,
        onResult: (List<DanmakuItem>) -> Unit,
    ) {
        if (!settings.danmakuEnabled) {
            onResult(emptyList())
            return
        }
        val prefs = settings.danmakuPrefs
        scope.launch {
            val items = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = engineFor(drama) ?: return@runCatching emptyList()
                    if (!engine.supportsDanmaku) return@runCatching emptyList()
                    val chapters = chaptersRaw[drama.id]
                        ?: fetchDetail(drama).second
                    val chapter = chapters.getOrNull(chapterIndex)
                        ?: return@runCatching emptyList()
                    val raw = dramaRaw[drama.id] ?: DramaItem(
                        id = drama.id, source = drama.source,
                        sourceId = sourceIdOf(drama), title = drama.title,
                        desc = drama.desc, coverURL = drama.coverUrl,
                        totalEpisodes = drama.totalEpisodes,
                    )
                    val task = engine.mediaTask(
                        raw, chapter, chapterIndex, chapters.size,
                    )
                    val ids = engine.danmakuIds(task)
                        ?: return@runCatching emptyList()
                    val collected = ArrayList<DanmakuItem>()
                    var startMs = 0L
                    for (pageIndex in 0 until 40) {
                        val page = runCatching {
                            engine.danmaku(
                                ids.first, ids.second,
                                startMs, 10 * 60 * 1000L,
                            )
                        }.getOrNull() ?: break
                        collected.addAll(page.items)
                        if (collected.size >= 20000) break
                        if (page.nextMs <= startMs || page.items.isEmpty()) break
                        startMs = page.nextMs
                        if (page.total > 0 && collected.size >= page.total) break
                    }
                    processDanmaku(
                        collected.take(20000), prefs.words, prefs.mergeSeconds,
                    )
                }.getOrDefault(emptyList())
            }
            onResult(items)
        }
    }

    fun refreshDiagnostics() {
        scope.launch {
            diagnosticsText = withContext(Dispatchers.IO) { buildDiagnostics() }
        }
    }

    private fun buildDiagnostics(): String {
        val lines = ArrayList<String>()
        lines.add("绿果视频 $APP_VERSION（Android）")
        lines.add("当前源：${currentSourceName.ifEmpty { "无" }}")
        lines.add("已安装模块 ${moduleStore.modules.size} 个：")
        moduleStore.modules.forEach { m ->
            lines.add(
                "· ${m.name} ${m.manifest?.version ?: ""}" +
                    (if (m.id == moduleStore.currentSourceId) "（当前源）" else "") +
                    (if (m.loadError.isNotEmpty()) " 加载错误：${m.loadError}" else "")
            )
        }
        lines.add("文件源 ${fileSourceStore.sources.size} 个")
        lines.add("下载任务 ${downloads.size} 个（已完成 " +
            "${downloads.count { it.state.name == "DONE" }}）")
        lines.add("历史 ${historyStore.entries.size} 条，收藏 " +
            "${historyStore.favorites.size} 条")
        lines.add("存储占用：${storageSummary()}")
        lines.add("缓存占用：${formatBytes(dirSize(appContext.cacheDir))}")
        lines.add("下载目录：${downloadStore.downloadDir.absolutePath}")
        lines.add(
            "备份目录：" + File(
                appContext.getExternalFilesDir(null) ?: appContext.filesDir,
                "backup",
            ).absolutePath
        )
        val diary = DiaryStore.entries
        lines.add("")
        lines.add("播放日记（${diary.size} 行）：")
        lines.addAll(diary)
        return lines.joinToString("\n")
    }

    fun clearCache() {
        scope.launch {
            val freed = withContext(Dispatchers.IO) {
                var total = 0L
                listOfNotNull(appContext.cacheDir, appContext.externalCacheDir)
                    .forEach { dir ->
                        total += dirSize(dir)
                        dir.listFiles()?.forEach { it.deleteRecursively() }
                    }
                total
            }
            message = "已清理缓存 ${formatBytes(freed)}"
            refreshDiagnostics()
            settings = settings.copy(
                storageText = withContext(Dispatchers.IO) { storageSummary() }
            )
        }
    }

    private fun dirSize(dir: File?): Long {
        if (dir == null || !dir.exists()) return 0L
        return dir.walkTopDown().filter { it.isFile }.sumOf { it.length() }
    }

    private fun storageSummary(): String {
        val internal = dirSize(appContext.filesDir)
        val external = dirSize(appContext.getExternalFilesDir(null))
        val cache = dirSize(appContext.cacheDir)
        return "内部 ${formatBytes(internal)} · 外部 ${formatBytes(external)}" +
            " · 缓存 ${formatBytes(cache)}"
    }

    // MARK: - 文件源 / 刮削片库

    fun addLocalTreeSource(uri: Uri, name: String) {
        val source = FileSource(
            id = "local-${System.currentTimeMillis()}",
            kind = "localTree",
            name = name.ifEmpty { "本地目录" },
            root = uri.toString(),
        )
        fileSourceStore.add(source)
        fileSources = fileSourceStore.sources
        message = "已添加本地目录「${source.name}」"
        openFileSource(source)
    }

    fun addLocalFilesSource(files: List<Pair<String, String>>) {
        if (files.isEmpty()) return
        val array = JSONArray()
        files.forEach { (uri, name) ->
            array.put(JSONObject().put("uri", uri).put("name", name))
        }
        val source = FileSource(
            id = "files-${System.currentTimeMillis()}",
            kind = "localFiles",
            name = "本地文件（${files.size} 个）",
            filesJson = array.toString(),
        )
        fileSourceStore.add(source)
        fileSources = fileSourceStore.sources
        message = "已添加 ${files.size} 个本地文件"
        openFileSource(source)
    }

    fun addWebDavSource(name: String, url: String, username: String, password: String) {
        val source = FileSource(
            id = "webdav-${System.currentTimeMillis()}",
            kind = "webdav",
            name = name.ifEmpty { "WebDAV" },
            root = url.trim(),
            username = username.trim(),
            password = password,
        )
        fileSourceStore.add(source)
        fileSources = fileSourceStore.sources
        message = "已添加 WebDAV「${source.name}」"
        openFileSource(source)
    }

    fun removeFileSource(source: FileSource) {
        fileSourceStore.remove(source.id)
        fileSources = fileSourceStore.sources
        if (fileSourceTitle == source.name) {
            fileGroups = emptyList()
            fileSourceTitle = ""
        }
        message = "已删除文件源「${source.name}」"
    }

    /** 打开文件源：列条目并按文件名刮削分组片库。 */
    fun openFileSource(source: FileSource) {
        fileSourceTitle = source.name
        fileLoading = true
        fileGroups = emptyList()
        scope.launch {
            try {
                val groups = withContext(Dispatchers.IO) {
                    FileSourceStore.scrape(fileSourceStore.listEntries(source))
                }
                fileGroups = groups
                if (groups.isEmpty()) message = "「${source.name}」里没有找到视频文件"
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "打开文件源失败：${e.message ?: "未知错误"}"
            } finally {
                fileLoading = false
            }
        }
    }

    /** 文件源片库播放请求（每集直达变体，切集不走模块）。 */
    fun filePlayRequest(group: ScrapeGroup, index: Int): PlayRequest {
        val variants = group.episodes.mapIndexed { i, entry ->
            UiVariant(
                id = "file#$i",
                label = "本地",
                url = entry.uriOrUrl,
                headers = entry.headers,
                isDefault = i == index,
            )
        }
        val chapters = group.episodes.mapIndexed { i, entry ->
            val episode = FileSourceStore.scrapeTitle(entry.name).second
            UiChapter(
                id = "file#$i",
                title = entry.name,
                episodeLabel = if (episode > 0) {
                    episode.toString()
                } else {
                    (i + 1).toString()
                },
            )
        }
        return PlayRequest(
            drama = UiDrama(
                id = "file:${group.title}",
                source = "file",
                title = group.title,
                totalEpisodes = group.episodes.size,
            ),
            chapters = chapters,
            chapterIndex = index,
            variants = listOf(variants[index]),
            variantsChapterIndex = index,
            chapterVariants = variants,
        )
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
