package com.lvguo.video.data

import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.lvguo.video.BuildConfig
import com.lvguo.video.module.CatalogCategory
import com.lvguo.video.module.ChapterItem
import com.lvguo.video.module.DanmakuItem
import com.lvguo.video.module.DramaItem
import com.lvguo.video.module.DramaPage
import com.lvguo.video.module.ModuleEngine
import com.lvguo.video.module.ModuleException
import com.lvguo.video.module.ModuleJson
import com.lvguo.video.module.ModuleAccountSlot
import com.lvguo.video.module.ModuleManifest
import com.lvguo.video.module.ModuleStore
import com.lvguo.video.module.PushHistoryResult
import com.lvguo.video.module.RankingBoard
import com.lvguo.video.ui.CoverLoader
import com.lvguo.video.ui.DanmakuPrefs
import com.lvguo.video.ui.HomeMode
import com.lvguo.video.ui.PlayRequest
import com.lvguo.video.ui.isTvDevice
import com.lvguo.video.ui.processDanmaku
import com.lvguo.video.ui.UiCategory
import com.lvguo.video.ui.UiChapter
import com.lvguo.video.ui.UiDownloadItem
import com.lvguo.video.ui.UiDrama
import com.lvguo.video.ui.UiHistoryItem
import com.lvguo.video.ui.UiModuleItem
import com.lvguo.video.ui.UiSettings
import com.lvguo.video.ui.UiVariant
import com.lvguo.video.playback.WebPlatformAdapter
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import java.util.concurrent.Callable
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.util.zip.ZipInputStream
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** 模块登录页请求（宿主只开 WebView，不读 cookie/令牌）。 */
data class LoginRequest(
    val moduleId: String, val moduleName: String, val url: String,
    // 309 登录桥：WebView 与模块 fetch 同 UA（模块 loginPage
    // 可给 userAgent，缺省宿主默认 UA）；cookieHosts 非空时
    // 关页导出该域 Cookie 交模块 importCookie（模块声明
    // cookieExport 能力或 loginPage 回 cookieExport:true）
    val userAgent: String = "",
    val cookieHosts: List<String> = emptyList(),
    /** 369 多账号槽位 id（三平台平台名），空=单账号源。 */
    val accountId: String = "",
    val accountName: String = "",
    /** 三平台扫码提示（loginPage.qrHints），TV 按此点选提取。 */
    val qrHints: com.lvguo.video.module.QrLoginHints? = null,
)

/** 312 原生短信登录请求：只针对当前源一个模块，不堆叠多源登录。 */
data class SmsLoginRequest(
    val module: com.lvguo.video.ui.UiModuleItem,
)

/** 模块账号展示资料（status 查询结果，只进界面不落盘）。 */
data class AccountProfile(
    val loggedIn: Boolean = false,
    val name: String = "",
    val avatarUrl: String = "",
    /** status 原样状态文案（message/statusText，模块给了才有）。 */
    val statusText: String = "",
    val profilePending: Boolean = false,
    /** 357 我的页顶部关注/粉丝数（源 status/myProfile 给，-1 没给）。 */
    val followingCount: Long = -1,
    val followerCount: Long = -1,
    /** 369 多账号槽位登录态（status.accounts 合并 manifest）。 */
    val accounts: List<ModuleAccountSlot> = emptyList(),
) {
    /** 界面一行摘要（对齐 iOS accountStatusSummary 文案）。 */
    val summaryText: String
        get() = when {
            statusText.isNotEmpty() -> statusText
            loggedIn && name.isNotEmpty() -> "已登录（$name）"
            loggedIn -> "已登录"
            else -> "未登录"
        }
}

/** 榜单一行（1.14）：名次 + 剧目 + 模块给的指标文案。 */
data class UiRankingItem(
    val rank: Int,
    val drama: UiDrama,
    val metric: String = "",
)

/**
 * 521 详情演职一行：UiDrama（HomeScreen）无演员字段，
 * 详情侧经 AppState.detailActors -> DetailScreen 入参
 * 扩展透传，不改 UiDrama。photoUrl 空 = 无照片
 * （详情只显名字胶囊，不挂灰头像）。
 */
data class DetailActor(
    val name: String,
    val photoUrl: String = "",
)

/**
 * 521 共用画质一组：UiVariant（HomeScreen）无来源字段，
 * 变体来源标识用本包装类型带 sourceId/sourceName，
 * 且异源变体 id 另赋 "shared:<sourceId>:<原id>"
 * （见 sharedQualityVariants），播放页据此判当前播
 * 变体属哪源，选中按源+URL 判定。
 */
data class SharedQualityGroup(
    val sourceId: String,
    val sourceName: String,
    val variants: List<UiVariant>,
)

/**
 * 应用内迷你播放器状态（4.29）：点「迷你窗」或系统 PiP 点窗
 * 回 App 时登记当前集并自动回该剧详情页，MainActivity 在
 * 详情/任意页右下角渲染小窗，PlaybackHolder 的同一播放器
 * 不释放、不重建地继续播；点小窗回全屏、详情选集切集都
 * 经同一份状态同步集号/进度（286）。
 */
data class MiniPlayerState(
    val drama: UiDrama,
    val chapterIndex: Int,
    val chapterTitle: String = "",
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val playing: Boolean = false,
)

/**
 * 数据层：接 ModuleStore / HistoryStore / SettingsStore，把模块 Models
 * 映射成 UI 的 Ui* 模型并持有全部界面状态（Compose snapshot state，
 * 主线程发布）。ModuleEngine 全部同步阻塞，一律在 Dispatchers.IO 调用；
 * 同一剧同一集的 resolveMedia 用 in-flight 表去重，推荐流预取与
 * 全屏播放共用同一份变体缓存。
 */

/** 326 历史回推结果：区分未登录/无条目/失败/模块已接收。 */
private data class HistoryPushOutcome(
    val state: String,
    val sent: Int = 0,
    val result: PushHistoryResult? = null,
)

/** 424 历史拉取结果：warning 是源给的真实原因
 *  （如三平台未登录），count=0 时顶替空文案展示。 */
private data class HistorySyncOutcome(
    val count: Int,
    val push: HistoryPushOutcome,
    val hasMore: Boolean,
    val warning: String = "",
)

/** 424 librarySync 单条写只认这三个平台段
 *  （sourceId 冒号前段），其余条目跳过不发。 */
private val LIBRARY_SYNC_PLATFORMS =
    emptySet<String>()
/** 截流切原生结果登记：首帧=成功、终局失败=失败。
 *  防横跳锁只锁失败/秒退回网页，不锁成功后正常重进
 *  （旧版发布即锁 3 分钟，不分成功失败）。只在内存
 *  存地址键与结果，不落盘、不进日志。 */
object CapturedNativeOutcome {
    private val outcomes =
        java.util.Collections.synchronizedMap(
            mutableMapOf<String, Pair<Boolean, Long>>(),
        )
    fun report(url: String, success: Boolean) {
        if (url.isBlank()) return
        synchronized(outcomes) {
            if (outcomes.size > 128) outcomes.clear()
            outcomes[url] = success to System.currentTimeMillis()
        }
    }
    /** true=成功 false=失败 null=无记录。 */
    fun outcome(url: String): Pair<Boolean, Long>? =
        outcomes[url]
}

class AppState(context: Context) {
    private val appContext = context.applicationContext
    /** 真 TV 设备（flavor/UiMode/leanback/无触摸屏，同 ui.isTvDevice 口径）：
     *  日记上报 TV 内置令牌全自动，不看手动开关存量值。 */
    private val tvDevice: Boolean by lazy { appContext.isTvDevice() }
    // 10114 TV 首页调用超时：引擎 categories/catalog 自带 20s
    // 总预算，旧外层 9s withTimeout+runInterruptible 先到点
    // 中断 future.get，引擎报「模块调用已取消」并报废实例；
    // TV 池仅 2，报废后冷建实例更慢，分类→第一页→加载
    // 更多级联 9s 超时（日记#715）。TV 外层放宽到 25s 让
    // 引擎 20s 口径收口，9-20s 慢源正常返回不取消；手机
    // 保持 9s 不回归。缓存先显/失败保留旧内容口径不变。
    private val homeCallTimeoutMs: Long
        get() = 25_000L // 524 预算对齐:cmsagg1.0.4分类5s/列表12s源内收口,引擎20s,外层25s不先取消
    private val moduleStore = ModuleStore(appContext)
    private val historyStore = HistoryStore(appContext)
    /** 507 共用源健康记账（起播选优一期）。 */
    private val sourceHealth = SourceHealthStore(appContext)
    private val settingsStore = SettingsStore(appContext)
    private val downloadStore = DownloadStore(appContext)
    private val accountProfiles = java.util.concurrent.ConcurrentHashMap<String, AccountProfile>()
    /** 363 myProfile manual 真刷新节流（模块 id -> 上次时刻，10 分钟一次防打官方）。 */
    private val myProfileManualAt = java.util.concurrent.ConcurrentHashMap<String, Long>()
    /** 账号状态查询代次：并发刷新时旧结果不许覆盖新结果
     *  （退出登录后迟到的 status 把界面打回已登录）。 */
    private val accountStatusGeneration = java.util.concurrent.ConcurrentHashMap<String, Int>()
    /** 登录入口唤起中标记：连点不重复发登录票据/开页。 */
    private val accountActionRunning = HashSet<String>()
    /** keepAlive 上次触发时刻（每模块 6 小时至多一次）。 */
    private val accountKeepAliveAt = HashMap<String, Long>()
    /** 330 进「我的」补刷账号资料节流（完整资料 5 分钟、
     *  昵称/头像缺失 45 秒重试，防头像长期空白；340
     *  修正写反的间隔，旧版不完整反而等 30 分钟）。 */
    private val accountRefreshAt = HashMap<String, Long>()
    /** 登录页关闭后 pullSession 确认中（与 loginRequest/
     *  accountActionRunning 一起构成「登录进行中」，期间
     *  feed 预载降级让路，见 pauseFeedPreloadForLogin）。 */
    private var loginSessionConfirming = false
    /** 379 账号确认中集合（模块 id）：关页核验/已登录
     *  复查/短信核验/退出确认期间，同模块再点登录/退出
     *  互斥挡下，不与确认流程并发打源（主线程读写）。 */
    private val loginConfirmingModules = HashSet<String>()
    private val followStore = FollowStore(appContext)
    /** 绿果自有同步客户端（真实接入，地址底层配置不展示）。 */
    val lvguoSync = LvguoSyncClient(appContext)
    /** 会话同步协调器（源契约 1.1.0）：宿主只加密/通道/
     * 注入，export/import 与裁决全在源 accountEntry。 */

    /** 爱优腾三平台（511 起一家一源，旧 triple 已删）。 */
    private val webPlatforms =
        emptySet<String>()

    /** 511 18+ 站源门（密码/首选源/指纹开关）。 */
    val adultGate = AdultGate(appContext)

    /** 开应用当前源为 18+ 且未解锁：密码页挂起首页。 */
    var adultGatePending by mutableStateOf(false)
        private set

    /**
     * 默认本家：空 accountId 对三平台源默认 moduleId；
     * 异平台 accountId 拒绝并记日记（回本家，不串台）；
     * 其余原样归一。
     */
    private fun defaultAccountId(
        moduleId: String,
        rawAccountId: String,
    ): String {
        val normalized = normalizeWebPlatform(rawAccountId)
        if (moduleId in webPlatforms) {
            if (normalized.isNotEmpty() &&
                normalized != moduleId
            ) {
                DiaryStore.add(
                    "异平台 accountId 拒绝：模块 $moduleId" +
                        " 收到 $normalized，按本家处理",
                )
            }
            return moduleId
        }
        return normalized.ifEmpty { rawAccountId }
    }

    /**
     * 511 一次性变换（旧 triple 全删的收尾，只跑一遍，
     * 标记 tripleRetired511；下版可整段删除）：历史/收藏/
     * 追剧/下载/墓碑/水位按平台段变换到三新源（不管新源
     * 装没装都变换，条目保留、装回对应源即可续播，不成
     * 孤儿），current=triple 切最近平台/首选源，已装
     * triple 模块强制卸载（含会话状态，未迁移设备三家
     * 需重新登录）。变换幂等，失败不落标记下次重试。
     */
    private fun retireTripleOnce() {
        val tripleDir = java.io.File(
            moduleStore.modulesDirectory, "triple",
        )
        if (settingsStore.getBoolean("tripleRetired511")) {
            if (tripleDir.exists()) {
                moduleStore.uninstall("triple")
                CatalogCache.clear(appContext, "triple")
            }
            return
        }
        val beforeHistory = historyStore.entries
        val afterHistory = retireHistoryList(beforeHistory)
        val tombstones = historyStore.tombstones
        val favTombstones = historyStore.favoriteTombstones
        fun retireTombs(
            map: Map<String, Long>,
        ): Map<String, Long> {
            val out = LinkedHashMap<String, Long>()
            for ((dramaId, at) in map) {
                val key = retireDramaId(dramaId)
                out[key] = maxOf(out[key] ?: 0L, at)
            }
            return out
        }
        val afterTombs = retireTombs(tombstones)
        val afterFavTombs = retireTombs(favTombstones)
        if (afterHistory != beforeHistory ||
            afterTombs != tombstones ||
            afterFavTombs != favTombstones
        ) {
            historyStore.applyRemoteTombstones(
                afterTombs, afterFavTombs,
            )
            historyStore.replaceAll(afterHistory)
            DiaryStore.add(
                "511 triple 一次性变换：历史/收藏 " +
                    "${beforeHistory.size}→" +
                    "${afterHistory.size} 条",
            )
        }
        val beforeFollows = followStore.entries
        val afterFollows = retireFollowList(beforeFollows)
        if (afterFollows != beforeFollows) {
            followStore.replaceAll(afterFollows)
            DiaryStore.add(
                "511 triple 一次性变换：追剧 " +
                    "${afterFollows.size} 条",
            )
        }
        downloadStore.remapRecords { record ->
            if (record.source == "triple") {
                retireDownload(record)
            } else {
                record
            }
        }
        val tripleWatermark = settingsStore.getString(
            "historyPushWatermark:triple",
        )
        if (tripleWatermark.isNotEmpty()) {
            for (platform in webPlatforms) {
                if (settingsStore.getString(
                        "historyPushWatermark:$platform",
                    ).isEmpty()
                ) {
                    settingsStore.put(
                        "historyPushWatermark:$platform",
                        tripleWatermark,
                    )
                }
            }
        }
        val wasCurrentTriple =
            moduleStore.currentSourceId == "triple"
        if (tripleDir.exists()) {
            moduleStore.uninstall("triple")
            CatalogCache.clear(appContext, "triple")
            DiaryStore.add("511 已强制卸载旧 triple 模块")
        }
        if (wasCurrentTriple) {
            val installed = moduleStore.modules
                .filter { it.enabled && it.isUsable }
            val recentPlatform = beforeHistory
                .filter { it.source == "triple" }
                .sortedByDescending { it.updatedAt }
                .firstNotNullOfOrNull { entry ->
                    retirePlatformOf(entry.resolvedSourceId)
                        .takeIf { platform ->
                            installed.any { it.id == platform }
                        }
                }
            val next = recentPlatform
                ?: installed.firstOrNull {
                    it.id == adultGate.preferredSourceId &&
                        it.manifest?.adult != true
                }?.id
                ?: installed.firstOrNull {
                    it.manifest?.adult != true
                }?.id
            if (next != null) {
                moduleStore.setCurrent(next)
                DiaryStore.add(
                    "511 当前源 triple→$next",
                )
            }
        }
        // triple 是唯一模块时卸载后无可用源：放行
        // 默认源自动安装，不把用户留在空源状态
        if (moduleStore.modules.none { it.isUsable }) {
            settingsStore.put(
                "moduleCatalogBootstrapped", false,
            )
        }
        lvguoSync.resetPushBaselineOnce("tripleRetired511")
        settingsStore.put("tripleRetired511", true)
        publishHistory()
        publishFollows()
    }

    /** sourceId 平台段（<platform>:<raw>），非三家回空。 */
    private fun retirePlatformOf(sourceId: String): String {
        val head = sourceId.substringBefore(':', "")
        return if (head in webPlatforms &&
            sourceId.length > head.length + 1
        ) {
            head
        } else {
            ""
        }
    }

    private fun retireDramaId(dramaId: String): String {
        if (!dramaId.startsWith("triple:")) return dramaId
        val sourceId = dramaId.removePrefix("triple:")
        val platform = retirePlatformOf(sourceId)
        return if (platform.isEmpty()) {
            dramaId
        } else {
            "$platform:$sourceId"
        }
    }

    private fun retireHistoryList(
        entries: List<HistoryEntry>,
    ): List<HistoryEntry> {
        val byKey = LinkedHashMap<String, HistoryEntry>()
        for (entry in entries) {
            val migrated = if (entry.source != "triple") {
                entry
            } else {
                val sourceId = entry.resolvedSourceId
                val platform = retirePlatformOf(sourceId)
                if (platform.isEmpty()) {
                    entry
                } else {
                    entry.copy(
                        dramaId = "$platform:$sourceId",
                        source = platform,
                        sourceId = sourceId,
                    )
                }
            }
            val cur = byKey[migrated.dramaId]
            byKey[migrated.dramaId] = if (cur == null) {
                migrated
            } else {
                val winner = if (
                    migrated.updatedAt > cur.updatedAt
                ) {
                    migrated
                } else {
                    cur
                }
                val loser = if (winner === cur) {
                    migrated
                } else {
                    cur
                }
                val maxEpisode = maxOf(
                    cur.episodeIndex, migrated.episodeIndex,
                )
                val progressSource = listOf(cur, migrated)
                    .filter { it.episodeIndex == maxEpisode }
                    .maxByOrNull { it.position } ?: winner
                winner.copy(
                    episodeIndex = maxEpisode,
                    episodeLabel = progressSource.episodeLabel
                        .ifEmpty { winner.episodeLabel },
                    position = progressSource.position,
                    duration = maxOf(
                        cur.duration, migrated.duration,
                    ),
                    totalEpisodes = maxOf(
                        winner.totalEpisodes,
                        loser.totalEpisodes,
                    ),
                    title = winner.title.ifEmpty {
                        loser.title
                    },
                    coverURL = winner.coverURL
                        .ifEmpty { loser.coverURL },
                    favorite = cur.favorite ||
                        migrated.favorite,
                )
            }
        }
        return byKey.values
            .sortedByDescending { it.updatedAt }
    }

    private fun retireFollowList(
        entries: List<FollowEntry>,
    ): List<FollowEntry> {
        val byKey = LinkedHashMap<String, FollowEntry>()
        for (entry in entries) {
            val alternates = entry.alternates
                .map { retireDramaId(it) }.distinct()
            val migrated = if (entry.source != "triple") {
                if (alternates == entry.alternates) {
                    entry
                } else {
                    entry.copy(alternates = alternates)
                }
            } else {
                val sourceId = entry.sourceId.ifEmpty {
                    entry.dramaId.removePrefix("triple:")
                }
                val platform = retirePlatformOf(sourceId)
                if (platform.isEmpty()) {
                    entry.copy(alternates = alternates)
                } else {
                    val dramaId = "$platform:$sourceId"
                    entry.copy(
                        dramaId = dramaId,
                        source = platform,
                        sourceId = sourceId,
                        alternates = alternates
                            .filter { it != dramaId },
                    )
                }
            }
            val cur = byKey[migrated.dramaId]
            byKey[migrated.dramaId] = when {
                cur == null -> migrated
                else -> {
                    val winner = if (
                        maxOf(
                            migrated.followedAt,
                            migrated.lastCheckedAt,
                        ) > maxOf(
                            cur.followedAt, cur.lastCheckedAt,
                        )
                    ) {
                        migrated
                    } else {
                        cur
                    }
                    winner.copy(
                        knownEpisodes = listOf(
                            cur.knownEpisodes,
                            migrated.knownEpisodes,
                        ).filter { it > 0 }.minOrNull()
                            ?: winner.knownEpisodes,
                        latestEpisodes = maxOf(
                            cur.latestEpisodes,
                            migrated.latestEpisodes,
                        ),
                        alternates = (cur.alternates +
                            migrated.alternates)
                            .filter { it != winner.dramaId }
                            .distinct(),
                    )
                }
            }
        }
        return byKey.values.toList()
    }

    private fun retireDownload(
        record: DownloadRecord,
    ): DownloadRecord {
        val sourceId = record.sourceId.ifEmpty {
            record.dramaId.removePrefix("triple:")
        }
        val platform = retirePlatformOf(sourceId)
        if (platform.isEmpty()) return record
        val dramaId = "$platform:$sourceId"
        return record.copy(
            id = if (record.id.startsWith(record.dramaId)) {
                dramaId + record.id
                    .removePrefix(record.dramaId)
            } else {
                record.id
            },
            dramaId = dramaId,
            source = platform,
            sourceId = sourceId,
        )
    }

    private fun sessionSyncFor(moduleId: String) =
        SessionSyncCoordinator(
            moduleId = moduleId,
            keyStore = SessionSyncKeyStore(
                appContext, lvguoSync.username,
            ),
            isLvguoLoggedIn = { lvguoSync.isLoggedIn },
            exportRecords = {
                val engine = moduleStore.engineFor(moduleId)
                val raw = engine?.accountEntry("exportSession")
                (unwrapAccountEnvelope(raw) as? JSONObject)
                    ?.optJSONArray("records")
            },
            importRecords = { records ->
                val engine = moduleStore.engineFor(moduleId)
                val raw = engine?.accountEntry(
                    "importSession",
                    JSONObject().put("records", records),
                )
                unwrapAccountEnvelope(raw) as? JSONObject
            },
            putEnvelope = { platform, body ->
                lvguoSync.putSessionEnvelope(platform, body)
            },
            getMetadata = { lvguoSync.sessionMetadata() },
            getEnvelope = { lvguoSync.sessionEnvelope(it) },
            localVersions = {
                val engine = moduleStore.engineFor(moduleId)
                val status = unwrapAccountEnvelope(
                    engine?.accountEntry("status"),
                ) as? JSONObject
                val accounts = status?.optJSONArray("accounts")
                val map = HashMap<String, Pair<Long, Long>>()
                if (accounts != null) {
                    for (i in 0 until accounts.length()) {
                        val a = accounts.optJSONObject(i) ?: continue
                        val id = a.optString("platform")
                            .ifEmpty { a.optString("id") }
                        if (id.isNotEmpty()) {
                            map[id] = a.optLong("sessionVersion") to
                                a.optLong("sessionUpdatedAt")
                        }
                    }
                }
                map
            },
            onImported = {
                // 导入采纳即证据：TV 纯靠 import 免登、
                // 从不在本机扫码核验，不写核验记录会被
                // 证据门把三家降级未登录 0/3 自锁
                manifestFor(moduleId)?.accountSlots
                    ?.forEach { markSlotVerified(moduleId, it.id) }
                accountRefreshAt.remove(moduleId)
                injectImportedCookies(moduleId)
                refreshAccountStatus(moduleId)
            },
        )

    /** 440 平台归一：三新源 moduleId 直认（见
     *  defaultAccountId），此处只剩旧 triple 迁移期
     *  只读归一（中文名/域名→规范 id，点边界在
     *  适配器 ownsHost）。 */
    private fun normalizeWebPlatform(
        vararg raw: String,
    ): String = WebPlatformAdapter.platformOf(*raw)

    /** 433 规范平台显示名（webPlatform 写回口径）。 */
    private fun webPlatformDisplayName(
        platformId: String,
    ): String = if (platformId in webPlatforms) {
        WebPlatformAdapter.forPlatform(platformId)
            .displayName
    } else {
        platformId
    }

    /** import 采纳后把源会话 cookie 注入 WebView 免登。
     *  overwrite=false（播放前补注入）：WebView 已有同名
     *  cookie 不覆盖——官方在播放/登录时轮换过的新令牌
     *  比源存储里的旧串新，每次播放拿旧串盖回去会把
     *  VIP 登录态盖失效、官方按未登录放贴片广告（419
     *  底层修）。只补缺失名，import 采纳新会话时才覆盖。 */
    private fun injectImportedCookies(
        moduleId: String,
        extraDomains: List<String> = emptyList(),
        overwrite: Boolean = true,
        onlyPlatform: String = "",
    ) {
        runCatching {
            val engine = moduleStore.engineFor(moduleId) ?: return
            val raw = unwrapAccountEnvelope(
                engine.accountEntry("exportSession"),
            ) as? JSONObject ?: return
            val records = raw.optJSONArray("records") ?: return
            val manager = android.webkit.CookieManager.getInstance()
            var count = 0
            for (i in 0 until records.length()) {
                val r = records.optJSONObject(i) ?: continue
                val cookie = r.optString("cookie")
                if (cookie.isEmpty()) continue
                if (r.optBoolean("deleted") ||
                    r.optString("state") == "deleted" ||
                    r.optString("state") == "expired"
                ) continue
                // 433 记录platform/onlyPlatform都归一：
                // 中文名/域名口径与规范id对齐，cookie链
                // 不再因口径不一致整家漏注入
                val platform = normalizeWebPlatform(
                    r.optString("platform"),
                    r.optString("accountId"),
                    r.optString("platformName"),
                ).ifEmpty { r.optString("platform") }
                val onlyId = normalizeWebPlatform(
                    onlyPlatform,
                ).ifEmpty { onlyPlatform }
                // 防风控：播放前只注入目标平台，不三家全灌
                if (onlyId.isNotEmpty() &&
                    platform != onlyId
                ) continue
                val slotHosts = manifestFor(moduleId)?.accountSlots
                    ?.firstOrNull { it.id == platform }?.hosts
                    .orEmpty()
                val allHosts = manifestFor(moduleId)?.hosts.orEmpty()
                val adapter = WebPlatformAdapter
                    .forModule(moduleId, platform)
                val token = adapter.rootDomain
                    .ifEmpty { platform }
                val hosts = slotHosts.ifEmpty {
                    // 433 域名点边界：evilqq.com不算qq.com
                    allHosts.filter { rawHost ->
                        val h = rawHost.trim().lowercase()
                            .removePrefix("*.")
                            .removePrefix(".")
                        h == token || h.endsWith(".$token")
                    }
                }.map { it.removePrefix("*.").removePrefix(".") }
                    .filter { it.contains(".") }.distinct()
                if (hosts.isEmpty()) continue
                // 410 VIP免广告根因：此前只 setCookie 到具体
                // host 生成 host-only cookie，播放页鉴权子域
                // （腾讯 access/video、爱奇艺/优酷各子域）
                // 拿不到登录态，官方按未登录放贴片广告。
                // 改带 Domain=.根域 Path=/ 注入，整站子域
                // 都带会话；只注入已有 cookie，不探活。
                val root = adapter.rootDomain
                    .ifEmpty { hosts.firstOrNull() ?: "" }
                // 源 webPlayback.cookieDomains 一并注入：
                // 此前只记日志未消费，播放鉴权域不在
                // manifest hosts 时会话进不了播放页
                val extra = extraDomains.map {
                    it.removePrefix("*.").removePrefix(".")
                        .substringBefore("/").lowercase()
                }.filter {
                    it.contains(".") &&
                        (it == root || it.endsWith("." + root))
                }
                // cookie 防污染：只注入本平台根域下 host，
                // slotHosts 混入别家域时绝不把本家 cookie
                // 写到别家域（日记 iqiyi/youku 名出现在
                // 腾讯页）；Domain=.根域 一次覆盖全部子域，
                // 不再逐 host 重复 set（516 条循环注入）
                val targets = (hosts + root + extra).distinct()
                    .filter { it == root || it.endsWith("." + root) }
                // 不覆盖模式：先读 WebView 现有 cookie 名
                // （只记名不记值），已有同名跳过不盖新令牌
                val existingNames = HashSet<String>()
                if (!overwrite) {
                    for (host in targets) {
                        val raw = manager.getCookie(
                            "https://$host/",
                        ).orEmpty()
                        for (part in raw.split(";")) {
                            val kv = part.trim()
                            val eq = kv.indexOf('=')
                            if (eq > 0 &&
                                kv.substring(eq + 1)
                                    .isNotBlank()
                            ) {
                                existingNames.add(
                                    kv.substring(0, eq),
                                )
                            }
                        }
                    }
                }
                // 429 存量污染按名洗：428只滤域，异家
                // cookie名已在正确域内自循环（腾讯页混
                // P00001/P00003/cna）。注入跳过异家名，
                // 并过期清掉WebView里已存的异家名。
                // 440 异家 cookie 名读适配器字段
                // （原样搬 429 白名单，不改名集）
                val foreignNames =
                    adapter.foreignCookieNames
                if (foreignNames.isNotEmpty()) {
                    val existing = manager.getCookie(
                        "https://$root/",
                    ).orEmpty()
                    for (part in existing.split(";")) {
                        val name = part.trim()
                            .substringBefore("=").trim()
                        if (name in foreignNames) {
                            manager.setCookie(
                                "https://$root/",
                                name + "=; Domain=." + root +
                                    "; Path=/; Secure" +
                                    "; Max-Age=0",
                            )
                            count++
                        }
                    }
                }
                val seenNames = HashSet<String>()
                for (pair in cookie.split(";")) {
                    run {
                        val kv = pair.trim()
                        val pairName = kv.substringBefore("=")
                            .trim()
                        if (!seenNames.add(pairName)) {
                            return@run
                        }
                        if (pairName in foreignNames) {
                            return@run
                        }
                        if (!overwrite &&
                            pairName in existingNames
                        ) return@run
                        if (kv.contains("=") &&
                            !kv.startsWith("Domain=", true) &&
                            !kv.startsWith("Path=", true) &&
                            !kv.startsWith("Expires=", true) &&
                            !kv.startsWith("Max-Age=", true) &&
                            !kv.equals("Secure", true) &&
                            !kv.equals("HttpOnly", true) &&
                            !kv.startsWith("SameSite=", true)
                        ) {
                            manager.setCookie(
                                "https://$root/",
                                kv + "; Domain=." + root +
                                    // 长久登录：注入带 180 天持久过期，
                                    // 进程被杀/重启不丢会话 cookie
                                    "; Path=/; Secure; Max-Age=15552000",
                            )
                            count++
                        }
                    }
                }
            }
            manager.flush()
            DiaryStore.add(
                "会话同步注入 cookie：$moduleId 条数=$count" +
                    if (overwrite) "" else " 补缺失不覆盖",
            )
        }
    }

    /**
     * 换绿果账号/退出隔离：清本机爱优腾源会话与
     * WebView cookie，不推墓碑（服务端旧账号记录
     * 保留，其他端不受影响；同账号重登 pull 恢复）。
     * 防旧账号 VIP 会话推到新账号或继续注入播放。
     */
    private fun clearLocalSourceSessionsForAccountSwitch() {
        val ids = webPlatforms
        for (id in ids) {
            if (moduleStore.modules.none { it.id == id }) {
                continue
            }
            runCatching {
                val engine = moduleStore.engineFor(id)
                val payloads = listOf(JSONObject())
                payloads.forEach { payload ->
                    runCatching {
                        engine?.accountEntry("logout", payload)
                    }
                }
            }
            runCatching {
                val manifest = manifestFor(id)
                if (manifest != null) {
                    val domains =
                        manifest.cookieDomainsFor(id)
                    clearWebViewCookies(domains.distinct())
                }
            }
            accountProfiles.remove(id)
            accountKeepAliveAt.remove(id)
        }
        DiaryStore.add(
            "绿果账号切换/退出：已清本机爱优腾源会话",
        )
        publishModules()
    }

    /** shouldExport 后后台推会话（含退出墓碑 PUT）。 */
    fun pushSessionSync(moduleId: String) {
        if (!lvguoSync.isLoggedIn) return
        scope.launch(Dispatchers.IO) {
            runCatching { sessionSyncFor(moduleId).pushExported() }
        }
    }

    private val pullSessionInFlight =
        java.util.concurrent.atomic.AtomicBoolean(false)
    private val pullSessionPending =
        java.util.concurrent.atomic.AtomicBoolean(false)

    @Volatile private var lastPullSessionAt = 0L

    /** 绿果登录后/启动拉会话 import（各带会话源）。
     *  防风控：非手动 5 分钟节流，播放进度 tick 连带
     *  的同步不再每 10 秒全量拉会话/注入/查状态。 */
    fun pullSessionSync(force: Boolean = false) {
        if (!lvguoSync.isLoggedIn) return
        val nowPull = System.currentTimeMillis()
        if (!force && nowPull - lastPullSessionAt < 300_000L) {
            return
        }
        lastPullSessionAt = nowPull
        // 单飞：刷新同步+syncLvguoNow 并发拉会重复
        // import/竞态消费重推标记
        if (!pullSessionInFlight.compareAndSet(false, true)) {
            // 排队不丢弃：本轮完再补拉一轮
            pullSessionPending.set(true)
            return
        }
        scope.launch(Dispatchers.IO) {
          try {
            var keyMismatch = false
            for (module in modules) {
                if (!hasAccountCapability(manifestFor(module.id))) {
                    continue
                }
                runCatching {
                    val coordinator = sessionSyncFor(module.id)
                    coordinator.pullAndImport()
                    if (coordinator.lastKeyMismatch) {
                        keyMismatch = true
                    }
                }
                // 长久登录：无更新记录时 import 不触发注入，
                // 启动仍把本机已有会话注入 WebView 免登
                // 只补缺失不覆盖，防旧串盖轮换新令牌
                injectImportedCookies(
                    module.id, overwrite = false,
                )
            }
            // 服务端会话是另一把密钥加密、本机解不开时
            // 不再静默装没同步：明说去已登录端重新登录
            // 绿果账号对齐密钥，之后本机自动免登
            if (keyMismatch) {
                message = "账号同步密钥未对齐：请在本机" +
                    "「我的」绿果账号区输入密码对齐密钥，" +
                    "对齐后自动同步免登"
            }
            // 密钥信封采纳换了密钥（重新登录自动同密
            // 钥）：本机旧密钥推过的会话密文其他端解不
            // 开，拉取 import 后用新密钥把本地记录重推
            // 一遍。信封 updatedAt 刷新为当前时刻，否
            // 则旧时间戳被服务端已有记录 409 挡下、其
            // 他端永远拉不到本机已登录会话（对齐 iOS
            // reexportAll 的换钥重推目的）
            val keyStore = SessionSyncKeyStore(
                appContext, lvguoSync.username,
            )
            // 406 会话 import 后真刷新账号状态显示
            refreshAccountStatuses()
            // 模块还没 publish 时空转不消费重推标记，
            // 否则换钥重推永久丢失
            if (modules.isNotEmpty() &&
                keyStore.consumeReexportPending()
            ) {
                for (module in modules) {
                    if (!hasAccountCapability(
                            manifestFor(module.id),
                        )
                    ) {
                        continue
                    }
                    runCatching {
                        sessionSyncFor(module.id)
                            .pushExported(freshTimestamp = true)
                    }
                }
            }
          } finally {
            pullSessionInFlight.set(false)
            if (pullSessionPending.getAndSet(false)) {
                pullSessionSync(force = true)
            }
          }
        }
    }
    private var lvguoSyncJob: Job? = null
    // 防抖/退避计时与在飞同步分开记：计时协程到点调
    // syncLvguoNow 时不能误判自己是「同步在飞」
    private var lvguoSyncTimerJob: Job? = null
    // 423 离线队列 dirty：同步在飞期间的新变更不丢，
    // 本轮结束自动补推一轮
    @Volatile private var lvguoSyncDirty = false
    /** 立即同步一轮（登录后/手动/启动），自有账号优先合并。 */
    fun syncLvguoNow() {
        // 登录/注册/配对/退出后都走这里：立即登记本机
        // （退出后以未登录状态登记供空间后台显示，app
        // 设备列表清空只认同账号）
        reportDeviceBinding()
        if (!lvguoSync.isLoggedIn) return
        if (lvguoSyncJob?.isActive == true) {
            lvguoSyncDirty = true
            return
        }
        // 立即同步作废待发防抖/退避计时，免重复一轮
        lvguoSyncTimerJob?.cancel()
        lvguoSyncTimerJob = null
        lvguoSyncDirty = false
        lvguoSyncJob = scope.launch {
            val result = lvguoSync.syncNow(
                historyStore, followStore,
            )
            // 绿果账号会话同步不被历史同步成败绑架：
            // 登录后历史推拉失败也要拉爱优腾等会话
            // import 免登+刷新三平台头像昵称
            pullSessionSync()
            if (result.isSuccess) {
                publishHistory()
                publishFollows()
                lvguoSyncRetryCount = 0
                // 官方双向对账：绿果总账本合并结果回推
                // 各源官方（限速/能力门控在推送内），
                // 源隔离逐源推，爱优腾平台在 sourceId 内
                historyStore.entries.map { it.source }
                    .filter { it.isNotEmpty() }.distinct()
                    .forEach { scheduleHistoryPush(it) }
                // 423 dirty 补推：本轮在飞期间有新变更，
                // 等本轮 job 收尾再排，免误判自己在飞
                if (lvguoSyncDirty) {
                    lvguoSyncDirty = false
                    val finished = lvguoSyncJob
                    scope.launch {
                        finished?.join()
                        scheduleLvguoSync()
                    }
                }
            } else if (lvguoSync.isLoggedIn &&
                lvguoSyncRetryCount < 5
            ) {
                // 离线队列：失败退避重试（1/2/4/8/16 分钟
                // 封顶），本地变更不丢，联网后自动补推；
                // 增量水位保证补推不覆盖别端新数据
                lvguoSyncRetryCount++
                val backoffMs = minOf(
                    60_000L shl (lvguoSyncRetryCount - 1),
                    16 * 60_000L,
                )
                lvguoSyncTimerJob = scope.launch {
                    delay(backoffMs)
                    syncLvguoNow()
                }
            }
        }
    }

    /**
     * 设备登记口径（用户定规）：未登录也照常登记供空间
     * 后台显示未登录设备；app 内列表只拉同绿果账号已
     * 登录设备。登录/退出/换号立即登记本机（账号变化
     * 绕节流在 DiaryUploader 内），换号/退出旧账号列表
     * 立即清空不残留计数。
     */
    private fun reportDeviceBinding() {
        val account =
            if (lvguoSync.isLoggedIn) lvguoSync.username else ""
        if (account != lvguoAccountName) {
            // 换号/退出：旧账号设备立即清掉不残留计数
            devices = emptyList()
            devicesError = ""
        }
        lvguoAccountName = account
        val modulesText = modules
            .joinToString("、") { "${it.name} ${it.version}" }
        if (modulesText.isEmpty()) return
        scope.launch {
            diaryUploader.reportDevice(modulesText, account)
        }
    }

    /** 同步时机：本地变更后 1 秒防抖推自有账号；
     *  防抖窗口内连发合并一轮，在飞期间变更记 dirty
     *  本轮结束补推，播放中持续变更也能周期推出，
     *  切端接续不依赖退出。源官方同步另行限速。 */
    fun scheduleLvguoSync() {
        // 本地缓存先落离线队列：未登录/断网变更不丢，
        // 登录后/下次启动补推绿果总账本
        lvguoSync.markPendingSync()
        if (!lvguoSync.isLoggedIn) return
        if (lvguoSyncJob?.isActive == true) {
            lvguoSyncDirty = true
            return
        }
        // 防抖/退避计时已排：窗口内变更随到点那轮
        // 一起推（同步读的是到点时的最新账本）
        if (lvguoSyncTimerJob?.isActive == true) return
        lvguoSyncTimerJob = scope.launch {
            // 423 进度 tick 本身 10 秒，推送再延 10 秒
            // 跨端要等约 20 秒；防抖只留 1 秒合并连发
            delay(1_000)
            syncLvguoNow()
        }
    }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    // MARK: - 界面状态（主线程读写）
    var modules by mutableStateOf<List<UiModuleItem>>(emptyList())
        private set
    /**
     * 287 模块源商店：仓库索引条目 + 本机已装/可更新状态
     * （见 ModuleCatalog）。软件不再内置模块，首启无模块
     * 自动拉商店装第一个非成人源；其余在商店页一键装/更新。
     */
    var moduleCatalog by mutableStateOf<List<CatalogModuleItem>>(
        emptyList(),
    )
        private set
    var moduleCatalogLoading by mutableStateOf(false)
        private set
    /** 商店索引拉取失败原因（页内展示+重试）；空 = 无失败。 */
    var moduleCatalogError by mutableStateOf("")
        private set
    /** 最近一次拉到的商店索引原始条目（publish 时拼已装状态）。 */
    private var catalogModules: List<CatalogModule> = emptyList()
    private var catalogInstallingIds: Set<String> = emptySet()
    /** 337 本会话已自动更新尝试过的模块 id@版本，防失败循环重试。 */
    private val autoModuleUpdateTried = mutableSetOf<String>()
    /** 341 自动更新失败次数（id@版本）：镜像旧缓存/截断
     *  是瞬时故障，不能一次失败就整会话不再更新。 */
    private val autoModuleUpdateAttempts = mutableMapOf<String, Int>()
    /** 341 定时重试撞上索引加载中时排队，不静默吞掉。 */
    private var pendingCatalogRefresh = false
    private var catalogInstallErrors: Map<String, String> = emptyMap()
    var categories by mutableStateOf<List<UiCategory>>(emptyList())
        private set
    var selectedCategoryId by mutableStateOf("")
        private set
    var homeItems by mutableStateOf<List<UiDrama>>(emptyList())
        private set
    // 初值 true：冷启动首帧先骨架，不闪空态；无源/失败/
    // 冷却等终局路径都必须清（见 refreshHome/loadFirstPage）
    var homeLoading by mutableStateOf(true)
        private set
    var homeHasMore by mutableStateOf(false)
        private set
    var homeWarning by mutableStateOf("")
        private set
    /** 364 源验证冷却截止时刻（epoch ms）+ 所属源：
     *  冷却期内宿主停首页刷新/加载更多/自动取流/评论预取，
     *  首页 warning 倒计时，到期只自动探活一次。
     *  日记#333：登录成功后源 global 冷却不清，宿主反复
     *  重试取流/刷新/加载更多（3秒4次）且无倒计时。 */
    var sourceCooldownUntilMs by mutableStateOf(0L)
        private set
    private var sourceCooldownModuleId = ""
    // 364 按源登记（切源不覆盖旧源闸门），job 同样按源
    private val cooldownUntilByModule = mutableMapOf<String, Long>()
    private val cooldownJobsByModule = mutableMapOf<String, Job>()
    /** 364 评论 verify 独立冷却（只停评论预取，不挡首页，
     *  同 iOS verifyUntil 口径）。 */
    private var commentCooldownUntilMs = 0L
    var homeMode by mutableStateOf(HomeMode.FEED)
        private set
    var searchResults by mutableStateOf<List<UiDrama>>(emptyList())
        private set
    var searchLoading by mutableStateOf(false)
        private set
    var searchLoadingMore by mutableStateOf(false)
        private set
    var searchHasMore by mutableStateOf(false)
        private set
    /** 已提交的搜索词（空 = 还没搜，页面显示最近搜索；对齐 iOS submittedQuery）。 */
    var searchQuery by mutableStateOf("")
        private set
    /** 页内搜索错误（失败/加载更多失败/模块 warning），页内展示+重试。 */
    var searchError by mutableStateOf("")
        private set
    var searchHistory by mutableStateOf<List<String>>(emptyList())
        private set
    /** 模块搜索建议（2.6）：输入防抖后 suggestions(query) 的结果。 */
    var searchSuggestions by mutableStateOf<List<String>>(emptyList())
        private set
    /** 当前模块是否声明 suggestions 能力（搜索页据此决定要不要请求）。 */
    var currentModuleSupportsSuggestions by mutableStateOf(false)
        private set
    /** 榜单（1.14）：当前模块清单声明的板 + 选中板的一页结果。 */
    var rankingBoards by mutableStateOf<List<RankingBoard>>(emptyList())
        private set
    var selectedRankingBoardId by mutableStateOf("")
        private set
    var rankingItems by mutableStateOf<List<UiRankingItem>>(emptyList())
        private set
    var rankingLoading by mutableStateOf(false)
        private set
    var rankingLoadingMore by mutableStateOf(false)
        private set
    var rankingHasMore by mutableStateOf(false)
        private set
    var rankingError by mutableStateOf("")
        private set
    /** 追剧（6.8）：全部关注 + 其中有更新的子集（更新列表页直接用）。 */
    var follows by mutableStateOf<List<FollowEntry>>(emptyList())
        private set
    var followUpdates by mutableStateOf<List<FollowEntry>>(emptyList())
        private set
    /** 应用内迷你播放器（4.29）：null = 没在小窗播。 */
    var miniPlayer by mutableStateOf<MiniPlayerState?>(null)
        private set
    /**
     * 286 当前播放同步源：全屏页切集/进度、PiP 内上下集、
     * 小窗轮询都写这里，详情高亮与 PiP 回详情登记小窗时
     * 读它，不再拿 PlayRequest 的初始集号猜当前集（播放页
     * 内切过集后初始值必 stale）。空 dramaId = 没在播。
     */
    var nowPlayingDramaId by mutableStateOf("")
        private set
    var nowPlayingChapterIndex by mutableStateOf(-1)
        private set
    var nowPlayingPositionMs by mutableStateOf(0L)
        private set
    var nowPlayingDurationMs by mutableStateOf(0L)
        private set
    var nowPlayingPlaying by mutableStateOf(false)
        private set
    /** 封面模糊会话模式 off/adult/all（对齐 iOS CoverBlurState，眼睛按钮切换）。 */
    var coverBlurMode by mutableStateOf("off")
        private set
    /** 当前模块是否声明 adult（封面模糊「仅限制级」判定）。 */
    var currentModuleAdult by mutableStateOf(false)
        private set
    /** 推荐流停留位置（切 tab/进详情返回后恢复，不回第一条）。
     *  374 流畅：普通变量不进 Compose 状态——每页落定写它曾让
     *  根层+HomeScreen 整树重组（正撞新页建播放器帧）；消费方
     *  只在 pager 重建时读一次恢复下标，无需响应式。 */
    var feedPageIndex = 0
        private set
    var feedPageItemId = ""
        private set
    var historyItems by mutableStateOf<List<UiHistoryItem>>(emptyList())
        private set
    var favorites by mutableStateOf<List<UiDrama>>(emptyList())
        private set
    var downloads by mutableStateOf<List<UiDownloadItem>>(emptyList())
        private set
    var settings by mutableStateOf(UiSettings(versionText = VERSION_TEXT))
        private set
    var detailDrama by mutableStateOf<UiDrama?>(null)
        private set
    var detailChapters by mutableStateOf<List<UiChapter>>(emptyList())
        private set
    var detailLoading by mutableStateOf(false)
        private set
    /** 521 当前详情演职（源给/补源/维基补图合并结果，
     *  只认 detailRequestId 那部剧，换剧先清防串）。 */
    var detailActors by mutableStateOf<List<DetailActor>>(
        emptyList(),
    )
        private set
    private val detailActorEnriching =
        java.util.Collections.synchronizedSet(
            mutableSetOf<String>(),
        )
    /** 521 演职补全节流：同剧 10 分钟只补一轮，
     *  无演员剧不每次进详情重复打共用源/维基。 */
    private val detailActorEnrichAt =
        java.util.concurrent.ConcurrentHashMap<String, Long>()
    /** 全屏播放页当前变体；playVariantsChapter 指明它们属于哪一集，防切集串流。 */
    var playDramaId by mutableStateOf("")
        private set
    var playVariants by mutableStateOf<List<UiVariant>>(emptyList())
        private set
    var playVariantsChapter by mutableStateOf(-1)
    /** 369 外部播放请求（三平台官方 App）：MainActivity
     *  消费后拉起官方 App/网页并关播放页。 */
    var externalPlayRequest by mutableStateOf<UiVariant?>(null)
    /** 376 网页播放请求（三平台绿果内官方网页）：
     *  MainActivity 消费后全屏 WebView 打开，不进播放器。 */
    var webPlayRequest by mutableStateOf<UiVariant?>(null)
    /** 429 网页恢复重开计数（key含此值重建WebView）。 */
    var webPlayReloadNonce by mutableStateOf(0)
        private set
    private val webRecoveredKeys =
        java.util.Collections.synchronizedSet(
            mutableSetOf<String>(),
        )
    var webPlayTitle by mutableStateOf("")
        private set
    private var webPlayModuleId = ""
    /** 440 网页播放适配器键（MainActivity 传屏）。 */
    val webPlayModuleIdPublic: String
        get() = webPlayModuleId

    /** 关闭网页播放：清平台状态防跨源串台。 */
    fun closeWebPlay() {
        webPlayRequest = null
        webPlayModuleId = ""
        webPlayAccountId = ""
        webPlayCookieDomains = emptyList()
    }
    // 439 当前请求集号：publish 验集号防同剧切集迟到串集
    private var playChapterRequest = -1
    private var webPlayAccountId = ""
    private var webPlayCookieDomains: List<String> = emptyList()
    /** 网页播放当前剧/集（播放内选集面板用，TV 遥控切集）。 */
    var webPlayDrama by mutableStateOf<UiDrama?>(null)
        private set
    var webPlayChapter by mutableStateOf(-1)
        private set

    /** 网页播放选集表：只出源真实集数（1.1.4 不补集，
     *  官方只有几集就几集，不按总集数合成假集）。 */
    fun webPlayEpisodes(): List<UiChapter> {
        val drama = webPlayDrama ?: return emptyList()
        return chaptersForPlayback(
            drama, webPlayChapter.coerceAtLeast(0),
        )
    }

    /** 432 影院续播：同集历史位置秒，异集不串。 */
    fun webResumeSec(): Int {
        val drama = webPlayDrama ?: return 0
        val old = historyStore.bestProgressEntry(
            drama.id, drama.title,
            drama.source.ifEmpty { moduleStore.currentSourceId },
        ) ?: return 0
        return if (old.episodeIndex == webPlayChapter) {
            old.position.toInt()
        } else {
            0
        }
    }

    /** 432 影院选集：走 beginPlay 正常取源切集。 */
    fun selectWebEpisode(index: Int) {
        val drama = webPlayDrama ?: return
        if (index == webPlayChapter) return
        beginPlay(drama, index)
    }

    /** 截流进原生播放器：官方页主流上报后验时长滤贴片
     *  广告（<100 秒拒），收集画质变体后切系统/内置
     *  播放器（暂停/拖进度/倍速/画质/选集全可用），
     *  不再停在网页控件。VIP 会话已注入，截到的是
     *  会员主流免广告；验不过留网页兜底不黑屏。 */
    var capturedStreamNonce by mutableStateOf(0)
        private set
    /** 420 截流切原生时的续播点：网页正片进度优先，
     *  无则同集历史进度；广告短进度不进这里。 */
    var capturedStartPositionMs by mutableStateOf(0L)
        private set
    private var capturedWebPositionMs = 0L
    private var capturedWebDurationMs = 0L
    private val capturedCandidates =
        java.util.Collections.synchronizedList(
            mutableListOf<UiVariant>(),
        )
    private var capturedPublishJob:
        kotlinx.coroutines.Job? = null
    // 防风控串行限速：验流只开 1 路。旧版每个候选各开一路
    // IO 验流（JS 一次可报几十个地址），清单/MP4 探测
    // 与 WebView 正片抢带宽和低端 TV CPU，越验越卡、
    // 画面越不出；同址在验中也不重复验。
    private val capturedVerifySemaphore =
        kotlinx.coroutines.sync.Semaphore(1)
    private val capturedInFlight =
        java.util.Collections.synchronizedSet(
            mutableSetOf<String>(),
        )
    private var capturedForKey = ""
    // 收集窗延长状态：首个验过候选起窗，后到更高画质
    // 延长截止（总上限 2.5s），验流在途未完也短延等
    // 它落池，防 800ms 窗把迟到最高画质丢在窗外
    @Volatile private var capturedPublishStartedAt = 0L
    @Volatile private var capturedPublishDeadlineMs = 0L
    @Volatile private var capturedBestQuality = -1
    private val capturedPublishedAt =
        java.util.Collections.synchronizedMap(
            mutableMapOf<String, Long>(),
        )
    // 426 候选时长表（variant id -> 秒）：发布前按时长
    // 滤试看/分片/预告，短流不冒充整集进本地播放器
    private val capturedDurations =
        java.util.Collections.synchronizedMap(
            mutableMapOf<String, Double>(),
        )
    // 439 截流池验 key：候选入池打所属集 key，发布
    // 只取本集候选，切集后迟到验完的旧集候选不混池
    private val capturedCandidateKeys =
        java.util.Collections.synchronizedMap(
            mutableMapOf<String, String>(),
        )
    // 433 试看提示去重（同集只提示一次，不刷屏）
    private var capturedTrialNoticeKey = ""

    /** 当前网页播放平台槽位是否已认已登录（VIP 认领）。
     *  槽位无缓存/未登录都算未认：试看流时长与试看页
     *  时长天然吻合，不能靠时长吻合冒充正片放行。 */
    private fun webVipRecognized(): Boolean {
        // 429 登录不等于VIP：只认源vipStatus真信号，
        // 未知/非会员都不放行试看冒充正片
        val accountId = normalizeWebPlatform(
            webPlayRequest?.webAccountId.orEmpty(),
            webPlayAccountId,
            webPlayRequest?.webPlatform.orEmpty(),
        )
        val slot = accountProfiles[webPlayModuleId]?.accounts
            ?.firstOrNull { it.id == accountId }
            ?: return false
        return slot.loggedIn && slot.vipKnown && slot.isVip
    }

    /** 429 页面没认VIP恢复：试看/广告被滤后只恢复
     *  一次——洗异家cookie名+重注入本平台会话+
     *  先认VIP+重开原页，让官方重新鉴权生成主流。
     *  同集只一次防风控，不探活不轮换身份。 */
    private fun recoverWebVipOnce(key: String) {
        if (!webRecoveredKeys.add(key)) return
        val moduleId = webPlayModuleId
        val accountId = normalizeWebPlatform(
            webPlayRequest?.webAccountId.orEmpty(),
            webPlayAccountId,
            webPlayRequest?.webPlatform.orEmpty(),
        )
        if (moduleId.isEmpty() || accountId.isEmpty()) return
        DiaryStore.add(
            "网页未认VIP恢复一次：平台=$accountId 集=" +
                (webPlayChapter + 1),
        )
        scope.launch {
            withContext(Dispatchers.IO) {
                injectImportedCookies(
                    moduleId, webPlayCookieDomains,
                    overwrite = true,
                    onlyPlatform = accountId,
                )
                fetchVipStatusBlocking(moduleId, accountId)
            }
            if (webPlayRequest != null &&
                (capturedForKey == key ||
                    capturedForKey.isEmpty())
            ) {
                capturedCandidates.clear()
                capturedDurations.clear()
                capturedCandidateKeys.clear()
                capturedWebDurationMs = 0L
                capturedWebPositionMs = 0L
                webPlayReloadNonce++
            }
        }
    }

    fun onWebStreamCaptured(
        streamUrl: String,
        headers: Map<String, String>,
        webPositionMs: Long = 0L,
        webDurationMs: Long = 0L,
        playlistText: String = "",
    ) {
        val drama = webPlayDrama ?: return
        if (webPlayRequest == null) return
        // 先认 VIP 再取源：VIP 集且该平台槽位缓存未认
        // 已登录时，截到的多半是试看/贴片，不发布进
        // 本地播放器，留原页等官方认会员后重报主流；
        // 槽位无缓存（未查过）不拦，防误杀免登同步态
        val vipSlot = accountProfiles[webPlayModuleId]
            ?.accounts?.firstOrNull {
                it.id == normalizeWebPlatform(
                    webPlayRequest?.webAccountId.orEmpty(),
                    webPlayAccountId,
                    webPlayRequest?.webPlatform.orEmpty(),
                )
            }
        // 433 trialInfo门控：会员集VIP未认（mayShowTrial/
        // trialRisk=high）截到的多半试看/贴片，不进本地
        // 播放器、如实提示留官方页；VIP已认后同集重报放行
        if ((webPlayRequest?.webMayShowTrial == true ||
                webPlayRequest?.webTrialRisk == "high") &&
            !webVipRecognized()
        ) {
            // 439 trial 门控触发 recover 重报：旧版只
            // 提示就 return，VIP 永不恢复、主流永不
            // 重报，截流永远0。先认VIP+重注入会话+
            // 重开原页一次（同集只一次防风控），重报
            // 后 VIP 已认则放行进本地播放器
            val recoverKey = drama.id + "#" + webPlayChapter
            if (capturedForKey.isEmpty()) {
                capturedForKey = recoverKey
            }
            recoverWebVipOnce(recoverKey)
            val noticeKey = drama.id + "#" + webPlayChapter
            if (capturedTrialNoticeKey != noticeKey) {
                capturedTrialNoticeKey = noticeKey
                DiaryStore.add(
                    "截流试看标记不取源 平台=" +
                        normalizeWebPlatform(
                            webPlayRequest
                                ?.webAccountId.orEmpty(),
                            webPlayAccountId,
                        ) + " 集=" + (webPlayChapter + 1) +
                        " trialRisk=" +
                        webPlayRequest?.webTrialRisk,
                )
                message = "会员集 VIP 未认到，官方页可能" +
                    "试看/广告，已留在官方页播放"
            }
            return
        }
        if (vipSlot != null && !vipSlot.loggedIn &&
            isVipChapter(drama.id, webPlayChapter)
        ) {
            DiaryStore.add(
                "截流未认VIP不取源 平台=" + vipSlot.id +
                    " 集=" + (webPlayChapter + 1),
            )
            return
        }
        // 防横跳只锁失败：原生终局失败后 3 分钟内同址
        // 不再截流（留网页兜底）；成功出过首帧不锁，
        // 用户正常重进/切回本集照常截流。无结果记录且
        // 发布后 20 秒内秒退回网页=原生没播起来就弹回，
        // 同样暂锁防循环横跳。内嵌清单无流地址时以
        // Referer 为键（发布/结果登记同口径）。
        val lockKey = streamUrl.ifEmpty {
            headers["Referer"].orEmpty()
        }
        val nowMs = System.currentTimeMillis()
        val outcome = if (lockKey.isEmpty()) null
            else CapturedNativeOutcome.outcome(lockKey)
        if (outcome != null && !outcome.first &&
            nowMs - outcome.second < 180_000L
        ) {
            return
        }
        val publishedAt = if (lockKey.isEmpty()) null
            else capturedPublishedAt[lockKey]
        if (publishedAt != null &&
            outcome?.first != true &&
            nowMs - publishedAt < 20_000L
        ) {
            return
        }
        val key = drama.id + "#" + webPlayChapter
        if (capturedForKey != key) {
            capturedForKey = key
            capturedPublishJob?.cancel()
            capturedCandidates.clear()
            capturedDurations.clear()
            capturedCandidateKeys.clear()
            capturedPublishStartedAt = 0L
            capturedPublishDeadlineMs = 0L
            capturedBestQuality = -1
            capturedWebPositionMs = 0L
            capturedWebDurationMs = 0L
        }
        // 只认正片时长下的网页进度，贴片广告 21 秒
        // 之类短进度不污染原生续播点
        // 时长与进度分开记：旧版进度不涨就不记时长，
        // 截流早期 pos=0 时正片时长永远记不上，后面
        // 时长吻合校验与续播点全失效。
        // VIP 集未认会员时 <10 分钟网页时长是试看时长，
        // 不记作正片时长——否则试看流靠时长吻合进本地
        // 播放器、整集主流反被时长不吻合拒掉
        val trialDuration = webDurationMs in 100_001L..599_999L &&
            isVipChapter(drama.id, webPlayChapter) &&
            !webVipRecognized()
        if (webDurationMs > 100_000L && !trialDuration) {
            capturedWebDurationMs = webDurationMs
            if (webPositionMs > capturedWebPositionMs) {
                capturedWebPositionMs = webPositionMs
            }
        }
        // 同 Referer/同流地址多档清单靠清单哈希区分，
        // 旧版只认流地址，高清档在验流入口就被去重丢掉
        val inFlightKey = when {
            playlistText.contains("#EXTM3U") ->
                streamUrl + "|pl:" + playlistText.hashCode()
            else -> streamUrl
        }
        if (!capturedInFlight.add(inFlightKey)) return
        scope.launch(Dispatchers.IO) {
          try {
            capturedVerifySemaphore.acquire()
            try {
            // 连接层自管头不透传：Range 会让清单只回
            // 一段、播放器定位读错位（同 sanitize 口径）
            val hdrs = headers.filterKeys { name ->
                name.lowercase() !in setOf(
                    "host", "range", "content-length",
                    "accept-encoding", "connection",
                    "transfer-encoding",
                )
            }.toMutableMap()
            runCatching {
                val cookie = android.webkit.CookieManager
                    .getInstance().getCookie(streamUrl)
                if (!cookie.isNullOrEmpty()) {
                    hdrs.putIfAbsent("Cookie", cookie)
                }
            }
            hdrs.putIfAbsent(
                "User-Agent",
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
                    "AppleWebKit/537.36 (KHTML, like Gecko) " +
                    "Chrome/120.0.0.0 Safari/537.36",
            )
            // 420 验总时长滤贴片/分片：HLS 清单 EXTINF
            // 求和（master 无 EXTINF 认主流）、DASH
            // mediaPresentationDuration、MP4 元数据
            // 时长+高度。验出 <=100 秒一律拒，不把广告
            // 或单个分片当整集切进原生播放器。
            val lowerPath = runCatching {
                java.net.URI(streamUrl).path
                    ?.lowercase().orEmpty()
            }.getOrDefault("")
            var durationSec = -1.0
            var bandwidth = 0L
            var height = 0
            var effectiveUrl = streamUrl
            val segments = lowerPath.split("/")
            val isManifestPath =
                lowerPath.endsWith(".m3u8") ||
                    lowerPath.endsWith(".mpd") ||
                    "m3u8" in segments || "mpd" in segments
            // 421 爱奇艺内嵌清单文本：EXTINF 总时长验正片。
            // 只认时长合格（>100 秒）且与流地址一致的清单：
            // 流地址非清单路径（mp4/页面）时清单与地址对不
            // 上，弃清单只验流地址本身；清单时长不合格也
            // 绝不塞进变体（旧版流地址时长合格就把不合格
            // 清单一并带上，播放器供给的是贴片清单）。
            var attachedPlaylist = ""
            if (playlistText.contains("#EXTM3U")) {
                val extinf = Regex("#EXTINF:([0-9.]+)")
                    .findAll(playlistText).sumOf {
                        it.groupValues[1].toDoubleOrNull() ?: 0.0
                    }
                when {
                    extinf <= 100.0 -> DiaryStore.add(
                        "截流内嵌清单时长不合格弃用 时长=" +
                            extinf.toInt() + "秒",
                    )
                    streamUrl.isEmpty() -> {
                        // 走 UiVariant.playlistText 内存供给，
                        // 不落盘；Referer 作相对分片解析基准
                        effectiveUrl = headers["Referer"]
                            ?: ""
                        durationSec = extinf
                        attachedPlaylist = playlistText
                    }
                    isManifestPath -> {
                        durationSec = extinf
                        attachedPlaylist = playlistText
                    }
                    else -> DiaryStore.add(
                        "截流内嵌清单与流地址不一致弃清单，" +
                            "只验流地址",
                    )
                }
                if (attachedPlaylist.isNotEmpty()) {
                    // 清单自带分辨率/码率先认，免合格清单
                    // 画质未知被低估
                    height = Regex("RESOLUTION=\\d+x(\\d+)")
                        .findAll(attachedPlaylist)
                        .mapNotNull {
                            it.groupValues[1].toIntOrNull()
                        }.maxOrNull() ?: 0
                    bandwidth = Regex("(?i)BANDWIDTH=(\\d+)")
                        .findAll(attachedPlaylist)
                        .mapNotNull {
                            it.groupValues[1].toLongOrNull()
                        }.maxOrNull() ?: 0L
                }
            }
            if (durationSec <= 0 && isManifestPath &&
                streamUrl.isNotEmpty()
            ) {
                runCatching {
                    // TV 慢修：清单流式逐行解析，不再整表
                    // 读进 200 万字缓冲再正则扫全表；超时
                    // 6s+下钻 6s 缩到 3.5s+3.5s，验不过
                    // 尽快放行下一候选，不拖住切原生。
                    fun fetchManifest(
                        target: String,
                    ): Triple<Double, Int, Pair<Long, String?>> {
                        val conn = java.net.URL(target)
                            .openConnection()
                            as java.net.HttpURLConnection
                        conn.connectTimeout = 3_500
                        conn.readTimeout = 3_500
                        hdrs.forEach { (k, v) ->
                            conn.setRequestProperty(k, v)
                        }
                        var extinf = 0.0
                        var maxHeight = 0
                        var maxBandwidth = 0L
                        var lastVariant: String? = null
                        var dashDuration = -1.0
                        try {
                            conn.inputStream.bufferedReader()
                                .useLines { lines ->
                                    for (raw in lines) {
                                        val line = raw.trim()
                                        if (line.startsWith(
                                                "#EXTINF:",
                                            )
                                        ) {
                                            extinf += line
                                                .removePrefix(
                                                    "#EXTINF:",
                                                )
                                                .substringBefore(",")
                                                .toDoubleOrNull()
                                                ?: 0.0
                                        } else if (line.startsWith(
                                                "#EXT-X-STREAM-INF",
                                            )
                                        ) {
                                            Regex(
                                                "RESOLUTION=\\d+x(\\d+)",
                                            ).find(line)?.let {
                                                maxHeight = maxOf(
                                                    maxHeight,
                                                    it.groupValues[1]
                                                        .toIntOrNull()
                                                        ?: 0,
                                                )
                                            }
                                            Regex(
                                                "(?i)BANDWIDTH=(\\d+)",
                                            ).find(line)?.let {
                                                maxBandwidth = maxOf(
                                                    maxBandwidth,
                                                    it.groupValues[1]
                                                        .toLongOrNull()
                                                        ?: 0L,
                                                )
                                            }
                                        } else if (line.isNotEmpty() &&
                                            !line.startsWith("#")
                                        ) {
                                            lastVariant = line
                                        }
                                        if (dashDuration <= 0 &&
                                            line.contains(
                                                "mediaPresentationDuration=",
                                            )
                                        ) {
                                            val dur = Regex(
                                                "mediaPresentationDuration=" +
                                                    "\"PT(?:(\\d+)H)?" +
                                                    "(?:(\\d+)M)?" +
                                                    "([0-9.]+)S\"",
                                            ).find(line)
                                            if (dur != null) {
                                                dashDuration =
                                                    (dur.groupValues[1]
                                                        .toDoubleOrNull()
                                                        ?: 0.0) * 3600 +
                                                        (dur.groupValues[2]
                                                            .toDoubleOrNull()
                                                            ?: 0.0) * 60 +
                                                        (dur.groupValues[3]
                                                            .toDoubleOrNull()
                                                            ?: 0.0)
                                            }
                                        }
                                        Regex(
                                            "height=\"(\\d+)\"",
                                        ).findAll(line).forEach {
                                            maxHeight = maxOf(
                                                maxHeight,
                                                it.groupValues[1]
                                                    .toIntOrNull()
                                                    ?: 0,
                                            )
                                        }
                                    }
                                }
                        } finally {
                            conn.disconnect()
                        }
                        val dur = if (extinf > 0) {
                            extinf
                        } else {
                            dashDuration
                        }
                        return Triple(
                            dur, maxHeight,
                            maxBandwidth to lastVariant,
                        )
                    }
                    val (dur0, height0, extra) =
                        fetchManifest(streamUrl)
                    if (dur0 > 0) durationSec = dur0
                    height = height0
                    bandwidth = extra.first
                    // master 无 EXTINF：下钻变体验总时长，
                    // 未知时长不放行（广告 master 时长短
                    // 会被滤）；只下钻一次、流式读。
                    val variantUrl = extra.second
                    if (durationSec <= 0 &&
                        variantUrl != null &&
                        !lowerPath.endsWith(".mpd") &&
                        "mpd" !in segments
                    ) {
                        runCatching {
                            val resolved = java.net.URI(
                                streamUrl,
                            ).resolve(variantUrl).toString()
                            val vdur = fetchManifest(
                                resolved,
                            ).first
                            if (vdur > 0) durationSec = vdur
                        }
                    }
                }
            } else if (durationSec <= 0 &&
                lowerPath.endsWith(".mp4")
            ) {
                runCatching {
                    val retriever =
                        android.media.MediaMetadataRetriever()
                    try {
                        retriever.setDataSource(
                            streamUrl, hdrs,
                        )
                        val durMs = retriever
                            .extractMetadata(
                                android.media
                                    .MediaMetadataRetriever
                                    .METADATA_KEY_DURATION,
                            )?.toLongOrNull() ?: -1L
                        if (durMs >= 0) {
                            durationSec = durMs / 1000.0
                        }
                        height = retriever.extractMetadata(
                            android.media
                                .MediaMetadataRetriever
                                .METADATA_KEY_VIDEO_HEIGHT,
                        )?.toIntOrNull() ?: 0
                    } finally {
                        retriever.release()
                    }
                }
            }
            // 421 验流收紧：未知时长改拒（旧 fail-open
            // 广告 master 可误切）；与网页正片时长差
            // 超 20% 也拒，防截到别的视频/广告
            if (durationSec <= 100.0) {
                DiaryStore.add(
                    "截流滤贴片/未知 时长=" +
                        durationSec.toInt() + "秒",
                )
                return@launch
            }
            if (capturedWebDurationMs > 100_000L) {
                val webSec = capturedWebDurationMs / 1000.0
                if (kotlin.math.abs(durationSec - webSec) >
                    webSec * 0.2
                ) {
                    DiaryStore.add(
                        "截流时长不吻合 流=" +
                            durationSec.toInt() + " 网页=" +
                            webSec.toInt(),
                    )
                    return@launch
                }
            }
            // 426 广告期短流拒：上报时网页时长是贴片
            // （<=100 秒）且候选 <10 分钟，多半试看/预告/
            // 分片（仙逆171 正片 3分29 即此），不进本地；
            // 广告期预载的整集主流时长够长照常放行跳广告
            if (webDurationMs in 1L..100_000L &&
                durationSec < 600.0
            ) {
                // 435 VIP已认短正片放行：#485仙逆171
                // 正片本身209秒，广告期截到主流被当
                // 试看滤掉，本地播放器0次只能等广告。
                // VIP已认+时长>100秒即正片主流，放行
                // 进本地播放器跳广告；未认仍滤防试看
                if (webVipRecognized()) {
                    DiaryStore.add(
                        "截流VIP短正片广告期放行 时长=" +
                            durationSec.toInt() + "秒",
                    )
                } else {
                    DiaryStore.add(
                        "截流滤广告期短流 时长=" +
                            durationSec.toInt() + "秒 网页=" +
                            (webDurationMs / 1000),
                    )
                    return@launch
                }
            }
            // 426 VIP集试看过滤（425 口径恢复）：VIP集
            // <10分钟且与网页正片时长不吻合一律拒，
            // 章节 vip 标记缺失时靠发布前短流确认兜底
            // 428 VIP 集 <10 分钟一律拒，不再认网页
            // 时长吻合例外（试看页时长与试看流吻合
            // 正是 426 卡死根因）
            if (isVipChapter(drama.id, webPlayChapter) &&
                durationSec < 600.0 &&
                // 435 VIP已认不滤短正片（广告期网页
                // 时长是贴片15秒，吻合校验永不成立）
                !webVipRecognized() &&
                !(capturedWebDurationMs > 100_000L &&
                    kotlin.math.abs(
                        durationSec -
                            capturedWebDurationMs / 1000.0,
                    ) <= capturedWebDurationMs / 1000.0 * 0.2)
            ) {
                DiaryStore.add(
                    "截流滤VIP试看 时长=" +
                        durationSec.toInt() + "秒",
                )
                recoverWebVipOnce(key)
                return@launch
            }
            if (effectiveUrl.isEmpty()) return@launch
            val quality = when {
                height >= 1800 -> 2160
                height >= 1260 -> 1440
                height >= 900 -> 1080
                height >= 600 -> 720
                height >= 420 -> 480
                height > 0 -> 360
                bandwidth >= 8_000_000 -> 2160
                bandwidth >= 4_000_000 -> 1080
                bandwidth >= 1_500_000 -> 720
                bandwidth > 0 -> 480
                // 高度码率都探不到=未知画质，不许伪造
                // 1080P 压过真实 720 档；0 档排序垫底，
                // 只作无已知档时的兜底线路
                else -> 0
            }
            val probe = when {
                attachedPlaylist.contains("#EXTM3U") -> "HLS"
                lowerPath.endsWith(".mpd") ||
                    "mpd" in segments -> "DASH"
                lowerPath.endsWith(".mp4") -> "MP4"
                else -> "HLS"
            }
            val variant = UiVariant(
                // 同 Referer 多档清单 id 带清单哈希区分
                id = "captured-" + effectiveUrl.hashCode() +
                    "-" + attachedPlaylist.hashCode(),
                label = if (quality > 0) {
                    quality.toString() + "P"
                } else {
                    "未知画质"
                },
                url = effectiveUrl,
                headers = hdrs,
                quality = quality,
                probeContainer = probe,
                playlistText = attachedPlaylist,
            )
            // 439 验流期间已切集：旧集候选不入新集池
            if (capturedForKey != key) {
                DiaryStore.add(
                    "截流候选集号已变丢弃 候选集=" + key +
                        " 当前集=" + capturedForKey,
                )
                return@launch
            }
            synchronized(capturedCandidates) {
                // 去重认 url+清单：同 Referer 不同清单是
                // 不同画质档全保留；同址同清单只留画质
                // 高的那条，旧版先到低清把后到高清顶掉
                val sameIdx = capturedCandidates
                    .indexOfFirst {
                        it.url == effectiveUrl &&
                            it.playlistText ==
                            attachedPlaylist
                    }
                when {
                    sameIdx < 0 ->
                        capturedCandidates.add(variant)
                    quality >
                        capturedCandidates[sameIdx].quality ->
                        capturedCandidates[sameIdx] = variant
                }
            }
            capturedDurations[variant.id] = durationSec
            capturedCandidateKeys[variant.id] = key
            DiaryStore.add(
                "截流主流 画质=" +
                    (if (quality > 0) quality.toString()
                    else "未知") +
                    " 时长=" + durationSec.toInt(),
            )
            // 收集窗：首个验过候选起 800ms；后到更高画质
            // 把截止延到其后 600ms、验流在途未完短延等
            // 落池，总上限首候选后 2.5s 封顶——既不丢迟到
            // 最高画质，也不无限推迟发布（旧版固定 800ms
            // 窗外高清全丢、更旧版每候选重计 2.5s 无限拖）。
            if (webPlayRequest == null) {
                // 已切原生后迟到的候选不留池，免同集重进
                // 网页时旧签名地址混进下一轮发布
                synchronized(capturedCandidates) {
                    capturedCandidates.remove(variant)
                }
                return@launch
            }
            val publishJob = synchronized(
                capturedCandidates,
            ) {
                val nowWin = System.currentTimeMillis()
                if (capturedPublishJob?.isActive == true) {
                    if (quality > capturedBestQuality) {
                        capturedBestQuality = quality
                        capturedPublishDeadlineMs = minOf(
                            capturedPublishStartedAt + 4_000L,
                            maxOf(
                                capturedPublishDeadlineMs,
                                nowWin + 800L,
                            ),
                        )
                    }
                    null
                } else {
                    capturedPublishStartedAt = nowWin
                    capturedPublishDeadlineMs = nowWin + 1_200L
                    capturedBestQuality = quality
                    scope.launch {
                while (true) {
                    val waitMs = capturedPublishDeadlineMs -
                        System.currentTimeMillis()
                    if (waitMs > 0) {
                        kotlinx.coroutines.delay(waitMs)
                        continue
                    }
                    // 还有候选在验流（可能是迟到高清）：
                    // 短延等它落池，总上限 4s 不突破
                    if (capturedInFlight.isNotEmpty() &&
                        System.currentTimeMillis() -
                        capturedPublishStartedAt < 4_000L
                    ) {
                        capturedPublishDeadlineMs = minOf(
                            capturedPublishStartedAt + 4_000L,
                            System.currentTimeMillis() + 500L,
                        )
                        continue
                    }
                    // 426 短流确认窗：池里最长 <10 分钟且
                    // 网页正片时长未确认吻合时不发布，等
                    // 整集主流/网页时长上报（上限 15 秒，
                    // 广告 15 秒内正片主流通常已预载上报）；
                    // 超时仍短流按试看丢弃留原页，不黑屏
                    val poolMaxDur = synchronized(
                        capturedCandidates,
                    ) {
                        capturedCandidates.maxOfOrNull {
                            capturedDurations[it.id] ?: 0.0
                        } ?: 0.0
                    }
                    val webSecNow =
                        capturedWebDurationMs / 1000.0
                    // 436 发布门控对齐435放行：#489仙逆171
                    // VIP已认+209秒正片已放行入池，但embed
                    // 网页时长报0，吻合校验永不成立，卡满
                    // 15秒整池丢弃本地播放器0次。VIP已认+
                    // 时长>100秒（贴片已在验流滤掉）即确认
                    // 发布跳广告；未认仍须网页时长吻合防试看
                    val shortConfirmed =
                        poolMaxDur >= 600.0 ||
                            (webVipRecognized() &&
                                poolMaxDur > 100.0) ||
                            (!isVipChapter(
                                drama.id, webPlayChapter,
                            ) && webSecNow > 100.0 &&
                                kotlin.math.abs(
                                    poolMaxDur - webSecNow,
                                ) <= webSecNow * 0.2)
                    if (!shortConfirmed &&
                        System.currentTimeMillis() -
                        capturedPublishStartedAt < 15_000L
                    ) {
                        capturedPublishDeadlineMs =
                            System.currentTimeMillis() + 1_000L
                        continue
                    }
                    break
                }
                // 439 publish 验集号：收集窗内切集时
                // capturedForKey 可能还没被新集捕获改写，
                // 必须核当前网页集号/剧 id 与候选集一致，
                // 旧集流绝不发布到新集号下串播
                if (capturedForKey != key ||
                    webPlayRequest == null ||
                    webPlayDrama?.id != drama.id ||
                    (drama.id + "#" + webPlayChapter) != key
                ) {
                    DiaryStore.add(
                        "截流发布集号不符丢弃 候选集=" + key +
                            " 当前集=" + webPlayDrama?.id +
                            "#" + webPlayChapter,
                    )
                    return@launch
                }
                val variants = synchronized(
                    capturedCandidates,
                ) {
                    // 有 HLS/DASH 清单主流时丢 mp4
                    // （可能是分片）；默认最高画质排首
                    fun isManifest(v: UiVariant): Boolean {
                        // 内嵌清单变体 url 是 Referer 页、
                        // 路径无 .m3u8，旧判定把它当 mp4
                        // 类丢掉，爱奇艺截流永远切不了原生
                        if (v.playlistText.contains(
                                "#EXTM3U",
                            )
                        ) {
                            return true
                        }
                        val path = runCatching {
                            java.net.URI(v.url).path
                                ?.lowercase().orEmpty()
                        }.getOrDefault("")
                        val segs = path.split("/")
                        return path.endsWith(".m3u8") ||
                            path.endsWith(".mpd") ||
                            "m3u8" in segs || "mpd" in segs
                    }
                    // 已知画质清单在场才丢 mp4（防分片）；
                    // 只有未知画质清单时不压真实已知档
                    // （如 720 mp4），未知档排序垫底兜底
                    // 426 时长过滤：与池内最长差一倍以上
                    // 的短流（试看/分片/预告）丢弃；最长
                    // 仍 <10 分钟且网页时长不吻合整池丢弃
                    // 留原页播放，不切本地黑屏错时长
                    val maxDur = capturedCandidates
                        .filter {
                            capturedCandidateKeys[it.id] == key
                        }
                        .maxOfOrNull {
                            capturedDurations[it.id] ?: 0.0
                        } ?: 0.0
                    val webSecPub =
                        capturedWebDurationMs / 1000.0
                    // 436 同上：VIP已认+>100秒即发布，
                    // 不再被网页时长0二次拦截（#489）
                    val durationOk = maxDur >= 600.0 ||
                        (webVipRecognized() &&
                            maxDur > 100.0) ||
                        (!isVipChapter(
                            drama.id, webPlayChapter,
                        ) && webSecPub > 100.0 &&
                            kotlin.math.abs(
                                maxDur - webSecPub,
                            ) <= webSecPub * 0.2)
                    if (!durationOk) {
                        DiaryStore.add(
                            "截流短流未确认不发布 最长=" +
                                maxDur.toInt() + "秒 网页=" +
                                webSecPub.toInt() +
                                " 留原页",
                        )
                        capturedCandidates.clear()
                        capturedDurations.clear()
                        capturedCandidateKeys.clear()
                        return@launch
                    }
                    val longPool = capturedCandidates
                        .filter {
                            // 439 池内只认本集 key 候选
                            capturedCandidateKeys[it.id] ==
                                key &&
                                (capturedDurations[it.id]
                                    ?: 0.0) >= maxDur * 0.5
                        }
                    val pool = if (longPool.any {
                            isManifest(it) && it.quality > 0
                        }
                    ) {
                        longPool.filter {
                            isManifest(it)
                        }
                    } else {
                        longPool
                    }
                    pool.sortedByDescending {
                        it.quality
                    }.mapIndexed { i, v ->
                        v.copy(isDefault = i == 0)
                    }.also {
                        // 发布即清池：旧签名地址不串
                        // 到下一轮截流
                        capturedCandidates.clear()
                        capturedDurations.clear()
                        capturedCandidateKeys.clear()
                    }
                }
                if (variants.isEmpty()) return@launch
                // 续播点：网页正片进度优先，无则同集
                // 历史进度（未看完才续）
                capturedStartPositionMs = when {
                    capturedWebDurationMs > 100_000L &&
                        capturedWebPositionMs > 1_000L &&
                        capturedWebPositionMs <
                        capturedWebDurationMs - 5_000L ->
                        capturedWebPositionMs
                    else -> historyItems.firstOrNull {
                        it.drama.id == drama.id &&
                            it.chapterIndex ==
                            webPlayChapter &&
                            !it.finished
                    }?.positionMs ?: 0L
                }
                playVariants = variants
                playVariantsChapter =
                    webPlayChapter.coerceAtLeast(0)
                // 截流变体进同集缓存：原生播放器恢复/
                // 切回本集先用它，不立刻弹回网页
                variantCache[key] =
                    variants to System.currentTimeMillis()
                variants.forEach {
                    capturedPublishedAt[it.url] =
                        System.currentTimeMillis()
                }
                capturedBestQuality = -1
                capturedPublishStartedAt = 0L
                capturedPublishDeadlineMs = 0L
                DiaryStore.add(
                    "截流切原生播放器 画质=" +
                        (variants.first().quality
                            .takeIf { it > 0 }
                            ?.let { it.toString() + "P" }
                            ?: "未知") +
                        " 变体=" + variants.size +
                        " 续播=" +
                        capturedStartPositionMs / 1000 +
                        "秒 系统核优先内置其次",
                )
                webPlayRequest = null
                capturedStreamNonce++
                onWebPlaybackSessionRefreshed()
                    }.also { capturedPublishJob = it }
                }
            }
            if (publishJob == null) return@launch
            } finally {
                capturedVerifySemaphore.release()
            }
          } finally {
            capturedInFlight.remove(inFlightKey)
          }
        }
    }

    private var lastWebSessionPushMs = 0L

    /** 网页播放中/退出时 cookie 可能已被官方刷新：flush 落盘 +
     *  节流 export 本地会话推同步最新（只读本机源存储，
     *  不探活、不重复登录、不打官方接口）。 */
    fun onWebPlaybackSessionRefreshed() {
        runCatching {
            android.webkit.CookieManager.getInstance().flush()
        }
        val moduleId = webPlayModuleId
        if (moduleId.isEmpty()) return
        val now = System.currentTimeMillis()
        if (now - lastWebSessionPushMs < 300_000L) return
        lastWebSessionPushMs = now
        // 1.1.3/1.1.4 长久登录被动回传：正常播放时官方
        // 刷新过的 cookie 从 WebView 被动读回交源
        // reportSession（cookiesByPlatform），源采纳续期
        // 打版本；同 cookie 源侧防抖、墓碑不复活。只读
        // 本机 cookie，不探活、不重复登录、不打官方接口，
        // cookie 值绝不进日记。回传后刷新该源三平台各自
        // 头像/昵称显示，shouldExport 时推会话同步最新。
        // 440 默认本家：三新源空 accountId 默认
        // moduleId，被动回传不丢
        val accountId = defaultAccountId(
            moduleId,
            normalizeWebPlatform(
                webPlayRequest?.webAccountId.orEmpty(),
                webPlayAccountId,
                webPlayRequest?.webPlatform.orEmpty(),
            ).ifEmpty { webPlayAccountId },
        )
        val domains = webPlayRequest?.webCookieDomains
            ?.ifEmpty { webPlayCookieDomains }
            ?: webPlayCookieDomains
        scope.launch(Dispatchers.IO) {
            runCatching {
                val manager =
                    android.webkit.CookieManager.getInstance()
                val pairs = LinkedHashMap<String, String>()
                // 426 只读当前平台域，三家 cookie 不交叉
                // cookie 防污染：只读当前平台根域，源给的
                // cookieDomains 含三家时不把别家 cookie
                // 读回冒充本家回传（交叉污染源头）
                val readRoot = WebPlatformAdapter
                    .forModule(moduleId, accountId)
                    .rootDomain
                val hosts = domains.map {
                    it.removePrefix("*.").removePrefix(".")
                        .substringBefore("/").lowercase()
                }.filter {
                    it.contains(".") && (readRoot.isEmpty() ||
                        it == readRoot ||
                        it.endsWith("." + readRoot))
                }.distinct()
                    .ifEmpty {
                        if (readRoot.isEmpty()) emptyList()
                        else listOf(readRoot)
                    }
                for (host in hosts) {
                    val raw = manager.getCookie(
                        "https://$host/",
                    ).orEmpty()
                    for (part in raw.split(";")) {
                        val kv = part.trim()
                        val eq = kv.indexOf('=')
                        if (eq > 0) {
                            pairs[kv.substring(0, eq)] = kv
                        }
                    }
                }
                if (pairs.isNotEmpty() &&
                    accountId.isNotEmpty()
                ) {
                    val engine =
                        moduleStore.engineFor(moduleId)
                    val payload = JSONObject()
                        .put("accountId", accountId)
                        .put("platform", accountId)
                        .put(
                            "cookiesByPlatform",
                            JSONObject().put(
                                accountId,
                                pairs.values.joinToString("; "),
                            ),
                        )
                    val raw = engine?.accountEntry(
                        "reportSession", payload,
                    )
                    val data = unwrapAccountEnvelope(raw)
                        as? JSONObject
                    val shouldExport = data
                        ?.optJSONObject("sessionSyncExport")
                        ?.optBoolean("shouldExport") == true ||
                        data?.optJSONObject("sessionSync")
                            ?.optBoolean("shouldExport") == true
                    DiaryStore.add(
                        "长久登录被动回传：$moduleId/$accountId" +
                            " 条数=" + pairs.size +
                            " 同步=" + shouldExport,
                    )
                    if (shouldExport &&
                        lvguoSync.isLoggedIn
                    ) {
                        pushSessionSync(moduleId)
                    }
                } else if (lvguoSync.isLoggedIn) {
                    pushSessionSync(moduleId)
                }
                // 三平台各自头像/昵称跟源 status 刷新
                refreshAccountStatus(moduleId)
            }
        }
    }

    /** 该剧所属源是否声明网页/外部播放（详情点播拦截：
     *  不开内置播放器，resolve 后直接开官方网页/App）。 */
    fun isExternalOrWebSource(drama: UiDrama): Boolean {
        val mf = manifestFor(
            drama.source.ifEmpty { moduleStore.currentSourceId },
        ) ?: return false
        return mf.hasWebPlayback || mf.hasExternalPlayback
    }

    /** 431 原页反推嵌入播放页（源 1.1.4 公式）：
     *  腾讯 txp iframe、优酷 player embed、爱奇艺 m 站
     *  lite；已是 embed/lite 或反推不出保持原样。 */
    private fun embedVariantOf(
        variant: UiVariant,
        moduleId: String = "",
    ): UiVariant {
        // 432 根因：webPlatform 是中文名（腾讯视频），
        // 431 只认 tencent 致 embed 反推永不触发；
        // accountId 优先+中文名+域名三重归一。
        // 433 归一结果写回 webAccountId/webPlatform
        // 规范值：源已给 embed/lite 也写回，cookie
        // onlyPlatform/VIP链/会话回传全拿到规范平台，
        // 不再各链自己猜口径；域名判定带点边界。
        val pageHost = runCatching {
            android.net.Uri.parse(
                variant.webFallbackUrl
                    .ifEmpty { variant.webPlayUrl },
            ).host.orEmpty().lowercase()
        }.getOrNull().orEmpty()
        // 440 当前 moduleId 直认优先（显式传参，
        // 不读全局旧 webPlayModuleId 防跨源串平台
        // 致本家 cookie 整家跳过），旧 triple 才
        // 走 accountId/中文名/域名 shim
        val platform = if (moduleId in webPlatforms) {
            defaultAccountId(
                moduleId, variant.webAccountId,
            )
        } else {
            normalizeWebPlatform(
                variant.webAccountId,
                variant.webPlatform,
                pageHost,
            )
        }
        val normalized = if (platform.isNotEmpty()) {
            variant.copy(
                webAccountId = platform,
                webPlatform = webPlatformDisplayName(
                    platform,
                ),
            )
        } else {
            variant
        }
        if (normalized.webRoute in setOf("embed", "lite")) {
            return normalized
        }
        val pageUrl = variant.webFallbackUrl
            .ifEmpty { variant.webPlayUrl }
        // 440 单家 embed 公式读适配器 deriveEmbed
        val (embed, route) = WebPlatformAdapter
            .forPlatform(platform).deriveEmbed(pageUrl)
            ?: return normalized
        DiaryStore.add(
            "431 embed嵌入页先保证能播 平台=" + platform +
                " route=" + route,
        )
        return normalized.copy(
            webPlayUrl = embed,
            webFallbackUrl = pageUrl,
            webRoute = route,
            webBorderless = route == "embed",
            // 434 契约referer原样：源没给时原页地址
            // 即referer（embed顶层加载带原页Referer）
            webReferer = normalized.webReferer
                .ifEmpty { pageUrl },
            webLoadMode = normalized.webLoadMode
                .ifEmpty { "top-level" },
        )
    }

    /** 外部/网页变体统一发布：网页优先，外部兜底。 */
    private fun publishExternalOrWeb(
        drama: UiDrama,
        variant: UiVariant,
        chapterIndex: Int = -1,
    ) {
        if (variant.isWeb) {
            // 410 播放前重新注入源会话 cookie 再打开网页：
            // 此前只在会话 import 时注入一次，注入失败/
            // cookie 被清后播放页永远未登录态（VIP 也放
            // 广告）。exportSession 只读本机源存储不打
            // 官方接口，不探活不触发风控。注入在 IO，
            // 完成后回主线程发布，迟到结果不串剧。
            val moduleId = drama.source.ifEmpty {
                moduleStore.currentSourceId
            }
            // 431 嵌入播放页先保证能播（主人拍板）：恢复
            // TV 1.0.38 能播的 embed 路线。源 1.1.7+ 只给
            // 原页，宿主按 1.1.4 同款公式从原页反推
            // embed/lite（纯字符串零请求），原页留作
            // fallback；截流只作增强，不挡 embed 画面。
            val effective = embedVariantOf(variant, moduleId)
            // 433 试看标记如实提示：会员集VIP未认可能
            // 试看/广告，不假称免广告；VIP已认广告仍
            // 可能播（源adMayPlay）只进日记不打扰
            if (effective.webMayShowTrial ||
                effective.webTrialRisk == "high"
            ) {
                message = "会员集 VIP 未认到，官方页可能" +
                    "试看/广告；先确认该平台登录与会员档位"
            }
            DiaryStore.add(
                "网页试看标记 平台=" + effective.webAccountId +
                    " trialRisk=" +
                    effective.webTrialRisk.ifEmpty { "未标记" } +
                    " mayShowTrial=" +
                    effective.webMayShowTrial +
                    " adMayPlay=" + effective.webAdMayPlay,
            )
            // 先认 VIP：播放前刷新账号状态，槽位缓存
            // 过期/为空时截流门控误判未认或漏放试看
            refreshAccountStatus(moduleId)
            scope.launch {
                // 434 源1.2.0契约：load前注入cookie完成
                // 才发布播放请求（WebView顶层加载embed
                // 不套iframe，cookie先行不匿名试看）
                withContext(Dispatchers.IO) {
                    injectImportedCookies(
                        moduleId, effective.webCookieDomains,
                        onlyPlatform = effective.webAccountId,
                        // 435 播放前覆盖注入：#485补缺失
                        // 条数4/0，WebView存量旧/匿名令牌
                        // 永不被源VIP会话替换，embed按
                        // 未认VIP放广告+209试看。源会话经
                        // 被动回传保持最新，覆盖为权威值
                        overwrite = true,
                    )
                }
                DiaryStore.add(
                    "网页播放契约 平台=" +
                        effective.webAccountId +
                        " loadMode=" +
                        effective.webLoadMode
                            .ifEmpty { "top-level" } +
                        " route=" + effective.webRoute +
                        " viewport=" +
                        effective.webViewportWidth +
                        " referer原样=" +
                        effective.webReferer.isNotEmpty() +
                        " UA桌面=" +
                        effective.webUserAgent
                            .contains("Windows NT"),
                )
                // 439 publish 验集号：同剧已切到别集时
                // 迟到的网页请求不覆盖当前集
                if (playDramaId == drama.id &&
                    (chapterIndex < 0 ||
                        playChapterRequest == chapterIndex)
                ) {
                    webPlayModuleId = moduleId
                    webPlayAccountId = effective.webAccountId
                    webPlayCookieDomains =
                        effective.webCookieDomains
                    webPlayTitle = drama.title
                    webPlayDrama = drama
                    if (chapterIndex >= 0) {
                        webPlayChapter = chapterIndex
                    }
                    webPlayRequest = effective
                    // 423 选集表为空先补拉详情，截流切
                    // 原生后选集/集数才有表可显
                    if (chaptersFor(drama.id).isEmpty()) {
                        prefetchDetail(drama)
                    }
                }
            }
        } else {
            externalPlayRequest = variant
        }
        playVariants = emptyList()
        playVariantsChapter = -1
    }
    /** 推荐流已 resolve 的变体（dramaId -> 第 1 集变体），失败记 feedErrors。 */
    var feedVariants by mutableStateOf<Map<String, List<UiVariant>>>(emptyMap())
        private set
    var feedErrors by mutableStateOf<Map<String, String>>(emptyMap())
        private set
    var feedLoadingIds by mutableStateOf<Set<String>>(emptySet())
        private set
    /**
     * 275 pager 会话键：只在切分类/切源（clearHomeCaches）时递增。
     * 旧版 HomeScreen 以首条 id 为 pager key，后台刷新/尾部合并
     * 换了首条就整 pager 重建、当前条被打断；会话键不变时
     * homeItems 尾部增删不重建 pager，当前页纹丝不动。
     */
    var feedSessionKey by mutableStateOf(0)
        private set
    /** 一次性提示（安装结果/错误/未接入功能），MainActivity 展示后 clearMessage。 */
    var message by mutableStateOf<String?>(null)
    /** 流量播放提醒待确认标题（非空时 MainActivity 弹确认；
     *  确认走 confirmTrafficPlay，取消走 cancelTrafficPlay）。 */
    var trafficWarnTitle by mutableStateOf<String?>(null)
        private set
    private var pendingTrafficPlay: Pair<UiDrama, Int>? = null
    private var trafficWarnAcked = false
        private set
    var loginRequest by mutableStateOf<LoginRequest?>(null)
        private set

    /** 已登录守卫：关登录请求并提示（MainActivity 渲染层兜底）。 */
    fun dismissLoginRequest(msg: String) {
        loginRequest = null
        message = msg
    }
    /** 312 原生短信登录弹窗（绕开登录页网关 502/显示不全）。 */
    var smsLoginRequest by mutableStateOf<SmsLoginRequest?>(null)
        private set
    var smsLoginBusy by mutableStateOf(false)
        private set
    var smsLoginError by mutableStateOf("")
        private set
    var smsLoginNotice by mutableStateOf("")
        private set
    /** 发码冷却截止时刻（epoch ms），弹窗据此倒计时。 */
    var smsResendAtMs by mutableStateOf(0L)
        private set
    var moduleHomeModes by mutableStateOf<Map<String, String>>(emptyMap())
        private set
    /** 355 每源短视频模式开关（源声明 shortVideo 才有）。 */
    var shortVideoModes by mutableStateOf<Map<String, Boolean>>(emptyMap())
        private set
    val shortVideoMode: Boolean
        // TV 短视频已删净：电视恒网格浏览，旧开关值保留
        // 不覆写（手机同账号不受影响），有效口径恒关
        get() = !tvDevice &&
            manifestFor(moduleStore.currentSourceId)
            ?.forcedGrid != true &&
            shortVideoModes[moduleStore.currentSourceId] == true &&
            manifestFor(moduleStore.currentSourceId)?.capabilities?.let {
                it.contains("shortVideo") || it.contains("shortVideoMode")
            } == true
    /**
     * TV 非短视频界面恒网格/行式浏览（HomeScreen TV 不进
     * pager），数据层冷启动与首页调度一律按 GRID 口径：
     * 不武装 FEED 独占门、不开 8 路竞速、不洗牌/不走流池。
     * 只改有效口径，不覆写 homeMode 状态与持久化值（手机
     * 偏好/切回手机口径不受影响）；短视频模式保留 FEED。
     */
    private val tvGridCaliber: Boolean
        get() = tvDevice && !shortVideoMode
    private val homeFeedCaliber: Boolean
        get() = shortVideoMode ||
            (homeMode == HomeMode.FEED && !tvGridCaliber)
    private val homeGridCaliber: Boolean
        get() = !homeFeedCaliber

    /** 358 短视频模式固定向源要 shortVideo 类别，永不拿短剧推荐类。 */
    private fun effectiveHomeCategoryId(): String =
        if (shortVideoMode) "shortVideo" else selectedCategoryId

    /**
     * 362 抖音官方推荐不洗牌：短剧 recommend（精选小剧场）与
     * 短视频 shortVideo（tab/feed）按源给的官方顺序上屏，
     * 下拉刷新传 refresh+seen 换批。其他源首页真随机是长期
     * 规格、抖音其他类别（题材/热播等）也维持原口径，
     * 一律不在这里动。
     */
    private fun officialOrder(
        moduleId: String = moduleStore.currentSourceId,
        categoryId: String = effectiveHomeCategoryId(),
    ): Boolean = moduleId == "douyin" &&
        (categoryId == "recommend" || categoryId == "shortVideo")

    /** 362 已看 sourceId（刷新换批去重用，封顶 500 防 payload 膨胀）。 */
    private fun seenSourceIds(): JSONArray {
        val seen = JSONArray()
        homeItems.asSequence()
            .map { sourceIdOf(it) }
            .filter { it.isNotEmpty() }
            .distinct()
            .take(500)
            .forEach { seen.put(it) }
        return seen
    }

    /** 358 短视频只刷短视频：源混入短剧/未标记条目一律滤掉。 */
    private fun shortOnly(items: List<UiDrama>): List<UiDrama> =
        if (!shortVideoMode) {
            items
        } else {
            items.filter { it.contentType == "shortVideo" }
        }

    var diagnosticsText by mutableStateOf("")
        private set
    var backupFilePath by mutableStateOf("")
        private set
    var storageBreakdown by mutableStateOf<StorageBreakdown?>(null)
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
    // 378 我的设备（三端同口径，复用日记仓注册表）
    var devices by mutableStateOf<List<DeviceInfo>>(emptyList())
        private set
    var devicesLoading by mutableStateOf(false)
        private set
    var devicesError by mutableStateOf("")
        private set
    // 382 当前绿果账号名（未登录为空）：设备列表门控
    // 与计数只认它，登录/退出即时刷新不滞后同步完成
    var lvguoAccountName by mutableStateOf(
        if (lvguoSync.isLoggedIn) lvguoSync.username else "",
    )
        private set

    private val diaryUploader = DiaryUploader(
        context = appContext,
        versionName = APP_VERSION,
        versionCode = BuildConfig.VERSION_CODE,
        settingsProvider = {
            // TV 内置令牌全自动上报：存量开关为关也有效开启；手机看开关
            (settings.diaryUploadEnabled || tvDevice) to
                settings.diaryUploadRepo
        },
    )

    /** 527 首页不显源名：只显当前合并分组名。 */
    val currentSourceName: String
        get() = SourceGroups.nameOf(settings.activeSourceGroup)

    /** 当前分组可用成员（已装+启用+非18+，按设置序）。 */
    fun activeGroupMembers(): List<String> {
        val wanted = if (
            SourceGroups.normalizeGroup(settings.activeSourceGroup) ==
            SourceGroups.SHORT
        ) settings.groupShortSources else settings.groupVideoSources
        val usable = moduleStore.modules
            .filter { it.isUsable && it.enabled && it.manifest?.adult != true }
            .map { it.id }.toSet()
        return wanted.filter { it in usable }
            .ifEmpty { wanted }
    }

    /** 一键切换分组：历史/收藏/搜索/首页全随分组。 */
    fun switchSourceGroup(groupId: String) {
        val next = SourceGroups.normalizeGroup(groupId)
        if (next == settings.activeSourceGroup &&
            categories.isNotEmpty()
        ) return
        updateSettings(settings.copy(activeSourceGroup = next))
        // 当前源对齐到新组首个可用成员（详情/取流底座），
        // 界面仍只显分组名
        activeGroupMembers().firstOrNull()?.let { first ->
            if (first != moduleStore.currentSourceId) {
                scope.launch {
                    withContext(Dispatchers.IO) {
                        moduleStore.setCurrent(first)
                    }
                    publishModules()
                }
            }
        }
        selectedCategoryId = "group:全部"
        // 不同分组不同界面：短剧竖屏流/视频网格
        if (!tvDevice) {
            homeMode = if (SourceProfiles.groupHomeMode(next) ==
                "feed"
            ) HomeMode.FEED else HomeMode.GRID
        }
        homeItems = emptyList()
        searchResults = emptyList()
        searchQuery = ""
        publishHistory()
        refreshHome(userRefresh = true)
    }

    /** 三平台源用 manifest 本家名（腾讯视频/爱奇艺/优酷）。 */
    private fun displayModuleName(id: String, name: String): String =
        when (id) {
            // catalog 名仍是英文 id，商店/胶囊显本家名
            else -> name
        }

    val currentSourceId: String
        get() = modules.firstOrNull { it.isCurrent }?.id ?: ""

    // MARK: - 内部缓存（原始模型，resolveMedia 需要 ChapterItem.raw 原样回传）
    // 主要缓存封顶 LRU：长会话/TV 常驻不无限涨。访问序
    // LinkedHashMap + 同步封装（取流/detail 多 IO 线程并发
    // 读写，260 口径）；超限摘最久未用，被摘条目下次现拉，
    // 只影响缓存命中不影响正确性。keys/values/entries 给
    // 快照（内部无迭代消费方）。切源 clearHomeCaches 全清。
    private class BoundedLruCache<K, V>(
        private val maxEntries: Int,
    ) : MutableMap<K, V> {
        private val map = LinkedHashMap<K, V>(16, 0.75f, true)

        private fun trimLocked() {
            while (map.size > maxEntries) {
                val eldest = map.keys.firstOrNull() ?: break
                map.remove(eldest)
            }
        }

        override val size: Int
            get() = synchronized(map) { map.size }
        override fun isEmpty(): Boolean =
            synchronized(map) { map.isEmpty() }
        override fun containsKey(key: K): Boolean =
            synchronized(map) { map.containsKey(key) }
        override fun containsValue(value: V): Boolean =
            synchronized(map) { map.containsValue(value) }
        override fun get(key: K): V? =
            synchronized(map) { map[key] }
        override fun put(key: K, value: V): V? =
            synchronized(map) {
                val prev = map.put(key, value)
                trimLocked()
                prev
            }
        override fun remove(key: K): V? =
            synchronized(map) { map.remove(key) }
        override fun putAll(from: Map<out K, V>) {
            synchronized(map) {
                for ((k, v) in from) map[k] = v
                trimLocked()
            }
        }
        override fun clear() {
            synchronized(map) { map.clear() }
        }
        override val keys: MutableSet<K>
            get() = synchronized(map) { LinkedHashSet(map.keys) }
        override val values: MutableCollection<V>
            get() = synchronized(map) { ArrayList(map.values) }
        override val entries: MutableSet<MutableMap.MutableEntry<K, V>>
            get() = synchronized(map) {
                LinkedHashSet<MutableMap.MutableEntry<K, V>>().apply {
                    for ((k, v) in map) {
                        add(object : MutableMap.MutableEntry<K, V> {
                            override val key: K = k
                            override var value: V = v
                            override fun setValue(newValue: V): V {
                                val old = value
                                value = newValue
                                return old
                            }
                            override fun equals(other: Any?): Boolean =
                                other is Map.Entry<*, *> &&
                                    key == other.key &&
                                    value == other.value
                            override fun hashCode(): Int =
                                (key?.hashCode() ?: 0) xor
                                    (value?.hashCode() ?: 0)
                            override fun toString(): String =
                                "$key=$value"
                        })
                    }
                }
            }
        override fun equals(other: Any?): Boolean =
            synchronized(map) { map == other }
        override fun hashCode(): Int =
            synchronized(map) { map.hashCode() }
        override fun toString(): String =
            synchronized(map) { map.toString() }
    }

    private val dramaRaw = BoundedLruCache<String, DramaItem>(600)
    private val chaptersRaw =
        BoundedLruCache<String, List<ChapterItem>>(120)
    // 333 详情新鲜度：5 分钟内进详情免重拉（模块侧同口径缓存）
    private val detailFetchedAt = BoundedLruCache<String, Long>(120)
    // 279 落盘第1集种子（跳过detail）
    private val feedSeeds = BoundedLruCache<String, ChapterItem>(120)
    // "dramaId#chapter" -> (变体, 取址时刻)；新鲜度 600 秒（对齐 iOS episodeCache）
    private val variantCache =
        BoundedLruCache<String, Pair<List<UiVariant>, Long>>(240)
    // 525 共用画质缓存：key=剧#集#集号#勾选集 ->
    // (分组, 时刻)。命中秒回不重查共用源；空结果
    // 只记 60 秒负缓存防面板连开反复打源。in-flight
    // 去重走 AppState scope，面板关掉/切集取消调用方
    // 也不中断后台补齐，补完进缓存下次秒开。
    private val sharedQualityCache =
        BoundedLruCache<String, Pair<List<SharedQualityGroup>, Long>>(120)
    private val sharedQualityInFlight =
        ConcurrentHashMap<String, Deferred<List<SharedQualityGroup>>>()
    // 525 共用源同名剧映射缓存：源#规范化标题 -> 该源
    // 剧目，免每集重开面板都 search 一遍（详情/变体
    // 各有自己的缓存，集数更新靠详情刷新）。
    private val sharedCandidateCache =
        BoundedLruCache<String, UiDrama>(240)
    private val inFlight =
        ConcurrentHashMap<String, Deferred<List<UiVariant>>>()
    // 285 峰时暴增调度（用户口径：首开最大并行竞速、快滑/
    // 快切集峰时临时增线程，正常后续不增、峰后回收）：
    // resolve 链准入闸——并发上限 = 模块实例池上限 4，超额
    // 链在 AppState 队列按优先级排队（当前0 > 下一条/竞速
    // 候选1 > 正常预取2 > 暴增外圈/重验3），不进实例池
    // 阻塞队列。池内排队不可取消（阻塞 acquire），快滑时
    // 过期链堵死池、当前链同优先级 FIFO 干等；闸内排队可
    // 取消可插队。外圈链（优先级>=2）至多占 3 名额，
    // 留 1 名额给快滑/快切的新当前直入，不等外圈收尾；
    // 当前/下一条/竞速候选可用满 4。闸本身不增线程：
    // 正常窗口 3 链直通，行为不变。与 ModuleEngine 池
    // 扩 8 的协调（285 验线B）：闸 4 为主协调，闸内链
    // 与常态池 4 对齐、正常永不触发扩容；池扩 8 只兜底
    // 闸外旁路（detail 预取/进详情、force 重试重复链）
    // 占池，且池未暖满 4 不扩，防首开冷建 WebView 拖
    // 首帧（见 ModuleEngine.acquireInstance）。
    private class ResolveGateWaiter(
        var priority: Int,
        val seq: Long,
        val deferred: CompletableDeferred<Unit>,
        val lvguo: Boolean = false,
    ) {
        var granted = false
    }
    private val resolveGateLock = Any()
    private var resolveGateRunning = 0
    // 4.0.28配套:红果官方空响应限流,lvguo源取流并发限3
    private var resolveGateLvguoRunning = 0
    private val LVGUO_RESOLVE_LIMIT = 1 // 486学官方:红果取流串行
    private var resolveGateSeq = 0L
    private val resolveGateQueue = ArrayList<ResolveGateWaiter>()
    private val resolveGateWaiterByKey =
        HashMap<String, ResolveGateWaiter>()
    // TV 池只有 2 实例，闸须与池同宽：闸 3 时第 3 条链
    // 进池排队，排队时长吃掉模块 15s 调用预算报模块
    // 超时；闸 2 让超额链在可取消/可升优先的闸内等。
    // 手机不变
    private val RESOLVE_GATE_LIMIT = 2 // 486学官方:取流并发封顶2
    /** inFlight 等待者计数：过期取消只取消独占等待的链，
     *  播放/下载同 key 在等时不误伤。 */
    private val inFlightWaiters =
        ConcurrentHashMap<String, java.util.concurrent.atomic.AtomicInteger>()
    // 285 首开竞速：首条无落盘流时首条+下3候选 4 链并行
    // （池上限），先到先播换位到首位；首帧/换位/滑走即
    // 结束竞速并回收外圈候选，后续恢复正常窗口。
    // 296 近期冷启动首条记忆（落盘12条）：池60带流常只有1条，
    // 旧版首条只在带流条里选=同一视频钉死首位（日记6次同首条）。
    // 首条改全池随机且避开近期首条，带流条只作竞速兜底候选。
    private val recentHeadPrefs by lazy {
        appContext.getSharedPreferences("feed_recent_heads", 0)
    }
    private fun recentHeadIds(): List<String> =
        recentHeadPrefs.getString("ids", "")?.split("\n")
            ?.filter { it.isNotEmpty() } ?: emptyList()
    private fun noteRecentHead(id: String) {
        if (id.isEmpty()) return
        val next = (listOf(id) + recentHeadIds().filter { it != id })
            .take(12)
        recentHeadPrefs.edit().putString("ids", next.joinToString("\n"))
            .apply()
    }
    /** 真随机开关（首页推荐设置）：开才洗牌+避近期首条，
     *  关按源给顺序原样上屏。allowShuffle=false 为下拉
     *  换一批关闭时本次刷新不洗牌。抖音官方推荐保序由
     *  调用方 officialOrder 另行守门，不在此放宽。 */
    private fun homeOrdered(
        items: List<UiDrama>,
        allowShuffle: Boolean = true,
    ): List<UiDrama> =
        if (settings.homeRandom && allowShuffle) {
            avoidRecentHead(items.shuffled())
        } else {
            items
        }

    private fun maybeShuffled(
        items: List<UiDrama>,
        allowShuffle: Boolean = true,
    ): List<UiDrama> =
        if (settings.homeRandom && allowShuffle) {
            items.shuffled()
        } else {
            items
        }

    // 长按不感兴趣：标记集落盘（封顶 500），首页各上屏
    // 路径经 deduped(filterDisliked=true) 过滤；搜索不滤
    // （主动搜仍找得到）。入口在 HomeScreen 长按卡片，
    // 接线点：combinedClickable onLongClick ->
    // appState.dislikeDrama(drama)，且仅
    // settings.homeLongPressDislike 开时挂长按。
    private var dislikedIdsCache: Set<String>? = null
    private var dislikedIds: Set<String>
        get() = dislikedIdsCache ?: runCatching {
            val array = JSONArray(
                settingsStore.getString("dislikedDramaIds", "[]"),
            )
            (0 until array.length())
                .mapNotNull {
                    array.optString(it).takeIf { id ->
                        id.isNotEmpty()
                    }
                }.toSet()
        }.getOrDefault(emptySet()).also {
            dislikedIdsCache = it
        }
        set(value) {
            dislikedIdsCache = value
        }

    fun dislikeDrama(drama: UiDrama) {
        if (!settings.homeLongPressDislike) return
        if (drama.id.isEmpty() || drama.id in dislikedIds) return
        dislikedIds = (dislikedIds + drama.id)
            .toList().takeLast(500).toSet()
        settingsStore.put(
            "dislikedDramaIds",
            JSONArray(dislikedIds.toList()).toString(),
        )
        homeItems = homeItems.filter { it.id != drama.id }
        message = "已标记不感兴趣，首页不再显示《${drama.title}》"
        DiaryStore.add("不感兴趣标记：${drama.title}（${drama.id}）")
    }

    /** 洗牌后避开近期首条：首条若是近期首条，与第一个非近期条换位。 */
    private fun avoidRecentHead(items: List<UiDrama>): List<UiDrama> {
        if (items.size < 2) return items
        val recent = recentHeadIds().toSet()
        if (items[0].id !in recent) return items
        val idx = items.indexOfFirst { it.id !in recent }
        if (idx <= 0) return items
        return items.toMutableList().also {
            val t = it[0]; it[0] = it[idx]; it[idx] = t
        }
    }
    // 285 快滑峰值：2s 内翻页>=3 次进暴增（窗口当前+5，
    // 外圈立即并行不等 900ms），停滑 4s 后回收到正常
    // 窗口当前+2 并取消外圈链，不常驻抢资源。
    private val feedChangeTimes = java.util.ArrayDeque<Long>()
    private var lastFeedIndex = -1
    // 285 快切集峰值：2s 内切集>=3 次（或 800ms 内连切
    // 2 次）进暴增，当前集最高优先 + 后续 4 集并行预取；
    // 正常切集只预取下一集（既有口径不变）。切过头/回退
    // 的预取链立即取消回收。
    private val episodeSwitchTimes = java.util.ArrayDeque<Long>()
    private var lastPlayChapterKey = ""
    private val neighborJobs = HashMap<String, Job>()
    private var playerResolveJob: Job? = null
    private var playerResolveKey = ""
    // 266 resolve 总超时（detail+resolveMedia 串行封顶）
    private val RESOLVE_TIMEOUT_MS = 20_000L
    // 271 流地址缓存 TTL 300->600s：日记 resolve 无缓存
    // 反复取流 14-19s；地址过期由播放恢复链 force 重取
    private val VARIANT_TTL_MS = 600_000L
    // 271 seasons 结果会话缓存：进详情不再每次打模块（LRU 封顶）
    private val seasonsCache =
        BoundedLruCache<String, List<UiSeasonEntry>>(120)
    // seasons 空结果负缓存时刻（10 分钟，防恒空源反复抢池）
    private val seasonsEmptyAt = BoundedLruCache<String, Long>(120)
    // seasons 单飞：全局至多一路选季查找占池。同剧并发
    // 进详情合并等同一结果；异剧查找进行中直接让路返回
    // 空（不负缓存，下次进详情再查），不让两路选季占满
    // TV 双实例池堵 resolve 取流
    private val seasonsInFlightLock = Any()
    private var seasonsInFlightKey: String? = null
    private var seasonsInFlight: Deferred<List<UiSeasonEntry>>? = null
    // 311 抖音锁集静默顶同集：换源UI归抖音源，宿主零弹窗；
    // 详情/开播时后台预找其他已装源同剧映射（严匹配宁缺
    // 毋错），锁集直接用映射源同集变体顶播，无感播放；
    // 找不到只提示「暂无免费版」，绝不弹官方解锁。
    private val douyinFreeMap =
        ConcurrentHashMap<String, List<UiDrama>>()
    private val douyinFreeMiss =
        ConcurrentHashMap<String, Long>()
    private val douyinFreeInFlight =
        ConcurrentHashMap<String, Deferred<List<UiDrama>>>()
    /** detail in-flight 合并表（260）：resolve 顺带 detail 与
     *  prefetchDetail/openDrama 同剧并发只打一次模块 detail，
     *  旧版各打各的、重复占 4 实例池（259 首页慢根因之一）。 */
    private val detailInFlight =
        ConcurrentHashMap<String, Deferred<Pair<DramaItem, List<ChapterItem>>>>()
    /** feed 异步探针去重（260）：同 key 只探一轮。 */
    private val asyncProbing = ConcurrentHashMap.newKeySet<String>()
    // 1.0.93 TV 异步探针串行：日记里同一秒 3 路探针
    // 各 2s 并发抢带宽/CPU，拖首帧与界面；TV 一次
    // 只探一路，手机不限
    private val tvProbeSemaphore =
        kotlinx.coroutines.sync.Semaphore(1)
    // 275 冷启动当前独占门：feed 冷启动武装，当前条首帧（或
    // 取流失败/12s 超时/用户切分类切模式手动刷新）才释放；
    // 释放前后台刷新、分类、账号、下载、异步探针全部
    // 排队等门，模块实例池与带宽只供当前条（优先级链：
    // 当前 > 下一条 > 低优先后台）。无缓存时立即释放——
    // 那时后台刷新本身就是内容通路，不许被门堵住。
    private var coldGateArmed = false
    private var coldGateReleased = false
    private var coldGateArmedAt = 0L
    private var coldGateReleaseReason = ""
    private val coldGateDeferred = CompletableDeferred<Unit>()
    // 275 冷启动分段计时（日记 #171 对照：274 冷启动首帧
    // 15.9s = 起播等待 4.8s + resolve 9.9s + 缓冲余量，
    // 旧日记只有总耗时分不清段）：load 起点/缓存上屏/当前
    // 取流起止/首帧，首帧到时打一条分段行。
    private var coldStartAt = 0L
    private var coldCachePublishedAt = 0L
    private var coldResolveStartAt = 0L
    private var coldResolveDoneAt = 0L
    private var coldHeadId = ""
    private var coldHeadHasStream = false
    private var coldSegmentDiaryDone = false
    /** feed 变体落盘/取流时刻（dramaId -> ms）：流池保存与
     *  落盘流过期重验判定共用；现取成功即刷新为当前时刻。 */
    private val streamSavedAt = HashMap<String, Long>()
    private var feedPoolSaveJob: Job? = null
    // 335 类别残缺自动重拉任务句柄
    private var categoryRetryJob: Job? = null
    private var loaded = false
    private var homePage = 0
    private var homeGeneration = 0
    // 340 首页目录任务句柄：切类别/刷新时取消旧 catalog/
    // loadMore 请求（阻塞调用走 runInterruptible 中断
    // future.get 腾实例池位，同 305 搜索口径），旧请求
    // 不再排队占池堵新类别首条
    private var homeCatalogJob: Job? = null
    private var homeLoadMoreJob: Job? = null
    // 第一页拉取在途代次戳：loadMore 防重入认它+续拉
    // job，不认 homeLoading（只无内容时 true）也不认
    // 整个 catalog job（冷门等待/类别刷新期 feed 续拉
    // 不该被挡，旧口径只挡第一页真拉取期）。代次戳
    // 防取消/切代后标志钉死：戳与当前代次不等即不挡
    private var homeFirstPageGen = -1
    // 340 网格详情预取句柄（错峰 wrapper + 内层预取）与
    // 已发起预取的剧 id：切类别整批取消，in-flight 合并表
    // 里无人等的那几路一并摘表取消
    private val gridDetailPrefetchJobs = mutableListOf<Job>()
    private val gridDetailPrefetchIds = mutableSetOf<String>()
    // 340 按类别内存缓存第一页（moduleId|categoryId）：
    // 切回已看过的类别秒显缓存再后台刷新，不顶着旧类别
    // 内容卡等网络；上限 12 类别防涨，只存第一页
    private data class CategoryPageCache(
        val items: List<UiDrama>,
        val hasMore: Boolean,
        // 已加载到的页码：切回恢复多页，不从第 1 页串行重拉
        val page: Int = 1,
    )
    private val categoryPageCache =
        LinkedHashMap<String, CategoryPageCache>()
    // 340 loadMore 失败退避：连续失败次数 + 下次可触发
    // 时刻（3s 起翻倍封顶 30s），防失败后自动触发无限
    // 重试打模块；成功/切类别/刷新清零
    private var homeLoadMoreFailures = 0
    private var homeLoadMoreRetryAtMs = 0L
    // TV 分页节流：上次 loadMore 发起时刻，两次间隔不足
    // 1.5s 不重复打源（网格多卡 LaunchedEffect 并发触发）
    private var homeLoadMoreLastAtMs = 0L
    private var searchGeneration = 0
    // 305 搜索/建议任务句柄：新请求取消旧的，阻塞调用走
    // runInterruptible 才能真正中断 future.get 腾池位
    private var searchJob: Job? = null
    // 307 搜索结果内存缓存：同源同词 5 分钟内秒显，
    // 后台静默刷新替换；上限 20 条防涨
    private data class SearchCacheEntry(
        val atMs: Long,
        val items: List<UiDrama>,
        val hasMore: Boolean,
    )
    private val searchCache =
        LinkedHashMap<String, SearchCacheEntry>()
    private var suggestionsJob: Job? = null
    private var lastSuggestionsQuery = ""
    private var searchPage = 0
    private var detailRequestId = ""
    private var suggestionsGeneration = 0
    private var rankingGeneration = 0
    private var rankingPage = 0
    // 10114 追剧全去除开关（定规）：检查/周期任务停跑，
    // 数据与同步字段保留兼容，不删云端字段。
    private val FOLLOW_REMOVED = true
    private var followCheckRunning = false
    private var followPeriodicStarted = false
    /** 历史推送防抖（6.6）：moduleId -> 待推送任务，进度连写只推最后一轮。 */
    private val historyPushJobs = java.util.concurrent.ConcurrentHashMap<String, kotlinx.coroutines.Job>()
    /** 374 流畅：进度记录的历史发布合并防抖任务（见 recordProgress）。 */
    private var publishHistoryJob: Job? = null
    private val historySyncRunning =
        java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    /** 429 官方历史限频：同模块60秒一轮防空转刷屏。 */
    private val historySyncAt =
        java.util.concurrent.ConcurrentHashMap<String, Long>()
    // 327 模块声明 history 却回未知操作（旧版模块）时
    // 按模块版本 latch 禁用，更新模块后自动解除。
    private val historyUnknownLatch =
        java.util.concurrent.ConcurrentHashMap<String, String>()
    /** 当前条目所属模块（切源识别旧源条目残留，对齐 iOS itemsModuleId）。 */
    private var itemsModuleId = ""
    /** 旧版单开关 blurCovers 迁移标记（load 时落盘新键，见 readSettings）。 */
    private var blurLegacyMigrated = false

    fun close() = scope.cancel()

    fun clearMessage() { message = null }

    fun showMessage(text: String) { message = text }

    // MARK: - 275 冷启动独占门

    private fun armColdGate() {
        if (coldGateArmed || coldGateReleased) return
        coldGateArmed = true
        coldGateArmedAt = System.currentTimeMillis()
        scope.launch {
            delay(12_000L)
            releaseColdGate("超时12s")
        }
    }

    private fun releaseColdGate(reason: String) {
        if (coldGateReleased) return
        coldGateReleased = true
        coldGateReleaseReason = reason
        coldGateDeferred.complete(Unit)
        if (coldGateArmed) {
            DiaryStore.add(
                "冷启动独占门释放：$reason，武装后 " +
                    "${System.currentTimeMillis() - coldGateArmedAt}ms，" +
                    "后台刷新/分类/账号/下载放行",
            )
            // 门开后低优先重验当前窗口的落盘流（过期才重取，
            // 当前条只更新缓存不换正在播的列表）
            revalidateFeedWindow()
        }
    }

    private suspend fun awaitColdGate() {
        if (coldGateReleased || !coldGateArmed) return
        coldGateDeferred.await()
    }

    /** 当前条首帧回报（HomeScreen FeedPage）：放门 + 分段日记。 */
    fun notifyFeedFirstFrame(dramaId: String) {
        if (dramaId != feedCurrentId && dramaId != coldHeadId) return
        // 285 首帧到 = 竞速结束，外圈候选回收（正常窗口内
        // 的下两条保留预取）
        releaseColdGate("当前首帧")
        logColdSegment("首帧")
    }

    private fun logColdSegment(outcome: String) {
        if (coldSegmentDiaryDone || coldStartAt == 0L) return
        coldSegmentDiaryDone = true
        val now = System.currentTimeMillis()
        fun seg(from: Long, to: Long): String =
            if (from > 0 && to >= from) "${to - from}ms" else "无"
        DiaryStore.add(
            "冷启动分段：结果=$outcome 总计${now - coldStartAt}ms " +
                "缓存上屏=${seg(coldStartAt, coldCachePublishedAt)} " +
                "取流等待=${seg(coldCachePublishedAt, coldResolveStartAt)} " +
                "取流耗时=${seg(coldResolveStartAt, coldResolveDoneAt)} " +
                "首帧缓冲=${
                    seg(
                        maxOf(coldResolveDoneAt, coldCachePublishedAt),
                        now,
                    )
                } " +
                "首条流=${if (coldHeadHasStream) "落盘缓存" else "现取"} " +
                "门释放=${coldGateReleaseReason.ifEmpty { "未释放" }}",
        )
    }


    // 515 MCP 界面/设置/源管理受控：白名单字段，
    // 记录类（历史/收藏/进度/隐私/记录开关）、凭据
    // （代理地址）、青少年/18+ 不开放 MCP 写
    private fun mcpUiJson(): JSONObject {
        val st = settings
        return JSONObject()
            .put("homeMode", homeMode.name.lowercase())
            .put("currentSource", moduleStore.currentSourceId)
            .put("appearance", st.appearance)
            .put("pureBlack", st.pureBlack)
            .put("themeColor", st.themeColor)
            .put("displayMode", st.displayMode)
            .put("screenOrientation", st.screenOrientation)
            .put("followSystemColor", st.followSystemColor)
            .put("historyTab", st.historyTab)
            .put("launchOnFavorites", st.launchOnFavorites)
            .put("homeRandom", st.homeRandom)
            .put("homeCarousel", st.homeCarousel)
            .put("homeLongPressDislike", st.homeLongPressDislike)
            .put("pullRefreshBatch", st.pullRefreshBatch)
            .put("eyeCare", st.eyeCare)
            .put("hapticFeedback", st.hapticFeedback)
            .put("hapticIntensity", st.hapticIntensity.toDouble())
            .put("backgroundPlay", st.backgroundPlay)
            .put("autoPip", st.autoPip)
            .put("defaultSpeed", st.defaultSpeed.toDouble())
            .put("longPressSpeed", st.longPressSpeed.toDouble())
            .put("skipIntroSec", st.skipIntroSec)
            .put("skipOutroSec", st.skipOutroSec)
            .put("showClock", st.showClock)
            .put("showSpeedMeter", st.showSpeedMeter)
            .put("swipeLevels", st.swipeLevels)
            .put("startMuted", st.startMuted)
            .put("keepScreenAwake", st.keepScreenAwake)
            .put("doubleTapSeek", st.doubleTapSeek)
            .put("swipeEpisodes", st.swipeEpisodes)
            .put("longPressBoostEnabled", st.longPressBoostEnabled)
            .put("videoFit", st.videoFit)
            .put("autoAdvance", st.autoAdvance)
            .put("danmakuEnabled", st.danmakuEnabled)
            .put("volumeBalance", st.volumeBalance)
            .put("sleepTimerMin", st.sleepTimerMin)
            .put("downloadWifiOnly", st.downloadWifiOnly)
            .put("downloadConcurrency", st.downloadConcurrency)
            .put("downloadQuality", st.downloadQuality)
            .put("pushEnabled", st.pushEnabled)
            // TV 界面调整手：布局/沉浸/主题/字号/密度/角标
            .put("tvDevice", tvDevice)
            .put("tvHomeLayout", st.tvHomeLayout)
            .put("tvHomeGrid", st.tvHomeGrid)
            .put("tvThemeMode", st.tvThemeMode)
            .put("tvFontScale", st.tvFontScale.toDouble())
            .put("tvGridDensity", st.tvGridDensity)
            .put("tvShowQualityBadge", st.tvShowQualityBadge)
    }

    private fun mcpUiApply(patch: JSONObject): JSONObject {
        var next = settings
        val applied = JSONArray()
        val rejected = JSONArray()
        val keys = patch.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val before = next
            next = when (key) {
                "appearance" -> next.copy(
                    appearance = patch.optString(key))
                "pureBlack" -> next.copy(
                    pureBlack = patch.optBoolean(key))
                "themeColor" -> next.copy(
                    themeColor = patch.optString(key))
                "displayMode" -> next.copy(
                    displayMode = patch.optString(key))
                "screenOrientation" -> next.copy(
                    screenOrientation = patch.optString(key))
                "followSystemColor" -> next.copy(
                    followSystemColor = patch.optBoolean(key))
                "historyTab" -> next.copy(
                    historyTab = patch.optBoolean(key))
                "launchOnFavorites" -> next.copy(
                    launchOnFavorites = patch.optBoolean(key))
                "homeRandom" -> next.copy(
                    homeRandom = patch.optBoolean(key))
                "homeCarousel" -> next.copy(
                    homeCarousel = patch.optBoolean(key))
                "homeLongPressDislike" -> next.copy(
                    homeLongPressDislike = patch.optBoolean(key))
                "pullRefreshBatch" -> next.copy(
                    pullRefreshBatch = patch.optBoolean(key))
                "eyeCare" -> next.copy(
                    eyeCare = patch.optBoolean(key))
                "hapticFeedback" -> next.copy(
                    hapticFeedback = patch.optBoolean(key))
                "hapticIntensity" -> next.copy(hapticIntensity =
                    patch.optDouble(key).toFloat()
                        .coerceIn(0f, 1f))
                "backgroundPlay" -> next.copy(
                    backgroundPlay = patch.optBoolean(key))
                "autoPip" -> next.copy(
                    autoPip = patch.optBoolean(key))
                "defaultSpeed" -> next.copy(defaultSpeed =
                    patch.optDouble(key).toFloat()
                        .coerceIn(0.25f, 4f))
                "longPressSpeed" -> next.copy(longPressSpeed =
                    patch.optDouble(key).toFloat()
                        .coerceIn(0.25f, 4f))
                "skipIntroSec" -> next.copy(skipIntroSec =
                    patch.optInt(key).coerceIn(0, 600))
                "skipOutroSec" -> next.copy(skipOutroSec =
                    patch.optInt(key).coerceIn(0, 600))
                "showClock" -> next.copy(
                    showClock = patch.optBoolean(key))
                "showSpeedMeter" -> next.copy(
                    showSpeedMeter = patch.optBoolean(key))
                "swipeLevels" -> next.copy(
                    swipeLevels = patch.optBoolean(key))
                "startMuted" -> next.copy(
                    startMuted = patch.optBoolean(key))
                "keepScreenAwake" -> next.copy(
                    keepScreenAwake = patch.optBoolean(key))
                "doubleTapSeek" -> next.copy(
                    doubleTapSeek = patch.optBoolean(key))
                "swipeEpisodes" -> next.copy(
                    swipeEpisodes = patch.optBoolean(key))
                "longPressBoostEnabled" -> next.copy(
                    longPressBoostEnabled = patch.optBoolean(key))
                "videoFit" -> next.copy(
                    videoFit = patch.optString(key))
                "autoAdvance" -> next.copy(
                    autoAdvance = patch.optBoolean(key))
                "danmakuEnabled" -> next.copy(
                    danmakuEnabled = patch.optBoolean(key))
                "volumeBalance" -> next.copy(
                    volumeBalance = patch.optBoolean(key))
                "sleepTimerMin" -> next.copy(sleepTimerMin =
                    patch.optInt(key).coerceIn(0, 600))
                "downloadWifiOnly" -> next.copy(
                    downloadWifiOnly = patch.optBoolean(key))
                "downloadConcurrency" -> next.copy(
                    downloadConcurrency =
                        patch.optInt(key).coerceIn(1, 8))
                "downloadQuality" -> next.copy(
                    downloadQuality = patch.optInt(key))
                "pushEnabled" -> next.copy(
                    pushEnabled = patch.optBoolean(key))
                "tvHomeLayout" -> next.copy(tvHomeLayout =
                    patch.optString(key).takeIf {
                        it in listOf("grid", "rows")
                    } ?: next.tvHomeLayout)
                "tvHomeGrid" -> next.copy(
                    tvHomeGrid = patch.optBoolean(key))
                "tvThemeMode" -> next.copy(tvThemeMode =
                    if (patch.optString(key) == "light") "light"
                    else "dark")
                "tvFontScale" -> next.copy(tvFontScale =
                    patch.optDouble(key).toFloat()
                        .coerceIn(0.9f, 1.3f))
                "tvGridDensity" -> next.copy(tvGridDensity =
                    patch.optString(key).takeIf {
                        it in listOf("compact", "standard", "large")
                    } ?: next.tvGridDensity)
                "tvShowQualityBadge" -> next.copy(
                    tvShowQualityBadge = patch.optBoolean(key))
                else -> before
            }
            // 信息键（回滚快照带回）忽略不报错
            if (key in setOf("homeMode", "currentSource", "tvDevice")) {
                continue
            }
            if (next !== before || key in mcpUiJsonKeys) {
                if (key in mcpUiJsonKeys) applied.put(key)
                else rejected.put(key)
            } else {
                rejected.put(key)
            }
        }
        if (applied.length() > 0) updateSettings(next)
        return JSONObject()
            .put("ok", rejected.length() == 0)
            .put("applied", applied)
            .put("rejected", rejected)
            .put("ui", mcpUiJson())
    }

    private val mcpUiJsonKeys = setOf(
        "appearance", "pureBlack", "themeColor", "displayMode",
        "screenOrientation", "followSystemColor", "historyTab",
        "launchOnFavorites", "homeRandom", "homeCarousel",
        "homeLongPressDislike", "pullRefreshBatch", "eyeCare",
        "hapticFeedback", "hapticIntensity", "backgroundPlay",
        "autoPip", "defaultSpeed", "longPressSpeed",
        "skipIntroSec", "skipOutroSec", "showClock",
        "showSpeedMeter", "swipeLevels", "startMuted",
        "keepScreenAwake", "doubleTapSeek", "swipeEpisodes",
        "longPressBoostEnabled", "videoFit", "autoAdvance",
        "danmakuEnabled", "volumeBalance", "sleepTimerMin",
        "downloadWifiOnly", "downloadConcurrency",
        "downloadQuality", "pushEnabled", "tvHomeLayout",
        "tvHomeGrid", "tvThemeMode",
        "tvFontScale", "tvGridDensity", "tvShowQualityBadge",
    )

    private fun mcpSourceAction(
        action: String,
        id: String,
        value: String,
    ): JSONObject {
        val module = modules.firstOrNull { it.id == id }
            ?: return JSONObject().put("ok", false)
                .put("error", "source not found: $id")
        // 18+ 源不经 MCP 启用/设当前（密码门只在应用内）
        if (module.adult && action != "setEnabled") {
            return JSONObject().put("ok", false)
                .put("error", "adult source via app only")
        }
        if (module.adult && action == "setEnabled" &&
            value == "true"
        ) {
            return JSONObject().put("ok", false)
                .put("error", "adult source via app only")
        }
        when (action) {
            "setCurrent" -> setCurrentModule(module)
            "setEnabled" ->
                setModuleEnabled(module, value == "true")
            "homeMode" -> setModuleHomeMode(id, value)
            else -> return JSONObject().put("ok", false)
                .put("error", "unknown action: $action")
        }
        return JSONObject().put("ok", true)
            .put("action", action).put("id", id)
            .put("value", value)
    }

    // MARK: - 启动

    fun load() {
        if (loaded) return
        loaded = true
        coldStartAt = System.currentTimeMillis()
        DiaryStore.init(appContext)
        // 514 本地 MCP（配置内置零填写）：回环只读
        // 历史/收藏/进度/源状态，令牌自动生成本地存
        McpServer.start(
            appContext,
            history = { historyStore.entries },
            sources = {
                moduleStore.modules.map { module ->
                    McpServer.SourceRow(
                        id = module.id,
                        name = module.name,
                        version = module.manifest?.version ?: "",
                        enabled = module.enabled,
                        current = module.id ==
                            moduleStore.currentSourceId,
                        adult = module.manifest?.adult == true,
                    )
                }
            },
            currentSource = { moduleStore.currentSourceId },
            version = { APP_VERSION },
            ui = { mcpUiJson() },
            uiApply = { patch -> mcpUiApply(patch) },
            sourceAct = { action, id, value ->
                mcpSourceAction(action, id, value)
            },
            platform = { if (tvDevice) "tv" else "android" },
        )
        McpRelay.start(lvguoSync)
        lvguoSync.onAccountSwitch = {
            clearLocalSourceSessionsForAccountSwitch()
        }
        // 8.12：未知能力安装留痕（ModuleStore 不直接依赖 data 层）
        moduleStore.diaryNote = { DiaryStore.add(it) }
        publishFollows()
        // 390 存量追剧补收藏（追剧=收藏口径，老条目
        // 一次补齐；已收藏不动，取消追剧不删收藏）
        followStore.entries.forEach { entry ->
            ensureFavorite(
                entry.dramaId, entry.source, entry.sourceId,
                entry.title, entry.coverUrl,
                entry.latestEpisodes,
            )
        }
        startFollowPeriodicCheck()
        CoverLoader.init(appContext)
        LineSpeedCache.init(appContext)
        CrossSourceMap.init(appContext)
        settings = readSettings()
        com.lvguo.video.playback.PlaybackTuning.bufferTier =
            settings.bufferTier
        com.lvguo.video.playback.PlaybackTuning
            .superResolutionSharpen =
            settings.superResolutionSharpen
        com.lvguo.video.playback.PlaybackTuning.remuxPriority =
            settings.remuxPriority
        com.lvguo.video.playback.PlaybackTuning
            .dolbyPassthrough = settings.dolbyPassthrough
        if (blurLegacyMigrated) {
            // 旧单开关迁移落盘新键，之后不再走迁移分支
            settingsStore.put("blurCoversButton", settings.blurCoversButton)
            settingsStore.put("blurCoversLaunch", settings.blurCoversLaunch)
            settingsStore.put("blurAllCovers", settings.blurAllCovers)
        }
        // 封面模糊会话初值（对齐 iOS CoverBlurState.init）：
        // 显示眼睛按钮时取「开屏自动模糊」模式，否则关闭
        coverBlurMode = if (settings.blurCoversButton) {
            settings.blurCoversLaunch
        } else {
            "off"
        }
        diaryTokenDraft = DiaryUploadTokenStore.readToken(appContext)
        refreshDiaryConnDisplay()
        DiaryStore.add(
            "应用启动：绿果视频 $APP_VERSION(${BuildConfig.VERSION_CODE})（Android）",
        )
        diaryUploader.bootstrap()
        // 离线队列补推：上次未同步完的本地变更启动补一轮
        if (lvguoSync.isLoggedIn && lvguoSync.hasPendingSync) {
            scope.launch {
                delay(12_000)
                syncLvguoNow()
            }
        }
        // 378 我的设备：启动后延迟上报本机（节流在
        // DiaryUploader 内，版本变或隔 6 小时才真发）
        // 379 启动 8 秒模块列表可能还没发布（publishModules
        // 在另一协程 IO 后）：空模块行不上报——reportDevice
        // 会写 6 小时节流时间戳，空行被锁死。等模块就绪
        // 再报（至多约 10 分钟）；仍为空（无模块/安装失败）
        // 本次不上报、不写节流，下次启动再报
        scope.launch {
            delay(8_000)
            var waitedMs = 0L
            while (modules.isEmpty() && waitedMs < 600_000L) {
                delay(15_000)
                waitedMs += 15_000L
            }
            // 未登录也登记（空间后台显示未登录设备）；
            // app 列表只拉同账号，见 loadDevices
            if (modules.isNotEmpty()) {
                val modulesText = modules
                    .joinToString("、") { "${it.name} ${it.version}" }
                diaryUploader.reportDevice(
                    modulesText,
                    if (lvguoSync.isLoggedIn) {
                        lvguoSync.username
                    } else {
                        ""
                    },
                )
            }
        }
        if ((settings.diaryUploadEnabled || tvDevice) &&
            BuiltinDiaryToken.effectiveToken(appContext).isNotEmpty() &&
            diaryUploader.lastConnectionCheck() == null
        ) {
            validateDiaryConnection()
        }
        // 每模块展示/短视频开关先读：下方冷启动口径
        // （TV 非短视频 GRID / 短视频 FEED）判定要用，
        // 旧版在武装独占门之后才读，短视频判定恒假
        moduleHomeModes = settingsStore.moduleHomeModes
        shortVideoModes = runCatching {
            val obj = JSONObject(
                settingsStore.getString("shortVideoModes", "{}"),
            )
            obj.keys().asSequence().associateWith { obj.optBoolean(it) }
        }.getOrDefault(emptyMap())
        // 冷启动首页形态按当前源每模块值（iOS「首页呈现」
        // 口径）：moduleHomeModes[当前源]，无显式值时 ncat
        // 默认网格、其余推荐流；强制网格源直接网格、短视频
        // 固定推荐流。旧全局 homeLayout/homeMode 键不再读
        // （旧版整包设置每次都写全局值，分不清显式选择，
        // 按 iOS 每模块口径忽略，旧存档不崩）。只定内存
        // 初值不回写：TV 非短视频靠 homeFeedCaliber 按
        // GRID 口径跑，手机每模块偏好原样保留。
        homeMode = when {
            manifestFor(moduleStore.currentSourceId)
                ?.forcedGrid == true -> HomeMode.GRID
            shortVideoMode -> HomeMode.FEED
            moduleHomeMode(moduleStore.currentSourceId) ==
                "grid" -> HomeMode.GRID
            else -> HomeMode.FEED
        }
        // 音量均衡冷启动即应用（旧版只在改设置时应用，
        // 重启后开关开着却没生效）
        applyVolumeBalance(settings.volumeBalance)
        // 275 feed 冷启动先武装独占门（缓存是否存在还不知道，
        // 无缓存时 refreshHome 立即释放）；网格口径不武装。
        // TV 冷启动首屏恒网格（短视频也要点开才进全屏），
        // 没有当前条首帧可放门，武装只会等满 12s 超时堵
        // 后台刷新/账号/下载——TV 一律不武装，手机不变
        if (homeFeedCaliber && !tvDevice) armColdGate()
        searchHistory = readSearchHistory()
        publishHistory()
        applyProxySettings(settings)
        downloadStore.wifiOnly = settings.downloadWifiOnly
        downloadStore.maxConcurrent = settings.downloadConcurrency
        downloadStore.bySource = settings.downloadBySource
        downloadStore.stationResolver = { record ->
            runCatching {
                val drama = UiDrama(
                    id = record.dramaId, source = record.source,
                    sourceId = record.sourceId, title = record.title,
                    coverUrl = record.coverUrl,
                    totalEpisodes = record.totalEpisodes,
                )
                val variants = resolveVariantsBlocking(
                    drama, record.chapterIndex,
                    chaptersRaw[drama.id] ?: fetchDetail(drama).second,
                )
                val variant = pickDownloadVariant(variants)
                if (variant == null ||
                    variant.decryptionKeyHex.isNotEmpty()
                ) {
                    null
                } else {
                    variant.url to variant.headers
                }
            }.getOrNull()
        }
        // 下载完成通知（推送设置真生效）：状态跃迁到 DONE
        // 才发一条；推送总开关或下载完成通知任一关都不发。
        // 初值先播种，冷启动旧 DONE 不补发
        var prevDownloadStates = downloadStore.items()
            .associate { it.id to it.state }
        downloadStore.onChange = { items ->
            val prev = prevDownloadStates
            prevDownloadStates = items.associate {
                it.id to it.state
            }
            if (settings.pushEnabled && settings.downloadNotify) {
                items.filter {
                    it.state ==
                        com.lvguo.video.ui.DownloadState.DONE &&
                        prev[it.id] !=
                        com.lvguo.video.ui.DownloadState.DONE &&
                        prev.containsKey(it.id)
                }.forEach { notifyDownloadDone(it) }
            }
            scope.launch { downloads = items }
        }
        downloads = downloadStore.items()
        scope.launch {
            // 287 不再内置模块：已装模块原样保留（老用户
            // 内置装的 ai2048/taiav 不删、不动用户数据）；
            // 首启一个可用模块都没有时拉商店自动装第一个
            // 非成人源（同 ensureCurrentModule 不默认成人
            // 口径）。装过/有模块后落标记，用户日后删光
            // 模块不复活自动安装，商店页手动装。
            val needBootstrap = withContext(Dispatchers.IO) {
                moduleStore.reload()
                // 511 triple 一次性变换+强制卸载先于
                // 首页/账号刷新（幂等，失败下次重试）
                runCatching { retireTripleOnce() }
                    .onFailure {
                        DiaryStore.add(
                            "511 triple 变换失败可重试：" +
                                it.message,
                        )
                    }
                ensureCurrentModule()
                // 511 开应用当前源为 18+ 且未解锁：
                // 先弹密码页，首页挂起不加载成人内容
                if (!AdultGate.sessionUnlocked &&
                    moduleStore.currentModule
                        ?.manifest?.adult == true
                ) {
                    adultGatePending = true
                }
                val hasUsable = moduleStore.modules.any { it.isUsable }
                if (hasUsable) {
                    settingsStore.put("moduleCatalogBootstrapped", true)
                }
                !hasUsable &&
                    !settingsStore.getBoolean("moduleCatalogBootstrapped")
            }
            // 冷启动自动选源落到强制网格源时收口网格
            applyCurrentModuleHomeMode()
            publishModules()
            // 278 模块实例并行预热：JS 加载提前与缓存上屏
            // 并行，首条 resolve 不再等实例冷加载
            // 285 首开最多线程：feed 冷启动预热满池 4 实例，
            // 竞速 4 候选不付实例冷加载；网格仍 2 个不抢
            // 首屏。预热是一次性峰值，实例回池后零常驻开销
            // TV 预热降到 2 个实例（GRID 口径同数）：6 路
            // 预热正撞 TV 首屏网格渲染与封面解码
            repeat(
                when {
                    tvDevice -> 2
                    homeMode == HomeMode.FEED -> 6
                    else -> 2
                },
            ) {
                scope.launch(Dispatchers.IO) {
                    runCatching { moduleStore.currentEngine()?.probeLoad() }
                }
            }
            // 275 优先级链：先上缓存池/当前条，榜单板声明是
            // 本地清单读不占网可立即；下载/账号/存储统计
            // 全部排到独占门后（当前首帧或超时才放行），不再
            // 与当前条 resolve 抢实例池（日记 #171 起播等待段）
            refreshHome(coldStart = true)
            refreshRankingBoards()
            if (needBootstrap) {
                message = "首次启动，正在从模块商店安装默认源…"
                loadModuleCatalog(autoInstallDefault = true)
            }
            awaitColdGate()
            // 非首启也后台拉一次商店索引：商店页秒开、
            // 已装模块的可更新状态提前算好；失败只记
            // moduleCatalogError，不弹提示打扰
            if (!needBootstrap) refreshModuleCatalog()
            downloadStore.pump()
            refreshAccountStatuses()
            val storage = withContext(Dispatchers.IO) { storageSummary() }
            settings = settings.copy(storageText = storage)
            refreshStorage()
        }.invokeOnCompletion { cause ->
            // 启动链抛错（如模块表读失败）不钉死骨架：
            // 清加载态，空态给文案，用户可去资源页处理
            if (cause != null &&
                cause !is CancellationException
            ) {
                homeLoading = false
                if (homeItems.isEmpty() &&
                    homeWarning.isEmpty()
                ) {
                    homeWarning = cause.message ?: "启动加载失败"
                }
                DiaryStore.add(
                    "冷启动链失败，已清加载态：${cause.message}",
                )
            }
        }
    }

    /** 当前源为空/被停用/不可用时，自动选第一个可用已启用模块为当前源。 */
    private fun ensureCurrentModule() {
        if (moduleStore.currentModule != null) return
        // 261: 自动选源跳过 adult 内置模块，首启不默认成人源
        val first = moduleStore.modules.firstOrNull {
            it.enabled && it.isUsable && it.manifest?.adult != true
        }
        if (first != null) moduleStore.setCurrent(first.id)
    }

    /**
     * 模块是否声明账号能力（289）：登录/历史同步入口或
     * login/account/history 能力任一。hgai/ai2048/taiav
     * 等无账号模块不查账号状态，免得 accountEntry
     * status 抛错刷失败日记/账号卡错误文案。
     */
    private fun hasAccountCapability(
        manifest: ModuleManifest?,
    ): Boolean = manifest != null && manifest.id != "ncat" &&
        // 网飞猫免登录（用户定不做官方登录）：即使模块
        // 将来声明账号能力也不显示登录入口、不查账号；
        // 历史/收藏/进度走绿果本地历史与继续观看。
        (manifest.hasLoginEntry ||
            manifest.hasHistorySyncEntry ||
            manifest.capabilities.any {
                it == "history" || it == "login" || it == "account" ||
                    it == "loginPage" || it == "sendCode" ||
                    it == "multiAccount" ||
                    it == "singleAccount"
            })

    private fun historyLatched(moduleId: String): Boolean {
        val version = manifestFor(moduleId)?.version ?: return false
        return historyUnknownLatch[moduleId] == version
    }

    private fun manifestFor(moduleId: String): ModuleManifest? =
        moduleStore.modules.firstOrNull { it.id == moduleId }?.manifest

    /**
     * 历史同步能力（326 真同步口径）：只认 history 入口/
     * history/historySync/syncBidirectional，account 只是
     * 账号通道不等于有历史（抖音有账号无历史，误判会
     * 必失败+回推刷日记）。
     */
    private fun hasHistoryCapability(
        manifest: ModuleManifest?,
    ): Boolean = manifest != null && manifest.id != "ncat" &&
        // 网飞猫条目不推任何源账号（异源 id 写进红果
        // 官方历史会污染账号），只进绿果本地历史。
        (manifest.hasHistorySyncEntry ||
            manifest.capabilities.any {
                it == "history" || it == "historySync" ||
                    it == "syncBidirectional"
            })

    /** 登录会话能力：pullSession 只对这类模块调，纯历史
     *  模块不问会话（未导出 accountEntry 会抛错刷日记）。 */
    private fun hasLoginCapability(
        manifest: ModuleManifest?,
    ): Boolean = manifest != null && manifest.id != "ncat" &&
        (manifest.hasLoginEntry ||
            manifest.capabilities.any {
                it == "login" || it == "account" ||
                    it == "loginPage" || it == "sendCode" ||
                    it == "cookieExport" || it == "multiAccount" ||
                    it == "singleAccount"
            })

    /** 登录进行中：唤起登录页/登录页打开/pullSession 确认中。 */
    private fun isLoginInProgress(): Boolean =
        loginRequest != null || smsLoginRequest != null ||
            loginSessionConfirming ||
            accountActionRunning.isNotEmpty()

    /**
     * 登录让路（日记 #223：登录期间 feed 取流 10-11s，
     * 预载与登录争抢实例池/带宽）：取消非当前条的 feed
     * 预载/重验/竞速外圈链（当前条与全屏正在播的不动），
     * 暴增窗口清零；登录结束 resumeFeedPreloadAfterLogin
     * 按当前页重开正常窗口。resolveFeed/onFeedPageChanged
     * 另有同口径门控，登录期间新预载不入闸。
     */
    private fun pauseFeedPreloadForLogin() {
        feedChangeTimes.clear()
        val stale = feedJobs.keys.filter {
            it != feedCurrentId && it != playDramaId
        }
        for (id in stale) {
            feedJobs.remove(id)?.first?.cancel()
            cancelInFlightIfSoleWaiter("$id#0")
            feedLoadingIds = feedLoadingIds - id
        }
        feedWantedIds = setOf(feedCurrentId, playDramaId)
            .filter { it.isNotEmpty() }.toSet()
        if (stale.isNotEmpty()) {
            DiaryStore.add(
                "登录让路：暂停 feed 预载${stale.size}链" +
                    "（只留当前条，登录结束恢复）",
            )
        }
    }

    /** 登录结束恢复 feed 预载：按当前页重触发窗口调度
     *  （同页重触发不计快滑暴增，当前条已有流直接跳过）。 */
    private fun resumeFeedPreloadAfterLogin() {
        if (isLoginInProgress()) return
        if (!homeFeedCaliber || homeItems.isEmpty()) return
        onFeedPageChanged(
            feedPageIndex.coerceIn(0, homeItems.lastIndex),
        )
    }

    private fun publishModules() {
        currentModuleAdult = moduleStore.currentModule
            ?.manifest?.adult == true
        currentModuleSupportsSuggestions = moduleStore.currentModule
            ?.manifest?.capabilities?.contains("suggestions") == true
        modules = moduleStore.modules.map { m ->
            UiModuleItem(
                id = m.id,
                name = displayModuleName(m.id, m.name),
                version = m.manifest?.version ?: "",
                desc = m.manifest?.description?.ifEmpty { m.loadError } ?: m.loadError,
                enabled = m.enabled,
                isCurrent = m.id == moduleStore.currentSourceId,
                hasLogin = hasLoginCapability(m.manifest),
                adult = m.manifest?.adult == true,
                hasHistory = hasHistoryCapability(m.manifest),
                loginStateText = accountProfiles[m.id]?.summaryText ?: "",
                accountName = accountProfiles[m.id]?.name ?: "",
                accountAvatarUrl = accountProfiles[m.id]?.avatarUrl ?: "",
                accountLoggedIn = accountProfiles[m.id]?.loggedIn == true,
                followingCount = accountProfiles[m.id]
                    ?.followingCount ?: -1,
                followerCount = accountProfiles[m.id]
                    ?.followerCount ?: -1,
                hasShortVideo = m.manifest?.capabilities?.let {
                    it.contains("shortVideo") ||
                        it.contains("shortVideoMode")
                } == true,
                shortVideoMode = shortVideoModes[m.id] == true,
                hasSingleAccount =
                    m.manifest?.hasSingleAccount == true,
                vipLabel = accountProfiles[m.id]?.accounts
                    ?.firstOrNull {
                        it.loggedIn && it.vipKnown && it.isVip
                    }?.vipLabel?.ifBlank { "VIP" }
                    ?: if (accountProfiles[m.id]?.accounts
                            ?.any {
                                it.loggedIn && it.vipKnown &&
                                    it.isVip
                            } == true
                    ) {
                        "VIP"
                    } else {
                        ""
                    },
                forcedGrid = m.manifest?.forcedGrid == true,
            )
        }
        publishModuleCatalog()
    }

    /** 商店条目拼本机已装版本/可更新/安装中/失败状态后发布。 */
    private fun publishModuleCatalog() {
        if (catalogModules.isEmpty()) {
            moduleCatalog = emptyList()
            return
        }
        val installed = moduleStore.modules.associate {
            it.id to (it.manifest?.version ?: "")
        }
        val brokenIds = moduleStore.modules
            .filter { it.loadError.isNotEmpty() }
            .map { it.id }
            .toSet()
        moduleCatalog = catalogModules.map { module ->
            val installedVersion = installed[module.id]
            CatalogModuleItem(
                module = module.copy(
                    name = displayModuleName(
                        module.id, module.name,
                    ),
                ),
                installedVersion = installedVersion ?: "",
                state = ModuleCatalog.stateFor(
                    module, installedVersion,
                ),
                installing = module.id in catalogInstallingIds,
                error = catalogInstallErrors[module.id] ?: "",
                broken = module.id in brokenIds,
            )
        }
    }

    // MARK: - 首页 / 分类 / 分页

    /** 364 当前源冷却剩余毫秒（切源后旧源冷却不挡新源）。 */
    private fun sourceCooldownRemainingMs(
        moduleId: String = moduleStore.currentSourceId,
    ): Long {
        if (moduleId.isEmpty()) return 0L
        val until = cooldownUntilByModule[moduleId] ?: 0L
        return (until - System.currentTimeMillis())
            .coerceAtLeast(0L)
    }

    private fun cooldownWarningText(remainingMs: Long): String {
        val sec = (remainingMs + 999) / 1000
        val label = if (sec >= 60) {
            "约${sec / 60}分${sec % 60}秒"
        } else {
            "约${sec}秒"
        }
        return "源验证冷却中，$label 后自动重试" +
            "（期间不再反复请求）"
    }

    /**
     * 364 识别源冷却并立闸：优先结构化 code/retryAfterMs
     * （364 引擎带出），旧源/WebView 通道只剩文案时按
     * 冷却文案兜底，时长解析「约X分钟/X秒」，无则默认
     * global 冷却 5 分钟。命中返回 true。立闸后每秒更新
     * 首页倒计时，到期清闸并只探活刷新一次；冷却期内
     * 重复命中不续期（源侧同口径，防越刷越久）。
     */
    private fun noteSourceCooldown(
        e: Throwable,
        // 无默认值：调用方必须传失败链真实所属源。旧版默认
        // 记当前源，切源后旧源迟到失败误记新源（lvguo）
        // 冷却，静默挡播新源首播
        moduleId: String,
    ): Boolean {
        val me = e as? ModuleException
        val msg = e.message ?: ""
        val structured = me != null && (me.retryAfterMs > 0 ||
            me.code in setOf("cooldown", "verify", "need_login"))
        val textual = listOf(
            "已暂停请求", "已冷却中", "要求完成验证",
            "被抖音风控拦截", "触发了验证", "已暂停约",
            // 439 目录空返回 warning 里的冷却文案也立闸：
            // triple 目录空丢 code/retryAfter（源问题），
            // 宿主只能从 warning 文案解析冷却立闸到期重试
            "冷却中", "请求频繁", "操作频繁", "访问频繁",
            "稍后再试", "请稍后重试", "请稍后再试",
            // 489 红果空返回限流文案立闸(旧版漏"限流/返回为空/稍后重试",冷却闸没立,预载刷新照打)
            "限流", "返回为空", "稍后重试",
        ).any { msg.contains(it) }
        if (!structured && !textual) return false
        // 364 搜索作用域冷却（文案带「搜索」）只挡搜索，
        // 不立首页全局闸，免搜一次验证首页陪停5分钟
        if (msg.contains("搜索")) return false
        if (moduleId.isEmpty()) return true
        val parsedMs = Regex("约(\\d+)分钟").find(msg)
            ?.groupValues?.get(1)?.toLongOrNull()?.times(60_000)
            ?: Regex("(\\d+)\\s*分钟").find(msg)
                ?.groupValues?.get(1)?.toLongOrNull()
                ?.times(60_000)
            ?: Regex("(\\d+)秒后").find(msg)
                ?.groupValues?.get(1)?.toLongOrNull()?.times(1000)
            ?: Regex("(\\d+)\\s*秒").find(msg)
                ?.groupValues?.get(1)?.toLongOrNull()
                ?.times(1000)
        // 489 时长钳制 5s..30min(红果源指数退避封顶30分钟)：防极大值溢出/钉死、
        // 极小值到期探活紧循环
        val durationMs = when {
            me != null && me.retryAfterMs > 0 -> me.retryAfterMs
            parsedMs != null && parsedMs > 0 -> parsedMs
            else -> 300_000L
        }.coerceIn(5_000L, 1_800_000L)
        val now = System.currentTimeMillis()
        val until = now + durationMs
        val existingUntil = cooldownUntilByModule[moduleId] ?: 0L
        if (existingUntil > now) {
            // 已在冷却：结构化剩余只许校准缩短，
            // 重复命中绝不往后推（真不续期）
            if (me != null && me.retryAfterMs > 0) {
                val calibrated = minOf(existingUntil, until)
                cooldownUntilByModule[moduleId] = calibrated
                if (moduleStore.currentSourceId == moduleId) {
                    sourceCooldownModuleId = moduleId
                    sourceCooldownUntilMs = calibrated
                }
            }
            return true
        }
        cooldownUntilByModule[moduleId] = until
        if (moduleStore.currentSourceId == moduleId) {
            sourceCooldownModuleId = moduleId
            sourceCooldownUntilMs = until
        }
        DiaryStore.add(
            "364 源冷却立闸：模块 $moduleId " +
                "${durationMs / 1000}s，停自动重试：$msg",
        )
        cooldownJobsByModule[moduleId]?.cancel()
        cooldownJobsByModule[moduleId] = scope.launch {
            while (true) {
                val remaining = sourceCooldownRemainingMs(moduleId)
                if (remaining <= 0) break
                if (moduleStore.currentSourceId == moduleId &&
                    (homeWarning.isEmpty() ||
                        homeWarning.startsWith("源验证冷却中"))
                ) {
                    homeWarning = cooldownWarningText(remaining)
                }
                delay(minOf(1000L, remaining))
            }
            cooldownUntilByModule.remove(moduleId)
            cooldownJobsByModule.remove(moduleId)
            if (sourceCooldownModuleId == moduleId) {
                sourceCooldownUntilMs = 0L
                sourceCooldownModuleId = ""
            }
            if (homeWarning.startsWith("源验证冷却中")) {
                homeWarning = ""
            }
            DiaryStore.add("364 源冷却到期，自动探活刷新一次")
            if (moduleStore.currentSourceId == moduleId) {
                // 当前条取流曾被冷却挡/失败：到期先补取，
                // 再探活刷新首页（只刷首页当前条仍是错误态）
                homeItems.firstOrNull { it.id == feedCurrentId }
                    ?.takeIf { feedErrors.containsKey(it.id) }
                    ?.let { retryFeed(it) }
                // 被闸掉的预载窗口重开（当前+下两条补取）
                resumeFeedPreloadAfterLogin()
                refreshHome()
            }
        }
        return true
    }

    /** 364 登录/验证成功清该源冷却闸（别挡已登录用户）。 */
    private fun clearSourceCooldown(moduleId: String) {
        if (cooldownUntilByModule.remove(moduleId) == null) return
        cooldownJobsByModule.remove(moduleId)?.cancel()
        if (sourceCooldownModuleId == moduleId) {
            sourceCooldownUntilMs = 0L
            sourceCooldownModuleId = ""
        }
        if (homeWarning.startsWith("源验证冷却中")) {
            homeWarning = ""
        }
        DiaryStore.add("364 登录成功清源冷却闸：$moduleId")
    }

    /**
     * 首页刷新（对齐 iOS HomeView.reloadFromModule）：先读落盘缓存秒显
     * （分类 + 选中 + 第一页），再后台刷新替换；无缓存才走骨架加载态。
     * 刷新失败且已有缓存时静默保留缓存内容（只记日记），不拿错误打扰。
     * 有缓存时分类刷新与第一页刷新并行（模块引擎单实例串行执行，
     * 结构上并行、实际排队，见清单 8.5）。
     */
    // ===== 527 合并源分组首页/搜索（两组同一界面）=====
    private var groupHomePage = 0

    private fun groupCategories(): List<UiCategory> {
        val base = SourceGroups.UNIFIED_CATEGORIES.map {
            UiCategory(id = "group:$it", name = it, group = "合并源")
        }
        // 绿果短剧分组专属：上新日历+热门榜单
        return if (SourceGroups.normalizeGroup(
                settings.activeSourceGroup,
            ) == SourceGroups.SHORT
        ) {
            base + listOf(
                UiCategory(
                    id = "group:上新日历", name = "上新日历",
                    group = "短剧",
                ),
                UiCategory(
                    id = "group:热门榜单", name = "热门榜单",
                    group = "短剧",
                ),
            )
        } else base
    }

    private fun selectedUnified(): String =
        selectedCategoryId.removePrefix("group:")
            .takeIf {
                it in SourceGroups.UNIFIED_CATEGORIES ||
                    it in listOf("上新日历", "热门榜单")
            }
            ?: "全部"

    /** 同剧多源只留一张卡：健康分高优先，其次有封面/
     *  评分/集数全者（自动选最佳线路的卡片口径，
     *  播放时共用画质再跨源选最优线）。 */
    private fun mergeGroupItems(
        items: List<UiDrama>,
    ): List<UiDrama> {
        // 第三方映射学习：同剧多源条目记映射表
        items.groupBy {
            SharedLibrary.normalizeTitle(it.title)
        }.forEach { (key, group) ->
            if (group.map { it.source }.distinct().size >= 2) {
                CrossSourceMap.learn(
                    key,
                    group.map {
                        CrossSourceMap.Entry(
                            it.source, it.sourceId,
                            it.title, it.coverUrl,
                        )
                    },
                )
            }
        }
        val byKey = LinkedHashMap<String, UiDrama>()
        for (item in items) {
            val key = SharedLibrary.normalizeTitle(item.title)
                .ifEmpty { item.id }
            val old = byKey[key]
            if (old == null) {
                byKey[key] = item
            } else {
                fun rank(d: UiDrama): Int =
                    sourceHealth.score(d.source) * 10 +
                        (if (d.coverUrl.isNotBlank()) 30 else 0) +
                        (d.score.toDoubleOrNull()
                            ?.times(5)?.toInt() ?: 0) +
                        minOf(d.totalEpisodes, 50) +
                        if (com.lvguo.video.playback
                                .PlaybackTuning.remuxPriority &&
                            com.lvguo.video.playback
                                .PlaybackTuning.isRemuxLabel(
                                    d.title + " " +
                                        d.tags.joinToString(" "),
                                )
                        ) 200 else 0
                if (rank(item) > rank(old)) byKey[key] = item
            }
        }
        // 封面再优化：胜出卡无封面/封面差时借同剧其他源
        // 最佳封面（https 优先），不显灰格
        return byKey.entries.map { (key, winner) ->
            val bestCover = items.filter {
                SharedLibrary.normalizeTitle(it.title) == key
            }.map { it.coverUrl }.filter { it.isNotBlank() }
                .maxByOrNull {
                    (if (it.startsWith("https://")) 100 else 0) +
                        it.length.coerceAtMost(80)
                }
            if (bestCover != null &&
                (winner.coverUrl.isBlank() ||
                    (!winner.coverUrl.startsWith("https://") &&
                        bestCover.startsWith("https://")))
            ) {
                winner.copy(coverUrl = bestCover)
            } else winner
        }
    }

    private suspend fun loadGroupPage(
        page: Int, unified: String,
    ): Pair<List<UiDrama>, Boolean> {
        if (unified == "上新日历" || unified == "热门榜单") {
            return loadShortSpecialPage(page, unified)
        }
        val members = activeGroupMembers()
        if (members.isEmpty()) return emptyList<UiDrama>() to false
        val results: List<Pair<List<DramaItem>, Boolean>?> =
            coroutineScope {
            members.map { member ->
                async<Pair<List<DramaItem>, Boolean>?>(
                    Dispatchers.IO,
                ) {
                    runCatching<Pair<List<DramaItem>, Boolean>?> {
                        val profile = SourceProfiles.of(member)
                        withTimeoutOrNull(profile.timeoutMs) {
                            val engine = moduleStore
                                .engineFor(member)
                                ?: return@withTimeoutOrNull
                                    emptyList<DramaItem>() to false
                            val cats = runCatching {
                                engine?.categories() ?: emptyList()
                            }.getOrDefault(emptyList())
                            val targets = if (unified == "全部") {
                                listOfNotNull(
                                    cats.firstOrNull()?.id,
                                ).ifEmpty { listOf("") }
                            } else {
                                cats.filter {
                                    SourceGroups.unifiedOf(
                                        it.name, it.group,
                                    ) == unified
                                }.take(profile.maxCategories)
                                    .map { it.id }
                                    .ifEmpty {
                                        // 不同源不同分类：
                                        // 强项分类对不上表
                                        // 时用首类兜底
                                        if (profile.strongCategory ==
                                            unified
                                        ) {
                                            listOfNotNull(
                                                cats.firstOrNull()?.id,
                                            )
                                        } else emptyList()
                                    }
                            }
                            if (targets.isEmpty()) {
                                return@withTimeoutOrNull
                                    emptyList<DramaItem>() to false
                            }
                            var hasMore = false
                            val items = ArrayList<DramaItem>()
                            for (catId in targets) {
                                val p = runCatching {
                                    engine.catalogPage(page, catId)
                                }.getOrNull() ?: continue
                                items += p.items
                                hasMore = hasMore || p.hasMore
                            }
                            items to hasMore
                        }
                    }.getOrNull()
                }
            }.map { it.await() }
        }
        var hasMore = false
        val all = ArrayList<UiDrama>()
        // 按成员序交错混排（同一首页不按源分块）
        val perMember = results.map { r ->
            if (r != null) hasMore = hasMore || r.second
            r?.first.orEmpty().map { cacheAndMap(it) }
        }
        // 逐源优化：强项源排前（动漫类动漫共和国先、
        // 短剧类绿果/西饭先），分类简洁不分块
        val orderedMembers = members.indices.sortedByDescending {
            if (SourceProfiles.of(members[it]).strongCategory ==
                unified
            ) 1 else 0
        }
        val orderedPerMember = orderedMembers.map { perMember[it] }
        var i = 0
        while (orderedPerMember.any { i < it.size }) {
            for (list in orderedPerMember) {
                if (i < list.size) all += list[i]
            }
            i++
        }
        return mergeGroupItems(deduped(all)) to hasMore
    }

    /** 短剧上新日历/热门榜单：组内池化短剧，
     *  上新按年份+更新口径新→旧（日历序），
     *  热门优先各源榜单板、兜底评分热度序。 */
    private suspend fun loadShortSpecialPage(
        page: Int, kind: String,
    ): Pair<List<UiDrama>, Boolean> {
        if (kind == "热门榜单") {
            val ranked: List<UiDrama> = coroutineScope {
                activeGroupMembers().map { member ->
                    async(Dispatchers.IO) {
                        runCatching {
                            withTimeoutOrNull(12_000L) {
                                val engine = moduleStore
                                    .engineFor(member)
                                    ?: return@withTimeoutOrNull
                                        emptyList<UiDrama>()
                                val board = engine
                                    .rankingBoards()
                                    .firstOrNull()
                                    ?: return@withTimeoutOrNull
                                        emptyList<UiDrama>()
                                engine.rankingPage(board.id, page)
                                    .items.map {
                                        cacheAndMap(it.drama)
                                    }
                            } ?: emptyList()
                        }.getOrDefault(emptyList<UiDrama>())
                    }
                }.map { it.await() }.flatten()
            }
            if (ranked.isNotEmpty()) {
                return mergeGroupItems(ranked) to true
            }
        }
        val (items, hasMore) = loadGroupPage(page, "短剧")
            .let { (list, more) ->
                if (list.isNotEmpty()) list to more
                else loadGroupPage(page, "全部")
            }
        val sorted = if (kind == "上新日历") {
            items.sortedWith(
                compareByDescending<UiDrama> {
                    it.year.filter { c -> c.isDigit() }
                        .take(4).toIntOrNull() ?: 0
                }.thenByDescending {
                    // 更新至N集/今日更新口径靠前
                    Regex("[0-9]+").find(it.remark)
                        ?.value?.toIntOrNull() ?: 0
                }.thenByDescending {
                    it.score.toDoubleOrNull() ?: 0.0
                },
            )
        } else {
            items.sortedByDescending {
                (it.score.toDoubleOrNull() ?: 0.0) * 100 +
                    minOf(it.totalEpisodes, 100)
            }
        }
        return sorted to hasMore
    }

    private fun refreshGroupHome(userRefresh: Boolean) {
        releaseColdGate("合并源首页")
        categories = groupCategories()
        if (!selectedCategoryId.startsWith("group:")) {
            selectedCategoryId = "group:全部"
        }
        val unified = selectedUnified()
        val generation = ++homeGeneration
        homeCatalogJob?.cancel()
        homeLoadMoreJob?.cancel()
        homeWarning = ""
        homeLoading = homeItems.isEmpty()
        homeCatalogJob = scope.launch {
            try {
                val (items, hasMore) = loadGroupPage(1, unified)
                if (generation != homeGeneration) return@launch
                if (items.isNotEmpty() || homeItems.isEmpty()) {
                    homeItems = items
                }
                groupHomePage = 1
                homePage = 1
                homeHasMore = hasMore && items.isNotEmpty()
                itemsModuleId =
                    activeGroupMembers().firstOrNull() ?: ""
                feedSessionKey++
                // 借 guoapp 思路：封面预加载+继续观看封面
                // 一并预热，滚到/点开秒显
                CoverLoader.prefetch(
                    (homeItems.take(24) +
                        historyItems.take(12).map { it.drama })
                        .map { it.coverUrl },
                )
                // 借 guoapp 思路：继续观看秒开——首条
                // 继续观看后台预取变体入缓存，点开直达
                // 播放不先等取流（延后不抢首页带宽）
                historyItems.firstOrNull {
                    !it.finished &&
                        (it.positionMs > 0 || it.chapterIndex > 0)
                }?.let { cont ->
                    scope.launch {
                        delay(3_000L)
                        runCatching {
                            peekVariants(
                                cont.drama, cont.chapterIndex,
                            )
                        }
                    }
                }
                // 首页预加载（老板批准）：后台预拉下一
                // 统一分类第一页封面，切分类秒显不白等
                scope.launch {
                    delay(4_000L)
                    runCatching {
                        val idx = SourceGroups
                            .UNIFIED_CATEGORIES.indexOf(unified)
                        val nextCat = SourceGroups
                            .UNIFIED_CATEGORIES
                            .getOrNull(idx + 1)
                        if (nextCat != null) {
                            val (pre, _) =
                                loadGroupPage(1, nextCat)
                            CoverLoader.prefetch(
                                pre.take(24).map { it.coverUrl },
                            )
                        }
                    }
                }
                DiaryStore.add(
                    "合并源首页：${currentSourceName}·$unified " +
                        "${items.size}条（成员" +
                        activeGroupMembers().joinToString(",") +
                        "）",
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation == homeGeneration) {
                    homeWarning = e.message ?: "加载失败，请重试"
                }
            } finally {
                if (generation == homeGeneration) {
                    homeLoading = false
                }
            }
        }
    }

    private fun loadMoreGroupHome() {
        if (homeLoadMoreJob?.isActive == true || !homeHasMore) {
            return
        }
        val generation = homeGeneration
        val unified = selectedUnified()
        val nextPage = groupHomePage + 1
        homeLoadMoreJob = scope.launch {
            try {
                val (items, hasMore) =
                    loadGroupPage(nextPage, unified)
                if (generation != homeGeneration) return@launch
                val before = homeItems.size
                homeItems = mergeGroupItems(homeItems + items)
                groupHomePage = nextPage
                homePage = nextPage
                homeHasMore = hasMore &&
                    homeItems.size > before
                CoverLoader.prefetch(
                    items.take(24).map { it.coverUrl },
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation == homeGeneration) {
                    homeWarning =
                        "加载更多失败：" + (e.message ?: "请重试")
                }
            }
        }
    }

    private suspend fun searchGroupPage(
        page: Int, query: String,
        onPartial: ((List<UiDrama>) -> Unit)? = null,
    ): Pair<List<UiDrama>, Boolean> {
        val members = activeGroupMembers()
        // 多源搜索增量去重（借 tvbox 思路）：谁先回
        // 先上屏合并去重，不等最慢源
        val partial = ArrayList<UiDrama>()
        val results = coroutineScope {
            members.map { member ->
                async(Dispatchers.IO) {
                    runCatching {
                        withTimeoutOrNull(
                            SourceProfiles.of(member).timeoutMs,
                        ) {
                            moduleStore.engineFor(member)
                                ?.search(page, query)
                        }
                    }.getOrNull()
                }
            }.map { deferred ->
                val r = deferred.await()
                if (r != null && onPartial != null) {
                    partial += r.items.map { cacheAndMap(it) }
                    onPartial(
                        mergeGroupItems(deduped(partial)),
                    )
                }
                r
            }
        }
        var hasMore = false
        val all = ArrayList<UiDrama>()
        for (r in results) {
            if (r == null) continue
            hasMore = hasMore || r.hasMore
            all += r.items.map { cacheAndMap(it) }
        }
        // 精确标题优先，其余保成员序
        val sorted = all.sortedByDescending {
            it.title.equals(query, ignoreCase = true)
        }
        return mergeGroupItems(deduped(sorted)) to hasMore
    }

    fun refreshHome(
        coldStart: Boolean = false,
        // 362 用户显式刷新（下拉/刷新钮/点已选中类别/重试）：
        // 抖音官方推荐传 refresh+seen 换批；冷启动/切源/切模式
        // 等普通进入不传，走缓存秒开。非抖音源忽略此标记。
        userRefresh: Boolean = false,
    ) {
        // 511 18+ 门：开应用当前源为 18+ 未解锁时
        // 首页挂起，输对密码/切首选源后才加载
        if (adultGatePending) {
            homeLoading = false
            return
        }
        // 527 合并源分组首页（源全自动池化不显源名）
        refreshGroupHome(userRefresh)
        return
        // 364 冷却期内手动刷新不真打源：提示倒计时，
        // 到期闸门自动探活一次（防3秒刷4次空转）
        if (userRefresh) {
            val remaining = sourceCooldownRemainingMs()
            if (remaining > 0) {
                homeWarning = cooldownWarningText(remaining)
                message = homeWarning
                // 早退终局：没有在跑的目录任务就清加载态，
                // 不让初值 true/旧 loading 钉死骨架
                if (homeCatalogJob?.isActive != true) {
                    homeLoading = false
                }
                return
            }
        }
        // 非冷启动的刷新（手动/切源）是用户意图，不许被独占门堵
        if (!coldStart) releaseColdGate("手动刷新")
        // 下拉换一批开关：关时用户刷新只重拉当前批——
        // 不传 refresh+seen 换批、本次不洗牌（真随机开关
        // 另管平时顺序）；开时维持原换批口径
        val batchRefresh = userRefresh && settings.pullRefreshBatch
        val allowShuffle = !userRefresh || settings.pullRefreshBatch
        // seen 在缓存上屏改 homeItems 前快照：去重的是用户
        // 刷新前正看着的这一批，不是刚恢复的缓存批
        val seenSnapshot = if (batchRefresh) seenSourceIds() else null
        val generation = ++homeGeneration
        homeWarning = ""
        // 340 新刷新取代旧目录/loadMore 请求，旧的取消腾池
        homeCatalogJob?.cancel()
        homeLoadMoreJob?.cancel()
        homeLoadMoreFailures = 0
        homeLoadMoreRetryAtMs = 0L
        homeCatalogJob = scope.launch {
            val moduleId = moduleStore.currentSourceId
            var restoredFromCache = false
            var restoredFeedPool = false
            // 358 短视频模式不恢复短剧目录/流池缓存，防冷启动先刷出短剧
            if (moduleId.isNotEmpty() && !shortVideoMode &&
                (homeItems.isEmpty() || itemsModuleId != moduleId)
            ) {
                val (cached, pool) = withContext(Dispatchers.IO) {
                    CatalogCache.load(appContext, moduleId) to
                        CatalogCache.loadFeedPool(appContext, moduleId)
                }
                if (generation != homeGeneration) return@launch
                // 275 feed 冷启动优先流池：洗牌上屏、首条带流
                // 直接起播；池分类与目录缓存选中不一致时不用池
                // （用户上次切了分类，池是旧分类的）
                if (pool != null && homeFeedCaliber &&
                    (cached == null || pool.categoryId.isEmpty() ||
                        pool.categoryId == cached.selectedCategory)
                ) {
                    restoredFromCache = true
                    restoredFeedPool = true
                    publishFeedPool(moduleId, pool, cached)
                } else if (cached != null) {
                    restoredFromCache = true
                    publishCachedCatalog(moduleId, cached)
                }
            }
            val engine = moduleStore.currentEngine()
            if (engine == null) {
                if (generation != homeGeneration) return@launch
                releaseColdGate("无可用源")
                categories = emptyList()
                homeItems = emptyList()
                selectedCategoryId = ""
                homeHasMore = false
                homeWarning =
                    "还没有可用源模块，去「我的 → 资源」安装"
                homeLoading = false
                return@launch
            }
            if (restoredFromCache && selectedCategoryId.isNotEmpty()) {
                // 缓存有内容才清加载态；缓存为空仍走骨架，
                // 等第一页回来 finally 清，不闪空态
                homeLoading = homeItems.isEmpty()
                // 275 独占门：后台刷新+分类等当前首帧/超时，
                // 当前条 resolve/缓冲独占实例池与带宽；门开后
                // 新池洗牌合并到尾部，不打断正在播的当前条
                awaitColdGate()
                if (generation != homeGeneration) return@launch
                // 325 先刷模块类别表再拉第一页：旧选中已不在
                // 新表时先回落模块首类，条目与类别不串；
                // 引擎单实例串行，先后无性能损失。
                val selectionChanged =
                    refreshCategories(generation)
                if (generation != homeGeneration) return@launch
                loadFirstPage(
                    generation = generation,
                    keepItemsOnFailure = true,
                    // 362 官方刷新换批整页替换保序，不走尾部
                    // 洗牌合并；普通后台刷新维持原合并口径
                    mergeTail = !selectionChanged &&
                        restoredFromCache &&
                        homeFeedCaliber &&
                        !(batchRefresh && officialOrder(moduleId)),
                    officialRefresh = batchRefresh,
                    seen = seenSnapshot,
                    allowShuffle = allowShuffle,
                )
                return@launch
            }
            // 无缓存/无选中分类：后台拉取本身就是内容通路，放门
            releaseColdGate("无缓存")
            // 364 冷却期不拉类别：缓存已上屏则保留，
            // 倒计时到期自动探活
            val cooldownLeft = sourceCooldownRemainingMs(moduleId)
            if (cooldownLeft > 0) {
                homeWarning = cooldownWarningText(cooldownLeft)
                homeLoading = false
                return@launch
            }
            // homeLoading 只无内容时 true（缓存/旧内容在屏
            // 时后台刷新不盖骨架）
            homeLoading = homeItems.isEmpty()
            try {
                // 类别拉取 9s 超时：超时保留已上屏缓存分类/
                // 内容，不无限等模块；无任何内容才报超时可重试
                val cats = withTimeoutOrNull(homeCallTimeoutMs) {
                    runInterruptible(Dispatchers.IO) {
                        engine?.categories() ?: emptyList()
                    }
                }
                if (cats == null) {
                    if (generation != homeGeneration) return@launch
                    DiaryStore.add(
                        "首页类别拉取超时 ${homeCallTimeoutMs / 1000} 秒，保留缓存内容",
                    )
                    if (homeItems.isEmpty()) {
                        homeWarning = "首页加载超时，请重试"
                    }
                    return@launch
                }
                if (generation != homeGeneration) return@launch
                val moduleCategories =
                    stripLegacyMixedCategory(cats.map {
                        UiCategory(it.id, it.name, it.group)
                    })
                categories = moduleCategories
                DiaryStore.add(
                    "首页类别（无缓存拉取 ${engine.manifest.id} " +
                        "${engine.manifest.version}）：" +
                        "${categories.take(6).joinToString("、") { it.name }}" +
                        "…共${categories.size}",
                )
                if (categories.any { it.group == "推荐" } &&
                    categories.none {
                        it.group == "短剧类型" || it.group == "题材"
                    }
                ) {
                    scheduleCategoryRetry()
                }
                selectedCategoryId = when {
                    moduleCategories.any {
                        it.id == selectedCategoryId
                    } -> selectedCategoryId
                    moduleCategories.isNotEmpty() ->
                        moduleCategories.first().id
                    else -> ""
                }
                // 无分类的模块仍按空分类拉目录（保留 Android 既有兜底）；
                // 已有内容时刷新失败保留旧内容（手动刷新同口径）
                loadFirstPage(
                    generation = generation,
                    keepItemsOnFailure = restoredFromCache ||
                        homeItems.isNotEmpty(),
                    officialRefresh = batchRefresh,
                    seen = seenSnapshot,
                    allowShuffle = allowShuffle,
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation != homeGeneration) return@launch
                if (noteSourceCooldown(e, moduleId)) {
                    homeWarning = cooldownWarningText(
                        sourceCooldownRemainingMs(moduleId),
                    )
                } else if (!restoredFromCache) {
                    homeWarning = e.message ?: "首页加载失败"
                } else {
                    DiaryStore.add(
                        "首页后台刷新失败，保留缓存内容：${e.message}"
                    )
                }
            } finally {
                if (generation == homeGeneration) homeLoading = false
            }
        }.also { job ->
            // 缓存读/上屏等未预料失败也不能把骨架钉死：
            // 本代次终局清 loading，空态给失败文案可重试
            job.invokeOnCompletion { cause ->
                if (cause != null &&
                    cause !is CancellationException &&
                    generation == homeGeneration
                ) {
                    homeLoading = false
                    if (homeItems.isEmpty() &&
                        homeWarning.isEmpty()
                    ) {
                        homeWarning =
                            cause.message ?: "首页加载失败"
                    }
                    DiaryStore.add(
                        "首页刷新未预料失败，已清加载态：" +
                            "${cause.message}",
                    )
                }
            }
        }
    }

    /** 缓存分类表+选中上屏（含老缓存合成项摘除与选中迁移）。 */
    private fun applyCachedCategories(cached: CatalogCache.Payload) {
        categories = stripLegacyMixedCategory(cached.categories.map {
            UiCategory(it.id, it.name.ifBlank { it.id }, it.group)
        })
        selectedCategoryId = cached.selectedCategory
        // 309 宿主不合成推荐：旧缓存选中合成项时回落
        // 模块第一个分类
        if (categories.none { it.id == selectedCategoryId }) {
            selectedCategoryId = categories.firstOrNull()?.id ?: ""
        }
        // 331 类别行首日记：缓存类别顺序/选中可查，
        // 类别「没改」时先看这里再看模块刷新行
        DiaryStore.add(
            "首页类别（缓存）：${categories.take(6).joinToString("、") { it.name }}" +
                "…共${categories.size} 选中=$selectedCategoryId",
        )
    }

    /** 缓存载荷上屏（同 iOS）。 */
    private fun publishCachedCatalog(
        moduleId: String,
        cached: CatalogCache.Payload,
    ) {
        applyCachedCategories(cached)
        // 278 缓存上屏也随机（旧版固定顺序，用户报不随机）；
        // 362 抖音官方推荐缓存按存的官方顺序上屏不洗牌
        val mapped = deduped(cached.items.map { cacheAndMap(it) }, filterDisliked = true)
        homeItems = if (homeFeedCaliber &&
            !officialOrder(moduleId, selectedCategoryId)
        ) {
            homeOrdered(mapped)
        } else {
            mapped
        }
        if (homeFeedCaliber) {
            noteRecentHead(homeItems.firstOrNull()?.id ?: "")
        }
        feedPageIndex = 0
        feedPageItemId = homeItems.firstOrNull()?.id ?: ""
        itemsModuleId = moduleId
        homePage = 1
        homeHasMore = cached.hasMore
        // 340 落盘缓存上屏顺带播种类别内存缓存，切走再
        // 切回秒显（后台刷新仍照常跑）
        rememberCategoryPage(
            moduleId, selectedCategoryId, mapped, cached.hasMore,
        )
        coldCachePublishedAt = System.currentTimeMillis()
        coldHeadId = homeItems.firstOrNull()?.id ?: ""
        coldHeadHasStream = false
        prefetchHomeCovers()
        prefetchGridDetails(homeItems)
        // 285 目录缓存无流：上屏瞬间起竞速，不等 pager
        // 组合后 onFeedPageChanged 才取流（打开就播）
        startColdHeadResolve()
    }

    /**
     * 275 流池上屏：池洗牌、首条必须是带落盘流的一条（优先
     * 未看过的），冷启动零 resolve 直接起播；其余随机排尾。
     * 落盘流灌入 feedVariants + variantCache（时刻记为现在，
     * 点进全屏不重取；真实落盘龄记 streamSavedAt 供门开后
     * 低优先重验）。分类表仍用目录缓存的（池不存分类表）。
     */
    private fun publishFeedPool(
        moduleId: String,
        pool: CatalogCache.FeedPool,
        cached: CatalogCache.Payload?,
    ) {
        if (cached != null) {
            applyCachedCategories(cached)
        } else {
            categories = emptyList()
            // 老流池选中合成「推荐」且无目录缓存：选中置空，
            // refreshHome 拉分类后回落模块首分类（一次性迁移）
            selectedCategoryId =
                if (pool.categoryId == LEGACY_MIXED_CATEGORY_ID) ""
                else pool.categoryId
        }
        val mapped = deduped(pool.items.map { cacheAndMap(it) }, filterDisliked = true)
        // 362 抖音官方推荐流池按存的官方顺序整池上屏：不随机
        // 选首条、不洗牌（362 起落盘也保序，见 scheduleFeedPoolSave；
        // 升级前旧池顺序要等一次刷新换批后才纠正）
        val official = officialOrder(
            moduleId,
            pool.categoryId.ifEmpty { selectedCategoryId },
        )
        val withStream = mapped.filter {
            pool.streams[it.id]?.variants?.isNotEmpty() == true
        }
        // 296 首条全池随机（未看+非近期首条优先），不再只选带流条；
        // 带流条进竞速候选兜底，首条无流靠竞速先到先播
        val recent = recentHeadIds().toSet()
        val headPool = mapped.filter { !it.watched && it.id !in recent }
            .ifEmpty { mapped.filter { it.id !in recent } }
            .ifEmpty { mapped.filter { !it.watched } }
            .ifEmpty { mapped }
        // 300 首条优先有种子条(跳detail直resolve),无种子
        // 首条结构性慢一截;近期避让已在headPool内
        val head = if (official || !settings.homeRandom) {
            mapped.firstOrNull()
        } else {
            headPool.filter { pool.seeds.containsKey(it.id) }
                .ifEmpty { headPool }.randomOrNull()
        }
        // 285 首条无流（带密钥流不落盘，池60带流0）走竞速：
        // 候选位优先未看+有第1集种子（跳 detail 直 resolve，
        // 先到概率高），组内仍洗牌保随机；首条带流时纯洗牌
        // 正常口径不变
        // 362 官方顺序整池原序，连种子/未看排序与带流塞位
        // 都不做；非官方维持原洗牌+排序口径
        val restSorted = if (official || !settings.homeRandom) {
            mapped.filter { it.id != head?.id }
        } else {
            mapped.filter { it.id != head?.id }.shuffled()
                .sortedBy { item ->
                    val seeded = pool.seeds.containsKey(item.id)
                    val recentPenalty = if (item.id in recent) 4 else 0
                    recentPenalty + when {
                        !item.watched && seeded -> 0
                        seeded -> 1
                        !item.watched -> 2
                        else -> 3
                    }
                }
        }
        // 带流兜底条塞进竞速候选区（第2-6位随机位），首条慢/失败时换位
        val rest = restSorted.toMutableList()
        val streamIdx = rest.indexOfFirst {
            pool.streams[it.id]?.variants?.isNotEmpty() == true &&
                it.id !in recent
        }
        if (!official && settings.homeRandom && streamIdx > 4) {
            val item = rest.removeAt(streamIdx)
            rest.add((1..4).random().coerceAtMost(rest.size), item)
        }
        homeItems = listOfNotNull(head) + rest
        noteRecentHead(head?.id ?: "")
        itemsModuleId = moduleId
        homePage = 1
        homeHasMore = pool.hasMore
        val mappedIds = mapped.mapTo(HashSet()) { it.id }
        val now = System.currentTimeMillis()
        feedVariants = pool.streams
            .filterKeys { it in mappedIds }
            .mapValues { it.value.variants }
        feedErrors = emptyMap()
        pool.streams.forEach { (id, stream) ->
            if (id in mappedIds) {
                streamSavedAt[id] = stream.savedAtMs
                variantCache["$id#0"] = stream.variants to stream.savedAtMs
            }
        }
        feedSeeds.clear()
        feedSeeds.putAll(pool.seeds.filterKeys { it in mappedIds })
        feedPageIndex = 0
        feedPageItemId = head?.id ?: ""
        coldCachePublishedAt = now
        coldHeadId = head?.id ?: ""
        coldHeadHasStream = head != null &&
            pool.streams[head.id]?.variants?.isNotEmpty() == true
        DiaryStore.add(
            "冷启动流池上屏：池${mapped.size}条 带流${withStream.size}条 " +
                "首条带流=$coldHeadHasStream 首条《${head?.title}》" +
                "id=${head?.id} 避开近期首条${recent.size}条（全池随机）",
        )
        // 独占门内只预取首条封面，不与首播抢带宽
        CoverLoader.prefetch(listOfNotNull(head?.coverUrl))
        // 285 首条无流：上屏瞬间 4 候选竞速（后台已被
        // 独占门挡住全让路），先到先播
        startColdHeadResolve()
    }

    /**
     * 流池落盘（防抖 1s 合并连写）：当前 homeItems 池 + 已
     * resolve 的第 1 集流。密钥/凭据头清洗在 CatalogCache
     * 落盘层统一做，这里只给快照。
     */
    private fun scheduleFeedPoolSave() {
        if (shortVideoMode) return // 358 不污染短剧流池
        val moduleId = moduleStore.currentSourceId
        if (moduleId.isEmpty() || itemsModuleId != moduleId) return
        if (homeItems.isEmpty() || selectedCategoryId.isEmpty()) return
        feedPoolSaveJob?.cancel()
        feedPoolSaveJob = scope.launch {
            delay(1_000L)
            // 280 防抖竞态/网格冲池：切源切模式后作废
            if (moduleId != moduleStore.currentSourceId ||
                itemsModuleId != moduleId || !homeFeedCaliber
            ) return@launch
            // 278 带流条目优先入池（首条随机池更大），其余洗牌补满；
            // 362 抖音官方推荐按当前官方顺序原样入池，下次冷启动
            // 上屏不乱序
            val items = if (officialOrder(moduleId, selectedCategoryId)) {
                homeItems.take(60)
            } else {
                val streamed = homeItems.filter {
                    feedVariants.containsKey(it.id)
                }
                val others = maybeShuffled(homeItems.filter {
                    !feedVariants.containsKey(it.id)
                })
                (streamed + others).take(60)
            }.mapNotNull { dramaRaw[it.id] }
            if (items.isEmpty()) return@launch
            val streams = feedVariants.mapValues { (id, variants) ->
                CatalogCache.CachedStream(
                    variants = variants,
                    savedAtMs = streamSavedAt[id]
                        ?: System.currentTimeMillis(),
                )
            }
            val categoryId = selectedCategoryId
            val hasMore = homeHasMore
            withContext(Dispatchers.IO) {
                // 280 合并恢复种子，防用一次就丢
                val seeds = feedSeeds.filterKeys { id ->
                    items.any { it.id == id }
                } + items.mapNotNull { item ->
                    chaptersRaw[item.id]?.firstOrNull()
                        ?.let { item.id to it }
                }.toMap()
                CatalogCache.saveFeedPool(
                    appContext, moduleId, categoryId,
                    items, hasMore, streams, seeds,
                )
            }
        }
    }

    /**
     * 分类表单独刷新：类别严格用模块 categories() 原样
     * 原序；失败/空表保留缓存分类。选中已不在新表时
     * 回落模块首类并返回 true（调用方据此不混旧流池）。
     */
    /** 335 类别残缺 20 秒后自动重拉一次（防重复排队）。 */
    private fun scheduleCategoryRetry() {
        if (categoryRetryJob?.isActive == true) return
        categoryRetryJob = scope.launch {
            // 364 冷却期类别重拉等到期后再探，不20秒一打
            delay(maxOf(20_000L, sourceCooldownRemainingMs() + 500L))
            val generation = homeGeneration
            val selectionChanged = refreshCategories(generation)
            if (selectionChanged && generation == homeGeneration) {
                loadFirstPage(
                    generation = generation,
                    keepItemsOnFailure = true,
                )
            }
        }
    }

    private suspend fun refreshCategories(
        generation: Int,
    ): Boolean {
        // 364 冷却期不刷类别表
        if (sourceCooldownRemainingMs() > 0) return false
        val engine = moduleStore.currentEngine() ?: return false
        return try {
            // 332 残缺分类表(有推荐组、无短剧类型题材组)
            // 强制模块重拉题材,不吃模块内题材缓存
            val incomplete = categories.isNotEmpty() &&
                categories.any { it.group == "推荐" } &&
                categories.none {
                    it.group == "短剧类型" || it.group == "题材"
                }
            // 类别刷新 9s 超时：超时保留缓存分类继续拉
            // 第一页，不让类别表堵住首页内容刷新
            val fresh = withTimeoutOrNull(homeCallTimeoutMs) {
                runInterruptible(Dispatchers.IO) {
                    engine.categories(force = incomplete)
                }
            }
            if (fresh == null) {
                DiaryStore.add(
                    "首页分类刷新超时 ${homeCallTimeoutMs / 1000} 秒，保留缓存分类",
                )
                return false
            }
            if (generation != homeGeneration ||
                fresh.isEmpty()
            ) {
                return false
            }
            val freshCats = stripLegacyMixedCategory(fresh.map {
                UiCategory(it.id, it.name, it.group)
            })
            // 334 残缺新表不覆盖更全的旧表：新表无题材组
            // 而旧表有，保留旧表（题材行不消失）
            val freshIncomplete = freshCats.any {
                it.group == "推荐"
            } && freshCats.none {
                it.group == "短剧类型" || it.group == "题材"
            }
            val currentFuller = categories.any {
                it.group == "短剧类型" || it.group == "题材"
            }
            if (!(freshIncomplete && currentFuller)) {
                categories = freshCats
            } else {
                DiaryStore.add("首页类别新表残缺，保留更全旧表")
            }
            DiaryStore.add(
                "首页类别（模块刷新 ${engine.manifest.id} " +
                    "${engine.manifest.version}）：" +
                    "${categories.take(6).joinToString("、") { it.name }}" +
                    "…共${categories.size} 选中=$selectedCategoryId",
            )
            // 335 新表仍残缺且无更全旧表:20 秒后自动重拉,
            // 不等用户切源/重启(题材接口 404 多为一时风控)
            if (freshIncomplete && !currentFuller) {
                scheduleCategoryRetry()
            }
            if (categories.none { it.id == selectedCategoryId }) {
                selectedCategoryId =
                    categories.firstOrNull()?.id ?: ""
                true
            } else {
                false
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            noteSourceCooldown(e, engine.manifest.id)
            DiaryStore.add(
                "首页分类刷新失败，保留缓存分类：${e.message}"
            )
            false
        }
    }

    /** 340 类别第一页入内存缓存（上限 12，超了摘最旧）。 */
    private fun rememberCategoryPage(
        moduleId: String,
        categoryId: String,
        items: List<UiDrama>,
        hasMore: Boolean,
        page: Int = 1,
    ) {
        if (moduleId.isEmpty() || categoryId.isEmpty() ||
            items.isEmpty()
        ) return
        val key = "$moduleId|$categoryId"
        categoryPageCache.remove(key)
        categoryPageCache[key] =
            CategoryPageCache(items.take(240), hasMore, page)
        while (categoryPageCache.size > 12) {
            categoryPageCache.remove(
                categoryPageCache.keys.first(),
            )
        }
    }

    /** 340 取消网格详情预取整批：错峰 wrapper 与内层
     *  预取 job 全取消；已进 detail 合并表的预取路，
     *  除正看详情/正播/feed 当前条外摘表取消，不让旧
     *  类别预取继续占实例池。阻塞中的 detail 调用本身
     *  中断不了（同 catalog 旧口径），但摘表后新请求
     *  不再 join 旧路、结果丢弃。 */
    private fun cancelGridDetailPrefetch() {
        if (gridDetailPrefetchJobs.isEmpty() &&
            gridDetailPrefetchIds.isEmpty()
        ) return
        gridDetailPrefetchJobs.forEach { it.cancel() }
        gridDetailPrefetchJobs.clear()
        val keep = setOf(
            detailRequestId, playDramaId, feedCurrentId,
        )
        var dropped = 0
        for (id in gridDetailPrefetchIds) {
            if (id in keep) continue
            val deferred = detailInFlight.remove(id)
            if (deferred != null && deferred.isActive) {
                deferred.cancel()
                dropped++
            }
        }
        gridDetailPrefetchIds.clear()
        if (dropped > 0) {
            DiaryStore.add(
                "切类别取消旧详情预取 $dropped 路腾实例池",
            )
        }
    }

    fun selectCategory(category: UiCategory) {
        if (category.id == selectedCategoryId) return
        if (category.id.startsWith("group:")) {
            selectedCategoryId = category.id
            homeItems = emptyList()
            feedSessionKey++
            refreshGroupHome(userRefresh = true)
            return
        }
        // 用户切分类是明确意图：放独占门 + pager 会话重建
        releaseColdGate("切分类")
        // 285 旧分类取流链立即回收，不占池堵新分类首条
        feedChangeTimes.clear()
        lastFeedIndex = -1
        cancelAllFeedJobs()
        feedSessionKey++
        selectedCategoryId = category.id
        val generation = ++homeGeneration
        homeWarning = ""
        // 340 旧类别 catalog/loadMore/详情预取整批取消，
        // 不排队占实例池堵新类别（代次已递增，旧任务
        // finally 不会误清新类别 loading）
        homeCatalogJob?.cancel()
        homeLoadMoreJob?.cancel()
        cancelGridDetailPrefetch()
        homeLoadMoreFailures = 0
        homeLoadMoreRetryAtMs = 0L
        // 340 缓存先行：切回看过的类别秒显第一页再后台
        // 刷新；无缓存立即清空旧内容走骨架，不顶着旧
        // 类别内容卡等网络
        val moduleId = moduleStore.currentSourceId
        val cachedPage = categoryPageCache[
            "$moduleId|${effectiveHomeCategoryId()}"
        ]?.takeIf { shortOnly(it.items).isNotEmpty() }
        if (cachedPage != null) {
            // 362 抖音官方推荐切回缓存保序，其余源维持随机
            homeItems = if (homeFeedCaliber &&
                !officialOrder(moduleId, effectiveHomeCategoryId())
            ) {
                homeOrdered(shortOnly(cachedPage.items))
            } else {
                shortOnly(cachedPage.items)
            }
            itemsModuleId = moduleId
            homePage = cachedPage.page
            homeHasMore = cachedPage.hasMore
            feedPageIndex = 0
            feedPageItemId = homeItems.firstOrNull()?.id ?: ""
            if (homeFeedCaliber) {
                noteRecentHead(feedPageItemId)
            }
            prefetchHomeCovers()
            DiaryStore.add(
                "切类别缓存秒显：${category.name} " +
                    "${cachedPage.items.size}条，后台刷新中",
            )
        } else {
            homeItems = emptyList()
            homeHasMore = false
            homePage = 0
            feedPageIndex = 0
            feedPageItemId = ""
        }
        // homeLoading 只无内容时 true：缓存秒显后后台
        // 刷新不盖骨架；落盘缓存命中在 loadFirstPage
        // 入口按内容重判
        homeLoading = homeItems.isEmpty()
        homeCatalogJob = scope.launch {
            // 439 内存无缓存时读落盘按分类存档秒显，
            // 再后台刷新；刷新失败保留该分类缓存不空白
            var diskRestored = false
            if (cachedPage == null && moduleId.isNotEmpty() &&
                !shortVideoMode
            ) {
                val disk = withContext(Dispatchers.IO) {
                    CatalogCache.load(
                        appContext, moduleId,
                        effectiveHomeCategoryId(),
                    )
                }
                if (generation == homeGeneration &&
                    disk != null &&
                    disk.selectedCategory ==
                    effectiveHomeCategoryId() &&
                    disk.items.isNotEmpty()
                ) {
                    val mapped = deduped(
                        disk.items.map { cacheAndMap(it) },
                        filterDisliked = true,
                    )
                    if (mapped.isNotEmpty()) {
                        homeItems = if (homeFeedCaliber &&
                            !officialOrder(
                                moduleId,
                                effectiveHomeCategoryId(),
                            )
                        ) {
                            homeOrdered(mapped)
                        } else {
                            mapped
                        }
                        itemsModuleId = moduleId
                        homePage = 1
                        homeHasMore = disk.hasMore
                        feedPageIndex = 0
                        feedPageItemId =
                            homeItems.firstOrNull()?.id ?: ""
                        diskRestored = true
                        DiaryStore.add(
                            "切类别落盘缓存秒显：" +
                                category.name +
                                " ${mapped.size}条",
                        )
                    }
                }
            }
            if (generation != homeGeneration) return@launch
            loadFirstPage(
                generation = generation,
                keepItemsOnFailure = cachedPage != null ||
                    diskRestored,
                // feed 有缓存秒显：新池尾部合并，不打断
                // 用户已滑到的当前条；网格整页替换保序
                mergeTail = cachedPage != null &&
                    homeFeedCaliber,
            )
        }
    }

    /**
     * 第一页加载。成功落盘缓存 + 预取封面；
     * 失败按 keepItemsOnFailure 决定保留旧内容还是报错清空（同 iOS）。
     */
    private suspend fun loadFirstPage(
        generation: Int,
        keepItemsOnFailure: Boolean,
        // 275 冷启动后台刷新：新池洗牌合并到尾部，不替换
        // 正在播的当前条与已排好的后续顺序
        mergeTail: Boolean = false,
        // 362 用户显式刷新 + 刷新前已看 sourceId 快照；
        // 仅抖音官方推荐消费，其余源/普通进入原样忽略
        officialRefresh: Boolean = false,
        seen: JSONArray? = null,
        // 下拉换一批关时本次刷新不洗牌（见 refreshHome）
        allowShuffle: Boolean = true,
    ) {
        val engine = moduleStore.currentEngine()
        if (engine == null) {
            // 无可用源终局清加载态（调用方已置 true）
            if (generation == homeGeneration) {
                homeLoading = false
                if (homeItems.isEmpty() && homeWarning.isEmpty()) {
                    homeWarning =
                        "还没有可用源模块，去「我的 → 资源」安装"
                }
            }
            return
        }
        val moduleId = moduleStore.currentSourceId
        val categoryId = effectiveHomeCategoryId()
        val official = officialOrder(moduleId, categoryId)
        val doOfficialRefresh = official && officialRefresh
        // 364 冷却期第一页不打源（切类别/自动刷新同口径），
        // 已上屏缓存保留，倒计时到期自动探活
        val cooldownLeft = sourceCooldownRemainingMs(moduleId)
        if (cooldownLeft > 0) {
            if (generation == homeGeneration) {
                homeWarning = cooldownWarningText(cooldownLeft)
                homeLoading = false
            }
            return
        }
        // homeLoading 只无内容时 true：已有缓存/旧内容
        // 在屏时第一页后台刷新不盖骨架
        homeLoading = homeItems.isEmpty()
        homeFirstPageGen = generation
        try {
            // 第一页 9s 超时：超时保留已上屏缓存内容，
            // 不无限等模块占池；无内容才报超时可重试
            val page = withTimeoutOrNull(homeCallTimeoutMs) {
                runInterruptible(Dispatchers.IO) {
                    when {
                        // 短视频官方推荐：refresh 在 cursor 里，
                        // seen 第三参数组（源内去重不足补拉）
                        doOfficialRefresh && categoryId == "shortVideo" ->
                            engine.recommendations(
                                "shortVideo",
                                JSONObject()
                                    .put("offset", 0)
                                    .put("refresh", true)
                                    .put("seen", seen ?: JSONArray()),
                                seen ?: JSONArray(),
                            )
                        // 短剧官方推荐：refresh/seen 在第 3 参
                        // options，refresh 严格布尔 true、仅第 1 页；
                        // seen 元素是 sourceId（aweme:<id>/剧 id），
                        // 源按条目 sourceId/id 匹配纯过滤不补拉
                        doOfficialRefresh -> engine.catalogPage(
                            1, categoryId,
                            JSONObject()
                                .put("refresh", true)
                                .put("seen", seen ?: JSONArray()),
                        )
                        // 普通进入不带 refresh，走源缓存秒开
                        else -> engine.catalogPage(1, categoryId)
                    }
                }
            }
            if (page == null) {
                if (generation != homeGeneration) return
                DiaryStore.add(
                    "首页第一页拉取超时 ${homeCallTimeoutMs / 1000} 秒，保留缓存内容" +
                        " 类别=$categoryId",
                )
                if (homeItems.isEmpty()) {
                    homeWarning = "首页加载超时，请重试"
                    homeHasMore = false
                }
                return
            }
            if (doOfficialRefresh) {
                DiaryStore.add(
                    "362 抖音官方推荐刷新：类别=$categoryId " +
                        "seen=${seen?.length() ?: 0}条 " +
                        "回${page.items.size}条 官方顺序不洗牌",
                )
            }
            val rawItems = page.items
            val hasMore = page.hasMore
            val warning = page.warning
            if (generation != homeGeneration) return
            val fresh = shortOnly(deduped(rawItems.map { cacheAndMap(it) }, filterDisliked = true))
            if (shortVideoMode && fresh.size != rawItems.size) {
                DiaryStore.add(
                    "短视频过滤非短视频条目：" +
                        "${rawItems.size - fresh.size}条，剩${fresh.size}条",
                )
            }
            // 362 官方刷新 seen 纯过滤可能把新批滤空：保留
            // 当前批不刷成空白，下次刷新 seen 已更新再换
            if (doOfficialRefresh && fresh.isEmpty() &&
                homeItems.isNotEmpty()
            ) {
                DiaryStore.add(
                    "362 抖音官方推荐刷新回空（seen 过滤），保留当前批",
                )
                return
            }
            // 439 空 items+warning 按失败处理：源冷却/
            // 验证时回空+warning，旧版当成功整页替换成
            // 空白并落盘空缓存（分类空白根因）。保留已
            // 上屏内容、不写落盘缓存、warning 解析冷却
            // 立闸（到期自动探活重试），无冷却文案也如实
            // 显 warning 可手动重试
            if (fresh.isEmpty() && warning.isBlank() &&
                generation == homeGeneration
            ) {
                // 10125 分类空修复：空返回不直接上屏空网格，
                // 带 refresh 串行重试一次绕模块缓存
                DiaryStore.add(
                    "首页第一页空返回，refresh 重试一次 类别=$categoryId",
                )
                val retryPage = withTimeoutOrNull(homeCallTimeoutMs) {
                    runInterruptible(Dispatchers.IO) {
                        engine.catalogPage(
                            1, categoryId,
                            JSONObject().put("refresh", true),
                        )
                    }
                }
                if (retryPage != null && retryPage.items.isNotEmpty() &&
                    generation == homeGeneration
                ) {
                    val retryFresh = shortOnly(
                        deduped(
                            retryPage.items.map { cacheAndMap(it) },
                            filterDisliked = true,
                        ),
                    )
                    if (retryFresh.isNotEmpty()) {
                        homeItems = retryFresh
                        itemsModuleId = moduleId
                        homePage = 1
                        homeHasMore = retryPage.hasMore
                        homeWarning = ""
                        rememberCategoryPage(
                            moduleId, categoryId, homeItems,
                            homeHasMore, homePage,
                        )
                        prefetchHomeCovers()
                        prefetchGridDetails(homeItems)
                        DiaryStore.add(
                            "首页第一页空返回重试成功 ${retryFresh.size}条",
                        )
                        return
                    }
                }
                if (homeItems.isNotEmpty()) {
                    DiaryStore.add("首页第一页重试仍空，保留已上屏内容不空网格")
                    return
                }
            }
            if (fresh.isEmpty() && warning.isNotBlank()) {
                DiaryStore.add(
                    "首页第一页空返回带warning按失败保留内容" +
                        " 类别=$categoryId warning=" +
                        warning.take(80),
                )
                if (noteSourceCooldown(
                        ModuleException(warning), moduleId,
                    )
                ) {
                    homeWarning = cooldownWarningText(
                        sourceCooldownRemainingMs(moduleId),
                    )
                } else {
                    homeWarning = warning
                }
                if (homeItems.isEmpty()) homeHasMore = false
                return
            }
            if (mergeTail && homeItems.isNotEmpty()) {
                val existingIds = homeItems.mapTo(HashSet()) { it.id }
                val newOnes = fresh
                    .filter { it.id !in existingIds }
                // 278 后台换池：当前条留在原下标（pager 页码
                // 不脱节、不打断播放），其余旧池+新条洗牌填回；
                // 362 抖音官方推荐不洗牌，新条按官方顺序接尾
                val curIdx = feedPageIndex.coerceIn(
                    0, homeItems.lastIndex,
                )
                val current = homeItems[curIdx]
                val rest = (homeItems.filterIndexed { i, _ ->
                    i != curIdx
                } + newOnes).let {
                    if (official) it else maybeShuffled(it, allowShuffle)
                }
                homeItems = rest.toMutableList().apply {
                    add(curIdx.coerceAtMost(size), current)
                }
                DiaryStore.add(
                    "冷启动后台池尾部合并：新条${newOnes.size}条" +
                        "洗牌追加，当前条不打断",
                )
            } else {
                // 网格切回多页缓存：后台刷新只换第一页，
                // 已加载的后续页保留接尾，不缩回一页重拉
                val keptExtra = if (keepItemsOnFailure &&
                    homeGridCaliber &&
                    homeItems.size > fresh.size
                ) {
                    val freshIds = fresh.mapTo(HashSet()) { it.id }
                    homeItems.filter { it.id !in freshIds }
                } else {
                    emptyList()
                }
                // 278 第一页 feed 恒洗牌随机，pager 回第一条；
                // 362 抖音官方推荐按官方顺序，首条就是官方首条
                homeItems = if (homeFeedCaliber && !official) {
                    homeOrdered(fresh, allowShuffle)
                } else {
                    fresh + keptExtra
                }
                if (homeFeedCaliber) {
                    feedSessionKey++
                    feedPageIndex = 0
                    feedPageItemId = homeItems.firstOrNull()?.id ?: ""
                    noteRecentHead(feedPageItemId) // 297 fresh首条也记近期
                }
            }
            itemsModuleId = moduleId
            // 362 recommendations 源内补拉多页时 cursor.offset
            // 已越过一页（源 PAGE_SIZE=20）：页码按 offset 推，
            // loadMore 不重复拉已补的页
            // 多页缓存保留时页码不回退到 1（homeItems
            // 已含后续页），hasMore 以缓存口径为准
            val keptMultiPage = keepItemsOnFailure &&
                homeGridCaliber &&
                homeItems.size > fresh.size
            if (!keptMultiPage) {
                homePage = if (page.cursorOffset > 0) {
                    maxOf(1, page.cursorOffset / 20)
                } else {
                    1
                }
                homeHasMore = hasMore
            }
            homeWarning = warning
            // 340 第一页入类别缓存供切回秒显；刷新成功
            // loadMore 退避清零
            rememberCategoryPage(
                moduleId, categoryId, homeItems, homeHasMore,
                homePage,
            )
            homeLoadMoreFailures = 0
            homeLoadMoreRetryAtMs = 0L
            prefetchHomeCovers()
            prefetchGridDetails(homeItems)
            scheduleFeedPoolSave()
            // 285 无缓存首开：目录现拉回来瞬间起竞速（冷
            // 分段未记完才算首开，手动刷新/切分类不暴增）
            if (!mergeTail && homeFeedCaliber &&
                !coldSegmentDiaryDone && coldStartAt > 0L &&
                System.currentTimeMillis() - coldStartAt < 20_000L
            ) {
                coldCachePublishedAt = System.currentTimeMillis()
                coldHeadId = homeItems.firstOrNull()?.id ?: ""
                coldHeadHasStream = false
                startColdHeadResolve()
            }
            // 332 残缺分类表不落盘:题材组缺失时存空表,
            // 下次冷启动走无缓存路重拉类别,残缺表不钉死
            // 首页(只剩真人/漫/AI/听书)。选中分类保留。
            val incompleteCats = categories.isNotEmpty() &&
                categories.any { it.group == "推荐" } &&
                categories.none {
                    it.group == "短剧类型" || it.group == "题材"
                }
            val snapshotCategories = if (incompleteCats) {
                DiaryStore.add("首页类别残缺(无题材组)，不落盘缓存")
                emptyList()
            } else {
                categories.map {
                    CatalogCategory(it.id, it.name, it.group)
                }
            }
            // 358 短视频条目不落短剧目录缓存，关模式不串
            if (!shortVideoMode) withContext(Dispatchers.IO) {
                CatalogCache.save(
                    appContext,
                    moduleId,
                    CatalogCache.Payload(
                        categories = snapshotCategories,
                        selectedCategory = categoryId,
                        items = rawItems,
                        hasMore = hasMore,
                    ),
                )
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (generation != homeGeneration) return
            if (e.message?.contains("模块调用已取消") == true) {
                // 523 取消不误报不清空:保留已上屏/缓存内容
                DiaryStore.add("首页第一页模块调用已取消，保留已上屏内容 类别=$categoryId")
                if (homeItems.isEmpty()) homeWarning = "加载被取消，请重试"
            } else if (noteSourceCooldown(e, moduleId)) {
                // 364 冷却：保留已上屏内容+倒计时，不清空
                homeWarning = cooldownWarningText(
                    sourceCooldownRemainingMs(moduleId),
                )
                if (!keepItemsOnFailure && homeItems.isEmpty()) {
                    homeHasMore = false
                }
            } else if (keepItemsOnFailure && homeItems.isNotEmpty()) {
                DiaryStore.add(
                    "首页第一页刷新失败，保留缓存内容：${e.message}"
                )
            } else {
                homeWarning = e.message ?: "加载失败"
                homeItems = emptyList()
                homeHasMore = false
            }
        } finally {
            if (homeFirstPageGen == generation) {
                homeFirstPageGen = -1
            }
            if (generation == homeGeneration) homeLoading = false
        }
    }

    fun loadMoreHome() {
        loadMoreGroupHome()
        return
        // 防重入认在途标志不认 homeLoading：homeLoading
        // 只无内容时 true，有内容后台刷新/续拉期间为
        // false，靠它防重入会重复打模块
        if (homeFirstPageGen == homeGeneration ||
            homeLoadMoreJob?.isActive == true ||
            !homeHasMore
        ) return
        // 364 冷却期加载更多静默停（自动触发不反复打源）
        if (sourceCooldownRemainingMs() > 0) return
        // 340 失败退避：退避窗内不重触发（自动触发的
        // LaunchedEffect/feed 近尾调用与手动按钮同口径，
        // 窗口最长 30s，手动重试至多等窗口结束），防
        // 失败后 loading 翻转反复自动重试打模块
        if (System.currentTimeMillis() < homeLoadMoreRetryAtMs) {
            return
        }
        // TV 节流：预取提前量大、多卡同时触发，1.5s 内只放一路
        if (tvDevice && System.currentTimeMillis() -
            homeLoadMoreLastAtMs < 1_500L
        ) {
            return
        }
        homeLoadMoreLastAtMs = System.currentTimeMillis()
        val generation = homeGeneration
        // 冷却记账认发起时的源，不认迟到失败时的当前源
        val loadModuleId = moduleStore.currentSourceId
        val categoryId = effectiveHomeCategoryId()
        // homeLoading 只无内容时 true：续拉有内容在屏，
        // 不盖骨架（防重入靠上方 job 闸）
        homeLoading = homeItems.isEmpty()
        homeLoadMoreJob = scope.launch {
            try {
                val engine = moduleStore.currentEngine()
                    ?: throw ModuleException("还没有可用源模块")
                val nextPage = homePage + 1
                // 362 抖音短视频续拉走 recommendations：
                // cursor.offset=已消费页数*20（源 PAGE_SIZE），
                // seen=当前全部 sourceId，源去重不足补拉；
                // 其余源/类别维持 catalogPage 分页
                val shortOfficial = officialOrder(
                    moduleStore.currentSourceId, categoryId,
                ) && categoryId == "shortVideo"
                val seenNow = if (shortOfficial) {
                    seenSourceIds()
                } else {
                    null
                }
                // TV 加载更多超时自动重试一次（退避 1.2s），
                // 冷却类错误不重试，仍失败才走下方退避提示
                var attempt = 0
                lateinit var page: DramaPage
                while (true) {
                    try {
                        // 续拉单次 9s 超时：超时按失败走下方
                        // TV 重试一次/退避，已上屏内容保留
                        page = withTimeoutOrNull(homeCallTimeoutMs) {
                            runInterruptible(Dispatchers.IO) {
                                if (shortOfficial) {
                                    engine.recommendations(
                                        "shortVideo",
                                        JSONObject()
                                            .put(
                                                "offset",
                                                homePage * 20,
                                            )
                                            .put(
                                                "seen",
                                                seenNow
                                                    ?: JSONArray(),
                                            ),
                                        seenNow ?: JSONArray(),
                                    )
                                } else {
                                    engine.catalogPage(
                                        nextPage, categoryId,
                                    )
                                }
                            }
                        } ?: throw ModuleException(
                            "加载更多超时，请重试",
                        )
                        break
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        val msg = e.message ?: ""
                        if (!tvDevice || attempt >= 1 ||
                            generation != homeGeneration ||
                            msg.contains("冷却") ||
                            msg.contains("频繁")
                        ) {
                            throw e
                        }
                        attempt++
                        DiaryStore.add(
                            "TV 加载更多失败自动重试一次：$msg",
                        )
                        delay(1_200L)
                    }
                }
                if (generation != homeGeneration) return@launch
                homePage = if (page.cursorOffset > 0) {
                    maxOf(nextPage, page.cursorOffset / 20)
                } else {
                    nextPage
                }
                val beforeCount = homeItems.size
                appendHomeItems(
                    shortOnly(page.items.map { cacheAndMap(it) }),
                )
                // 343 空页/全重复页新增0条就停，防连环续拉打模块
                homeHasMore = page.hasMore &&
                    homeItems.size > beforeCount
                // 340 成功清退避与旧失败提示（模块 warning
                // 原样保留）；网格自动触发据失败前缀停
                homeLoadMoreFailures = 0
                homeLoadMoreRetryAtMs = 0L
                homeWarning = page.warning
                // 多页入类别缓存：切走切回不串行重拉
                rememberCategoryPage(
                    moduleStore.currentSourceId, categoryId,
                    homeItems, homeHasMore, homePage,
                )
                // 预取新页封面（旧版预取首 4 张重复无用）
                prefetchHomeCovers(
                    shortOnly(page.items.map { cacheAndMap(it) }),
                )
                prefetchGridDetails(
                    shortOnly(page.items.map { cacheAndMap(it) }),
                )
                scheduleFeedPoolSave()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation == homeGeneration &&
                    noteSourceCooldown(e, loadModuleId)
                ) {
                    // 364 冷却：退避直接拉到冷却到期，
                    // warning 倒计时，不报「加载更多失败」
                    homeLoadMoreRetryAtMs = sourceCooldownUntilMs
                    homeWarning = cooldownWarningText(
                        sourceCooldownRemainingMs(),
                    )
                    DiaryStore.add("364 加载更多遇源冷却，停到到期")
                } else if (generation == homeGeneration) {
                    // 340 连续失败退避翻倍封顶 30s；失败
                    // 前缀供 HomeScreen 停网格自动触发、
                    // 只留手动「重试加载更多」按钮
                    homeLoadMoreFailures++
                    val backoffMs = minOf(
                        3_000L shl (homeLoadMoreFailures - 1)
                            .coerceAtMost(4),
                        // TV 底部小条手动重试别等太久，封顶 5s
                        if (tvDevice) 5_000L else 30_000L,
                    )
                    homeLoadMoreRetryAtMs =
                        System.currentTimeMillis() + backoffMs
                    homeWarning = "加载更多失败：" +
                        (e.message ?: "请稍后重试")
                    DiaryStore.add(
                        "加载更多失败第${homeLoadMoreFailures}次" +
                            "，退避${backoffMs / 1000}s：" +
                            "${e.message}",
                    )
                }
            } finally {
                if (generation == homeGeneration) homeLoading = false
            }
        }
    }

    /**
     * 分页追加：feed 模式新页洗牌后接尾（随机池口径，当前
     * 与已排顺序不动）；网格模式保持目录顺序。
     */
    private fun appendHomeItems(newItems: List<UiDrama>) {
        val existingIds = homeItems.mapTo(HashSet()) { it.id }
        val fresh = deduped(newItems, filterDisliked = true)
            .filter { it.id !in existingIds }
        // 362 抖音官方推荐续页按官方顺序接尾不洗牌
        homeItems = homeItems + if (homeFeedCaliber &&
            !officialOrder()
        ) {
            maybeShuffled(fresh)
        } else {
            fresh
        }
    }

    /**
     * 老缓存一次性迁移：309 起分类/推荐由源决定，宿主不合成
     * 「推荐」；旧缓存分类表里的合成项残留直接摘掉（按 id
     * 去重），选中回落模块首分类由调用方处理。
     * 329 类别内容同 iOS：模块给的类别按组排——推荐组
     * （推荐/发现）在前、短剧类型题材其次、其余（真人/漫/
     * AI/听书等）原序在后；老缓存旧顺序也一并纠正。
     * 组内保持模块原序，宿主不合成、不改名。
     */
    private fun stripLegacyMixedCategory(
        cats: List<UiCategory>,
    ): List<UiCategory> {
        fun rank(cat: UiCategory): Int = when {
            cat.group == "推荐" || cat.group == "feed" -> 0
            cat.group.isBlank() &&
                (cat.name == "推荐" || cat.name == "发现") -> 0
            cat.group == "短剧类型" || cat.group == "题材" ||
                cat.group == "short-drama-type" -> 1
            else -> 2
        }
        return cats.distinctBy { it.id }
            .filter { it.id != LEGACY_MIXED_CATEGORY_ID }
            .withIndex()
            .sortedWith(
                compareBy({ rank(it.value) }, { it.index }),
            )
            .map { it.value }
    }

    /** 条目按 id 去重，只留第一条（分页重叠时防网格 key
     *  身份错乱）；filterDisliked 时同时滤掉不感兴趣标记
     *  （只首页上屏路径传 true，搜索不滤）。 */
    private fun deduped(
        items: List<UiDrama>,
        filterDisliked: Boolean = false,
    ): List<UiDrama> {
        val seen = HashSet<String>(items.size)
        return items.filter {
            seen.add(it.id) &&
                (!filterDisliked || it.id !in dislikedIds)
        }
    }

    /** 封面预取：已加载条目的封面先入缓存，快滑到时直接命中。 */
    private fun prefetchHomeCovers(
        items: List<UiDrama> = homeItems,
    ) {
        // 262: 只预取首屏几张（旧版全量至多 24 张与首播抢
        // 带宽）；feed 当前+下一条另有定向预取，网格按需载。
        // 275 独占门内只取首条封面，其余等门开
        // TV 网格首屏 8 列×3 行：预取 24 张（解码并发
        // 已封顶 3 路，不抢首播），滚到即命中
        val count = when {
            coldGateArmed && !coldGateReleased -> 1
            // TV GRID 口径首屏 8 列×3 行，预取 24 张滚到
            // 即命中（解码并发已封顶，不抢首屏）；短视频
            // FEED 口径不走这支，维持独占门/4 张
            tvGridCaliber -> 12 // TV卡:24张预取抢带宽/解码,降12
            else -> 4
        }
        CoverLoader.prefetch(items.take(count).map { it.coverUrl })
    }

    /** 首页眼睛按钮：会话模糊模式在 关闭 ↔ 全部 之间切换（同 iOS）。 */
    fun toggleCoverBlur() {
        coverBlurMode = if (coverBlurMode == "off") "all" else "off"
    }

    /**
     * 封面是否模糊（对齐 iOS CoverBlurState.blurs）：显示眼睛按钮 &&
     * (探索面 || 模糊所有界面) && (模式=全部 || (模式=仅限制级 &&
     * 当前模块声明 adult))。explore=true 为首页/搜索/推荐流。
     */
    // 496 音量均衡：全局输出 LoudnessEnhancer（失败静默不崩）
    private var loudness: android.media.audiofx.LoudnessEnhancer? = null
    fun applyVolumeBalance(on: Boolean) {
        runCatching {
            if (on && loudness == null) {
                loudness = android.media.audiofx.LoudnessEnhancer(0).apply {
                    setTargetGain(300); enabled = true
                }
            } else if (!on) {
                loudness?.release(); loudness = null
            }
        }
    }

    fun blursCover(explore: Boolean): Boolean {
        if (settings.youthMode) return true // 496 青少年：封面全模糊
        if (!settings.blurCoversButton) return false
        if (!explore && !settings.blurAllCovers) return false
        return when (coverBlurMode) {
            "all" -> true
            "adult" -> currentModuleAdult
            else -> false
        }
    }

    /** 首页形态切换（当前源）：写当前源每模块值并立即
     *  生效；切网格放冷门+取消 feed 任务，强制网格源
     *  守门不许切推荐流且不落盘假偏好（iOS 禁用口径）。 */
    fun updateHomeMode(mode: HomeMode) {
        val id = moduleStore.currentSourceId
        if (mode == HomeMode.FEED &&
            manifestFor(id)?.forcedGrid == true
        ) {
            homeMode = HomeMode.GRID
            releaseColdGate("强制网格")
            cancelAllFeedJobs()
            publishModules()
            return
        }
        if (mode == HomeMode.GRID) {
            releaseColdGate("切网格")
            // 285 网格不预取 feed 流，竞速/暴增链全回收
            cancelAllFeedJobs()
        }
        homeMode = mode
        if (id.isNotEmpty()) {
            moduleHomeModes = moduleHomeModes +
                (id to if (mode == HomeMode.FEED) {
                    "feed"
                } else {
                    "grid"
                })
            settingsStore.moduleHomeModes = moduleHomeModes
        }
        publishModules()
    }

    /** 设置页「首页形态」绑当前源每模块值（iOS 口径，
     *  资源页分段已删只剩这一处）：当前源走 updateHomeMode
     *  全套（放冷门/取消 feed 任务/forcedGrid 守门）；
     *  非当前源只落该源记录、不翻当前首页形态。 */
    fun setModuleHomeMode(moduleId: String, mode: String) {
        val normalized = if (mode == "grid") "grid" else "feed"
        if (normalized == "feed" &&
            manifestFor(moduleId)?.forcedGrid == true
        ) {
            return
        }
        if (moduleId == moduleStore.currentSourceId) {
            updateHomeMode(
                if (normalized == "grid") {
                    HomeMode.GRID
                } else {
                    HomeMode.FEED
                },
            )
        } else if (moduleId.isNotEmpty()) {
            moduleHomeModes =
                moduleHomeModes + (moduleId to normalized)
            settingsStore.moduleHomeModes = moduleHomeModes
            publishModules()
        }
    }

    /** 每模块首页形态：forcedGrid 恒网格；显式值优先；
     *  无显式值 ncat 默认网格、其余推荐流。 */
    fun moduleHomeMode(moduleId: String): String =
        if (manifestFor(moduleId)?.forcedGrid == true) {
            "grid"
        } else {
            moduleHomeModes[moduleId]
                ?.takeIf { it == "feed" || it == "grid" }
                ?: if (moduleId == "ncat") "grid" else "feed"
        }

    /** 切源/冷启动收口后首页模式：按新当前源每模块值；
     *  强制网格放冷门+取消 feed 任务，短视频固定推荐流。 */
    private fun applyCurrentModuleHomeMode() {
        val id = moduleStore.currentSourceId
        when {
            manifestFor(id)?.forcedGrid == true -> {
                releaseColdGate("强制网格")
                cancelAllFeedJobs()
                homeMode = HomeMode.GRID
            }
            shortVideoMode -> homeMode = HomeMode.FEED
            moduleHomeMode(id) == "grid" -> {
                releaseColdGate("切网格")
                cancelAllFeedJobs()
                homeMode = HomeMode.GRID
            }
            else -> homeMode = HomeMode.FEED
        }
    }

    fun setShortVideoMode(moduleId: String, enabled: Boolean) {
        val next = shortVideoModes + (moduleId to enabled)
        shortVideoModes = next
        settingsStore.put(
            "shortVideoModes",
            JSONObject(next).toString(),
        )
        if (moduleId == moduleStore.currentSourceId) {
            // 358 开/关都清旧池：短视频与短剧永不串刷
            homeItems = emptyList()
            homeHasMore = false
            homePage = 0
            feedPageIndex = 0
            feedPageItemId = ""
            homeLoading = true
            if (enabled &&
                manifestFor(moduleId)?.forcedGrid != true
            ) {
                // 短视频固定推荐流只定内存口径，不写每模块
                // 偏好，关短视频后恢复该源原形态
                homeMode = HomeMode.FEED
            } else if (!enabled) {
                homeMode = if (moduleHomeMode(moduleId) ==
                    "grid"
                ) {
                    releaseColdGate("切网格")
                    cancelAllFeedJobs()
                    HomeMode.GRID
                } else {
                    HomeMode.FEED
                }
            }
            refreshHome()
        }
        publishModules()
    }

    fun shortVideoActionJson(
        drama: UiDrama, action: String, extraJson: String,
        onResult: (String) -> Unit,
    ) {
        val extra = runCatching { JSONObject(extraJson) }
            .getOrDefault(JSONObject())
        shortVideoAction(drama, action, extra) { result ->
            onResult(result?.toString() ?: "")
        }
    }

    /** 357 我的页关注/粉丝：源动作转发（列表/取消关注/myProfile）。 */
    fun moduleAccountActionJson(
        moduleId: String, action: String, extraJson: String,
        onResult: (String) -> Unit,
    ) {
        val engine = moduleStore.engineFor(moduleId)
            ?: moduleStore.currentEngine()
        if (engine == null) {
            onResult("")
            return
        }
        val extra = runCatching { JSONObject(extraJson) }
            .getOrDefault(JSONObject())
        scope.launch {
            suspend fun fetch(payload: JSONObject): JSONObject? =
                runCatching {
                    withContext(Dispatchers.IO) {
                        unwrapAccountEnvelope(
                            engine.accountEntry(action, payload),
                        ) as? JSONObject
                    }
                }.getOrElse {
                    // 360 myProfile 是进页静默探活，未登录/失败不弹提示
                    if (action != "myProfile") {
                        message = it.message ?: "操作失败"
                    }
                    null
                }
            // 363 同步 iOS133 关注/粉丝根因修复：myProfile
            // 传空 payload 时源见旧资料直接回快照不刷新，
            // 拿回的还是 0 占位（数字不显示）。带 force 让
            // 源刷新过期资料（源内 6 小时新鲜缓存仍生效，
            // 不频繁打 profile/self 防互踢）；force 后仍
            // 双 0/缺失再带 manual 真刷新一次，宿主侧
            // 10 分钟节流。直调 accountEntry 不走短视频
            // 动作名单门控，旧版模块没声明 myProfile 也
            // 能调到源（未知动作源回 ok=false 无害）。
            var result = if (action == "myProfile" &&
                !extra.has("force")
            ) {
                fetch(JSONObject(extra.toString()).put("force", true))
            } else {
                fetch(extra)
            }
            if (action == "myProfile") {
                fun countsOf(r: JSONObject?): Pair<Long, Long> {
                    if (r == null) return 0L to 0L
                    val nests = listOfNotNull(
                        r,
                        r.optJSONObject("profile"),
                        r.optJSONObject("raw"),
                        r.optJSONObject("user"),
                    )
                    fun pick(keys: List<String>): Long =
                        nests.maxOfOrNull { nest ->
                            keys.maxOfOrNull { key ->
                                if (nest.has(key) &&
                                    nest.opt(key) !== JSONObject.NULL
                                ) {
                                    nest.optLong(key, 0L)
                                        .coerceAtLeast(0L)
                                } else {
                                    0L
                                }
                            } ?: 0L
                        } ?: 0L
                    return pick(
                        listOf(
                            "followingCount", "following_count",
                            "followCount",
                        ),
                    ) to pick(
                        listOf(
                            "followerCount", "follower_count",
                            "fansCount", "fans_count",
                            "mplatform_followers_count",
                        ),
                    )
                }
                val (following, follower) = countsOf(result)
                if (following == 0L && follower == 0L) {
                    val now = System.currentTimeMillis()
                    val last = myProfileManualAt[moduleId] ?: 0L
                    if (now - last > 600_000L) {
                        myProfileManualAt[moduleId] = now
                        val manual = fetch(
                            JSONObject(extra.toString())
                                .put("force", true)
                                .put("manual", true),
                        )
                        // manual 仍双 0 时不覆盖 force 结果
                        // （昵称/头像别被空资料丢掉）
                        if (manual != null &&
                            (result == null ||
                                countsOf(manual).let {
                                    it.first > 0L || it.second > 0L
                                })
                        ) {
                            result = manual
                        }
                    }
                }
            }
            val finalResult = result
            val msg = finalResult?.optString("message") ?: ""
            if (action != "myProfile" && msg.isNotBlank() &&
                finalResult?.optBoolean("ok", true) == false
            ) {
                message = msg
            }
            // myProfile 顺手回填关注/粉丝数到我的页顶部。
            // 360 资料还没建（old=null）也建，不丢数量；
            // 字段认驼峰/下划线别名与 profile/user 嵌套。
            // 363 ok 才认数（含真 0）；ok=false/拿不到且
            // 双数无真值时保持 -1 显示「—」，不摆假 0
            if (action == "myProfile" && finalResult != null &&
                finalResult.optBoolean("ok", true)
            ) {
                val old = accountProfiles[moduleId]
                    ?: AccountProfile()
                val nests = listOfNotNull(
                    finalResult,
                    finalResult.optJSONObject("profile"),
                    finalResult.optJSONObject("raw"),
                    finalResult.optJSONObject("user"),
                )
                // 363 计数取各嵌套/别名最大值：一边真值
                // 一边 0 占位时不许先到先得拿 0（iOS133）
                fun countOf(keys: List<String>): Long? {
                    var best: Long? = null
                    for (nest in nests) {
                        for (key in keys) {
                            if (nest.has(key) &&
                                nest.opt(key) !== JSONObject.NULL
                            ) {
                                val v = nest.optLong(key, -1)
                                val currentBest = best
                                if (v >= 0 &&
                                    (currentBest == null ||
                                        v > currentBest)
                                ) {
                                    best = v
                                }
                            }
                        }
                    }
                    return best
                }
                fun textOf(keys: List<String>): String =
                    nests.firstNotNullOfOrNull { nest ->
                        keys.firstNotNullOfOrNull { key ->
                            nest.optString(key)
                                .takeIf { it.isNotBlank() }
                        }
                    } ?: ""
                accountProfiles[moduleId] = old.copy(
                    loggedIn = old.loggedIn ||
                        finalResult.optBoolean("loggedIn", false),
                    followingCount = maxOf(
                        countOf(
                            listOf(
                                "followingCount", "following_count",
                                "followCount",
                            ),
                        ) ?: -1L,
                        old.followingCount,
                    ),
                    followerCount = countOf(
                        listOf(
                            "followerCount", "follower_count",
                            "fansCount", "fans_count",
                            "mplatform_followers_count",
                        ),
                    )?.let { maxOf(it, old.followerCount) }
                        ?: old.followerCount,
                    name = textOf(listOf("nickname", "name"))
                        .ifEmpty { old.name },
                    avatarUrl = textOf(
                        listOf("avatar", "avatarUrl"),
                    ).ifEmpty { old.avatarUrl },
                )
                publishModules()
                DiaryStore.add(
                    "关注/粉丝已取：模块 $moduleId " +
                        "关注${accountProfiles[moduleId]?.followingCount} " +
                        "粉丝${accountProfiles[moduleId]?.followerCount}",
                )
            } else if (action == "myProfile") {
                DiaryStore.add("关注/粉丝未取到：模块 $moduleId")
            }
            onResult(finalResult?.toString() ?: "")
        }
    }

    /** 355 短视频源动作：实际功能源提供，宿主只转发呈现。 */
    fun shortVideoAction(
        drama: UiDrama,
        action: String,
        extra: JSONObject = JSONObject(),
        onResult: (JSONObject?) -> Unit = {},
    ) {
        val engine = engineFor(drama) ?: run { onResult(null); return }
        // 362 评论类动作失败由评论页内提示（needVerify/
        // needLogin/retryAfterMs），不走全局 toast 双报；
        // 预取静默，绝不打扰滑动
        val commentAction = action == "shortComments" ||
            action == "shortCommentPost" ||
            action == "prefetchShortComments"
        scope.launch {
            val result = runCatching {
                withContext(Dispatchers.IO) {
                    val sourceId = sourceIdOf(drama)
                    val payload = JSONObject(extra.toString())
                        .put("sourceId", sourceId)
                        // 362 awemeId 可能为空（作者页作品网格
                        // 没填）：sourceId=aweme:<id> 兜底拆
                        .put(
                            "awemeId",
                            drama.awemeId.ifEmpty {
                                if (sourceId.startsWith("aweme:")) {
                                    sourceId.removePrefix("aweme:")
                                } else {
                                    ""
                                }
                            },
                        )
                        .put("authorId", drama.authorId)
                        .put("title", drama.title)
                    // 362 不抛解包：源失败是
                    // {ok:true,data:{ok:false,needVerify/…}}，
                    // 抛错解包会把 need* 全丢、评论页只剩
                    // 「加载失败」；内层失败原样透给调用方
                    unwrapAccountEnvelopeLenient(
                        engine.accountEntry(action, payload),
                    ) as? JSONObject
                }
            }.getOrElse {
                if (!commentAction) {
                    message = it.message ?: "操作失败"
                }
                null
            }
            if (action == "shortShare") {
                val url = result?.optString("shareUrl")
                    ?.ifEmpty { result.optString("url") } ?: ""
                if (url.isNotBlank()) message = url
            }
            // 364 评论 needVerify 立评论冷却，只停预取
            // （手动打开评论不拦，同 iOS verifyUntil）
            if (result?.optBoolean("needVerify") == true) {
                val retryMs = result.optLong("retryAfterMs")
                commentCooldownUntilMs = System.currentTimeMillis() +
                    if (retryMs > 0) {
                        retryMs.coerceIn(5_000L, 300_000L)
                    } else {
                        300_000L
                    }
            }
            val msg = result?.optString("message") ?: ""
            if (!commentAction && msg.isNotBlank() &&
                result?.optBoolean("ok", true) == false
            ) {
                message = msg
            }
            // 362 评论总数回填右侧评论数（条目 commentCount
            // 会假 0）：total 官方没给时=本页条数，只认
            // 比现值大的（下限口径，不把真总数改小）
            if (result != null &&
                (action == "shortComments" ||
                    action == "prefetchShortComments")
            ) {
                backfillCommentCount(
                    drama.id, result.optLong("total"),
                )
            }
            onResult(result)
        }
    }

    private fun backfillCommentCount(dramaId: String, total: Long) {
        if (total <= 0) return
        val index = homeItems.indexOfFirst { it.id == dramaId }
        if (index < 0) return
        val current = homeItems[index]
        if (total <= current.commentCount) return
        homeItems = homeItems.toMutableList().apply {
            this[index] = current.copy(commentCount = total)
        }
    }

    // 362 评论预取节流：同条目只预取一次、并发封顶 1 路、
    // 落定 700ms 后才发（不与当前条取流/滑动抢池），
    // 忙时只记最新一条待预取，滑走的自动作废
    private val prefetchedCommentIds = HashSet<String>()
    private var commentPrefetchInFlight = false
    private var commentPrefetchPending: UiDrama? = null

    private fun prefetchShortCommentsFor(drama: UiDrama) {
        if (!shortVideoMode) return
        // 364 评论/源冷却期不预取评论
        if (System.currentTimeMillis() < commentCooldownUntilMs ||
            sourceCooldownRemainingMs() > 0
        ) return
        val source = drama.source.ifEmpty { moduleStore.currentSourceId }
        if (manifestFor(source)?.capabilities
                ?.contains("comments") != true
        ) {
            return
        }
        if (drama.id in prefetchedCommentIds) return
        if (commentPrefetchInFlight) {
            commentPrefetchPending = drama
            return
        }
        commentPrefetchInFlight = true
        scope.launch {
            delay(700L)
            // 700ms 内已滑走：不预取、不标记，滑回再试
            if (feedCurrentId != drama.id || !shortVideoMode) {
                commentPrefetchInFlight = false
                drainCommentPrefetchPending()
                return@launch
            }
            if (prefetchedCommentIds.size > 300) {
                prefetchedCommentIds.clear()
            }
            prefetchedCommentIds.add(drama.id)
            // 入参只给 count（awemeId 由 shortVideoAction 拼，
            // 不带 replyId/refresh，预取首屏入源缓存）
            shortVideoAction(
                drama, "prefetchShortComments",
                JSONObject().put("count", 20),
            ) {
                commentPrefetchInFlight = false
                drainCommentPrefetchPending()
            }
        }
    }

    private fun drainCommentPrefetchPending() {
        val pending = commentPrefetchPending ?: return
        commentPrefetchPending = null
        if (pending.id == feedCurrentId) {
            prefetchShortCommentsFor(pending)
        }
    }


    // MARK: - 搜索（对齐 iOS SearchView：分页/最近搜索/页内错误重试）

    fun search(query: String) {
        val q = query.trim()
        if (q.isEmpty()) return
        searchQuery = q
        searchHistory = (listOf(q) + searchHistory.filter { it != q }).take(20)
        settingsStore.put("searchHistory", JSONArray(searchHistory).toString())
        val generation = ++searchGeneration
        // 305 正式搜索先掐建议与旧搜索，不排队等过期请求
        suggestionsJob?.cancel()
        clearSearchSuggestions()
        searchJob?.cancel()
        searchLoading = true
        searchError = ""
        // 307 结果先上屏：缓存命中秒显（后台刷新替换），
        // 无缓存先显首页已加载的本地命中，网络回来再换全量
        val cacheKey = "group:" +
            settings.activeSourceGroup + "\n" + q.lowercase()
        val cached = searchCache[cacheKey]
        if (cached != null &&
            System.currentTimeMillis() - cached.atMs < 300_000L
        ) {
            searchResults = cached.items
            searchPage = 1
            searchHasMore = cached.hasMore
        } else {
            val local = homeItems.filter {
                it.title.contains(q, ignoreCase = true)
            }.take(24)
            searchResults = deduped(local)
            searchHasMore = false
        }
        searchJob = scope.launch {
            try {
                // 527 搜索按分组：组内全成员并行搜、同剧合并
                val (merged, more) = searchGroupPage(1, q) { part ->
                    if (generation == searchGeneration &&
                        part.isNotEmpty()
                    ) {
                        searchResults = part
                    }
                }
                if (generation != searchGeneration) return@launch
                searchResults = merged
                searchPage = 1
                searchHasMore = more
                searchError = ""
                val page = DramaPage(
                    items = emptyList(), hasMore = more,
                )
                searchCache[cacheKey] = SearchCacheEntry(
                    System.currentTimeMillis(),
                    searchResults, page.hasMore,
                )
                while (searchCache.size > 20) {
                    searchCache.remove(searchCache.keys.first())
                }
                CoverLoader.prefetch(searchResults.take(12).map { it.coverUrl }) // 305 预取封顶12
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation == searchGeneration) {
                    // 307 已先上屏的缓存/本地命中不因刷新
                    // 失败被清掉，只在上方报错误可重试
                    if (searchResults.isEmpty()) {
                        searchHasMore = false
                    }
                    searchError = e.message ?: "搜索失败"
                }
            } finally {
                if (generation == searchGeneration) searchLoading = false
            }
        }
    }

    /** 搜索分页加载更多（对齐 iOS loadMore）：失败保留已有结果，页内报错可重试。 */
    fun loadMoreSearch() {
        if (!searchHasMore || searchLoadingMore || searchLoading) return
        val generation = searchGeneration
        val q = searchQuery
        if (q.isEmpty()) return
        searchLoadingMore = true
        scope.launch {
            try {
                val nextPage = searchPage + 1
                val (merged, more) = searchGroupPage(nextPage, q)
                if (generation != searchGeneration) return@launch
                searchResults = mergeGroupItems(
                    searchResults + merged,
                )
                searchPage = nextPage
                searchHasMore = more
                searchError = ""
                CoverLoader.prefetch(
                    merged.take(12).map { it.coverUrl },
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation == searchGeneration) {
                    searchError = e.message ?: "加载更多失败"
                }
            } finally {
                if (generation == searchGeneration) {
                    searchLoadingMore = false
                }
            }
        }
    }

    /** 页内重试：已有结果时重试加载更多，否则重搜第一页。 */
    fun retrySearch() {
        if (searchResults.isNotEmpty() && searchHasMore) {
            loadMoreSearch()
        } else if (searchQuery.isNotEmpty()) {
            search(searchQuery)
        }
    }

    /** 清除最近搜索（对齐 iOS「清除」按钮，落盘空数组）。 */
    fun clearSearchHistory() {
        searchHistory = emptyList()
        settingsStore.put("searchHistory", JSONArray().toString())
    }

    /** 打开搜索时复位到最近搜索态（对齐 iOS 每次推入搜索页的初始态）。 */
    fun resetSearch() {
        searchGeneration++
        clearSearchSuggestions()
        searchQuery = ""
        searchResults = emptyList()
        searchHasMore = false
        searchError = ""
        searchLoading = false
        searchLoadingMore = false
        searchPage = 0
    }

    private fun readSearchHistory(): List<String> {
        val text = settingsStore.getString("searchHistory", "")
        if (text.isEmpty()) return emptyList()
        return runCatching {
            val array = JSONArray(text)
            (0 until array.length()).mapNotNull { array.optString(it).ifEmpty { null } }
        }.getOrDefault(emptyList())
    }

    // MARK: - 搜索建议（2.6，模块 suggestions 能力消费）

    /**
     * 输入变化时调用：250ms 防抖后问当前模块要建议词（同 Flutter
     * search_page 的 generation 口径，旧请求结果不许覆盖新输入）。
     * 模块未声明 suggestions 能力直接清空、不发请求。
     */
    fun requestSearchSuggestions(query: String) {
        val q = query.trim()
        // 305 同词去重 + 取消上一个建议任务（原只防抖不取消，
        // 打字停顿几次过期建议占满 4 实例堵住正式搜索）
        if (q == lastSuggestionsQuery && q.isNotEmpty()) return
        lastSuggestionsQuery = q
        val generation = ++suggestionsGeneration
        suggestionsJob?.cancel()
        if (q.isEmpty() || !currentModuleSupportsSuggestions) {
            searchSuggestions = emptyList()
            return
        }
        suggestionsJob = scope.launch {
            delay(180) // 307 联想防抖缩短，结果更快出现
            if (generation != suggestionsGeneration) return@launch
            val items = runInterruptible(Dispatchers.IO) {
                runCatching {
                    moduleStore.currentEngine()?.suggestions(q).orEmpty()
                }.getOrDefault(emptyList())
            }
            if (generation == suggestionsGeneration) {
                searchSuggestions = items
            }
        }
    }

    fun clearSearchSuggestions() {
        suggestionsGeneration++
        suggestionsJob?.cancel()
        lastSuggestionsQuery = ""
        searchSuggestions = emptyList()
    }

    // MARK: - 榜单（1.14，模块 rankings 能力消费）

    /**
     * 刷新当前模块的榜单板声明（只读清单、不发 JS 调用，启动/切源
     * 时安全）；选中板默认第一块，内容在榜单页点选板时加载，
     * 避免冷启动白跑一次 rankingPage。
     */
    fun refreshRankingBoards() {
        val engine = moduleStore.currentEngine()
        rankingBoards = engine?.rankingBoards().orEmpty().distinctBy { it.id }
        if (rankingBoards.isEmpty()) {
            selectedRankingBoardId = ""
            rankingItems = emptyList()
            rankingHasMore = false
            return
        }
        if (rankingBoards.none { it.id == selectedRankingBoardId }) {
            selectedRankingBoardId = rankingBoards.first().id
            rankingItems = emptyList()
            rankingHasMore = false
            rankingPage = 0
        }
    }

    fun selectRankingBoard(boardId: String) {
        if (rankingBoards.none { it.id == boardId }) return
        selectedRankingBoardId = boardId
        loadRankingPage(boardId, page = 1, append = false)
    }

    fun loadMoreRankings() {
        val boardId = selectedRankingBoardId
        if (boardId.isEmpty() || !rankingHasMore ||
            rankingLoading || rankingLoadingMore
        ) {
            return
        }
        loadRankingPage(boardId, page = rankingPage + 1, append = true)
    }

    private fun loadRankingPage(boardId: String, page: Int, append: Boolean) {
        val generation = ++rankingGeneration
        if (append) rankingLoadingMore = true else rankingLoading = true
        rankingError = ""
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    val engine = moduleStore.currentEngine()
                        ?: throw ModuleException("还没有可用的站源模块")
                    engine.rankingPage(boardId, page)
                }
                if (generation != rankingGeneration ||
                    boardId != selectedRankingBoardId
                ) {
                    return@launch
                }
                val mapped = result.items.map { item ->
                    UiRankingItem(
                        rank = item.rank,
                        drama = cacheAndMap(item.drama),
                        metric = item.metric,
                    )
                }
                val dedupedMapped = mapped.distinctBy { it.drama.id }
                rankingItems = if (append) {
                    val seen = rankingItems.map { it.drama.id }.toSet()
                    rankingItems + dedupedMapped.filter { it.drama.id !in seen }
                } else {
                    dedupedMapped
                }
                rankingPage = result.page
                rankingHasMore = result.hasMore
                CoverLoader.prefetch(mapped.map { it.drama.coverUrl })
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation == rankingGeneration) {
                    rankingError = e.message ?: "榜单加载失败"
                    if (!append) rankingItems = emptyList()
                }
            } finally {
                if (generation == rankingGeneration) {
                    rankingLoading = false
                    rankingLoadingMore = false
                }
            }
        }
    }

    // MARK: - 详情 / 章节

    /** 首页预取详情/选集：进详情直接展示，不等网络。
     *  260 走 detail in-flight 合并表，与 resolve 顺带 detail
     *  同剧只打一次，不再重复抢实例池。 */
    fun prefetchDetail(drama: UiDrama): Job? {
        // 489 冷却期停详情预取
        if (sourceCooldownRemainingMs(
                drama.source.ifEmpty { moduleStore.currentSourceId }) > 0) return null
        if (chaptersRaw[drama.id]?.isNotEmpty() == true) return null
        if (detailInFlight.size >= 3) return null
        // 340 记预取剧 id，切类别时合并表里这路可摘表取消
        gridDetailPrefetchIds.add(drama.id)
        return scope.launch {
            runCatching { fetchDetailShared(drama) }
            // 预取失败静默，进详情时正常加载
        }
    }

    /** 333 网格首屏详情预取：前 9 条错峰预拉选集，
     *  点进详情直接展示不等网络。只网格模式，feed
     *  模式带宽留给首帧；in-flight 合并防重复打。
     *  TV 例外：lvguo 等 FEED 源在 TV 上也是网格呈现，
     *  跳过预取等于点开才现拉详情+取流串行等，首播
     *  卡住；TV 照跑（4 路错峰，见下）。手机不变。 */
    private fun prefetchGridDetails(items: List<UiDrama>) {
        if (!homeGridCaliber) return
        // 364 源冷却期停网格详情预取（自动请求）
        if (sourceCooldownRemainingMs() > 0) return
        // 340 句柄表先摘已完成，防长会话无限涨
        gridDetailPrefetchJobs.removeAll { it.isCompleted }
        // TV 每页 9 路详情预取占模块池，分页请求排队等
        // 池位显慢：TV 降到 4 路、错峰拉长，分页优先
        items.take(if (tvDevice) 1 else 3) // 485学官方:网格详情预取降到3路 // TV双池:预取只1路,留池给用户详情/取流
            .forEachIndexed { index, drama ->
            if (chaptersRaw[drama.id]?.isNotEmpty() == true) {
                return@forEachIndexed
            }
            // 340 错峰 wrapper 与内层预取 job 都存句柄，
            // 切类别整批取消（见 cancelGridDetailPrefetch）
            gridDetailPrefetchJobs += scope.launch {
                delay(index * if (tvDevice) 1200L else 900L) // 485错峰900ms
                prefetchDetail(drama)?.let {
                    gridDetailPrefetchJobs += it
                }
            }
        }
    }

    /** detail 合并入口：同剧并发调用共用一个 in-flight 请求，
     *  完成即摘表（后续 openDrama 仍可静默刷新，不吃旧缓存）。 */
    private suspend fun fetchDetailShared(
        drama: UiDrama,
        forceFresh: Boolean = false,
    ): Pair<DramaItem, List<ChapterItem>> {
        // 266 force/重试不 join 挂住的旧 detail：摘表另起
        // 一路（旧路迟到结果仍写 chaptersRaw，不浪费），
        // invokeOnCompletion 按身份摘表不会误删新路
        if (forceFresh) detailInFlight.remove(drama.id)
        val deferred = detailInFlight.computeIfAbsent(drama.id) {
            scope.async { runInterruptible(Dispatchers.IO) { fetchDetail(drama) } }.also { d -> // 取消真中断future.get腾池
                d.invokeOnCompletion {
                    detailInFlight.remove(drama.id, d)
                }
            }
        }
        return deferred.await()
    }

    fun openDrama(drama: UiDrama) {
        // 439 进详情清旧 message：上一剧/上一操作提示
        // 不残留盖在新详情上误导
        message = null
        // TV 双实例池：进详情先停网格详情预取让池，
        // 预取占满 2 实例时详情排队 15s 超时选集为 0
        if (tvDevice) {
            cancelGridDetailPrefetch()
            // 10114 TV 双池：进详情同时停首页加载更多，
            // 分页请求占池会让详情排队等满引擎预算
            // （日记#715 详情 27.9/12.4/11.5s）；已加载
            // 内容保留，回首页可继续续拉。
            homeLoadMoreJob?.cancel()
        }
        detailRequestId = drama.id
        detailDrama = drama
        // 521 演职先认本剧原始缓存（预取详情已带演员
        // 时秒显），无缓存清上一剧防串
        detailActors = dramaRaw[drama.id]?.let {
            actorsOf(it)
        } ?: emptyList()
        detailChapters = chaptersRaw[drama.id]?.map { it.toUi() } ?: emptyList()
        // 已预取到选集：立即展示，后台静默刷新，不转圈
        detailLoading = detailChapters.isEmpty()
        // 333 选集 5 分钟内新鲜：免重拉，详情秒开且
        // 不与续播预热抢实例池
        val fetchedAt = detailFetchedAt[drama.id] ?: 0L
        // 411 选集明显少于已知总集数不吃新鲜缓存，
        // 强制重拉（源补齐后立即恢复齐全选集）
        val episodesShort = drama.totalEpisodes > 0 &&
            detailChapters.isNotEmpty() &&
            detailChapters.size < drama.totalEpisodes
        if (detailChapters.isNotEmpty() && !episodesShort &&
            System.currentTimeMillis() - fetchedAt < 300_000L
        ) {
            detailLoading = false
            // 521 吃新鲜缓存不重拉详情，演职补源/补图
            // 仍后台跑（手机专用，TV 不查不占池）
            if (!tvDevice) {
                dramaRaw[drama.id]?.let {
                    enrichDetailActors(drama, it)
                }
            }
            return
        }
        val startedAt = System.currentTimeMillis()
        val hadCache = detailChapters.isNotEmpty()
        scope.launch {
            try {
                // TV/手机共用：模块瞬时超时/加载失败自动重试
                // 一次（退避 800ms，forceFresh 摘表另起一路，
                // 不 join 已挂住的旧请求），仍失败才报错；
                // 有缓存先显缓存，后台刷新失败静默不弹错
                var lastError: Exception? = null
                var detail: Pair<DramaItem, List<ChapterItem>>? = null
                val maxAttempt = if (tvDevice) 2 else 1
                for (attempt in 0..maxAttempt) {
                    try {
                        detail = fetchDetailShared(
                            drama, forceFresh = attempt > 0,
                        )
                        // 439 空集+total>0 重试：源选集空
                        // 返回（triple 残留）不是真0集，
                        // 已知总集数>0 时 forceFresh 重拉
                        // 一次，不把选集0钉死在详情页
                        val totalKnown = maxOf(
                            drama.totalEpisodes,
                            detail?.first?.totalEpisodes ?: 0,
                        )
                        if (detail?.second.isNullOrEmpty() &&
                            totalKnown > 0 &&
                            attempt < maxAttempt
                        ) {
                            DiaryStore.add(
                                "详情选集空返回但总集数=" +
                                    totalKnown +
                                    "，重试一次 集数=0",
                            )
                            detail = null
                            delay(800L * (attempt + 1))
                            continue
                        }
                        break
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        lastError = e
                        if (attempt < if (tvDevice) 2 else 1) {
                            delay(800L * (attempt + 1))
                        }
                    }
                }
                val loaded = detail ?: throw lastError
                    ?: ModuleException("详情加载失败")
                DiaryStore.add(
                    "详情加载：${System.currentTimeMillis() - startedAt}ms" +
                        " 集数=${loaded.second.size}",
                )
                if (detailRequestId != drama.id) return@launch
                detailDrama = cacheAndMap(loaded.first)
                // 521 演职透传上屏+后台补源补图（手机
                // 专用；失败静默不挡详情/选集）
                if (!tvDevice) {
                    detailActors = actorsOf(loaded.first)
                    enrichDetailActors(drama, loaded.first)
                }
                // 439 空集不覆盖已有好选集（fetchDetail
                // 已保缓存，这里再守一层上屏）
                if (loaded.second.isNotEmpty() ||
                    detailChapters.isEmpty()
                ) {
                    detailChapters =
                        loaded.second.map { it.toUi() }
                }
                message = null
                // 10125 详情预取当前集取流：停详情点播放不等现取，
                // 低优先串行不抢详情/播放（已缓存跳过）
                if (tvDevice && loaded.second.isNotEmpty()) {
                    val hist = historyStore.entryFor(drama.id)
                    val target = (hist?.episodeIndex ?: 0)
                        .coerceIn(0, loaded.second.lastIndex)
                    if (freshVariantCache(drama.id, target) == null) {
                        scope.launch {
                            delay(600L)
                            if (detailRequestId == drama.id) {
                                runCatching {
                                    resolveVariants(
                                        detailDrama ?: drama, target,
                                        force = false, probe = false,
                                        priority = 2,
                                    )
                                }
                            }
                        }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 有缓存选集可看时刷新失败不打扰用户，
                // 无缓存才进错误卡（重试钮保留）
                if (detailRequestId == drama.id && !hadCache) {
                    message = e.message ?: "详情加载失败"
                }
            } finally {
                if (detailRequestId == drama.id) detailLoading = false
            }
        }
    }

    /**
     * 跨条目合季查找（3.6）：引擎在此私有层，状态机在
     * DetailSeasons。单飞 + 失败/空结果负缓存 10 分钟：
     * 模块超时后反复进详情不再反复打模块占池；查找本身
     * 不重试、总预算/低优先见 DetailSeasons，不堵播放。
     */
    suspend fun lookupSeasons(drama: UiDrama): List<UiSeasonEntry> {
        seasonsCache[drama.id]?.let { return it }
        seasonsEmptyAt[drama.id]?.let {
            if (System.currentTimeMillis() - it < 600_000L) {
                return emptyList()
            }
        }
        val deferred: Deferred<List<UiSeasonEntry>>
        synchronized(seasonsInFlightLock) {
            val running = seasonsInFlight?.takeIf { it.isActive }
            if (running != null) {
                // 同剧合并等同一路；异剧让路且不负缓存
                if (seasonsInFlightKey == drama.id) {
                    deferred = running
                } else {
                    return emptyList()
                }
            } else {
                // scope 独立于详情页组合：离开详情页取消
                // await 不取消查找本身（阻塞模块调用也
                // 中断不了），跑完照常写正/负缓存，下次
                // 进详情直接命中，不再重打
                val created = scope.async<List<UiSeasonEntry>> {
                    // null = 引擎不可用，不负缓存（装好/
                    // 启用模块后下次进详情立即可查）
                    val found: List<UiSeasonEntry>? = try {
                        withContext(Dispatchers.IO) {
                            val engine = engineFor(drama)
                                ?: return@withContext null
                            val active = drama.copy(
                                sourceId = sourceIdOf(drama),
                            ).toDramaItem()
                            DetailSeasons.lookup(engine, active)
                                .map { it.toUi() }
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        DiaryStore.add(
                            "选季查找异常（不重试）：" +
                                (e.message ?: "未知错误")
                        )
                        emptyList()
                    }
                    when {
                        found == null -> emptyList()
                        found.isNotEmpty() -> {
                            seasonsCache[drama.id] = found
                            found
                        }
                        else -> {
                            // 失败/空结果负缓存 10 分钟：
                            // seasons 恒空或模块超时的源
                            // 每次进详情重跑标题搜索抢 TV
                            // 双实例池、与首播取流排队；
                            // 10 分钟后仍可重试
                            seasonsEmptyAt[drama.id] =
                                System.currentTimeMillis()
                            found
                        }
                    }
                }
                seasonsInFlightKey = drama.id
                seasonsInFlight = created
                created.invokeOnCompletion {
                    synchronized(seasonsInFlightLock) {
                        if (seasonsInFlight === created) {
                            seasonsInFlight = null
                            seasonsInFlightKey = null
                        }
                    }
                }
                deferred = created
            }
        }
        return deferred.await()
    }

    /** 后台线程调用：detail 并缓存原始 drama/chapters。 */
    private fun fetchDetail(drama: UiDrama): Pair<DramaItem, List<ChapterItem>> {
        val engine = engineFor(drama)
            ?: throw ModuleException("该剧所属模块不可用（未安装或已停用）")
        val detail = engine.detail(sourceIdOf(drama))
        // 521 演职合并：详情给名单认详情（照片缺位
        // 用旧缓存同名照片填），详情没给认旧缓存，
        // 不被空返回清掉已补好的演职
        val oldRaw = dramaRaw[drama.id]
        val mergedActors: List<String>
        val mergedActorPhotos: List<String>
        if (detail.drama.actors.isNotEmpty()) {
            mergedActors = detail.drama.actors
            val oldPhotos = oldRaw?.let {
                it.actors.zip(
                    it.actorPhotoURLs +
                        List(
                            maxOf(
                                0,
                                it.actors.size -
                                    it.actorPhotoURLs.size,
                            ),
                        ) { "" },
                ).toMap()
            } ?: emptyMap()
            mergedActorPhotos = mergedActors.mapIndexed {
                    index, name ->
                detail.drama.actorPhotoURLs
                    .getOrElse(index) { "" }
                    .ifEmpty { oldPhotos[name] ?: "" }
            }
        } else {
            mergedActors = oldRaw?.actors ?: emptyList()
            mergedActorPhotos = mergedActors.mapIndexed {
                    index, _ ->
                oldRaw?.actorPhotoURLs
                    ?.getOrElse(index) { "" } ?: ""
            }
        }
        val merged = detail.drama.copy(
            id = detail.drama.id.ifEmpty { drama.id },
            source = detail.drama.source.ifEmpty { drama.source },
            sourceId = detail.drama.sourceId.ifEmpty { sourceIdOf(drama) },
            title = detail.drama.title.ifEmpty { drama.title },
            desc = detail.drama.desc.ifEmpty { drama.desc },
            coverURL = detail.drama.coverURL.ifEmpty { drama.coverUrl },
            backdropURL = detail.drama.backdropURL.ifEmpty { drama.backdropUrl },
            score = detail.drama.score.ifEmpty { drama.score },
            year = detail.drama.year.ifEmpty { drama.year },
            tags = detail.drama.tags.ifEmpty { drama.tags },
            finished = detail.drama.finished || drama.finished,
            remark = detail.drama.remark.ifEmpty { drama.remark },
            totalEpisodes = when {
                detail.drama.totalEpisodes > 0 ->
                    detail.drama.totalEpisodes
                detail.chapters.isNotEmpty() ->
                    detail.chapters.size
                // 439 空集保留已知总集数供重试判定，
                // 不被空返回清成0
                else -> drama.totalEpisodes
            },
            actors = mergedActors,
            actorPhotoURLs = mergedActorPhotos,
        )
        dramaRaw[drama.id] = merged
        if (merged.id != drama.id) dramaRaw[merged.id] = merged
        // 439 空集不覆盖好缓存：源空返回时保留旧选集
        // 并回旧表上屏，detailFetchedAt 不刷新（下次
        // 进详情仍可重拉，不吃5分钟新鲜缓存钉死0集）
        val oldChapters = chaptersRaw[drama.id]
        val effectiveChapters = if (
            detail.chapters.isEmpty() &&
            !oldChapters.isNullOrEmpty()
        ) {
            DiaryStore.add(
                "详情选集空返回保留好缓存 集数=" +
                    oldChapters.size,
            )
            oldChapters
        } else {
            chaptersRaw[drama.id] = detail.chapters
            detailFetchedAt[drama.id] =
                System.currentTimeMillis()
            detail.chapters
        }
        // 311 抖音剧详情一到就后台预找免费同剧映射：
        // 有锁集才找，找好缓存，滑/切到锁集零等待顶播
        if (isDouyinDrama(drama) &&
            detail.chapters.any { chapterLocked(it.raw) }
        ) {
            prefindDouyinFree(drama.copy(title = merged.title))
        }
        return merged to effectiveChapters
    }

    /** 521 DramaItem 平行表 -> 详情演职行。 */
    private fun actorsOf(item: DramaItem): List<DetailActor> =
        item.actors.mapIndexed { index, name ->
            DetailActor(
                name = name,
                photoUrl = item.actorPhotoURLs
                    .getOrElse(index) { "" },
            )
        }.filter { it.name.isNotBlank() }

    /**
     * 521 演职补全（手机详情专用，TV 不调用）：
     * 本源详情名单/照片不全时，串行只查勾选共用源
     * （当前源须在勾选集，口径同共用历史；非 18+、
     * 已装启用）同名剧详情合并演员与照片，仍缺照片
     * 再查维基百科外部人物图（精确同名+描述含演员
     * 类词，本机缓存）。18+ 源不外查（共用集本就
     * 排除 18+，维基也不查）。全程失败静默，只更新
     * 仍停留在本剧详情的演职行，不挡选集/播放。
     */
    private fun enrichDetailActors(
        drama: UiDrama, item: DramaItem,
    ) {
        if (tvDevice) return
        val source = drama.source.ifEmpty {
            moduleStore.currentSourceId
        }
        // 18+ 不外查：补源与维基都不走
        if (manifestFor(source)?.adult == true) return
        val initial = actorsOf(item)
        if (initial.isNotEmpty() &&
            initial.all { it.photoUrl.isNotBlank() }
        ) {
            return
        }
        val lastEnrichAt = detailActorEnrichAt[drama.id] ?: 0L
        if (System.currentTimeMillis() - lastEnrichAt <
            600_000L
        ) {
            return
        }
        if (!detailActorEnriching.add(drama.id)) return
        detailActorEnrichAt[drama.id] =
            System.currentTimeMillis()
        scope.launch {
            try {
                var actors = initial
                fun merge(found: List<DetailActor>) {
                    if (found.isEmpty()) return
                    if (actors.isEmpty()) {
                        actors = found
                        return
                    }
                    val photos = found
                        .filter { it.photoUrl.isNotBlank() }
                        .associate { it.name to it.photoUrl }
                    actors = actors.map { actor ->
                        if (actor.photoUrl.isBlank()) {
                            actor.copy(
                                photoUrl = photos[actor.name]
                                    ?: "",
                            )
                        } else {
                            actor
                        }
                    }
                }
                fun publish() {
                    if (detailRequestId == drama.id) {
                        detailActors = actors
                    }
                }
                // 补源：串行勾选共用源（当前源在勾选集
                // 才跨源，未勾选不串），同名规范化精确
                // 命中才拉详情，不模糊顶替
                val shared = effectiveSharedSources()
                if (source in shared) {
                    val key = SharedLibrary
                        .normalizeTitle(drama.title)
                    if (key.isNotEmpty()) {
                        for (other in shared) {
                            if (other == source) continue
                            if (actors.isNotEmpty() &&
                                actors.all {
                                    it.photoUrl.isNotBlank()
                                }
                            ) {
                                break
                            }
                            val module = moduleStore.modules
                                .firstOrNull { it.id == other }
                                ?: continue
                            if (!module.enabled ||
                                !module.isUsable ||
                                module.manifest?.adult == true
                            ) {
                                continue
                            }
                            val engine = moduleStore
                                .engineFor(other) ?: continue
                            val found = run {
                              try {
                                val page = withContext(
                                    Dispatchers.IO,
                                ) {
                                    engine.search(
                                        1, drama.title,
                                    )
                                }
                                val hit = page.items
                                    .firstOrNull {
                                        SharedLibrary
                                            .normalizeTitle(
                                                it.title,
                                            ) == key
                                    } ?: return@run emptyList()
                                val candidate = cacheAndMap(
                                    hit.copy(
                                        source = hit.source
                                            .ifEmpty { other },
                                    ),
                                )
                                actorsOf(
                                    fetchDetailShared(
                                        candidate,
                                    ).first,
                                )
                              } catch (e: CancellationException) {
                                throw e
                              } catch (e: Exception) {
                                emptyList()
                              }
                            }
                            if (found.isNotEmpty()) {
                                merge(found)
                                publish()
                            }
                        }
                    }
                }
                // 维基补图：只补已有名单里缺照片的人，
                // 串行逐人查（本机缓存先行），失败静默
                if (actors.any { it.photoUrl.isBlank() }) {
                    val filled = ArrayList<DetailActor>(
                        actors.size,
                    )
                    for (actor in actors) {
                        if (actor.photoUrl.isNotBlank()) {
                            filled.add(actor)
                            continue
                        }
                        val url = try {
                            withContext(Dispatchers.IO) {
                                wikiActorPhoto(actor.name)
                            }
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            ""
                        }
                        filled.add(
                            actor.copy(photoUrl = url),
                        )
                    }
                    actors = filled
                    publish()
                }
                // 补全结果回写原始缓存，同剧再进详情
                // 秒显完整演职（fetchDetail 合并认旧缓存）
                if (actors.isNotEmpty()) {
                    dramaRaw[drama.id]?.let { raw ->
                        dramaRaw[drama.id] = raw.copy(
                            actors = actors.map { it.name },
                            actorPhotoURLs = actors.map {
                                it.photoUrl
                            },
                        )
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 补演职失败静默：详情照常，演职行
                // 有多少显多少
            } finally {
                detailActorEnriching.remove(drama.id)
            }
        }
    }

    /**
     * 521 维基百科人物图（后台线程调用）：精确同名
     * 条目且描述含演员类词才认图，防同名异人/同名
     * 作品串图；命中与未命中（7 天）都进本机缓存，
     * 不反复外查。失败回空串静默。
     */
    private fun wikiActorPhoto(name: String): String {
        val prefs = appContext.getSharedPreferences(
            "actor_photo_cache_v1", 0,
        )
        prefs.getString(name, null)?.let { cached ->
            if (cached.startsWith("http")) return cached
            val missAt = cached.removePrefix("miss:")
                .toLongOrNull() ?: 0L
            if (System.currentTimeMillis() - missAt <
                7L * 24 * 3600 * 1000
            ) {
                return ""
            }
        }
        fun miss(): String {
            prefs.edit().putString(
                name,
                "miss:" + System.currentTimeMillis(),
            ).apply()
            return ""
        }
        val encoded = java.net.URLEncoder.encode(
            name, "UTF-8",
        )
        val url = "https://zh.wikipedia.org/w/api.php" +
            "?action=query&format=json&formatversion=2" +
            "&prop=pageimages%7Cdescription" +
            "&piprop=thumbnail&pithumbsize=240" +
            "&redirects=1&titles=" + encoded
        val conn = java.net.URL(url).openConnection()
            as java.net.HttpURLConnection
        conn.connectTimeout = 4_000
        conn.readTimeout = 4_000
        conn.setRequestProperty(
            "User-Agent",
            "LvguoVideo/521 (actor photo lookup)",
        )
        val text = try {
            if (conn.responseCode !in 200..299) {
                return miss()
            }
            conn.inputStream.bufferedReader()
                .use { it.readText() }
        } finally {
            conn.disconnect()
        }
        val page = JSONObject(text)
            .optJSONObject("query")
            ?.optJSONArray("pages")
            ?.optJSONObject(0) ?: return miss()
        // 精确同名：重定向到异名条目不认
        if (page.optString("title") != name) return miss()
        val description = page.optString("description")
        val actorWords = listOf(
            "演员", "艺人", "歌手", "主持人", "模特",
        )
        if (actorWords.none { description.contains(it) }) {
            return miss()
        }
        val thumb = page.optJSONObject("thumbnail")
            ?.optString("source") ?: ""
        if (!thumb.startsWith("http")) return miss()
        prefs.edit().putString(name, thumb).apply()
        return thumb
    }

    /**
     * 521 共用画质（525 改后台异步补）：当前源不在
     * 勾选共用集直接回空（不查任何源）；在集内各
     * 勾选的非 18+ 已装启用源并行查（旧版串行逐源
     * search+详情+取流，整表等最慢源之和，面板迟迟
     * 不齐）——本源用当前剧目直达，其余源 search
     * 同名规范化精确命中（映射缓存，免每集重搜）->
     * 详情对集（集号标签对位）-> resolveVariants
     * 过滤可播变体。单源 15 秒超时/失败静默跳过不
     * 拖垮整表。结果按剧+集缓存 10 分钟（空结果
     * 60 秒负缓存），同 key 并发共用一个后台请求，
     * 调用方取消不中断补齐。播放页开面板先秒显
     * 当前源、本表后台补齐后合并（见 PlayerScreen），
     * 首帧后还会后台预取本表，开面板多半已命中。
     * 异源变体 id 赋 "shared:<sourceId>:<原id>" 作
     * 来源标识（UiVariant 无来源字段），本源变体
     * id 原样，播放页选中按源+URL 判定。
     */
    suspend fun sharedQualityVariants(
        drama: UiDrama,
        chapterIndex: Int,
        episodeLabel: String = "",
    ): List<SharedQualityGroup> {
        val source = drama.source.ifEmpty {
            moduleStore.currentSourceId
        }
        val shared = effectiveSharedSources()
        if (source !in shared) return emptyList()
        val key = SharedLibrary.normalizeTitle(drama.title)
        if (key.isEmpty()) return emptyList()
        val cacheKey = drama.id + "#" + chapterIndex + "#" +
            episodeLabel.trim() + "#" +
            shared.sorted().joinToString(",")
        sharedQualityCache[cacheKey]?.let { (cached, at) ->
            val ttl = if (cached.isEmpty()) 60_000L else 600_000L
            if (System.currentTimeMillis() - at < ttl) {
                return cached
            }
        }
        val deferred = sharedQualityInFlight
            .computeIfAbsent(cacheKey) {
                scope.async {
                    val groups = loadSharedQualityGroups(
                        drama, source, shared, key,
                        chapterIndex, episodeLabel,
                    )
                    sharedQualityCache[cacheKey] =
                        groups to System.currentTimeMillis()
                    groups
                }.also { d ->
                    d.invokeOnCompletion {
                        sharedQualityInFlight.remove(cacheKey, d)
                    }
                }
            }
        return deferred.await()
    }

    /** 525 共用画质实际查询（并行各源，口径见上）。 */
    private suspend fun loadSharedQualityGroups(
        drama: UiDrama,
        source: String,
        shared: Set<String>,
        key: String,
        chapterIndex: Int,
        episodeLabel: String,
    ): List<SharedQualityGroup> {
        // 对集基准：调用方集号标签优先，空时认本源
        // 已缓存选集同下标标签，再空认下标+1
        val wantLabel = episodeLabel.trim().ifEmpty {
            chaptersRaw[drama.id]
                ?.getOrNull(chapterIndex)
                ?.episodeLabel?.trim() ?: ""
        }
        val wantNumber = wantLabel.toIntOrNull()
            ?: (chapterIndex + 1)
        fun matchChapter(
            chapters: List<ChapterItem>,
        ): Int {
            if (chapters.isEmpty()) return -1
            val byNumber = chapters.indexOfFirst {
                it.episodeLabel.trim().toIntOrNull() ==
                    wantNumber
            }
            if (byNumber >= 0) return byNumber
            if (wantLabel.isNotEmpty() &&
                wantLabel.toIntOrNull() == null
            ) {
                val byLabel = chapters.indexOfFirst {
                    it.episodeLabel.trim() == wantLabel
                }
                if (byLabel >= 0) return byLabel
            }
            // 标签全非数字且对不上时才认同下标；
            // 数字集号对不上 = 缺集，整组不返回
            val anyNumeric = chapters.any {
                it.episodeLabel.trim().toIntOrNull() != null
            }
            return if (!anyNumeric &&
                chapterIndex in chapters.indices
            ) {
                chapterIndex
            } else {
                -1
            }
        }
        // 本源在前，其余按勾选序；525 各源并行查、
        // 单源 15 秒封顶，整表耗时约等于最慢一源而
        // 不是逐源相加；返回序仍按 order 不跳位
        val order = listOf(source) +
            shared.filter { it != source }
        val jobs = order.map { other ->
            scope.async {
            val module = moduleStore.modules
                .firstOrNull { it.id == other }
                ?: return@async null
            if (!module.enabled || !module.isUsable ||
                module.manifest?.adult == true
            ) {
                return@async null
            }
            val engine = moduleStore.engineFor(other)
                ?: return@async null
            withTimeoutOrNull(15_000L) {
              try {
                val candidate: UiDrama
                val matchedIndex: Int
                val cachedCandidate =
                    sharedCandidateCache[other + "#" + key]
                        // 第三方映射直达免重搜
                        ?: CrossSourceMap.lookup(key)
                            .firstOrNull { it.source == other }
                            ?.let { e ->
                                UiDrama(
                                    id = e.source + ":" +
                                        e.sourceId,
                                    source = e.source,
                                    sourceId = e.sourceId,
                                    title = e.title
                                        .ifEmpty { drama.title },
                                    coverUrl = e.coverURL,
                                )
                            }
                if (other == source) {
                    candidate = drama
                    val chapters = chaptersRaw[drama.id]
                        ?: fetchDetailShared(drama).second
                    matchedIndex = matchChapter(chapters)
                } else if (cachedCandidate != null) {
                    // 525 同名映射命中免 search 直达详情
                    candidate = cachedCandidate
                    val chapters = fetchDetailShared(
                        candidate,
                    ).second
                    matchedIndex = matchChapter(chapters)
                } else {
                    val page = withContext(Dispatchers.IO) {
                        engine.search(1, drama.title)
                    }
                    val hits = page.items.filter {
                        SharedLibrary.normalizeTitle(
                            it.title,
                        ) == key
                    }
                    if (hits.isEmpty()) {
                        return@withTimeoutOrNull null
                    }
                    // 同名多条：集数与本源已知集数一致
                    // 者优先，否则认第一条
                    val hit = hits.firstOrNull {
                        drama.totalEpisodes > 0 &&
                            it.totalEpisodes ==
                            drama.totalEpisodes
                    } ?: hits.first()
                    candidate = cacheAndMap(
                        hit.copy(
                            source = hit.source
                                .ifEmpty { other },
                        ),
                    )
                    sharedCandidateCache[other + "#" + key] =
                        candidate
                    val chapters = fetchDetailShared(
                        candidate,
                    ).second
                    matchedIndex = matchChapter(chapters)
                }
                if (matchedIndex < 0) {
                    return@withTimeoutOrNull null
                }
                val variants = resolveVariants(
                    candidate, matchedIndex,
                    probe = false, priority = 1,
                ).filter { it.isPlayable }
                if (variants.isEmpty()) {
                    return@withTimeoutOrNull null
                }
                SharedQualityGroup(
                    sourceId = other,
                    sourceName = module.name,
                    variants = if (other == source) {
                        variants
                    } else {
                        variants.map { variant ->
                            variant.copy(
                                id = "shared:" + other +
                                    ":" + variant.id,
                            )
                        }
                    },
                )
              } catch (e: CancellationException) {
                throw e
              } catch (e: Exception) {
                null
              }
            }
            }
        }
        return jobs.mapNotNull { it.await() }
    }

    // MARK: - 311 抖音锁集静默顶同集（零弹窗预找映射）

    private fun isDouyinDrama(drama: UiDrama): Boolean =
        drama.source == "douyin" || drama.id.startsWith("douyin:")

    /** 章节锁集判定：只认抖音源结构化锁标记（locked/
     *  isLocked/unlockRequired/lockReason），vip/paid 单独
     *  出现是付费剧标记、已购集照样可播，不判锁。 */
    private fun chapterLocked(raw: JSONObject?): Boolean {
        if (raw == null) return false
        for (key in listOf("locked", "isLocked", "unlockRequired")) {
            if (raw.opt(key) == true ||
                raw.optString(key) == "true"
            ) return true
        }
        if (raw.optString("lockReason").isNotEmpty()) {
            return true
        }
        // 付费集标记：price/coin>0 且未购
        val price = maxOf(
            raw.optInt("price"), raw.optInt("coin"),
            raw.optInt("coins"), raw.optInt("gold"),
        )
        return price > 0 &&
            raw.opt("purchased") != true &&
            raw.opt("unlocked") != true
    }

    /** 取流错误是否锁集类（官方解锁文案绝不透传给用户，
     *  命中即静默顶同集，顶不到提示暂无免费版）。 */
    private fun isLockedError(message: String?): Boolean {
        val text = message ?: return false
        return listOf(
            "尚未解锁", "未解锁", "需在抖音内解锁",
            "解锁后观看", "解锁后回来", "付费/解锁集",
            // MaMa 等付费集：金币/购买类一律跨源找免费
            "金币", "付费集", "需购买", "购买后观看",
            "付费观看", "会员专享", "解锁本集",
        ).any { text.contains(it) }
    }

    /** 后台预找映射（去重+负缓存10分钟），不阻塞播放。 */
    private fun prefindDouyinFree(drama: UiDrama) {
        if (!isDouyinDrama(drama)) return
        if (douyinFreeMap.containsKey(drama.id)) return
        val missAt = douyinFreeMiss[drama.id] ?: 0L
        if (System.currentTimeMillis() - missAt < 600_000L) return
        scope.launch {
            runCatching { findDouyinFreeMapping(drama) }
        }
    }

    private fun loadPersistedDouyinFree(
        drama: UiDrama,
    ): List<UiDrama> {
        val prefs = appContext
            .getSharedPreferences("douyin_free_map", 0)
        // agg6别名库：先按抖音id，再按归一化基名+季跨id命中
        val aliasKey = "alias:" + agg6Base(drama.title) +
            ":" + agg6Season(drama.title)
        val text = prefs.getString(drama.id, "")
            ?.ifEmpty { null }
            ?: prefs.getString(aliasKey, "") ?: ""
        if (text.isEmpty()) return emptyList()
        val array = runCatching { JSONArray(text) }
            .getOrNull() ?: return emptyList()
        val out = ArrayList<UiDrama>()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val source = obj.optString("source")
            val sourceId = obj.optString("sourceId")
            val title = obj.optString("title")
            if (source.isEmpty() || sourceId.isEmpty() ||
                source == "douyin"
            ) continue
            // 别名30天过期（agg6），过期重新打分预找
            val ts = obj.optLong("ts")
            if (ts > 0 && System.currentTimeMillis() - ts >
                30L * 24 * 3600 * 1000
            ) continue
            // 映射源已卸载/停用就不认，重新预找；
            // 18+严格隔离：别名源成人标与抖音不一致不认
            val candidateModule = moduleStore.modules
                .firstOrNull { it.id == source }
            val douyinAdult = moduleStore.modules
                .firstOrNull { it.id == "douyin" }
                ?.manifest?.adult == true
            if (candidateModule == null ||
                (candidateModule.manifest?.adult == true) !=
                douyinAdult
            ) continue
            if (moduleStore.engineFor(source) == null) continue
            out.add(
                UiDrama(
                    id = obj.optString("id")
                        .ifEmpty { "$source:$sourceId" },
                    source = source,
                    sourceId = sourceId,
                    title = title,
                    totalEpisodes = obj.optInt("total"),
                ),
            )
        }
        return out
    }

    private fun persistDouyinFree(
        drama: UiDrama,
        mapping: List<UiDrama>,
    ) {
        val array = JSONArray()
        for (item in mapping) {
            array.put(
                JSONObject()
                    .put("id", item.id)
                    .put("source", item.source)
                    .put("sourceId", sourceIdOf(item))
                    .put("title", item.title)
                    .put("total", item.totalEpisodes)
                    .put("ts", System.currentTimeMillis()),
            )
        }
        val aliasKey = "alias:" + agg6Base(drama.title) +
            ":" + agg6Season(drama.title)
        appContext.getSharedPreferences("douyin_free_map", 0)
            .edit()
            .putString(drama.id, array.toString())
            .putString(aliasKey, array.toString())
            .apply()
    }

    /**
     * 预找/现找同剧映射：其他已装非成人源并行按剧名搜，
     * 严匹配（标题全等+季一致+集数一致+同源多条全等
     * 歧义整源弃用），详情再验集数与集号。宁缺毋错。
     */
    private suspend fun findDouyinFreeMapping(
        drama: UiDrama,
    ): List<UiDrama> {
        douyinFreeMap[drama.id]?.let { return it }
        val persisted = loadPersistedDouyinFree(drama)
        if (persisted.isNotEmpty()) {
            douyinFreeMap[drama.id] = persisted
            return persisted
        }
        val missAt = douyinFreeMiss[drama.id] ?: 0L
        if (System.currentTimeMillis() - missAt < 600_000L) {
            return emptyList()
        }
        val deferred = douyinFreeInFlight.computeIfAbsent(
            drama.id,
        ) {
            scope.async {
                // 预找总封顶12s：锁集现找也不许拖过取流
                // 20s总超时，超时按无映射报暂无免费版
                val found = withTimeoutOrNull(12_000L) {
                    searchDouyinFreeMapping(drama)
                } ?: emptyList()
                if (found.isNotEmpty()) {
                    douyinFreeMap[drama.id] = found
                    douyinFreeMiss.remove(drama.id)
                    persistDouyinFree(drama, found)
                    DiaryStore.add(
                        "抖音锁集预找映射：《${drama.title}》" +
                            "打分>=80 " + found.joinToString(",") {
                            it.source
                        },
                    )
                } else {
                    douyinFreeMiss[drama.id] =
                        System.currentTimeMillis()
                    DiaryStore.add(
                        "抖音锁集预找映射：《${drama.title}》" +
                            "无>=80免费源",
                    )
                }
                found
            }.also { d ->
                d.invokeOnCompletion {
                    douyinFreeInFlight.remove(drama.id, d)
                }
            }
        }
        return deferred.await()
    }

    // ---- agg6 打分 v2（满分100，>=80静默顶，<80不换）----
    // 标题50+集数20+封面15+简介10+演员5；演员两边源
    // 当前都不给数据，记0且不封顶（agg6缺失口径）。
    private data class FreeCandidate(
        val drama: UiDrama,
        val viaSynonym: Boolean,
        var score: Int = 0,
    )

    private val marketingWords = listOf(
        "合集", "完整版", "全集", "高清", "蓝光", "独家首播",
        "全网热播", "热播", "爆款", "强推", "必看", "免费看",
        "一口气看完", "精选", "推荐", "真人版", "AI版", "动态漫",
    )
    private val synonymPairs = listOf(
        "霸总" to "总裁", "重生" to "归来", "逆袭" to "翻身",
        "穿越" to "来到", "甜宠" to "偏爱", "千金" to "身世",
        "财神" to "福星", "反派" to "反向", "战神" to "将军",
        "赘婿" to "上门女婿", "神医" to "圣手", "龙王" to "龙主",
        "兵王" to "特种兵", "首富" to "富豪", "后妈" to "继母",
        "富二代" to "公子",
    )

    /** agg6归一化基名：去季号/营销词/标点空白/尾集数噪声。 */
    private fun agg6Base(title: String): String {
        var text = title.trim()
        SeriesSeason.parse(text)?.let {
            // 基名已去季号（normalizeBase口径）
            text = it.base
        }
        for (word in marketingWords) text = text.replace(word, "")
        for (word in listOf("短剧", "漫剧")) {
            if (text.endsWith(word)) {
                text = text.dropLast(word.length)
            }
        }
        text = text.replace(
            Regex("(全\\d+集|更新至\\d+集|\\d+集全)$"), "",
        )
        return text.filter { it.isLetterOrDigit() }.lowercase()
    }

    private fun agg6Season(title: String): Int =
        SeriesSeason.parse(title)?.season ?: 1

    private fun bigramDice(a: String, b: String): Double {
        if (a.isEmpty() || b.isEmpty()) return 0.0
        if (a == b) return 1.0
        if (a.length < 2 || b.length < 2) return 0.0
        val setA = (0 until a.length - 1)
            .map { a.substring(it, it + 2) }.toSet()
        val setB = (0 until b.length - 1)
            .map { b.substring(it, it + 2) }.toSet()
        val hit = setA.intersect(setB).size
        return 2.0 * hit / (setA.size + setB.size)
    }

    private fun editDistanceAtMost1(a: String, b: String): Boolean {
        if (kotlin.math.abs(a.length - b.length) > 1) return false
        var i = 0
        var j = 0
        var diff = 0
        while (i < a.length && j < b.length) {
            if (a[i] == b[j]) {
                i++; j++
            } else {
                diff++
                if (diff > 1) return false
                when {
                    a.length > b.length -> i++
                    b.length > a.length -> j++
                    else -> { i++; j++ }
                }
            }
        }
        return diff + (a.length - i) + (b.length - j) <= 1
    }

    /** 标题分50（agg6档位）；返回分 to 是否封顶54。 */
    private fun agg6TitleScore(
        douyinTitle: String,
        candidateTitle: String,
    ): Pair<Int, Boolean> {
        val a = agg6Base(douyinTitle)
        val b = agg6Base(candidateTitle)
        if (a.isEmpty() || b.isEmpty()) return 0 to true
        if (a == b) return 50 to false
        val prefix = (a.startsWith(b) || b.startsWith(a)) &&
            kotlin.math.abs(a.length - b.length) <= 2
        if (prefix) return 42 to false
        if (a.length >= 5 && editDistanceAtMost1(a, b)) {
            return 38 to false
        }
        val dice = bigramDice(a, b)
        return when {
            dice >= 0.85 -> 38 to false
            dice >= 0.7 -> 30 to false
            dice >= 0.55 -> 22 to false
            dice >= 0.4 -> 12 to false
            else -> 0 to true
        }
    }

    /** 集数分20（agg6 3.1分档）；分 to 封顶值（0=不封）。 */
    private fun agg6EpisodeScore(
        n: Int,
        m: Int,
    ): Pair<Int, Int> {
        if (n <= 0 || m <= 0) return 0 to 79
        return when {
            m == n -> 20 to 0
            kotlin.math.abs(m - n) <= 2 -> 16 to 0
            m < n && m >= 0.85 * n -> 12 to 0
            m > n && m <= 1.15 * n -> 10 to 79
            else -> 0 to 54
        }
    }

    /** 简介分10：bigram Dice + 人名模式交集加权。 */
    private fun agg6IntroScore(a: String, b: String): Int {
        if (a.isBlank() || b.isBlank()) return 0
        val dice = bigramDice(
            a.filter { it.isLetterOrDigit() },
            b.filter { it.isLetterOrDigit() },
        )
        var score = when {
            dice >= 0.5 -> 10
            dice >= 0.35 -> 7
            dice >= 0.2 -> 4
            else -> 0
        }
        val namePattern = Regex(
            "([\\u4e00-\\u9fa5]{1,3}(?:总|小姐|夫人))|" +
                "「([\\u4e00-\\u9fa5]{2,4})」",
        )
        fun names(text: String): Set<String> =
            namePattern.findAll(text).map {
                it.groupValues[1].ifEmpty { it.groupValues[2] }
            }.filter { it.isNotEmpty() }.toSet()
        score += names(a).intersect(names(b)).size * 2
        return minOf(score, 10)
    }

    /** 封面pHash(32x32 DCT低频8x8)+dHash，距离打分15。 */
    private suspend fun agg6CoverScore(
        douyinCover: String,
        candidateCover: String,
    ): Int {
        if (douyinCover.isBlank() || candidateCover.isBlank()) {
            return 0
        }
        val a = runCatching {
            CoverLoader.load(douyinCover, 128)
        }.getOrNull() ?: return 0
        val b = runCatching {
            CoverLoader.load(candidateCover, 128)
        }.getOrNull() ?: return 0
        fun gray(
            bitmap: android.graphics.Bitmap,
            w: Int,
            h: Int,
        ): DoubleArray {
            val scaled = android.graphics.Bitmap
                .createScaledBitmap(bitmap, w, h, true)
            val out = DoubleArray(w * h)
            for (y in 0 until h) for (x in 0 until w) {
                val px = scaled.getPixel(x, y)
                out[y * w + x] = 0.299 *
                    android.graphics.Color.red(px) +
                    0.587 * android.graphics.Color.green(px) +
                    0.114 * android.graphics.Color.blue(px)
            }
            return out
        }
        fun pHash(bitmap: android.graphics.Bitmap): Long {
            val px = gray(bitmap, 32, 32)
            val dct = DoubleArray(64)
            for (v in 0 until 8) for (u in 0 until 8) {
                var sum = 0.0
                for (y in 0 until 32) for (x in 0 until 32) {
                    sum += px[y * 32 + x] *
                        kotlin.math.cos(
                            (2 * x + 1) * u * Math.PI / 64,
                        ) * kotlin.math.cos(
                            (2 * y + 1) * v * Math.PI / 64,
                        )
                }
                dct[v * 8 + u] = sum
            }
            val sorted = dct.drop(1).sorted()
            val median = sorted[sorted.size / 2]
            var hash = 0L
            for (i in 0 until 64) {
                if (dct[i] > median) hash = hash or (1L shl i)
            }
            return hash
        }
        fun dHash(bitmap: android.graphics.Bitmap): Long {
            val px = gray(bitmap, 9, 8)
            var hash = 0L
            var bit = 0
            for (y in 0 until 8) for (x in 0 until 8) {
                if (px[y * 9 + x] > px[y * 9 + x + 1]) {
                    hash = hash or (1L shl bit)
                }
                bit++
            }
            return hash
        }
        val pDist = java.lang.Long.bitCount(
            pHash(a) xor pHash(b),
        )
        var score = when {
            pDist <= 6 -> 15
            pDist <= 10 -> 11
            pDist <= 14 -> 6
            else -> 0
        }
        val dDist = java.lang.Long.bitCount(
            dHash(a) xor dHash(b),
        )
        if (dDist <= 8) score = minOf(score + 2, 15)
        return score
    }

    /** 变体词表：V0原名 V1基名 V3拆分 V4同义词 V5核心词。
     *  变体只召回不加分；viaSynonym标记供改名通道。 */
    private fun agg6Variants(
        title: String,
    ): List<Pair<String, Boolean>> {
        val out = LinkedHashMap<String, Boolean>()
        fun add(word: String, synonym: Boolean = false) {
            val w = word.trim()
            if (w.length >= 2 && w !in out) out[w] = synonym
        }
        add(title)
        val base = agg6Base(title)
        add(base)
        val season = agg6Season(title)
        if (season > 1) add(base + "第" + season + "季")
        for (sep in listOf("：", ":", "，", ",")) {
            if (title.contains(sep)) {
                add(title.substringBefore(sep))
            }
        }
        var replaced = title
        var hitSynonym = false
        for ((from, to) in synonymPairs) {
            if (replaced.contains(from)) {
                replaced = replaced.replace(from, to)
                hitSynonym = true
            }
        }
        if (hitSynonym) add(replaced, synonym = true)
        val core = base.filter {
            it !in "的了是我在和与之"
        }.take(8)
        add(core)
        return out.entries.map { it.key to it.value }
    }

    /**
     * agg6找源：变体轮次召回（单源轮次<=4优先、8s封顶
     * 由外层12s总封顶兜），季号硬排除，打分v2含封面/
     * 简介精算，>=80才入映射静默顶；55-79不自动换
     * （换源UI归抖音源，宿主不呈现），<55不展示，
     * 锁集顶不到统一报暂无免费版。
     */
    private suspend fun searchDouyinFreeMapping(
        drama: UiDrama,
    ): List<UiDrama> {
        val douyinCount = chaptersRaw[drama.id]?.size
            ?: drama.totalEpisodes
        val douyinSeason = agg6Season(drama.title)
        // 找源顺序：红果→西饭→黄果→ai2048→taiav；
        // 18+严格隔离：抖音非18+只在非18+源间换，
        // 18+源只许18+间换，绝不跨界顶集
        val sourceOrder = listOf(
            "lvguo", "xifan", "hgai", "ai2048", "taiav",
        )
        val douyinAdult = moduleStore.modules
            .firstOrNull { it.id == "douyin" }
            ?.manifest?.adult == true
        val modules = moduleStore.modules.filter {
            it.enabled && it.isUsable && it.id != "douyin" &&
                (it.manifest?.adult == true) == douyinAdult
        }.sortedBy {
            sourceOrder.indexOf(it.id)
                .takeIf { idx -> idx >= 0 } ?: 99
        }
        if (modules.isEmpty()) return emptyList()
        val pool = LinkedHashMap<String, FreeCandidate>()
        val variants = agg6Variants(drama.title)
        val startedAt = System.currentTimeMillis()
        for ((round, variant) in variants.withIndex()) {
            if (round >= 4 && pool.isNotEmpty()) break
            if (System.currentTimeMillis() - startedAt > 8_000L) {
                break
            }
            val (word, viaSynonym) = variant
            val pages = coroutineScope {
                modules.map { module ->
                    async(Dispatchers.IO) {
                        runCatching {
                            moduleStore.engineFor(module.id)
                                ?.search(1, word)?.items
                                ?: emptyList()
                        }.getOrDefault(emptyList())
                    }
                }.map { it.await() }
            }
            for (items in pages) for (item in items) {
                if (item.title.isBlank() ||
                    item.title == "短剧"
                ) continue
                if (agg6Season(item.title) != douyinSeason) {
                    continue
                }
                val ui = cacheAndMap(item)
                if (ui.id !in pool) {
                    pool[ui.id] = FreeCandidate(ui, viaSynonym)
                }
            }
            // 粗分已能到80（标题+集数+简介）即停轮次护源
            val quickBest = pool.values.maxOfOrNull {
                val (titleScore, _) = agg6TitleScore(
                    drama.title, it.drama.title,
                )
                val (epScore, _) = agg6EpisodeScore(
                    douyinCount, it.drama.totalEpisodes,
                )
                titleScore + epScore + agg6IntroScore(
                    drama.desc, it.drama.desc,
                )
            } ?: 0
            if (quickBest >= 80) break
        }
        if (pool.isEmpty()) return emptyList()
        // 粗排前5拉详情+封面精算
        val ranked = pool.values.sortedByDescending {
            val (titleScore, _) = agg6TitleScore(
                drama.title, it.drama.title,
            )
            val (epScore, _) = agg6EpisodeScore(
                douyinCount, it.drama.totalEpisodes,
            )
            titleScore + epScore
        }.take(5)
        for (candidate in ranked) {
            val detail = runCatching {
                fetchDetailShared(candidate.drama)
            }.getOrNull()
            val chapters = detail?.second ?: emptyList()
            val total = when {
                chapters.isNotEmpty() -> chapters.size
                candidate.drama.totalEpisodes > 0 ->
                    candidate.drama.totalEpisodes
                else -> 0
            }
            val (titleRaw, cap54) = agg6TitleScore(
                drama.title, candidate.drama.title,
            )
            val (epScore, epCap) = agg6EpisodeScore(
                douyinCount, total,
            )
            val coverScore = agg6CoverScore(
                drama.coverUrl, candidate.drama.coverUrl,
            )
            val introScore = agg6IntroScore(
                drama.desc,
                candidate.drama.desc.ifBlank {
                    detail?.first?.desc ?: ""
                },
            )
            // 改名通道：V4召回+集数满分+封面>=11+简介>=7
            // 时标题按30计且解除标题封顶
            val renameChannel = candidate.viaSynonym &&
                epScore == 20 && coverScore >= 11 &&
                introScore >= 7
            val titleScore = if (renameChannel) {
                maxOf(titleRaw, 30)
            } else {
                titleRaw
            }
            var score = titleScore + epScore +
                coverScore + introScore
            if (cap54 && !renameChannel) {
                score = minOf(score, 54)
            }
            if (titleScore < 25 && !renameChannel) {
                score = minOf(score, 79)
            }
            if (epCap > 0) score = minOf(score, epCap)
            if (total <= 0) score = minOf(score, 79)
            candidate.score = score
            DiaryStore.add(
                "抖音同剧打分：《${drama.title}》vs" +
                    "《${candidate.drama.title}》" +
                    candidate.drama.source +
                    " 标题$titleScore 集数$epScore" +
                    " 封面$coverScore 简介$introScore" +
                    " 总$score",
            )
        }
        return ranked.filter { it.score >= 80 }
            .sortedByDescending { it.score }
            .map {
                it.drama.copy(
                    totalEpisodes = chaptersRaw[it.drama.id]
                        ?.size ?: it.drama.totalEpisodes,
                )
            }
    }

    /**
     * 锁集静默顶同集：映射源同集号取流，变体挂回抖音剧
     * 当前集发布，界面/选集/进度全不动，零弹窗。映射
     * 逐个试，集号标签对不上/该集也锁的跳过；全顶不到
     * 抛「暂无免费版」（播放页只提示这一句）。
     */
    private suspend fun resolveDouyinFreeTop(
        drama: UiDrama,
        chapterIndex: Int,
        douyinChapters: List<ChapterItem>,
        probe: Boolean,
    ): List<UiVariant> {
        val mapping = findDouyinFreeMapping(drama)
        val wantLabel = douyinChapters
            .getOrNull(chapterIndex)?.episodeLabel
            ?.trim()?.toIntOrNull() ?: (chapterIndex + 1)
        for (candidate in mapping) {
            val chapters = runCatching {
                fetchDetailShared(candidate).second
            }.getOrNull() ?: continue
            // agg6集数容差已在打分封顶，顶集只验同集号
            // 存在+标签对上（少列付费集时超界自然顶不到）
            val chapter = chapters.getOrNull(chapterIndex)
                ?: continue
            val label = chapter.episodeLabel.trim()
                .toIntOrNull()
            if (label != null && label != wantLabel) continue
            if (chapterLocked(chapter.raw)) continue
            val variants = runCatching {
                withContext(Dispatchers.IO) {
                    resolveVariantsBlocking(
                        candidate, chapterIndex,
                        chapters, probe,
                    )
                }
            }.getOrNull()
            if (!variants.isNullOrEmpty()) {
                DiaryStore.add(
                    "抖音锁集静默顶同集：《${drama.title}》" +
                        "第${chapterIndex + 1}集 ← " +
                        candidate.source,
                )
                return variants
            }
        }
        throw ModuleException("暂无免费版")
    }

    // MARK: - resolveMedia（变体，含 headers）

    // 285 准入闸：见字段处口径。放行在锁外 complete，
    // 防 Main.immediate 内联恢复重入改队列。
    private fun resolveGateLimitFor(priority: Int): Int =
        if (priority <= 1) RESOLVE_GATE_LIMIT
        else RESOLVE_GATE_LIMIT - 1

    private fun admitResolveWaitersLocked(
    ): List<CompletableDeferred<Unit>> {
        val admitted = ArrayList<CompletableDeferred<Unit>>()
        while (resolveGateQueue.isNotEmpty()) {
            // lvguo限3:队首lvguo满额时跳过它放行其他源,
            // 不让红果限流堵住全源取流
            val next = resolveGateQueue
                .filter { !it.lvguo ||
                    resolveGateLvguoRunning < LVGUO_RESOLVE_LIMIT }
                .minWithOrNull(
                    compareBy<ResolveGateWaiter>(
                        { it.priority }, { it.seq }),
                ) ?: break
            if (resolveGateRunning >=
                resolveGateLimitFor(next.priority)
            ) break
            resolveGateQueue.remove(next)
            next.granted = true
            resolveGateRunning++
            if (next.lvguo) resolveGateLvguoRunning++
            admitted.add(next.deferred)
        }
        return admitted
    }

    private suspend fun acquireResolveSlot(priority: Int, key: String, lvguo: Boolean = false) {
        val waiter: ResolveGateWaiter
        synchronized(resolveGateLock) {
            if (resolveGateRunning < resolveGateLimitFor(priority) &&
                (!lvguo ||
                    resolveGateLvguoRunning < LVGUO_RESOLVE_LIMIT) &&
                resolveGateQueue.none { it.priority < priority }
            ) {
                resolveGateRunning++
                if (lvguo) resolveGateLvguoRunning++
                return
            }
            waiter = ResolveGateWaiter(
                priority, resolveGateSeq++, CompletableDeferred(),
                lvguo,
            )
            resolveGateQueue.add(waiter)
            resolveGateWaiterByKey[key] = waiter
        }
        try {
            waiter.deferred.await()
        } catch (e: CancellationException) {
            // 过期链在闸内被取消：未放行直接出队，永不进
            // 实例池；已放行但恢复前被取消则把名额转给
            // 队列里最高优先者，不漏名额不堵死
            val admitted: List<CompletableDeferred<Unit>>
            synchronized(resolveGateLock) {
                if (resolveGateWaiterByKey[key] === waiter) {
                    resolveGateWaiterByKey.remove(key)
                }
                admitted = if (waiter.granted) {
                    resolveGateRunning--
                    if (waiter.lvguo) resolveGateLvguoRunning--
                    admitResolveWaitersLocked()
                } else {
                    resolveGateQueue.remove(waiter)
                    emptyList()
                }
            }
            admitted.forEach { it.complete(Unit) }
            throw e
        }
        synchronized(resolveGateLock) {
            if (resolveGateWaiterByKey[key] === waiter) {
                resolveGateWaiterByKey.remove(key)
            }
        }
    }

    private fun releaseResolveSlot(lvguo: Boolean = false) {
        val admitted: List<CompletableDeferred<Unit>>
        synchronized(resolveGateLock) {
            resolveGateRunning--
            if (lvguo) resolveGateLvguoRunning--
            admitted = admitResolveWaitersLocked()
        }
        admitted.forEach { it.complete(Unit) }
    }

    /** 同 key 链已在闸内排队时被当前页 join：升到当前
     *  优先级，不等外圈预取先跑（已进池运行的不可抢占，
     *  等其收尾，至多一条模块调用的时长）。升优先后立即
     *  尝试放行：外圈至多占 3 名额时第 4 名额本就是给新
     *  当前预留的，只改优先级不放行会让预留名额空转、
     *  当前页干等外圈链收尾（285 验线B）。放行仍在锁外
     *  complete，防 Main.immediate 内联恢复重入。 */
    private fun boostResolveSlot(key: String, priority: Int) {
        val admitted: List<CompletableDeferred<Unit>>
        synchronized(resolveGateLock) {
            val waiter = resolveGateWaiterByKey[key] ?: return
            if (priority >= waiter.priority) return
            waiter.priority = priority
            admitted = admitResolveWaitersLocked()
        }
        admitted.forEach { it.complete(Unit) }
    }

    /** 过期链真取消：独占等待才取消 inFlight 本体（旧版
     *  只取消等待方，scope.async 本体继续占池跑完整链，
     *  快滑越滑越堵）。已进模块阻塞调用的等其自然收尾，
     *  但 detail->resolve 第二段不再执行，名额提前回收。 */
    private fun cancelInFlightIfSoleWaiter(key: String) {
        if ((inFlightWaiters[key]?.get() ?: 0) > 1) return
        val deferred = inFlight.remove(key) ?: return
        if (deferred.isActive) {
            deferred.cancel()
            DiaryStore.add("取流过期链取消回收：$key")
        }
    }

    /**
     * 取某集变体：缓存命中直接回；force 时绕过缓存重取（播放失败重试，
     * 地址可能已过期）。同 key 并发调用共用一个 in-flight 请求。
     */
    private suspend fun resolveVariants(
        drama: UiDrama,
        chapterIndex: Int,
        force: Boolean = false,
        // 260 feed 快路：探针不堵 resolve（旧版 VariantGate
        // 同步探针最长堵 2 秒/条），先回未探变体起播，探针
        // 转后台异步跑、结果只更新缓存（不换正在播的列表，
        // 免 variantIndex 归零重播）；死链由换源链顺位处理。
        probe: Boolean = true,
        tag: String = "",
        // 266 当前页/强制重试：20s 超时后自动再试一次
        // （新开一路，不 join 挂住的旧 inFlight）
        retryOnce: Boolean = false,
        // 285 准入闸优先级：0 当前/播放/恢复，1 下一条/
        // 竞速候选，2 正常预取/下载/窥探，3 暴增外圈/重验
        priority: Int = 2,
        // 490 手机当前集封顶 15s（实测取流 4.8-13.8s）：
        // 超了快速落失败/force，不假等 20s 再叠重试；
        // TV/预取/feed 传默认 20s 口径不变
        timeoutMs: Long = RESOLVE_TIMEOUT_MS,
        // 491 恢复链专用：透传模块清自身取流缓存重取，
        // feed force/revalidate 不带（不烧官方请求）
        forceModuleRefresh: Boolean = false,
        // 504 播放反馈契约：失败变体 siteId/纯线路名只随
        // 恢复链 force 重取透传模块记健康账（见
        // ModuleEngine.resolveMedia），其余入口恒空。
        failedSiteId: String = "",
        failedLineName: String = "",
    ): List<UiVariant> {
        val key = "${drama.id}#$chapterIndex"
        if (!force) variantCache[key]?.let { (cached, storedAt) ->
            if (System.currentTimeMillis() - storedAt < VARIANT_TTL_MS) {
                if (tag.isNotEmpty()) {
                    DiaryStore.add(
                        "取流缓存命中：《${drama.title}》$tag " +
                            "缓存龄 ${System.currentTimeMillis() - storedAt}ms",
                    )
                }
                return cached
            }
        }
        val startedAt = System.currentTimeMillis()
        // 266 当前优先+超时封顶：detail+resolve 串行总时长
        // 20s 封顶（模块单调用超时 60s，串行最坏 120s，
        // 旧版当前页能干等两分钟）。detail 依赖 chapter.raw
        // 砍不掉串行，但超时即报错/重试，不再无限等；
        // force 与重试不 join 挂住的旧 inFlight，摘表另起
        // 一路占池中另一实例，旧路迟到只写缓存不发布。
        var lastError: Exception? = null
        val attempts = if (retryOnce) 2 else 1
        for (attempt in 0 until attempts) {
            val fresh = force || attempt > 0
            if (fresh) {
                val stale = inFlight.remove(key)
                // TV：摘表另起前真取消旧链。旧版只摘表不
                // 取消，超时/被取代的僵尸链继续占闸占池，
                // 新链排队等它自堵（切源首播卡住根源之一）。
                // 独占等待（<=1）才取消，多等待者不误伤；
                // 已进模块阻塞调用的等其收尾，但闸名额与
                // 后续段提前回收。手机口径不变
                if (tvDevice && stale != null && stale.isActive &&
                    (inFlightWaiters[key]?.get() ?: 0) <= 1
                ) {
                    stale.cancel()
                    DiaryStore.add("TV 取流旧链取消回收：$key")
                }
            }
            val deferred = inFlight.computeIfAbsent(key) {
                scope.async {
                    // 285 先过准入闸再进实例池：超额链在闸内
                    // 按优先级排队可取消，池永不被过期链堵死
                    val lvguoGate = drama.source == "lvguo" ||
                        drama.id.startsWith("lvguo:")
                    acquireResolveSlot(priority, key, lvguoGate)
                    try {
                        // 279 种子跳过detail：只第1集可用，总集数
                        // 用 drama.totalEpisodes 兜底传给模块
                        val seed = if (chapterIndex == 0) {
                            feedSeeds[drama.id]
                        } else null
                        val chapters = chaptersRaw[drama.id]
                            ?: seed?.let { listOf(it) }
                            ?: fetchDetailShared(
                                drama, forceFresh = fresh,
                            ).second
                        // 311 抖音锁集：不走官方取流（不弹
                        // 官方解锁），静默顶打分>=80免费源同集；
                        // 种子只有第1集时先补全详情验集数
                        if (isDouyinDrama(drama) &&
                            chapterLocked(
                                chapters.getOrNull(
                                    chapterIndex,
                                )?.raw,
                            )
                        ) {
                            val full = chaptersRaw[drama.id]
                                ?: fetchDetailShared(drama).second
                            return@async resolveDouyinFreeTop(
                                drama, chapterIndex, full, probe,
                            )
                        }
                        try {
                            runInterruptible(Dispatchers.IO) {
                                resolveVariantsBlocking(
                                    drama, chapterIndex, chapters, probe,
                                    forceModuleRefresh = forceModuleRefresh,
                                    failedSiteId = failedSiteId,
                                    failedLineName = failedLineName,
                                    totalOverride = if (seed != null &&
                                        chaptersRaw[drama.id] == null
                                    ) drama.totalEpisodes else 0,
                                )
                            }
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            // 311 详情没标锁、取流才报未解锁：
                            // 同样静默顶同集，官方解锁文案
                            // 绝不透传，顶不到只报暂无免费版
                            if (isDouyinDrama(drama) &&
                                isLockedError(e.message)
                            ) {
                                val full =
                                    chaptersRaw[drama.id]
                                        ?: chapters
                                return@async resolveDouyinFreeTop(
                                    drama, chapterIndex,
                                    full, probe,
                                )
                            }
                            // 280 种子失败作废并回退 detail，不死循环
                            if (seed == null ||
                                chaptersRaw[drama.id] != null
                            ) {
                                throw e
                            }
                            feedSeeds.remove(drama.id)
                            val detailChapters = fetchDetailShared(
                                drama, forceFresh = fresh,
                            ).second
                            runInterruptible(Dispatchers.IO) {
                                resolveVariantsBlocking(
                                    drama, chapterIndex,
                                    detailChapters, probe,
                                    forceModuleRefresh = forceModuleRefresh,
                                    failedSiteId = failedSiteId,
                                    failedLineName = failedLineName,
                                )
                            }
                        }
                    } finally {
                        releaseResolveSlot(lvguoGate)
                    }
                }.also { d ->
                    d.invokeOnCompletion { inFlight.remove(key, d) }
                }
            }
            // join 已排队链时升优先（预取升当前页）
            boostResolveSlot(key, priority)
            val waiterCounter = inFlightWaiters.computeIfAbsent(key) {
                java.util.concurrent.atomic.AtomicInteger(0)
            }
            waiterCounter.incrementAndGet()
            try {
                val variants = withTimeoutOrNull(timeoutMs) {
                    deferred.await()
                } ?: run {
                    // 超时摘表：下一轮/下一次调用另起一路，
                    // 不再 join 这一路挂住的请求
                    inFlight.remove(key, deferred)
                    throw ModuleException("取流超时（${timeoutMs / 1000}秒）")
                }
                variantCache[key] = variants to System.currentTimeMillis()
                sourceHealth.record(
                    drama.source.ifEmpty {
                        moduleStore.currentSourceId
                    },
                    ok = true,
                    latencyMs = System.currentTimeMillis() -
                        startedAt,
                )
                DiaryStore.add(
                    "取流耗时：《${drama.title}》第${chapterIndex + 1}集 " +
                        "${System.currentTimeMillis() - startedAt}ms " +
                        "探针=${if (probe) "同步" else "异步"} $tag" +
                        (if (attempt > 0) "（重试成功）" else ""),
                )
                if (!probe) scheduleAsyncProbe(drama, chapterIndex, variants)
                return variants
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                lastError = e
                // 下架/官方空返回不自动重试：600ms 后同结果且放大限流
                val noRetry = Regex("下架|返回为空|冷却中|限流|稍后重试|请求频繁|操作频繁|访问频繁")
                    .containsMatchIn(e.message ?: "")
                if (attempt + 1 < attempts && !noRetry) {
                    DiaryStore.add(
                        "取流失败自动重试：《${drama.title}》$tag " +
                            "${e.message ?: "取流失败"}",
                    )
                    delay(600L)
                }
            } finally {
                if (waiterCounter.decrementAndGet() <= 0) {
                    inFlightWaiters.remove(key, waiterCounter)
                }
            }
        }
        sourceHealth.record(
            drama.source.ifEmpty { moduleStore.currentSourceId },
            ok = false,
            latencyMs = System.currentTimeMillis() - startedAt,
        )
        throw lastError ?: ModuleException("取流失败")
    }

    /** feed 异步探针（260）：后台 VariantGate 重排后只更新
     *  变体缓存（全屏/下次进 feed 受益），不回写 feedVariants
     *  正在播的列表。同 key 只探一轮，失败静默。 */
    private fun scheduleAsyncProbe(
        drama: UiDrama,
        chapterIndex: Int,
        variants: List<UiVariant>,
    ) {
        // 376 外部/网页变体无流可探，探针只会烧池
        if (variants.any { it.isExternalOrWeb }) return
        if (variants.size <= 1 &&
            variants.firstOrNull()?.decryptionKeyHex.isNullOrBlank()
        ) return
        // 声明容器全已知且无密钥（网飞猫 type:hls 多线）：
        // 探针只剩可达排序，源已按线路优先级排好，晚高峰
        // 后台探针抢带宽/模块池还可能把默认线探成不可达
        // 误排；跳过，死线恢复链顺位换。带密钥/容器不明
        // 照旧异步探（判加密与容器结论进缓存）
        if (variants.all {
                it.probeContainer.isNotBlank() &&
                    it.decryptionKeyHex.isBlank()
            }
        ) return
        val key = "${drama.id}#$chapterIndex"
        if (!asyncProbing.add(key)) return
        scope.launch(Dispatchers.IO) {
            var probePermit = false
            try {
                if (tvDevice) {
                    tvProbeSemaphore.acquire()
                    probePermit = true
                }
                // 275 低优先后台：独占门内不探针抢带宽
                awaitColdGate()
                val startedAt = System.currentTimeMillis()
                val ordered = runCatching {
                    VariantGate.order(variants, drama.source.ifEmpty { null })
                }.getOrNull() ?: return@launch
                // 525 探针结论进缓存时同样重标默认最优，
                // 不把低档可达线顶成默认
                variantCache[key] = optimalSmoothDefault(ordered) to
                    System.currentTimeMillis()
                DiaryStore.add(
                    "异步探针耗时：《${drama.title}》" +
                        "${System.currentTimeMillis() - startedAt}ms（只更新缓存）",
                )
            } finally {
                if (probePermit) tvProbeSemaphore.release()
                asyncProbing.remove(key)
            }
        }
    }

    /** 525 画质档归一：quality-v 编码（1079 等线路
     *  优先级）归到标准档，同档多线才可比稳定性。 */
    private fun qualityTierOf(quality: Int): Int =
        listOf(360, 480, 540, 720, 1080, 1440, 2160)
            .firstOrNull {
                kotlin.math.abs(it - quality) <= 10
            } ?: quality

    /**
     * 525 默认最优且流畅优先（老板定：不管哪个源
     * 打开都默认最优画质流畅播）：取流 funnel 出口
     * 统一重标默认——已知画质里最高档优先（探针已
     * 判不可达的线不进候选，有可达/未探线时不选
     * 死线），同档内按稳定性排序：探针可达 > 源
     * 默认线（模块线路优先级）> 明文（系统核直
     * 播）> 容器已知，同分保持源给顺序。未知画质
     * 全表/网页外部单变体保持源默认不假造。选定
     * 项标 isDefault 并排首，其余保序作恢复顺位；
     * 播放中卡顿由播放页自动降一档（PlayerScreen）。
     */
    /** 真实清晰度：quality=0 时从标签/线路名/地址解析。 */
    private fun realQualityOf(v: UiVariant): Int {
        if (v.quality > 0) return qualityTierOf(v.quality)
        val text = (v.label + " " + v.lineName + " " +
            v.url.substringBefore('?')).lowercase()
        Regex("(2160|1440|1080|720|540|480|360)\\s*p?")
            .find(text)?.let {
                return it.groupValues[1].toInt()
            }
        return when {
            "4k" in text || "uhd" in text ||
                "原盘" in text || "remux" in text -> 2160
            "2k" in text -> 1440
            "蓝光" in text || "bluray" in text ||
                "fhd" in text || "全高清" in text -> 1080
            "超清" in text -> 720
            "高清" in text -> 720
            "标清" in text -> 480
            "流畅" in text -> 360
            else -> 0
        }
    }

    private fun optimalSmoothDefault(
        rawList: List<UiVariant>,
    ): List<UiVariant> {
        val list = rawList.map {
            val q = realQualityOf(it)
            if (q > 0 && it.quality <= 0) {
                it.copy(quality = q)
            } else it
        }
        if (list.size <= 1 ||
            list.any { it.isExternalOrWeb }
        ) {
            return list
        }
        val known = list.filter {
            it.isPlayable && it.url.isNotBlank() &&
                qualityTierOf(it.quality) > 0
        }
        if (known.isEmpty()) return list
        val pool = known.filter {
            it.probeReachable != false
        }.ifEmpty { known }
        val topTier = pool.maxOf { qualityTierOf(it.quality) }
        val best = pool.filter {
            qualityTierOf(it.quality) == topTier
        }.sortedWith(
            compareBy<UiVariant>(
                { if (it.probeReachable == true) 0 else 1 },
                // 原盘优先：同档原盘/蓝光/杜比线先
                {
                    if (com.lvguo.video.playback.PlaybackTuning
                            .remuxPriority &&
                        com.lvguo.video.playback.PlaybackTuning
                            .isRemuxLabel(
                                it.label + " " + it.lineName,
                            )
                    ) 0 else 1
                },
                // 线路测速缓存同档快线优先
                {
                    -LineSpeedCache.score(
                        runCatching {
                            java.net.URL(it.url).host ?: ""
                        }.getOrDefault(""),
                    )
                },
                { if (it.isDefault) 0 else 1 },
                { if (it.decryptionKeyHex.isBlank()) 0 else 1 },
                { if (it.probeContainer.isNotBlank()) 0 else 1 },
            ),
        ).first()
        return listOf(best.copy(isDefault = true)) +
            list.filter { it !== best }.map {
                if (it.isDefault) {
                    it.copy(isDefault = false)
                } else {
                    it
                }
            }
    }

    /** 后台线程调用：章节由调用方经 detail 合并表备好。 */
    private fun resolveVariantsBlocking(
        drama: UiDrama,
        chapterIndex: Int,
        chapters: List<ChapterItem>,
        probe: Boolean = true,
        totalOverride: Int = 0,
        forceModuleRefresh: Boolean = false,
        // 504 失败变体标识透传（口径见 resolveVariants）
        failedSiteId: String = "",
        failedLineName: String = "",
    ): List<UiVariant> {
        val chapter = chapters.getOrNull(chapterIndex)
            ?: throw ModuleException("这一集不存在")
        val engine = engineFor(drama)
            ?: throw ModuleException("该剧所属模块不可用（未安装或已停用）")
        val raw = dramaRaw[drama.id] ?: DramaItem(
            id = drama.id, source = drama.source, sourceId = sourceIdOf(drama),
            title = drama.title, desc = drama.desc, coverURL = drama.coverUrl,
            totalEpisodes = drama.totalEpisodes,
        )
        val plan = engine.resolveMedia(raw, chapter, chapterIndex, totalOverride.takeIf { it > 0 } ?: chapters.size, forceRefresh = forceModuleRefresh, failedSiteId = failedSiteId, failedLineName = failedLineName)
        // 376 网页播放优先（用户改口径）：绿果内官方
        // 网页无感播放，不拉起官方 App；external 只兜底
        plan.web?.let { web ->
            // 433 先归一平台再先认VIP：accountId中文名/
            // 域名口径时VIP链也拿到规范平台
            val webAccountId = normalizeWebPlatform(
                web.accountId, web.platform,
                web.platformName,
                runCatching {
                    android.net.Uri.parse(web.url).host
                        .orEmpty()
                }.getOrNull().orEmpty(),
            ).ifEmpty { web.accountId }
            // 429 播放前先认VIP（只读源缓存串行单平台）
            val vipSlot = fetchVipStatusBlocking(
                engine.manifest.id, webAccountId,
            )
            DiaryStore.add(
                "网页播放：《${drama.title}》第${chapterIndex + 1}集" +
                    " 平台=${web.platformName.ifEmpty { web.platform }}" +
                    " cookie域=${web.cookieDomains.size}" +
                    " hints=${web.nativeHints != null}" +
                    " fillCss=${web.nativeHints?.fillCss?.length ?: 0}" +
                    " inject=${web.nativeHints?.injectScript?.length ?: 0}" +
                    " route=${web.route}" +
                    " hide=${web.nativeHints?.hideSelectors?.size ?: 0}" +
                    " vipKnown=${vipSlot?.vipKnown}" +
                    " isVip=${vipSlot?.isVip}" +
                    " vipLabel=${vipSlot?.vipLabel}",
            )
            return listOf(
                UiVariant(
                    id = "web",
                    label = web.qualityLabel.ifEmpty { "官方网页" },
                    isDefault = true,
                    webPlayUrl = web.url,
                    webPlatform = if (webAccountId in
                        emptySet<String>()
                    ) {
                        webPlatformDisplayName(webAccountId)
                    } else {
                        web.platformName.ifEmpty {
                            web.platform
                        }
                    },
                    webAccountId = webAccountId,
                    webCookieDomains = web.cookieDomains,
                    webNativeHints = web.nativeHints,
                    webFallbackUrl = web.fallbackUrl,
                    webRoute = web.route,
                    webBorderless = web.borderless,
                    webTrialRisk = web.trialRisk,
                    webMayShowTrial = web.mayShowTrial,
                    webRequiresVip = web.requiresVip,
                    webAdMayPlay = web.adMayPlay,
                    webReferer = web.referer,
                    webUserAgent = web.userAgent,
                    webViewportWidth = web.viewportWidth,
                    webLoadMode = web.loadMode,
                    // 兜底拉起信息一并带上（网页失败改官方App）
                    externalAppUrl = plan.external?.appUrl ?: "",
                    externalWebUrl = plan.external?.webUrl ?: "",
                    externalPackage =
                        plan.external?.packageName ?: "",
                    externalPackages =
                        plan.external?.packageNames ?: emptyList(),
                    externalPlatform =
                        plan.external?.platform ?: "",
                    externalQualityLabel =
                        plan.external?.qualityLabel ?: "",
                ),
            )
        }
        // 369 外部播放：三平台源不给流、给官方 App
        // 深链+网页兜底，宿主跳转（画质权益官方决定）
        plan.external?.let { ext ->
            DiaryStore.add(
                "外部播放：《${drama.title}》第${chapterIndex + 1}集" +
                    " 平台=${ext.platform.ifEmpty { "未声明" }}" +
                    " app链=${ext.appUrl.isNotEmpty()}" +
                    " 网页=${ext.webUrl.isNotEmpty()}" +
                    " 包名=${ext.packageName.isNotEmpty()}",
            )
            return listOf(
                UiVariant(
                    id = "external",
                    label = ext.qualityLabel.ifEmpty { "官方播放" },
                    isDefault = true,
                    externalAppUrl = ext.appUrl,
                    externalWebUrl = ext.webUrl,
                    externalPackage = ext.packageName,
                    externalPackages = ext.packageNames,
                    externalPlatform = ext.platform,
                    externalQualityLabel = ext.qualityLabel,
                ),
            )
        }
        val playable = plan.variants.filter { it.url.isNotEmpty() }
        if (playable.isEmpty()) {
            // 只有内嵌 playlistText、无 URL 的变体仍无通道
            // （文本供给需原 URL 作解析基准/拦截键，taiav 有 URL）
            throw ModuleException("模块未返回可播放地址")
        }
        var defaultMarked = false
        return playable.mapIndexed { index, variant ->
            val isDefault = !defaultMarked && variant.url == plan.url &&
                variant.quality == plan.quality
            if (isDefault) defaultMarked = true
            // 375 quality-v 编码（1079 等）显示归一标准档
            val displayQuality = listOf(
                360, 480, 540, 720, 1080, 1440, 2160,
            ).firstOrNull {
                kotlin.math.abs(it - variant.quality) <= 10
            } ?: variant.quality
            UiVariant(
                id = "${variant.quality}#$index",
                // 366 线路名优先（网飞猫同 1080 多线路靠
                // 超清2/极速蓝光/IK 区分），无名才用画质
                label = when {
                    variant.label.isBlank() ->
                        if (variant.quality > 0) "${displayQuality}P"
                        else "线路${index + 1}"
                    // 线路名+画质都给（超清2 · 1080P），
                    // 名字已含画质数字不重复拼
                    variant.quality >= 100 &&
                        !variant.label.contains(
                            variant.quality.toString(),
                        ) -> {
                        // 375 源用 quality-v 编码线路优先级
                        // （1080/1079/1078），显示归一到标准档
                        "${variant.label} · ${displayQuality}P"
                    }
                    else -> variant.label
                },
                // 504 siteId/纯线路名透传：label 已拼画质
                // 显示，lineName 保持源原名供失败反馈与
                // 本会话坏线识别；手机/TV 同一构造点，
                // 清晰度菜单同显「线路名 · 画质」。
                siteId = variant.siteId,
                lineName = variant.lineName.ifBlank { variant.label },
                url = variant.url,
                headers = variant.headers,
                isDefault = isDefault,
                decryptionKeyHex = variant.decryptionKeyHex,
                quality = variant.quality,
                tlsInsecure = variant.tlsInsecure,
                // 声明容器借 probeContainer 槽位传递：
                // containerOf 认它定 MIME；真探针跑过时
                // VariantGate 以实测结论覆盖此槽位
                probeContainer = variant.declaredContainer,
                // 列表文本随变体走（此前在此丢弃，播放器只能
                // 重拉列表）；同址无文本时回落计划主文本，
                // 异址降档不套主列表
                playlistText = variant.playlistText.ifEmpty {
                    if (variant.url == plan.url) plan.playlistText else ""
                },
            )
        }.let { list ->
            if (list.any { it.isDefault }) list
            else list.mapIndexed { i, v -> if (i == 0) v.copy(isDefault = true) else v }
        }.let { list ->
            // 变体门控（4.22，对齐 iOS 明文优先审计）：探针判
            // 加密/可达后重排默认变体；探针失败不阻断播放。
            // 260 feed 传 probe=false 跳过同步探针（异步补探
            // 见 scheduleAsyncProbe），其余入口照旧同步探。
            if (!probe) {
                // 263 日记#158：feed 跳过探针时模块默认变体
                // 常是无扩展名 UNKNOWN 流，Exo 直接容器不
                // 支持，而同集有 .m3u8 可达变体。无密钥时
                // 按地址容器可判性即时重排（已知容器优先、
                // 同档清晰度高优先），不堵取流；带密钥保持
                // 模块选择走 libmpv。
                // 266 feed 变体 isDefault 排首：旧版模块默认
                // 变体常不在首位，feed 初值取下标 0 播的是
                // 非默认线路。所有分支返回前默认项稳定排首
                fun defaultFirst(vs: List<UiVariant>): List<UiVariant> {
                    val i = vs.indexOfFirst { it.isDefault }
                    return if (i <= 0) vs
                    else listOf(vs[i]) + vs.filterIndexed { j, _ -> j != i }
                }
                val chosen = list.firstOrNull { it.isDefault }
                if (chosen == null ||
                    chosen.decryptionKeyHex.isNotBlank()
                ) {
                    defaultFirst(list)
                } else {
                    fun known(v: UiVariant): Int {
                        // 声明容器已知即已知（网飞猫 type:hls
                        // 无 .m3u8 不再被当 UNKNOWN 降序换线）
                        if (v.probeContainer.isNotBlank()) {
                            return 0
                        }
                        val u = v.url.lowercase()
                            .substringBefore('?')
                        return when {
                            u.endsWith(".m3u8") || u.endsWith(".mpd") ||
                                u.endsWith(".mp4") || u.endsWith(".ts") ||
                                u.endsWith(".mkv") -> 0
                            // 368 日记#340：ai2048 代理线
                            // /m3u8/proxy?path=...m3u8 路径无
                            // 扩展名，旧判全 UNKNOWN；与
                            // PlaybackSources.containerOf 同口径
                            // 认 /m3u8/ 段与 query 藏的 .m3u8
                            "/m3u8/" in u -> 0
                            ".m3u8" in v.url.lowercase() ||
                                ".mp4" in u -> 1
                            else -> 2
                        }
                    }
                    if (known(chosen) == 0) {
                        defaultFirst(list)
                    } else {
                        list.sortedWith(
                            compareBy<UiVariant>(
                                { known(it) },
                                { -it.quality },
                            ),
                        ).mapIndexed { i, v ->
                            v.copy(isDefault = i == 0)
                        }
                    }
                }
            } else {
                // 375 明文 HLS 默认线免同步探针（最坏堵首播
                // 2s，网飞猫 IP 线探针还逐跳握手）：先播，
                // 死线由恢复链顺位换线；带密钥/容器不明
                // 照旧同步探判加密与可达。
                val chosen = list.firstOrNull { it.isDefault }
                val plainHls = chosen != null &&
                    chosen.decryptionKeyHex.isBlank() &&
                    (chosen.probeContainer == "HLS" ||
                        chosen.url.substringBefore('?')
                        .lowercase().let {
                            it.endsWith(".m3u8") ||
                                ".m3u8" in it || "/m3u8/" in it
                        })
                if (plainHls) {
                    list
                } else {
                    runCatching {
                        VariantGate.order(
                            list, drama.source.ifEmpty { null },
                        )
                    }.getOrDefault(list)
                }
            }
        }.let { list ->
            // 525 出口统一默认最优流畅（见上），探针/
            // 门控结论只作同档稳定性排序依据，不再把
            // 默认压到低档线
            optimalSmoothDefault(list)
        }
    }

    /** 影子预开窥探（4.23）：取相邻集变体（走缓存/预解析），失败回空表。 */
    suspend fun peekVariants(drama: UiDrama, chapterIndex: Int): List<UiVariant> =
        runCatching { resolveVariants(drama, chapterIndex, force = false) }
            .getOrDefault(emptyList())

    // MARK: - 全屏播放

    /** 进入全屏播放：先用缓存变体（推荐流预取的直接续播），没有再 resolve。 */
    /** 426 缓存取源新鲜度：普通变体 600 秒，截流
     *  签名地址只认 120 秒，过期回原页重新认 VIP
     *  取源，不拿旧签名进本地播放器黑屏。 */
    private fun freshVariantCache(
        dramaId: String,
        chapterIndex: Int,
    ): List<UiVariant>? {
        val entry = variantCache["$dramaId#$chapterIndex"]
            ?: return null
        val age = System.currentTimeMillis() - entry.second
        val captured = entry.first.any {
            it.id.startsWith("captured-")
        }
        val ttl = if (captured) 120_000L else VARIANT_TTL_MS
        return entry.first.takeIf { age < ttl }
    }

    private fun onCellular(): Boolean = runCatching {
        val manager = appContext.getSystemService(
            Context.CONNECTIVITY_SERVICE,
        ) as? android.net.ConnectivityManager
            ?: return@runCatching false
        val network = manager.activeNetwork
            ?: return@runCatching false
        val caps = manager.getNetworkCapabilities(network)
            ?: return@runCatching false
        caps.hasTransport(
            android.net.NetworkCapabilities.TRANSPORT_CELLULAR,
        ) && !caps.hasTransport(
            android.net.NetworkCapabilities.TRANSPORT_WIFI,
        ) && !caps.hasTransport(
            android.net.NetworkCapabilities.TRANSPORT_ETHERNET,
        )
    }.getOrDefault(false)

    fun confirmTrafficPlay() {
        trafficWarnAcked = true
        trafficWarnTitle = null
        val pending = pendingTrafficPlay
        pendingTrafficPlay = null
        if (pending != null) {
            beginPlay(pending.first, pending.second)
        }
    }

    fun cancelTrafficPlay() {
        trafficWarnTitle = null
        pendingTrafficPlay = null
    }

    private fun notifyDownloadDone(item: UiDownloadItem) {
        runCatching {
            val manager = appContext.getSystemService(
                Context.NOTIFICATION_SERVICE,
            ) as? android.app.NotificationManager ?: return
            val channelId = "lvguo_download_done"
            if (android.os.Build.VERSION.SDK_INT >= 26 &&
                manager.getNotificationChannel(channelId) == null
            ) {
                manager.createNotificationChannel(
                    android.app.NotificationChannel(
                        channelId, "下载完成",
                        android.app.NotificationManager
                            .IMPORTANCE_DEFAULT,
                    ),
                )
            }
            val launch = appContext.packageManager
                .getLaunchIntentForPackage(appContext.packageName)
            val contentIntent = launch?.let {
                android.app.PendingIntent.getActivity(
                    appContext, item.id.hashCode(), it,
                    android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                        android.app.PendingIntent.FLAG_IMMUTABLE,
                )
            }
            val notification =
                androidx.core.app.NotificationCompat.Builder(
                    appContext, channelId,
                )
                    .setSmallIcon(
                        android.R.drawable.stat_sys_download_done,
                    )
                    .setContentTitle("下载完成")
                    .setContentText(
                        "${item.drama.title} ${item.chapterTitle}"
                            .trim(),
                    )
                    .setAutoCancel(true)
                    .setContentIntent(contentIntent)
                    .build()
            manager.notify(item.id.hashCode(), notification)
        }
    }

    fun beginPlay(drama: UiDrama, chapterIndex: Int) {
        // 流量播放提醒：蜂窝下本次打开应用首次点播先确认，
        // 确认后本次不再提醒；开关关/ Wi-Fi 直接播。
        // 推荐流自动播放不走 beginPlay（HomeScreen/Player
        // 接线点另注），此处管详情/历史等点播入口
        if (settings.trafficWarn && !trafficWarnAcked &&
            onCellular()
        ) {
            pendingTrafficPlay = drama to chapterIndex
            trafficWarnTitle = drama.title
            return
        }
        // TV 点开播放先取消首页目录/续拉任务让池：双
        // 实例池下首页后台刷新占一路，取流排队就是
        // 起播慢。代次递增防迟到结果盖首页，loading
        // 清掉防返回首页骨架钉死（内容保留上屏）。
        // 短视频 feed 续拉靠目录任务，不取消
        if (tvDevice && !shortVideoMode &&
            (homeCatalogJob?.isActive == true ||
                homeLoadMoreJob?.isActive == true)
        ) {
            homeGeneration++
            homeCatalogJob?.cancel()
            homeLoadMoreJob?.cancel()
            homeLoading = false
            DiaryStore.add("TV 点开播放取消首页目录任务让池")
        }
        // 439 beginPlay 清旧 webPlayRequest：切集/换剧
        // 后旧网页屏不残留盖住新集（新集若仍网页路线
        // 由 publishExternalOrWeb 重新发布）；截流池
        // 旧集候选一并清，防串集发布
        webPlayRequest = null
        externalPlayRequest = null
        playChapterRequest = chapterIndex
        capturedPublishJob?.cancel()
        synchronized(capturedCandidates) {
            capturedCandidates.clear()
        }
        capturedDurations.clear()
        capturedCandidateKeys.clear()
        capturedPublishStartedAt = 0L
        capturedPublishDeadlineMs = 0L
        capturedBestQuality = -1
        // 423 点集即记：不等首帧/10 秒 tick，历史先
        // 落当前集（同集续播位保留），排同步推总账本
        run {
            val old = historyStore.bestProgressEntry(
                drama.id, drama.title,
                drama.source.ifEmpty {
                    moduleStore.currentSourceId
                },
            )
            val pos = if (old != null &&
                old.episodeIndex == chapterIndex
            ) {
                (old.position * 1000).toLong()
            } else {
                0L
            }
            val dur = if (old != null &&
                old.episodeIndex == chapterIndex
            ) {
                (old.duration * 1000).toLong()
            } else {
                0L
            }
            // 点集即记是真观看：pos 可能为 0（新集从头），
            // 集号先落历史；守卫对 0 位仍拦更后集回退，
            // 但同集/更后集照记
            recordProgress(
                drama, chapterIndex, pos, dur,
                explicitChapter = true,
            )
        }
        // 311 抖音开播即预找免费映射，后续锁集无感顶播
        prefindDouyinFree(drama)
        playDramaId = drama.id
        noteEpisodeSwitch(drama, chapterIndex)
        val cached = freshVariantCache(drama.id, chapterIndex)
        val cachedExternal = cached?.firstOrNull { it.isExternalOrWeb }
        if (cachedExternal != null) {
            publishExternalOrWeb(drama, cachedExternal, chapterIndex)
        } else if (cached != null) {
            playVariants = cached
            playVariantsChapter = chapterIndex
            prefetchNextAfterSwitch(drama, chapterIndex)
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
        playChapterRequest = chapterIndex
        // 285 切集峰值检测 + 过期预取回收（快切才暴增）
        noteEpisodeSwitch(drama, chapterIndex)
        // 切集先发布新鲜缓存（300 秒内），不打穿预解析；强制重取走恢复链
        val cached = freshVariantCache(drama.id, chapterIndex)
        if (cached != null) {
            val external = cached.firstOrNull { it.isExternalOrWeb }
            if (external != null) {
                publishExternalOrWeb(drama, external, chapterIndex)
            } else {
                playVariants = cached
                playVariantsChapter = chapterIndex
                prefetchNextAfterSwitch(drama, chapterIndex)
            }
            return
        }
        val key = "${drama.id}#$chapterIndex"
        // 同集已在取流（beginPlay 后 PlayerScreen 再回调）
        // 不重复 launch 等待者，免快切时计数误判独占
        if (playerResolveKey == key &&
            playerResolveJob?.isActive == true
        ) {
            prefetchNextAfterSwitch(drama, chapterIndex)
            return
        }
        // 285 快切回收：上一集取流还没回来就切走，取消其
        // 等待与独占链，不占池堵当前集；同集重试不取消
        // 自己（join 同链升优先即可）
        if (playerResolveKey.isNotEmpty() &&
            playerResolveKey != key
        ) {
            cancelInFlightIfSoleWaiter(playerResolveKey)
            playerResolveJob?.cancel()
        }
        playerResolveKey = key
        playerResolveJob = scope.launch {
            try {
                // 490 手机首路成功即播：单链单次（重试只由
                // PlayerScreen 首播链 force 一次，不再内层
                // retryOnce 叠成 4 次假等）；同步探针转后台
                // 异步（最坏堵首播 2s），死线恢复链顺位换。
                // TV 同步探针一并关（对齐手机）：晚高峰探针
                // 2s 封顶无结论只烧首帧，容器靠源声明判，
                // 死线恢复链顺位换线；TV 保留 retryOnce+20s
                val variants = resolveVariants(
                    drama, chapterIndex, force = false,
                    probe = false,
                    retryOnce = tvDevice, priority = 0,
                    timeoutMs = if (tvDevice) {
                        RESOLVE_TIMEOUT_MS
                    } else {
                        15_000L
                    },
                )
                // 只发布仍是当前集的结果，快切迟到不串集
                if (playDramaId == drama.id &&
                    playerResolveKey == key
                ) {
                    val external =
                        variants.firstOrNull { it.isExternalOrWeb }
                    if (external != null) {
                        publishExternalOrWeb(drama, external, chapterIndex)
                    } else {
                        playVariants = variants
                        playVariantsChapter = chapterIndex
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (playDramaId == drama.id &&
                    playerResolveKey == key
                ) {
                    message = e.message ?: "取播放地址失败"
                }
            }
        }
        // 当前集链已入闸，暴增后续集随后并行（峰时才有）
        prefetchNextAfterSwitch(drama, chapterIndex)
    }


    /** 486学官方:切集只保留下一集预取,旧预取链取消。 */
    private fun noteEpisodeSwitch(drama: UiDrama, chapterIndex: Int): Boolean {
        val key = "${drama.id}#$chapterIndex"
        lastPlayChapterKey = key
        val window = setOf("${drama.id}#${chapterIndex + 1}")
        val stale = neighborJobs.keys.filter { it !in window && it != key }
        for (staleKey in stale) {
            neighborJobs.remove(staleKey)?.cancel()
            cancelInFlightIfSoleWaiter(staleKey)
        }
        return false
    }

    /** 暴增预取必须在当前集链已入闸后启动，否则后续集
     *  先占满闸名额、当前集反而排队（优先级只管排队序，
     *  管不了已占名额）。 */
    private fun prefetchNextAfterSwitch(
        drama: UiDrama,
        chapterIndex: Int,
    ) {
        // TV 首帧前不预取后集：首播链与后 2 集预取同抢
        // 冷池/闸，首帧被拖住。延到首帧后——PlayerScreen
        // 首帧回调 onPrefetchNeighbors 照常预取下一集起，
        // 不丢预取。手机口径不变
        if (tvDevice) return
        // 289激进:正常也预取后续,暴增扩窗
        val total = maxOf(
            chaptersRaw[drama.id]?.size ?: 0,
            drama.totalEpisodes,
        )
        if (total > 0) prefetchNeighbors(drama, chapterIndex, total)
    }

    private fun launchNeighborPrefetch(
        drama: UiDrama,
        target: Int,
        priority: Int,
    ) {
        val key = "${drama.id}#$target"
        if (neighborJobs[key]?.isActive == true) {
            // 285 验线B：暴增时已排队邻集链随距离变近升闸
            // 优先级（同 feed 口径），不然暴增窗口里它仍按
            // 旧外圈优先级排队，暴增等于没暴增
            boostResolveSlot(key, priority)
            return
        }
        val cachedAt = variantCache[key]?.second ?: 0L
        if (System.currentTimeMillis() - cachedAt < VARIANT_TTL_MS) return
        neighborJobs[key] = scope.launch {
            // 490 当前集优先：当前集取流链还在跑时预载不入
            // 闸排队（红果闸串行 1，预载排在当前集后、当前
            // 集成功后又占闸挡恢复 force）；等当前集发布/
            // 链结束再错峰 1.2s 预载下一集。详情预热无当前
            // 链时不等，口径不变
            if (!tvDevice) {
                var waitedMs = 0L
                while (waitedMs < 16_000L &&
                    playerResolveKey == "${drama.id}#${target - 1}" &&
                    playerResolveJob?.isActive == true &&
                    !(playDramaId == drama.id &&
                        playVariantsChapter == target - 1 &&
                        playVariants.isNotEmpty())
                ) {
                    delay(250L)
                    waitedMs += 250L
                }
            }
            delay(1_200L) // 487当前集稳播后错峰预载下一集,不抢首播带宽
            try {
                // 267 切集预取不堵同步探针（探针转后台异步），
                // 下一集取址更快，切集不等探针
                runCatching {
                    resolveVariants(
                        drama, target, force = false, probe = false,
                        tag = "切集预取", priority = priority,
                    )
                }
            } finally {
                if (neighborJobs[key] === coroutineContext[Job]) {
                    neighborJobs.remove(key)
                }
            }
        }
    }

    /**
     * 恢复链专用取址：force 重取、20 秒硬超时由调用侧 withTimeout 包裹；
     * 成功后发布到播放页状态。失败抛异常给恢复链消耗 attempt。
     */
    suspend fun resolveForRecovery(
        drama: UiDrama, chapterIndex: Int,
        // 504 失败变体标识（PlayerScreen 恢复链传入）：
        // 首播无失败变体时为空，force 重取时透传模块
        // 记线路健康账降权。注意首播单链先等
        // needVariants 结果成功即返回、不 force，此时
        // 不回传（还没真失败重取，不误记账）。
        failedSiteId: String = "",
        failedLineName: String = "",
    ): List<UiVariant> {
        // TV 首播单链：PlayerScreen 首播同时回调
        // onNeedVariants（resolveForPlayer 非 force 链）与
        // 本函数（force 链），旧版双路并发、force 摘表另
        // 起、旧链不取消占闸占池，超时僵尸链自堵。TV 先
        // 等 needVariants 链结果：成功直接用其发布变体，
        // 失败立即 force，超时先取消旧链再 force，任一
        // 时刻只有一条取流链。手机口径不变
        // 490 手机同 TV 单链：首播 needVariants 链与本
        // force 链旧版双跑，红果闸串行 1 时 force 纯排队
        // 叠时、成功后僵尸链还占闸挡下一集。先等首路，
        // 首路成功即播，失败/超时才 force 一次
        run {
            val key = "${drama.id}#$chapterIndex"
            val pending = playerResolveJob?.takeIf { it.isActive }
            if (pending != null && playerResolveKey != key) {
                // 旧集/旧剧链还占着：force 前先回收
                cancelInFlightIfSoleWaiter(playerResolveKey)
                pending.cancel()
            } else if (pending != null) {
                // 1.0.93 等待封顶 10s（旧 15s：日记 #601-
                // #603 链常等满 15s 才 force、再跑十几秒
                // 撞 30s 准备超时落失败页；预取收窄后链
                // 正常应 10s 内出，超了早切 force 更划算）；
                // 链失败快返回则不等满
                // TV 等待封顶 10s（原口径）；手机首路封顶
                // 15s（实测取流上限 13.8s，不误杀将成链）
                withTimeoutOrNull(
                    if (tvDevice) 6_000L else 15_000L,
                ) { pending.join() }
                if (playDramaId == drama.id &&
                    playVariantsChapter == chapterIndex &&
                    playVariants.isNotEmpty()
                ) {
                    return playVariants
                }
                if (webPlayRequest != null ||
                    externalPlayRequest != null
                ) {
                    // 已发布网页/外部播放，不再 force 重取
                    return emptyList()
                }
                if (pending.isActive) {
                    // 超时未出结果：取消旧链再 force，不双跑
                    DiaryStore.add(
                        "首播单链：needVariants 链超时未出" +
                            "结果，取消旧链改 force 取流",
                    )
                    cancelInFlightIfSoleWaiter(key)
                    pending.cancel()
                    // 单会话串行：旧链真退出才 force，不并发互杀
                    withTimeoutOrNull(3_000L) { pending.join() }
                }
            }
        }
        run {
            // 490 当前集优先于下一集预载（TV 同口径，旧版 TV 漏取消）：预载链占闸（红果
            // 串行 1）时 force 会排在它后面叠时；独占等待
            // 才取消，首帧后 onPrefetchNeighbors 会重预载
            val neighborKey = "${drama.id}#${chapterIndex + 1}"
            neighborJobs.remove(neighborKey)?.cancel()
            cancelInFlightIfSoleWaiter(neighborKey)
        }
        val variants = resolveVariants(
            drama, chapterIndex, force = true, priority = 0,
            forceModuleRefresh = true,
            failedSiteId = failedSiteId,
            failedLineName = failedLineName,
            // TV force 链同样不烧同步探针（对齐手机）
            probe = false,
            timeoutMs = if (tvDevice) {
                RESOLVE_TIMEOUT_MS
            } else {
                15_000L
            },
        )
        val external = variants.firstOrNull { it.isExternalOrWeb }
        if (external != null) {
            if (playDramaId == drama.id) {
                publishExternalOrWeb(drama, external, chapterIndex)
            }
            return emptyList()
        }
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
        // 489 红果冷却期停一切邻集预载(零请求等标记消退)
        if ((drama.source == "lvguo" || drama.id.startsWith("lvguo:")) &&
            sourceCooldownRemainingMs("lvguo") > 0) return
        // 376 网页/外部源无流预取：邻集 resolve 只拼
        // 官方页链接，预取纯浪费池且可能刷源请求
        if (isExternalOrWebSource(drama)) return
        // 260 正常只预解析下一集：上一集回看概率低、纯浪费
        // 实例池与带宽（同 feed 只预载下一条口径）
        // 285 快切峰时临时扩到后续 4 集并行，峰后 ready
        // 回调自然回落到只预取下一集；外圈链切走即取消
        // 1.0.93 TV 只预取下一集（快切峰至多 2 集）：日记
        // #601/#599 TV 双实例池被 +1/+2 两路预取各占
        // 6~14s，前台切集/恢复链排队等池、首播链 15s
        // 未出再 force，30s 落失败页。手机口径不变
        val count = 1 // 485学官方:只预解析下一集,不暴增
        for (offset in 1..count) {
            val target = chapterIndex + offset
            if (target !in 0 until total) continue
            launchNeighborPrefetch(
                drama, target,
                // 305 下一集恒优先于下下集（原正常档同为2靠序号）
                priority = when {
                    offset == 1 -> 1
                    offset == 2 -> 2
                    else -> 3
                },
            )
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

    /** feed 取流任务表（260 优先级调度）：id -> (任务, 是否当前页高优先)。
     *  口径借 Media3 DefaultPreloadManager 的 ranking 思路：
     *  当前页最高优先、只预载下一条、滑走的过期任务立即取消，
     *  不再 5 条 resolve + 2 条 detail 无优先级抢 4 实例池。 */
    private val feedJobs = HashMap<String, Pair<Job, Boolean>>()
    private var feedWantedIds: Set<String> = emptySet()
    private var feedCurrentId: String = ""

    fun onFeedPageChanged(index: Int) {
        // TV 非短视频网格浏览不进 feed 预载（8 路竞速/
        // 暴增窗口全免）；短视频 FEED 口径照常
        if (tvGridCaliber) return
        val items = homeItems
        if (index !in items.indices) return
        // 记停留位置：切 tab/进详情返回后恢复到这一条，不回第一条
        feedPageIndex = index
        feedPageItemId = items[index].id
        val current = items[index]
        val next = items.getOrNull(index + 1)
        feedCurrentId = current.id
        val windowSize = if (isLoginInProgress()) 1 else 2
        // 485学官方:只当前+下一条,不冷启动竞速、不快滑暴增
        val window = items.drop(index).take(windowSize)
        feedWantedIds = window.map { it.id }.toSet()
        // 过期取消：已滑走的取流任务取消等待 + 独占链本体
        // （285 旧版只取消等待，链本体继续占池越滑越堵；
        // 闸内排队的过期链永不进池。正在全屏播的同剧不误伤）
        val stale = feedJobs.keys.filter { it !in feedWantedIds }
        for (id in stale) {
            feedJobs.remove(id)?.first?.cancel()
            if (id != playDramaId) cancelInFlightIfSoleWaiter("$id#0")
            feedLoadingIds = feedLoadingIds - id
            DiaryStore.add("feed取流过期取消：$id")
        }
        // 当前条先入闸（最高优先），其余按距离并行：
        // 正常下一条立即、下下条延后 900ms（279 不抢首播
        // 带宽）；暴增/竞速外圈立即并行不等，闸上限 4 链
        // 与实例池对齐，超额闸内排队、滑走即取消回收。
        // 封面只取当前+下一条，暴增不抢当前缓冲带宽。
        window.forEachIndexed { offset, item ->
            resolveFeed(item, highPriority = offset == 0, priority = offset)
        }
        if (coldGateReleased && !isLoginInProgress()) {
            revalidateFeedWindow()
        }
        // detail 已并入 resolve 的合并表，不再单独 prefetchDetail
        // 登录中封面也只取当前条，不抢登录带宽
        CoverLoader.prefetch(
            if (isLoginInProgress()) {
                listOf(current.coverUrl)
            } else {
                listOfNotNull(current.coverUrl, next?.coverUrl)
            }
        )
        // 362 短视频刷到条目预取评论首屏（节流见
        // prefetchShortCommentsFor），点开评论零请求命中源缓存
        if (shortVideoMode && !isLoginInProgress()) {
            prefetchShortCommentsFor(current)
        }
        if (index >= items.size - 4) loadMoreHome()
    }


    /** 486学官方:冷启动只取首条,不竞速候选。 */
    private fun startColdHeadResolve() {
        if (isLoginInProgress() || !homeFeedCaliber) return
        if (coldSegmentDiaryDone && coldGateReleased) return
        if (feedPageIndex != 0) return
        val head = homeItems.firstOrNull() ?: return
        if (feedVariants[head.id]?.isNotEmpty() == true) return
        feedCurrentId = head.id; feedPageItemId = head.id; lastFeedIndex = 0
        feedWantedIds = setOf(head.id)
        resolveFeed(head, highPriority = true, priority = 0)
    }

    /** 切分类/切源/切网格：feed 取流链全回收，不占池。 */
    private fun cancelAllFeedJobs() {
        val ids = feedJobs.keys.toList()
        for (id in ids) {
            feedJobs.remove(id)?.first?.cancel()
            if (id != playDramaId) cancelInFlightIfSoleWaiter("$id#0")
        }
        feedWantedIds = emptySet()
        feedLoadingIds = emptySet()
    }




    fun retryFeed(drama: UiDrama) {
        variantCache.remove("${drama.id}#0")
        feedVariants = feedVariants - drama.id
        feedErrors = feedErrors - drama.id
        resolveFeed(drama, force = true, highPriority = true)
    }

    /**
     * 275 落盘流低优先重验：门开后对当前窗口（当前+下两条）
     * 中落盘龄超变体 TTL 的流强制重取。当前条只更新缓存/
     * 落盘、不换正在播的列表（换了会重建播放器重缓冲）；
     * 下两条直接发布新流。失败保留旧流不报错，滑到播放
     * 真失败再走重试链。
     */
    private fun revalidateFeedWindow() {
        if (!coldGateReleased || isLoginInProgress()) return
        val index = homeItems.indexOfFirst { it.id == feedCurrentId }
        if (index < 0) return
        val now = System.currentTimeMillis()
        for (offset in 0..2) {
            val drama = homeItems.getOrNull(index + offset) ?: continue
            val savedAt = streamSavedAt[drama.id] ?: continue
            if (!feedVariants.containsKey(drama.id)) continue
            if (now - savedAt < VARIANT_TTL_MS) continue
            resolveFeed(
                drama, highPriority = false, revalidate = true,
                priority = 3,
            )
        }
    }

    private fun resolveFeed(
        drama: UiDrama,
        force: Boolean = false,
        highPriority: Boolean = true,
        revalidate: Boolean = false,
        priority: Int = if (highPriority) 0 else 2,
    ): Job? {
        // 登录让路总闸：非当前条预载/重验/竞速外圈一律不
        // 入闸（不记 loading、不记失败），登录结束按当前页
        // 重开窗口自然补上；当前条与用户手动重试（force）照常
        if (isLoginInProgress() && !highPriority && !force) {
            return null
        }
        // 364 源冷却期自动取流停（预载/重验/竞速/当前条
        // 自动重试真打官方接口，可能加深风控）；用户手动
        // 重试 force 照常。到期探活刷新后窗口自然补取。
        if (!force && sourceCooldownRemainingMs() > 0) {
            return null
        }
        if (!force && !revalidate &&
            feedVariants.containsKey(drama.id)
        ) return null
        val existing = feedJobs[drama.id]
        if (existing != null && existing.first.isActive) {
            // 低优先排队中的任务升为当前页：取消重发高优先，
            // 不等它排在别人后面（重验任务不升：当前条正播
            // 落盘流，重验只更新缓存，取消重发反而抢当前）
            if (highPriority && !existing.second && !revalidate) {
                existing.first.cancel()
                feedJobs.remove(drama.id)
            } else {
                // 285 已排队链随距离变近升闸优先级
                boostResolveSlot("${drama.id}#0", priority)
                return existing.first
            }
        }
        if (!revalidate) feedLoadingIds = feedLoadingIds + drama.id
        val startedAt = System.currentTimeMillis()
        if (highPriority && !revalidate && coldResolveStartAt == 0L &&
            drama.id == coldHeadId
        ) {
            coldResolveStartAt = startedAt
        }
        val job = scope.launch {
            try {
                val variants = resolveVariants(
                    drama, 0, force || revalidate,
                    probe = false,
                    tag = when {
                        revalidate -> "feed流重验"
                        highPriority -> "feed当前"
                        else -> "feed预载下一条"
                    },
                    // 当前页失败/超时自动重试一次；预载/重验
                    // 不重试免占池，滑到变当前时自然升优先重取
                    retryOnce = highPriority && !revalidate,
                    priority = priority,
                )
                // 369 外部播放源不在 feed 内播：不发布变体、
                // 不落流池，提示点开详情走官方 App
                if (variants.any { it.isExternalOrWeb }) {
                    // 外部条不拖冷启动门/竞速窗口
                    releaseColdGate("外部播放条")
                    if (drama.id in feedWantedIds || force) {
                        feedErrors = feedErrors +
                            (drama.id to "官方网页播放：点开详情选集")
                    }
                    return@launch
                }
                streamSavedAt[drama.id] = System.currentTimeMillis()
                if (highPriority && !revalidate &&
                    drama.id == coldHeadId
                ) {
                    coldResolveDoneAt = System.currentTimeMillis()
                }
                if (drama.id in feedWantedIds || force) {
                    // 重验当前条不发布：正在播的列表换掉会
                    // 重建播放器；新流已进 variantCache+落盘
                    if (!(revalidate && drama.id == feedCurrentId)) {
                        feedVariants =
                            feedVariants + (drama.id to variants)
                    }
                    if (drama.id in feedErrors) feedErrors = feedErrors - drama.id
                }
                scheduleFeedPoolSave()
                // 285 竞速先到先播（首条先到则结束竞速回收）
                DiaryStore.add(
                    "feed取流${
                        when {
                            revalidate -> "重验"
                            highPriority -> "当前"
                            else -> "预载"
                        }
                    }耗时：《${drama.title}》" +
                        "${System.currentTimeMillis() - startedAt}ms",
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 364 取流命中风控文案立闸，停后续自动取流；
                // 记账认该剧所属源，旧源迟到失败不误记新源
                noteSourceCooldown(
                    e,
                    drama.source.ifEmpty {
                        moduleStore.currentSourceId
                    },
                )
                if (!revalidate &&
                    (drama.id in feedWantedIds || force)
                ) {
                    feedErrors =
                        feedErrors + (drama.id to (e.message ?: "取流失败"))
                }
                // 当前条取流终局失败：放独占门，后台别陪等；
                // 分段日记记未出首帧（竞速未决时等候选）
                if (highPriority && !revalidate &&
                    drama.id == feedCurrentId
                ) {
                    releaseColdGate("当前取流失败")
                    if (drama.id == coldHeadId) {
                        logColdSegment("取流失败")
                    }
                }
            } finally {
                if (drama.id in feedLoadingIds) feedLoadingIds = feedLoadingIds - drama.id
                if (feedJobs[drama.id]?.first === coroutineContext[Job]) {
                    feedJobs.remove(drama.id)
                }
            }
        }
        feedJobs[drama.id] = job to highPriority
        return job
    }

    // MARK: - 历史 / 收藏

    fun recordProgress(
        drama: UiDrama,
        chapterIndex: Int,
        positionMs: Long,
        durationMs: Long,
        // 播放页/小窗/点集的真观看=true：用户实际在看
        // 这一集，集号必须落历史，不许被「只进不退」
        // 守卫拦掉（旧条目集号虚高/共用源更远时，
        // 看到第18集历史永远不更新即此因）。推荐流
        // 恒记第1集走默认 false，仍受守卫防覆盖。
        explicitChapter: Boolean = false,
    ) {
        if (positionMs < 0 || chapterIndex < 0) return
        if (!settings.recordHistory || settings.privacyMode) {
            // 516 写入被开关拦必须留痕：此前静默返回，
            // 历史全断无从定位（隐私模式关掉后
            // recordHistory 不恢复即此坑）
            DiaryStore.add(
                "历史写入被拦：《${drama.title}》" +
                    "记录开关=${settings.recordHistory} " +
                    "隐私模式=${settings.privacyMode}",
            )
            return
        }
        // 423 进度只前进：点回旧集的 0 位不顶掉已看
        // 到的更后集进度
        val existing = historyStore.bestProgressEntry(
            drama.id, drama.title,
            drama.source.ifEmpty { moduleStore.currentSourceId },
        )
        // 进度只进不退：推荐流恒记第 1 集不许覆盖
        // 已看到的更后集；退页先 release 后 dispose
        // 回报的 0 位不许把同集进度清零
        if (existing != null &&
            existing.episodeIndex > chapterIndex &&
            // 真观看照记当前集（含切集即记的 0 位）；
            // 只有推荐流恒记第1集受此守卫
            !explicitChapter
        ) {
            return
        }
        if (existing != null && positionMs == 0L &&
            existing.episodeIndex == chapterIndex &&
            existing.position > 0.0
        ) {
            return
        }
        // 推荐流恒记第1集小位置不许把同集已看进度
        // 顶回去（真观看拖回旧位 explicit 照记）
        if (!explicitChapter && existing != null &&
            existing.episodeIndex == chapterIndex &&
            positionMs < existing.position * 1000
        ) {
            return
        }
        val label = chaptersRaw[drama.id]?.getOrNull(chapterIndex)?.episodeLabel
            ?: (chapterIndex + 1).toString()
        historyStore.record(
            HistoryEntry(
                dramaId = drama.id,
                // 本地修复（未发版）：源为空时 isVisible
                // 认不可见、历史整条不显示，补当前源
                source = drama.source.ifEmpty {
                    moduleStore.currentSourceId
                },
                sourceId = sourceIdOf(drama),
                title = drama.title,
                coverURL = drama.coverUrl,
                totalEpisodes = drama.totalEpisodes,
                episodeIndex = chapterIndex,
                episodeLabel = label,
                position = positionMs / 1000.0,
                duration = durationMs / 1000.0,
                updatedAt = System.currentTimeMillis(),
            ),
            localExplicit = true,
        )
        // 历史集号变化留日记痕迹（此前零痕迹，历史
        // 不更新无从定位写入/显示哪环断）；同集周期
        // 落盘不记，免刷爆环形缓冲
        if (existing == null ||
            existing.episodeIndex != chapterIndex
        ) {
            DiaryStore.add(
                "历史进度写入：《${drama.title}》" +
                    "第${chapterIndex + 1}集 " +
                    "位置=${positionMs}ms 源=${drama.source}",
            )
        }
        // 374 流畅：publishHistory 是主线程全表排序+映射（上限
        // 1000 条），连滑每页都发会卡落定帧；进度路径 600ms
        // 合并防抖只发一次，收藏/删除等显式操作仍立即发布
        publishHistoryJob?.cancel()
        publishHistoryJob = scope.launch {
            delay(600)
            publishHistory()
        }
        // 6.6：进度落盘后防抖推送给所属模块（模块未实现 pushHistory
        // 时静默无-op，见 pushHistoryBlocking）
        scheduleHistoryPush(drama.source.ifEmpty { moduleStore.currentSourceId })
        // 设备实时心跳：播放进度/切集即时上报
        // （防抖在 DeviceHeartbeat 内，只连自有服务器）
        DeviceHeartbeat.notePlayback(
            source = drama.source,
            title = drama.title,
            episode = label,
            positionSec = positionMs / 1000.0,
            playing = true,
        )
        scheduleLvguoSync()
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

    /**
     * 390 追剧自动收藏：确保已收藏（已收藏不动、不取消）。
     * 收藏走既有 historyStore.favoriteEntry，按源隔离
     * （dramaId 含源前缀），并同步模块+绿果自有账号。
     */
    private fun ensureFavorite(
        dramaId: String, source: String, sourceId: String,
        title: String, coverUrl: String, totalEpisodes: Int,
        force: Boolean = false,
    ) {
        if (historyStore.isFavorite(dramaId)) return
        // 删除/取消收藏防复活：启动补收藏与源追剧同步
        // 不许把用户删掉的历史/取消的收藏推回来；
        // 用户明确点追剧（force）才复活
        // 取消收藏墓碑在时启动补收藏/源追剧同步
        // 不许复活（旧版条目还在就不查墓碑，追剧
        // 剧取消收藏后每次重启都被补回来）
        if (!force &&
            (dramaId in historyStore.favoriteTombstones ||
                (historyStore.entryFor(dramaId) == null &&
                    dramaId in historyStore.tombstones))
        ) {
            return
        }
        historyStore.favoriteEntry(
            HistoryEntry(
                dramaId = dramaId,
                source = source.ifEmpty {
                    moduleStore.currentSourceId
                },
                sourceId = sourceId,
                title = title,
                coverURL = coverUrl,
                totalEpisodes = totalEpisodes,
                updatedAt = System.currentTimeMillis(),
            ),
        )
        publishHistory()
        scheduleHistoryPush(
            source.ifEmpty { moduleStore.currentSourceId },
        )
        scheduleLvguoSync()
    }

    fun toggleFavorite(drama: UiDrama) {
        if (isFavorite(drama)) {
            // 506 取消收藏跨勾选源逐条摘标记+墓碑；
            // 本源无条目（只共用源收藏）也能清干净
            historyStore.setFavorite(drama.id, false, touch = true)
            historyStore.setFavoriteSharedByTitle(
                drama.title,
                drama.source.ifEmpty {
                    moduleStore.currentSourceId
                },
                favorite = false,
            )
        } else {
            historyStore.favoriteEntry(
                HistoryEntry(
                    dramaId = drama.id,
                    // 源为空时收藏条目不可见（同
                    // recordProgress 本地修复口径）
                    source = drama.source.ifEmpty {
                        moduleStore.currentSourceId
                    },
                    sourceId = sourceIdOf(drama),
                    title = drama.title,
                    coverURL = drama.coverUrl,
                    totalEpisodes = drama.totalEpisodes,
                    updatedAt = System.currentTimeMillis(),
                )
            )
        }
        publishHistory()
        // 收藏改动同步给模块（更新时间戳后回推，模块按新旧合并；
        // 不推的话下一轮同步会被账号侧旧收藏状态顶掉）
        scheduleHistoryPush(drama.source.ifEmpty { moduleStore.currentSourceId })
        scheduleLvguoSync()
    }

    fun isFavorite(dramaId: String): Boolean = historyStore.isFavorite(dramaId)

    /** 506 详情续播条目：本源条目优先，无本源条目
     *  时同键勾选源合并条目（进度已取最大）也可续。 */
    fun historyItemFor(drama: UiDrama): UiHistoryItem? {
        historyItems.firstOrNull {
            it.drama.id == drama.id
        }?.let { return it }
        val source = drama.source.ifEmpty {
            moduleStore.currentSourceId
        }
        val shared = effectiveSharedSources()
        if (source !in shared) {
            return null
        }
        val key = SharedLibrary.normalizeTitle(drama.title)
        if (key.isEmpty()) return null
        return historyItems.firstOrNull {
            it.source in shared &&
                SharedLibrary.normalizeTitle(it.drama.title) ==
                key
        }
    }

    /**
     * 507 共用源自适应起播选优（一期）：当前源在
     * 勾选集且同键共用源有原始条目时，比较健康分
     * （取流成功率+速度记账）；异源明显更优（高
     * 15 分且本源低于 70）才换源起播，进度走合并
     * 最大值续播。未勾选源永不参与。详情页选集属
     * 原源、卡顿中途跨源切备线为二期，本期只在
     * 历史/收藏继续播入口选优（选集可合成占位）。
     */
    fun preferredSharedDrama(
        drama: UiDrama, chapterIndex: Int,
    ): UiDrama {
        val source = drama.source.ifEmpty {
            moduleStore.currentSourceId
        }
        val shared = effectiveSharedSources()
        if (source !in shared) return drama
        val key = SharedLibrary.normalizeTitle(drama.title)
        if (key.isEmpty()) return drama
        val currentScore = sourceHealth.score(source)
        if (currentScore >= 70) return drama
        val best = historyStore.entries
            .filter {
                it.source in shared && it.source != source &&
                    it.resolvedSharedKey == key &&
                    (it.totalEpisodes == 0 ||
                        it.totalEpisodes > chapterIndex)
            }
            .maxByOrNull { sourceHealth.score(it.source) }
            ?: return drama
        val bestScore = sourceHealth.score(best.source)
        if (bestScore < currentScore + 15) return drama
        DiaryStore.add(
            "共用源起播选优：《${drama.title}》$source" +
                "(健康$currentScore)→${best.source}" +
                "(健康$bestScore)，进度共用续播",
        )
        return best.toDramaItem().toUi(watched = true)
    }

    /** 506 共用口径星标：同键勾选源任一收藏即收藏。 */
    fun isFavorite(drama: UiDrama): Boolean =
        historyStore.isFavoriteShared(
            drama.id, drama.title,
            drama.source.ifEmpty { moduleStore.currentSourceId },
        )

    fun deleteHistory(item: UiHistoryItem) =
        deleteHistoryItems(listOf(item))

    /** 多选删除历史：逐条 remove 写逐条墓碑，
     *  发布/排同步只一次，逐源官方回推+绿果总账本
     *  同步；不要一键清空。 */
    fun deleteHistoryItems(items: List<UiHistoryItem>) {
        if (items.isEmpty()) return
        val sources = LinkedHashSet<String>()
        for (item in items.distinctBy { it.drama.id }) {
            // 合并条目删除传播到共用源同伴，官方
            // 回推也要逐源推，不只推合并条目所在源
            historyStore.counterpartEntries(item.drama.id)
                .forEach { sources.add(it.source) }
            historyStore.remove(item.drama.id)
            sources.add(
                item.source.ifEmpty {
                    moduleStore.currentSourceId
                },
            )
        }
        publishHistory()
        sources.filter { it.isNotEmpty() }
            .forEach { scheduleHistoryPush(it) }
        scheduleLvguoSync()
        message = "已删除 ${items.size} 条历史"
    }

    /** 423 批量删除入口（同 deleteHistoryItems，
     *  逐条墓碑一份实现不重复）。 */
    fun deleteHistoryBatch(items: List<UiHistoryItem>) =
        deleteHistoryItems(items)

    /** 多选取消收藏：逐条摘标记刷新时间+逐条收藏
     *  墓碑，发布/排同步只一次，不删观看进度、
     *  不要一键清空。 */
    fun unfavoriteHistoryItems(items: List<UiHistoryItem>) {
        if (items.isEmpty()) return
        val sources = LinkedHashSet<String>()
        for (item in items.distinctBy { it.drama.id }) {
            historyStore.counterpartEntries(item.drama.id)
                .forEach { sources.add(it.source) }
            historyStore.setFavorite(
                item.drama.id, false, touch = true,
            )
            sources.add(
                item.source.ifEmpty {
                    moduleStore.currentSourceId
                },
            )
        }
        publishHistory()
        sources.filter { it.isNotEmpty() }
            .forEach { scheduleHistoryPush(it) }
        scheduleLvguoSync()
        message = "已取消收藏 ${items.size} 条"
    }

    /** 423 批量取消收藏入口（同
     *  unfavoriteHistoryItems，一份实现不重复）。 */
    fun unfavoriteBatch(items: List<UiHistoryItem>) =
        unfavoriteHistoryItems(items)

    /** 有效共用勾选集：18+ 源即使被旧设置/备份
     *  导入勾选也不进共用（设置页列表已排除，
     *  落盘值本身也要守 18+ 隔离红线）。未安装源
     *  manifest 为空保留（默认勾选装好后生效）。 */
    fun activeGroupMemberSet(): Set<String> =
        effectiveSharedSources()

    private fun effectiveSharedSources(): Set<String> =
        // 527 共用口径=当前合并分组全体成员（自动选最佳
        // 线路/画质/历史收藏合并同此集），18+ 仍隔离
        activeGroupMembers().filter {
            manifestFor(it)?.adult != true
        }.toSet()

    private fun publishHistory() {
        // 374 显式发布作废待发防抖，防 600ms 内重复全表发布
        publishHistoryJob?.cancel()
        publishHistoryJob = null
        // 506 共用口径发布：勾选集以落盘设置为准注入
        // store（墓碑传播范围），展示只发当前源可见且
        // 同键合并后的一条——首页网格/历史/收藏三处
        // 共用同一份 historyItems，未勾选异源绝不串入，
        // 勾选源换源可见。原始条目全量保留在 store，
        // 同步/删除仍按原始条目逐条走。
        historyStore.sharedSources = effectiveSharedSources()
        val groupMembers = effectiveSharedSources()
        // 旧单源条目按所属分组归队（分组一优先）；不属
        // 任一组的旧条目只在「绿果视频」组兜底可见不丢
        val groupEntries = historyStore.entries.filter { e ->
            val g = SourceGroups.groupOfSource(
                e.source, settings.groupVideoSources,
                settings.groupShortSources,
            )
            g == SourceGroups.normalizeGroup(
                settings.activeSourceGroup,
            ) || (g == null &&
                SourceGroups.normalizeGroup(
                    settings.activeSourceGroup,
                ) == SourceGroups.VIDEO)
        }
        val moduleNames = moduleStore.modules
            .associate { it.id to it.name }
        // 当前源未就绪/被卸载时不整表隐藏：回退最近
        // 一条历史的源，数据在 store 里不许假装全丢
        val displaySource = groupMembers.firstOrNull()
            ?: moduleStore.currentSourceId
        historyItems = SharedLibrary.mergeForDisplay(
            groupEntries,
            displaySource,
            groupMembers.ifEmpty { setOf(displaySource) },
        ).map { entry ->
            UiHistoryItem(
                drama = entry.toDramaItem().toUi(watched = true),
                chapterTitle = if (entry.episodeLabel.isNotEmpty()) {
                    "第 ${entry.episodeLabel} 集"
                } else {
                    ""
                },
                chapterIndex = entry.episodeIndex,
                positionMs = (entry.position * 1000).toLong(),
                durationMs = (entry.duration * 1000).toLong(),
                updatedAt = entry.updatedAt,
                favoriteUpdatedAt = entry.favoriteUpdatedAt,
                favorite = entry.favorite,
                source = entry.source,
                // 源名显示：三平台源显本家名；511 变换
                // 后仍剩的无平台段旧条目标爱优腾
                // 527 历史/收藏只显分组名不显源名
                sourceName = SourceGroups.nameOf(
                    settings.activeSourceGroup,
                ),
                episodeNumber = entry.episodeNumber,
                totalEpisodes = entry.totalEpisodes,
                finished = entry.finished,
            )
        }
        favorites = historyItems.filter { it.favorite }
            .map { it.drama }
    }

    fun toggleHistoryFavorite(item: UiHistoryItem) {
        val sources = historyStore
            .counterpartEntries(item.drama.id)
            .map { it.source }.toSet()
        historyStore.setFavorite(item.drama.id, !item.favorite, touch = true)
        publishHistory()
        (sources + item.drama.source.ifEmpty {
            moduleStore.currentSourceId
        }).filter { it.isNotEmpty() }
            .forEach { scheduleHistoryPush(it) }
        // 423 取消/加收藏都要推自有总账本，不等下次变更
        scheduleLvguoSync()
    }

    // MARK: - 设置持久化

    fun updateSettings(next: UiSettings) {
        // 整包批量落盘：约 70 个键只序列化写一次，
        // 未变键跳过（SettingsStore 增量+防抖）
        settingsStore.batch { updateSettingsNow(next) }
    }

    private fun updateSettingsNow(nextIn: UiSettings) {
        // 隐私模式开着时记录历史强制关（设置页已联动，
        // 这里守门防整包回写把 recordHistory 又打开）
        val next = when {
            nextIn.privacyMode && nextIn.recordHistory ->
                nextIn.copy(recordHistory = false)
            // 516 隐私模式关掉必须恢复记录：旧版关隐私
            // 不恢复 recordHistory，写入链永久全断，
            // 新观看不产生记录、进度一点不更新
            !nextIn.privacyMode && settings.privacyMode ->
                nextIn.copy(recordHistory = true)
            else -> nextIn
        }
        if (next.youthMode && !settings.youthMode &&
            manifestFor(moduleStore.currentSourceId)
                ?.adult == true
        ) {
            message = "青少年模式已开启：当前是成人源，封面全部模糊，" +
                "请切到非成人源"
        }
        settings = next.copy(versionText = VERSION_TEXT)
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
        settingsStore.put("tvHomeGrid", next.tvHomeGrid)
        settingsStore.put(
            "tvHomeLayout",
            next.tvHomeLayout.takeIf {
                it in listOf("grid", "rows")
            } ?: "grid",
        )
        // TV 外观四键：写前收口到合法档位，脏值不落盘
        settingsStore.put(
            "tvThemeMode",
            if (next.tvThemeMode == "light") "light" else "dark",
        )
        settingsStore.put(
            "tvFontScale",
            when {
                next.tvFontScale < 0.95f -> 0.9
                next.tvFontScale < 1.075f -> 1.0
                next.tvFontScale < 1.225f -> 1.15
                else -> 1.3
            },
        )
        settingsStore.put(
            "tvGridDensity",
            next.tvGridDensity.takeIf {
                it in listOf("compact", "standard", "large")
            } ?: "standard",
        )
        settingsStore.put("tvShowQualityBadge", next.tvShowQualityBadge)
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
        // 代理 iOS 键名（resource-settings 口径）
        settingsStore.put("proxyMode", next.proxyMode)
        settingsStore.put("proxyUrl", next.proxyUrl)
        val sourceProxies = JSONObject()
        next.sourceProxyModes.forEach { (id, mode) ->
            if (mode != "follow") {
                val entry = JSONObject().put("mode", mode)
                if (mode == "manual") {
                    entry.put("url", next.sourceProxyUrls[id] ?: "")
                }
                sourceProxies.put(id, entry)
            }
        }
        settingsStore.put("sourceProxies", sourceProxies.toString())
        settingsStore.put("downloadWifiOnly", next.downloadWifiOnly)
        settingsStore.put("wifiOnlyDownloads", next.downloadWifiOnly)
        settingsStore.put(
            "downloadConcurrency",
            if (next.downloadConcurrency in 1..6) {
                next.downloadConcurrency
            } else {
                2
            },
        )
        settingsStore.put("downloadBySource", next.downloadBySource)
        settingsStore.put(
            "downloadQuality",
            if (next.downloadQuality in listOf(0, 1080, 720, 480)) {
                next.downloadQuality
            } else {
                0
            },
        )
        settingsStore.put("includeVip", next.includeVip)
        settingsStore.pureBlack = next.pureBlack
        settingsStore.themeColorName = next.themeColor
        settingsStore.displayMode = next.displayMode
        settingsStore.put(
            "screenOrientation",
            next.screenOrientation.takeIf {
                it in listOf("auto", "portrait", "landscape")
            } ?: "portrait",
        )
        settingsStore.put("followSystemColor", next.followSystemColor)
        settingsStore.put("hapticFeedback", next.hapticFeedback)
        LvHaptics.enabled = next.hapticFeedback
        settingsStore.put(
            "hapticIntensity", next.hapticIntensity.toDouble(),
        )
        LvHaptics.intensity = next.hapticIntensity
        // 外观三件套 + 封面模糊（iOS AppearanceStore 键名/口径）
        settingsStore.put("historyTab", next.historyTab)
        settingsStore.put("launchOnFavorites", next.launchOnFavorites)
        settingsStore.put("blurCoversButton", next.blurCoversButton)
        settingsStore.put("blurCoversLaunch", next.blurCoversLaunch)
        settingsStore.put("blurAllCovers", next.blurAllCovers)
        // 496 跟进iOS设置持久化。首页形态不在整包设置里：
        // 每模块值只走 setModuleHomeMode/updateHomeMode，
        // 改其它设置绝不无条件翻 homeMode
        settingsStore.put("homeRandom", next.homeRandom)
        settingsStore.put("homeCarousel", next.homeCarousel)
        settingsStore.put("homeLongPressDislike", next.homeLongPressDislike)
        settingsStore.put("pullRefreshBatch", next.pullRefreshBatch)
        settingsStore.put("pushEnabled", next.pushEnabled)
        settingsStore.put("sleepTimerMin", next.sleepTimerMin)
        settingsStore.put("youthMode", next.youthMode)
        settingsStore.put("eyeCare", next.eyeCare)
        settingsStore.put("volumeBalance", next.volumeBalance)
        settingsStore.put("privacyMode", next.privacyMode)
        settingsStore.put("trafficWarn", next.trafficWarn)
        settingsStore.put("downloadNotify", next.downloadNotify)
        settingsStore.put("fontScaleChoice", next.fontScaleChoice)
        settingsStore.put("gridDensity", next.gridDensity)
        settingsStore.put("showQualityBadge", next.showQualityBadge)
        // 506 共用勾选变更：落盘+注入 store+立即重发
        // 合并视图（勾选合并/取消拆分，条目不删）+日记留痕
        if (settingsStore.sharedHistorySources !=
            next.sharedHistorySources
        ) {
            DiaryStore.add(
                "共用历史与收藏勾选变更：" +
                    next.sharedHistorySources
                        .sorted().joinToString(",")
                        .ifEmpty { "（无，全部隔离）" } +
                    "；未勾选源历史不串入当前源首页/历史/收藏",
            )
        }
        settingsStore.sharedHistorySources =
            next.sharedHistorySources
        settingsStore.put(
            "activeSourceGroup",
            SourceGroups.normalizeGroup(next.activeSourceGroup),
        )
        settingsStore.put(
            "groupVideoSources",
            JSONArray(next.groupVideoSources).toString(),
        )
        settingsStore.put(
            "groupShortSources",
            JSONArray(next.groupShortSources).toString(),
        )
        settingsStore.put(
            "superResolutionSharpen", next.superResolutionSharpen,
        )
        settingsStore.put(
            "bufferTier",
            next.bufferTier.takeIf {
                it in listOf("auto", "fast", "balanced", "deep")
            } ?: "auto",
        )
        com.lvguo.video.playback.PlaybackTuning.bufferTier =
            next.bufferTier
        com.lvguo.video.playback.PlaybackTuning
            .superResolutionSharpen = next.superResolutionSharpen
        settingsStore.put("remuxPriority", next.remuxPriority)
        settingsStore.put(
            "dolbyPassthrough", next.dolbyPassthrough,
        )
        com.lvguo.video.playback.PlaybackTuning.remuxPriority =
            next.remuxPriority
        com.lvguo.video.playback.PlaybackTuning
            .dolbyPassthrough = next.dolbyPassthrough
        historyStore.sharedSources = effectiveSharedSources()
        publishHistory()
        applyVolumeBalance(next.volumeBalance)
        downloadStore.wifiOnly = next.downloadWifiOnly
        downloadStore.maxConcurrent = next.downloadConcurrency
        downloadStore.bySource = next.downloadBySource
        applyProxySettings(next)
        if (!next.downloadWifiOnly) downloadStore.pump()
    }

    private fun readSourceProxies(): Map<String, Pair<String, String>> {
        val text = settingsStore.getString("sourceProxies", "")
        if (text.isBlank()) return emptyMap()
        val obj = runCatching { JSONObject(text) }.getOrNull()
            ?: return emptyMap()
        val out = LinkedHashMap<String, Pair<String, String>>()
        obj.keys().forEach { id ->
            val entry = obj.optJSONObject(id) ?: return@forEach
            val mode = entry.optString("mode", "follow")
                .takeIf { it in listOf("auto", "direct", "manual") }
                ?: return@forEach
            out[id] = mode to if (mode == "manual") {
                entry.optString("url", "")
            } else {
                ""
            }
        }
        return out
    }

    /** 同步代理快照（改完不用重启，同 iOS generation 机制）。 */
    private fun applyProxySettings(next: UiSettings) {
        ProxySettings.configure(
            ProxySettings.Entry(next.proxyMode, next.proxyUrl),
            next.sourceProxyModes.mapValues { (id, mode) ->
                ProxySettings.Entry(mode, next.sourceProxyUrls[id] ?: "")
            },
        )
    }

    /** 下载画质选择（5.8）：精确匹配，否则不高于指定值的最高档。 */
    private fun pickDownloadVariant(
        variants: List<UiVariant>,
    ): UiVariant? {
        val playable = variants.filter { !it.isExternalOrWeb }
        if (playable.isEmpty()) return null
        val quality = settings.downloadQuality
        if (quality == 0) {
            return playable.firstOrNull { it.isDefault }
                ?: playable.firstOrNull()
        }
        return playable.firstOrNull { it.quality == quality }
            ?: playable.filter { it.quality in 1..quality }
                .maxByOrNull { it.quality }
            ?: playable.filter { it.quality > 0 }
                .minByOrNull { it.quality }
            ?: playable.firstOrNull { it.isDefault }
            ?: playable.firstOrNull()
    }

    private fun episodeSaveBase(
        drama: UiDrama,
        chapterIndex: Int,
    ): String {
        val chapter = chaptersRaw[drama.id]?.getOrNull(chapterIndex)
        val label = chapter?.episodeLabel
            ?.ifEmpty { (chapterIndex + 1).toString() }
            ?: (chapterIndex + 1).toString()
        val season = chapter?.season?.trim()?.toIntOrNull()
            ?.takeIf { it > 0 }
        val title = DownloadStore.sanitizeFileName(drama.title)
            .ifEmpty {
                DownloadStore.sanitizeFileName(chapter?.title ?: "")
            }
        if (title.isEmpty()) return ""
        return if (season != null) {
            "$title-第${season}季-第${label}集"
        } else {
            "$title-第${label}集"
        }
    }

    private fun isVipChapter(dramaId: String, chapterIndex: Int): Boolean {
        // 426 vip 标记多口径：章节 vip/isVip/locked 任一
        // 为真，或整剧 vip（章节表未拉到时靠剧级标记，
        // 防详情竞态下试看流漏过过滤）
        fun flag(raw: org.json.JSONObject?): Boolean {
            if (raw == null) return false
            return listOf(
                "vip", "isVip", "locked", "isLocked",
                "unlockRequired",
            ).any { k ->
                raw.opt(k) == true ||
                    raw.optString(k) == "true" ||
                    raw.optInt(k) == 1
            }
        }
        val chapter = chaptersRaw[dramaId]
            ?.getOrNull(chapterIndex)?.raw
        if (flag(chapter)) return true
        // 章节表未拉到时认详情选集 rawJson 里的 vip
        val uiRaw = if (detailDrama?.id == dramaId) {
            detailChapters.getOrNull(chapterIndex)?.rawJson
        } else {
            null
        }
        return flag(
            uiRaw?.let {
                runCatching { org.json.JSONObject(it) }
                    .getOrNull()
            },
        )
    }

    private fun readGroupSources(
        key: String, fallback: List<String>,
    ): List<String> {
        val raw = settingsStore.getString(key, "")
        if (raw.isBlank()) return fallback
        val parsed = runCatching {
            val a = JSONArray(raw)
            (0 until a.length()).mapNotNull {
                a.optString(it).ifEmpty { null }
            }
        }.getOrDefault(emptyList())
        return parsed.ifEmpty { fallback }
    }

    private fun readSettings(): UiSettings {
        // 封面模糊读入（iOS AppearanceStore 口径）：historyTab 默认开、
        // blurAllCovers 默认开、blurCoversLaunch 默认 off（旧键
        // blurCoversOnLaunch=true 迁移为 all）。
        // 旧版 Android 只有一个「模糊封面」总开关，写在 blurAllCovers
        // 键上：它为 true 且新键从未写过 = 旧开关开着，迁移为
        // 显示眼睛按钮 + 开屏全部模糊，保住原可见行为（load 时落盘）。
        val storedLaunch = settingsStore.getString("blurCoversLaunch", "")
        val legacyBlurOn = settingsStore.getBoolean("blurAllCovers", false) &&
            !settingsStore.getBoolean("blurCoversButton", false) &&
            storedLaunch.isEmpty()
        blurLegacyMigrated = legacyBlurOn
        val blurButton = legacyBlurOn ||
            settingsStore.getBoolean("blurCoversButton", false)
        val blurLaunch = when {
            legacyBlurOn -> "all"
            storedLaunch in listOf("off", "adult", "all") -> storedLaunch
            settingsStore.getBoolean("blurCoversOnLaunch", false) -> "all"
            else -> "off"
        }
        // 从未配置过新方案（按钮/开屏键都没写过）时 blurAllCovers
        // 按 iOS 默认开，不被旧版默认写入的 false 误关
        val blurAll = if (!blurButton && storedLaunch.isEmpty()) {
            true
        } else {
            settingsStore.getBoolean("blurAllCovers", true)
        }
        return UiSettings(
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
        // 隐私模式开着时历史强制不记（旧存档两键同开也收口）
        // 516 一次性恢复：隐私关着却被旧版联动把
        // recordHistory 永久关死的存档，恢复记录一次；
        // 之后用户手动关记录照旧尊重
        recordHistory = run {
            val privacy = settingsStore.getBoolean("privacyMode")
            val stored = settingsStore.getBoolean("recordHistory", true)
            if (!privacy && !stored &&
                !settingsStore.getBoolean("historyRestored516")
            ) {
                settingsStore.put("historyRestored516", true)
                settingsStore.put("recordHistory", true)
                true
            } else {
                stored && !privacy
            }
        },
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
        // TV 默认开（内置令牌全自动）；手机默认关，存量值优先
        diaryUploadEnabled = settingsStore.getBoolean(
            "diaryUploadEnabled", tvDevice,
        ),
        tvHomeGrid = settingsStore.getBoolean("tvHomeGrid", true),
        // 新键缺失时迁移：旧版选行式（tvHomeGrid=false）
        // 保留行式，其余进 CatTV 沉浸新默认
        // 老板定 TV 首页用原来的：存量 cattv 沉浸一律
        // 迁回原网格，行式保留；新装默认网格
        tvHomeLayout = settingsStore
            .getString("tvHomeLayout", "")
            .let { if (it == "rows") "rows" else "grid" }
            .also { migrated ->
                // 10123 强制落盘：存量 cattv 不只读入迁，
                // 写回网格防同步/备份把沉浸带回来
                if (settingsStore.getString("tvHomeLayout", "") != migrated) {
                    settingsStore.put("tvHomeLayout", migrated)
                }
            },
        tvThemeMode = settingsStore.getString("tvThemeMode", "dark")
            .takeIf { it == "light" } ?: "dark",
        // 字号读入吸附到四档，旧值/脏值不带出任意倍率
        tvFontScale = settingsStore.getDouble("tvFontScale", 1.0)
            .let { stored ->
                when {
                    stored < 0.95 -> 0.9f
                    stored < 1.075 -> 1.0f
                    stored < 1.225 -> 1.15f
                    else -> 1.3f
                }
            },
        tvGridDensity = settingsStore
            .getString("tvGridDensity", "standard")
            .takeIf { it in listOf("compact", "standard", "large") }
            ?: "standard",
        tvShowQualityBadge = settingsStore
            .getBoolean("tvShowQualityBadge", false),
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
        proxyMode = settingsStore.getString("proxyMode", "")
            .takeIf { it in listOf("auto", "direct", "manual") }
            ?: if (settingsStore.getBoolean("proxyEnabled") &&
                settingsStore.getString("proxyAddress", "").isNotBlank()
            ) {
                "manual"
            } else {
                "auto"
            },
        proxyUrl = settingsStore.getString("proxyUrl", "")
            .ifEmpty { settingsStore.getString("proxyAddress", "") },
        sourceProxyModes = readSourceProxies().mapValues { it.value.first },
        sourceProxyUrls = readSourceProxies().mapValues { it.value.second },
        downloadWifiOnly = settingsStore.getBoolean(
            "wifiOnlyDownloads",
            settingsStore.getBoolean("downloadWifiOnly", false),
        ),
        downloadConcurrency = settingsStore
            .getInt("downloadConcurrency", 2)
            .takeIf { it in 1..6 } ?: 2,
        downloadBySource = settingsStore.getBoolean("downloadBySource"),
        downloadQuality = settingsStore.getInt("downloadQuality", 0)
            .takeIf { it in listOf(0, 1080, 720, 480) } ?: 0,
        includeVip = settingsStore.getBoolean("includeVip"),
        pureBlack = settingsStore.pureBlack,
        themeColor = settingsStore.themeColorName,
        displayMode = settingsStore.displayMode,
        // 298 非播放界面默认竖屏（未设置过即竖屏）
        screenOrientation = settingsStore
            .getString("screenOrientation", "portrait")
            .takeIf { it in listOf("auto", "portrait", "landscape") }
            ?: "portrait",
        followSystemColor = settingsStore.getBoolean("followSystemColor", false),
        hapticFeedback = settingsStore.getBoolean("hapticFeedback", true)
            .also { LvHaptics.enabled = it },
        hapticIntensity = settingsStore
            .getDouble("hapticIntensity", 0.5).toFloat()
            .also { LvHaptics.intensity = it },
        historyTab = settingsStore.getBoolean("historyTab", true),
        launchOnFavorites = settingsStore.getBoolean(
            "launchOnFavorites", false,
        ),
        blurCoversButton = blurButton,
        blurCoversLaunch = blurLaunch,
        blurAllCovers = blurAll,
        homeRandom = settingsStore.getBoolean("homeRandom", true),
        homeCarousel = settingsStore.getBoolean("homeCarousel", true),
        homeLongPressDislike = settingsStore.getBoolean("homeLongPressDislike", true),
        pullRefreshBatch = settingsStore.getBoolean("pullRefreshBatch", true),
        pushEnabled = settingsStore.getBoolean("pushEnabled"),
        sleepTimerMin = settingsStore.getInt("sleepTimerMin", 0)
            .takeIf { it in listOf(0, 15, 30, 60, 90) } ?: 0,
        youthMode = settingsStore.getBoolean("youthMode"),
        eyeCare = settingsStore.getBoolean("eyeCare"),
        volumeBalance = settingsStore.getBoolean("volumeBalance"),
        privacyMode = settingsStore.getBoolean("privacyMode"),
        trafficWarn = settingsStore.getBoolean("trafficWarn", true),
        downloadNotify = settingsStore.getBoolean("downloadNotify", true),
        fontScaleChoice = settingsStore
            .getString("fontScaleChoice", "standard")
            .takeIf {
                it in listOf("small", "standard", "large", "xlarge")
            } ?: "standard",
        gridDensity = settingsStore.getString("gridDensity", "standard")
            .takeIf {
                it in listOf("compact", "standard", "large")
            } ?: "standard",
        showQualityBadge = settingsStore.getBoolean("showQualityBadge", true),
        sharedHistorySources = settingsStore.sharedHistorySources,
        activeSourceGroup = SourceGroups.normalizeGroup(
            settingsStore.getString("activeSourceGroup", "video"),
        ),
        groupVideoSources = readGroupSources(
            "groupVideoSources", SourceGroups.DEFAULT_VIDEO,
        ),
        groupShortSources = readGroupSources(
            "groupShortSources", SourceGroups.DEFAULT_SHORT,
        ),
        superResolutionSharpen = settingsStore.getBoolean(
            "superResolutionSharpen", false,
        ),
        bufferTier = settingsStore.getString("bufferTier", "auto")
            .takeIf {
                it in listOf("auto", "fast", "balanced", "deep")
            } ?: "auto",
        remuxPriority = settingsStore.getBoolean(
            "remuxPriority", true,
        ),
        dolbyPassthrough = settingsStore.getBoolean(
            "dolbyPassthrough", true,
        ),
        versionText = VERSION_TEXT,
        )
    }

    // MARK: - 追剧（6.8/12.6）

    private fun publishFollows() {
        follows = followStore.entries
        // 10114 追剧去除：新集角标/提醒不再发布（旧数据
        // hasUpdate 残留不显），数据本身保留兼容同步。
        followUpdates = emptyList()
    }

    fun isFollowing(dramaId: String): Boolean = followStore.isFollowing(dramaId)

    /** 390 追剧跨源合并：同剧任一源已追即显示已追。 */
    fun isFollowing(drama: UiDrama): Boolean =
        followStore.isFollowing(drama.id) ||
            followStore.isFollowingTitle(drama.title)

    /** 355 追剧源同步：源声明 follow 才调，失败本机为准不报错。
     *  424 librarySync 源（triple）follow 是读列表、unfollow
     *  未知动作，写映射 setFollow+follow 布尔；followSeen
     *  源无此概念，不发。 */
    private fun syncFollowToSource(
        source: String, sourceId: String, action: String,
        drama: UiDrama? = null,
    ) {
        val manifest = manifestFor(source) ?: return
        if ("follow" !in manifest.capabilities &&
            "favorites" !in manifest.capabilities
        ) return
        val librarySync = "librarySync" in manifest.capabilities
        if (librarySync && action == "followSeen") return
        val engine = moduleStore.engineFor(source) ?: return
        scope.launch(Dispatchers.IO) {
            runCatching {
                if (librarySync) {
                    val follow = when (action) {
                        "follow" -> true
                        "unfollow" -> false
                        else -> return@runCatching
                    }
                    val platform = sourceId.substringBefore(':')
                    engine.accountEntry(
                        "setFollow",
                        JSONObject()
                            .put("accountId", platform)
                            .put("platform", platform)
                            .put("sourceId", sourceId)
                            .put("follow", follow)
                            .put("title", drama?.title ?: "")
                            .put("cover", drama?.coverUrl ?: "")
                            .put(
                                "totalEpisodes",
                                drama?.totalEpisodes ?: 0,
                            )
                            .put(
                                "updatedAt",
                                System.currentTimeMillis(),
                            ),
                    )
                } else {
                    unwrapAccountEnvelope(
                        engine.accountEntry(
                            action,
                            JSONObject()
                                .put("sourceId", sourceId)
                                .put("title", drama?.title ?: "")
                                .put("cover", drama?.coverUrl ?: "")
                                .put(
                                    "totalEpisodes",
                                    drama?.totalEpisodes ?: 0,
                                ),
                        ),
                    )
                }
            }
        }
    }

    /** 355 拉源追剧列表合并本机（hasUpdate/updateBadge 认源字段）。 */
    private fun mergeSourceFollows() {
        val sources = moduleStore.modules
            .filter { m ->
                m.enabled && m.manifest?.capabilities?.any {
                    it == "follow" || it == "favorites"
                } == true
            }.map { it.id }
        for (source in sources) {
            val engine = moduleStore.engineFor(source) ?: continue
            runCatching {
                // 424 librarySync 源无 followList，读列表
                // 动作就是 follow；其余源保持 followList
                val librarySync = manifestFor(source)
                    ?.capabilities?.contains("librarySync") == true
                val data = unwrapAccountEnvelope(
                    engine.accountEntry(
                        if (librarySync) "follow" else "followList",
                        JSONObject(),
                    ),
                )
                val items = when (data) {
                    is JSONArray -> data
                    is JSONObject -> data.optJSONArray("items")
                        ?: data.optJSONArray("follows")
                    else -> null
                } ?: return@runCatching
                for (i in 0 until items.length()) {
                    val item = items.optJSONObject(i) ?: continue
                    var sourceId = ModuleJson.str(item.opt("sourceId"))
                        .ifEmpty {
                            ModuleJson.str(item.opt("id"))
                                .substringAfter(':', "")
                        }
                    if (sourceId.isEmpty()) continue
                    // 源条目 sourceId 不带平台段时用 platform
                    // 字段补齐，与历史条目同一复合键口径
                    val itemPlatform =
                        ModuleJson.str(item.opt("platform"))
                    if (':' !in sourceId &&
                        itemPlatform in LIBRARY_SYNC_PLATFORMS
                    ) {
                        sourceId = "$itemPlatform:$sourceId"
                    }
                    // 390 本机已取消追剧（墓碑）不被源列表复活
                    if (followStore.isTombstoned(
                            ModuleJson.str(item.opt("title")),
                        )
                    ) {
                        continue
                    }
                    val dramaId = "$source:$sourceId"
                    val latest = maxOf(
                        ModuleJson.int(item.opt("latestEpisode")),
                        ModuleJson.int(item.opt("latestEpisodes")),
                        ModuleJson.int(item.opt("totalEpisodes")),
                        ModuleJson.int(item.opt("totalEpisode")),
                        // 424 librarySync 条目集数在 episode
                        ModuleJson.int(item.opt("episode")),
                    )
                    val existing = followStore.entryFor(dramaId)
                    val newCount = ModuleJson.int(
                        item.opt("newEpisodeCount"),
                    )
                    val known = when {
                        existing != null -> existing.knownEpisodes
                        ModuleJson.bool(item.opt("hasUpdate")) &&
                            latest > 0 -> maxOf(0, latest - maxOf(1, newCount))
                        else -> latest
                    }
                    val wasFollowing =
                        followStore.isFollowing(dramaId)
                    followStore.follow(
                        FollowEntry(
                            dramaId = dramaId, source = source,
                            sourceId = sourceId,
                            title = ModuleJson.str(item.opt("title")),
                            coverUrl = ModuleJson.nativeText(
                                item.opt("cover"),
                            ).ifEmpty {
                                ModuleJson.nativeText(item.opt("coverUrl"))
                            },
                            knownEpisodes = known,
                            latestEpisodes = maxOf(latest, known),
                        ),
                    )
                    // 390 源同步新追剧同样自动收藏
                    if (!wasFollowing) {
                        ensureFavorite(
                            dramaId, source, sourceId,
                            ModuleJson.str(item.opt("title")),
                            ModuleJson.nativeText(
                                item.opt("cover"),
                            ).ifEmpty {
                                ModuleJson.nativeText(
                                    item.opt("coverUrl"),
                                )
                            },
                            latest,
                        )
                    }
                    // follow() 对已存在条目不更新集数，补 update
                    followStore.entryFor(dramaId)?.let { cur ->
                        followStore.update(
                            cur.copy(
                                knownEpisodes = known,
                                latestEpisodes = maxOf(latest, known),
                                lastCheckedAt = System.currentTimeMillis(),
                            ),
                        )
                    }
                }
            }
        }
    }

    /** 关注/取关切换（详情页按钮）；关注时已知集数取当前条目集数。 */
    fun toggleFollow(drama: UiDrama) {
        // 390 跨源合并条目：任一源点取消即取消整条
        // （收藏不连带删，用户明确取消收藏才删）
        val existing = followStore.entryFor(drama.id)
            ?: followStore.entryForTitle(drama.title)
        if (existing != null) {
            followStore.unfollow(existing.dramaId)
            syncFollowToSource(
                drama.source.ifEmpty { moduleStore.currentSourceId },
                sourceIdOf(drama), "unfollow", drama,
            )
            message = "已取消追剧「${drama.title}」"
        } else {
            val known = maxOf(
                drama.totalEpisodes,
                chaptersRaw[drama.id]?.size ?: 0,
            )
            followStore.follow(
                FollowEntry(
                    dramaId = drama.id,
                    source = drama.source.ifEmpty { moduleStore.currentSourceId },
                    sourceId = sourceIdOf(drama),
                    title = drama.title,
                    coverUrl = drama.coverUrl,
                    knownEpisodes = known,
                    latestEpisodes = known,
                )
            )
            syncFollowToSource(
                drama.source.ifEmpty { moduleStore.currentSourceId },
                sourceIdOf(drama), "follow", drama,
            )
            // 390 追剧同时加入收藏（各入口一致走此处）
            ensureFavorite(
                drama.id,
                drama.source.ifEmpty { moduleStore.currentSourceId },
                sourceIdOf(drama), drama.title,
                drama.coverUrl, known, force = true,
            )
            message = "已加入追剧「${drama.title}」并收藏，有新集会在更新列表里提醒"
        }
        publishFollows()
        scheduleLvguoSync()
    }

    /** 多选取消追剧：逐条删+逐条墓碑+逐条官方回推。 */
    fun unfollowMany(dramaIds: List<String>) {
        if (dramaIds.isEmpty()) return
        val entries = dramaIds.mapNotNull {
            followStore.entryFor(it)
        }
        val removed = followStore.unfollowMany(dramaIds)
        entries.forEach {
            syncFollowToSource(it.source, it.sourceId, "unfollow")
        }
        if (removed > 0) {
            publishFollows()
            scheduleLvguoSync()
            message = "已取消追剧 $removed 部"
        }
    }

    fun unfollow(dramaId: String) {
        val entry = followStore.entryFor(dramaId)
        if (followStore.unfollow(dramaId)) {
            if (entry != null) {
                syncFollowToSource(entry.source, entry.sourceId, "unfollow")
            }
            publishFollows()
            scheduleLvguoSync()
        }
    }

    /** 423 多选取消追剧：逐条 unfollow 写逐条标题
     *  墓碑+逐条源同步，发布/自有同步只一次。 */
    fun unfollowBatch(dramaIds: List<String>) {
        if (dramaIds.isEmpty()) return
        var changed = false
        for (dramaId in dramaIds) {
            val entry = followStore.entryFor(dramaId)
            if (followStore.unfollow(dramaId)) {
                changed = true
                if (entry != null) {
                    syncFollowToSource(
                        entry.source, entry.sourceId,
                        "unfollow",
                    )
                }
            }
        }
        if (changed) {
            publishFollows()
            scheduleLvguoSync()
        }
    }

    /** 打开更新条目后调用：已知集数追平最新，更新标记消失。 */
    fun markFollowSeen(dramaId: String) {
        val entry = followStore.entryFor(dramaId)
        if (followStore.markSeen(dramaId)) {
            if (entry != null) {
                syncFollowToSource(entry.source, entry.sourceId, "followSeen")
            }
            publishFollows()
        }
    }

    /**
     * 周期检查（同 Flutter FollowUpdater：启动 30 秒后首查、之后
     * 每 30 分钟一轮；单条 6 小时复查间隔 + 失败退避在 FollowStore
     * dueEntries 里判）。进程内只起一份，close() 随 scope 取消。
     */
    fun startFollowPeriodicCheck() {
        // 10114 老板定规：追剧功能全去除。停周期检查任务
        // （旧版启动30s后逐条 detail 占 TV 双实例池，与
        // 首页/详情抢池是慢因之一）；追剧数据与同步字段
        // 保留兼容旧数据，不盲删云端字段、不崩旧版本。
        if (FOLLOW_REMOVED) return
        if (followPeriodicStarted) return
        followPeriodicStarted = true
        scope.launch {
            delay(30_000)
            while (true) {
                checkFollowUpdates()
                delay(30L * 60 * 1000)
            }
        }
    }

    /**
     * 立即检查一轮到期追剧（更新列表页下拉/手动刷新也走这里）：
     * 逐条 detail 比对集数（章节数与 totalEpisodes 取大），多了
     * 记 latestEpisodes 待用户确认；失败记 failures 退避。
     * force=true 时无视到期判定、查全部未完结（手动刷新口径）。
     */
    fun checkFollowUpdates(force: Boolean = false) {
        // 10114 追剧全去除：停检查/停通知，入口已无（TV
        // 段二去入口、手机底栏换历史）；数据/同步保留。
        if (FOLLOW_REMOVED) return
        if (followCheckRunning) return
        val due = if (force) {
            followStore.entries.filter { !it.finished }
                .take(FollowStore.DEFAULT_LIMIT)
        } else {
            followStore.dueEntries()
        }
        if (due.isEmpty() && !force) return
        followCheckRunning = true
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    mergeSourceFollows()
                    for (entry in due) {
                        val now = System.currentTimeMillis()
                        val drama = UiDrama(
                            id = entry.dramaId,
                            source = entry.source,
                            sourceId = entry.sourceId,
                            title = entry.title,
                            coverUrl = entry.coverUrl,
                            totalEpisodes = entry.knownEpisodes,
                        )
                        // 390 合并条目：主源查不到依次试备选
                        // 源（失败才试，不并发扇出）
                        val candidates = listOf(drama) +
                            entry.alternates.mapNotNull { alt ->
                                val src = alt.substringBefore(
                                    ':', "",
                                )
                                val sid = alt.substringAfter(
                                    ':', "",
                                )
                                if (src.isEmpty() ||
                                    sid.isEmpty()
                                ) {
                                    null
                                } else {
                                    UiDrama(
                                        id = alt, source = src,
                                        sourceId = sid,
                                        title = entry.title,
                                        coverUrl = entry.coverUrl,
                                        totalEpisodes =
                                            entry.knownEpisodes,
                                    )
                                }
                            }
                        var checked: Triple<Int, String, String>? =
                            null
                        for (candidate in candidates) {
                            checked = runCatching {
                                val detail =
                                    fetchDetail(candidate)
                                Triple(
                                    maxOf(
                                        detail.second.size,
                                        detail.first.totalEpisodes,
                                    ),
                                    detail.first.title,
                                    detail.first.coverURL,
                                )
                            }.getOrNull()
                            if (checked != null &&
                                checked.first > 0
                            ) {
                                break
                            }
                        }
                        val latest = checked?.first
                        if (checked != null && latest != null && latest > 0) {
                            followStore.update(
                                entry.copy(
                                    latestEpisodes = maxOf(
                                        latest, entry.latestEpisodes,
                                    ),
                                    title = checked.second
                                        .ifEmpty { entry.title },
                                    coverUrl = checked.third
                                        .ifEmpty { entry.coverUrl },
                                    lastCheckedAt = now,
                                    failures = 0,
                                )
                            )
                        } else {
                            followStore.update(
                                entry.copy(
                                    lastCheckedAt = now,
                                    failures = entry.failures + 1,
                                )
                            )
                        }
                    }
                }
                publishFollows()
                val updated = followUpdates.size
                if (updated > 0) {
                    DiaryStore.add("追剧检查：$updated 部有新集")
                }
            } finally {
                followCheckRunning = false
            }
        }
    }

    // MARK: - 应用内迷你播放器（4.29）

    /** 286 播放同步写入：切集先报集号（进度归零），
     * 进度回调再补位置/时长/播态；同剧小窗在播时一并
     * 同步小窗集号，详情选集与小窗显示不各说各话。 */
    fun noteNowPlaying(
        dramaId: String,
        chapterIndex: Int,
        positionMs: Long? = null,
        durationMs: Long? = null,
        playing: Boolean? = null,
        chapterTitle: String? = null,
    ) {
        if (dramaId.isEmpty() || chapterIndex < 0) return
        val sameChapter = nowPlayingDramaId == dramaId &&
            nowPlayingChapterIndex == chapterIndex
        nowPlayingDramaId = dramaId
        nowPlayingChapterIndex = chapterIndex
        nowPlayingPositionMs = positionMs
            ?: if (sameChapter) nowPlayingPositionMs else 0L
        nowPlayingDurationMs = durationMs
            ?: if (sameChapter) nowPlayingDurationMs else 0L
        playing?.let { nowPlayingPlaying = it }
        val mini = miniPlayer
        if (mini != null && mini.drama.id == dramaId) {
            miniPlayer = mini.copy(
                chapterIndex = chapterIndex,
                // 286 验线：切集且新集名未知时清旧名，
                // 小窗回落「第 N 集」，不挂上一集标题
                chapterTitle = chapterTitle
                    ?: if (sameChapter) mini.chapterTitle else "",
                positionMs = nowPlayingPositionMs,
                durationMs = nowPlayingDurationMs,
                playing = nowPlayingPlaying,
            )
        }
    }

    /** 286 显式停播（关小窗/退全屏释放/PiP 点 X）清同步源。 */
    fun clearNowPlaying() {
        nowPlayingDramaId = ""
        nowPlayingChapterIndex = -1
        nowPlayingPositionMs = 0L
        nowPlayingDurationMs = 0L
        nowPlayingPlaying = false
    }

    /**
     * 播放页退到应用内小窗时登记（PlayerScreen「迷你窗」或
     * MainActivity 在 PiP 点窗回 App 时调用）；渲染归
     * MainActivity，状态只此一份。登记不释放播放器——
     * PlaybackHolder 同一实例继续播，退页路径靠
     * MainActivity 的保播标记跳过 release（286）。
     */
    fun showMiniPlayer(state: MiniPlayerState) {
        miniPlayer = state
        noteNowPlaying(
            state.drama.id, state.chapterIndex,
            positionMs = state.positionMs,
            durationMs = state.durationMs,
            playing = state.playing,
            chapterTitle = state.chapterTitle,
        )
    }

    /**
     * 286 小窗回详情：登记小窗 + 打开该剧详情（选集缓存
     * 先展示、后台刷新，同 openDrama 口径）。本地已下载
     * 无模块详情页，调用方不走这里、只登记小窗回原页。
     */
    fun returnToDetailWithMiniPlayer(state: MiniPlayerState) {
        showMiniPlayer(state)
        openDrama(state.drama)
    }

    /**
     * 286 小窗点回全屏/深链续播的选集兜底：缓存选集优先，
     * 其次当前详情选集，都没有（feed/历史直达未缓存）按
     * 总集数合成占位选集立即进播放页取流——旧版拿空表
     * 进 play() 被拦截且小窗已先关掉，播放直接丢。
     * 占位封顶 2000，同 283 防脏数据大集数。
     */
    fun chaptersForPlayback(
        drama: UiDrama,
        chapterIndex: Int,
    ): List<UiChapter> {
        val cached = chaptersFor(drama.id)
        if (chapterIndex in cached.indices) return cached
        if (detailDrama?.id == drama.id &&
            chapterIndex in detailChapters.indices
        ) {
            return detailChapters
        }
        // 1.1.4 不补集：只出官方真实集数。440 改
        // 能力/适配器标志判定（webPlayback/
        // externalPlayback 源与三新源同样不补集），
        // 不再只认 source==triple
        val noSyntheticEpisodes =
            drama.source == "triple" ||
                drama.source in webPlatforms ||
                manifestFor(drama.source)?.let {
                    it.hasWebPlayback ||
                        it.hasExternalPlayback
                } == true
        if (noSyntheticEpisodes) {
            return cached.ifEmpty {
                if (detailDrama?.id == drama.id) {
                    detailChapters
                } else {
                    emptyList()
                }
            }
        }
        val count = maxOf(
            cached.size, detailChapters.size
                .takeIf { detailDrama?.id == drama.id } ?: 0,
            drama.totalEpisodes,
            chapterIndex.coerceAtMost(1999) + 1, 1,
        ).coerceAtMost(2000)
        return (0 until count).map { i ->
            cached.getOrNull(i) ?: UiChapter(title = "第${i + 1}集")
        }
    }

    fun updateMiniPlayer(
        positionMs: Long? = null,
        durationMs: Long? = null,
        playing: Boolean? = null,
        chapterIndex: Int? = null,
        chapterTitle: String? = null,
    ) {
        val current = miniPlayer ?: return
        miniPlayer = current.copy(
            positionMs = positionMs ?: current.positionMs,
            durationMs = durationMs ?: current.durationMs,
            playing = playing ?: current.playing,
            chapterIndex = chapterIndex ?: current.chapterIndex,
            chapterTitle = chapterTitle ?: current.chapterTitle,
        )
    }

    fun dismissMiniPlayer() {
        miniPlayer = null
    }

    // MARK: - 模块管理（安装 URL/文件、启停、设当前、删除）

    /** 511 首选源（默认绿果视频）：未装/停用/成人时
     *  回退绿果，再回退第一个可用非成人源。 */
    fun preferredModule(): UiModuleItem? {
        val pref = adultGate.preferredSourceId
        return modules.firstOrNull {
            it.id == pref && it.enabled && !it.adult
        } ?: modules.firstOrNull {
            it.id == AdultGate.DEFAULT_PREFERRED &&
                it.enabled && !it.adult
        } ?: modules.firstOrNull { it.enabled && !it.adult }
    }

    /** 511 18+ 输错三次/忘记密码：切到首选源。 */
    fun switchToPreferredSource() {
        adultGatePending = false
        val target = preferredModule()
        if (target == null) {
            message = "没有可用的首选源，请在资源页选择源"
            homeLoading = false
            return
        }
        DiaryStore.add(
            "18+ 门：切换到首选源 ${target.id}",
        )
        setCurrentModule(target)
    }

    /** 511 18+ 密码/指纹解锁成功：放行首页加载。 */
    fun unlockAdultGate() {
        AdultGate.sessionUnlocked = true
        val wasPending = adultGatePending
        adultGatePending = false
        if (wasPending) {
            refreshHome()
            refreshRankingBoards()
        }
    }

    fun setCurrentModule(module: UiModuleItem) {
        // 511 18+ 未解锁不许切到成人源（先过密码门）
        if (module.adult && !AdultGate.sessionUnlocked) {
            adultGatePending = true
            message = "当前源为 18+ 源，输入密码后显示"
            return
        }
        // 青少年模式：开启期间不许把成人源设为当前源
        if (settings.youthMode &&
            manifestFor(module.id)?.adult == true
        ) {
            message = "青少年模式开启中，不能切换到成人源；" +
                "先在外观设置关闭青少年模式"
            return
        }
        DiaryStore.add("资源页点按：设模块「${module.name}」为当前")
        homeMode = if (moduleHomeMode(module.id) == "grid") {
            HomeMode.GRID
        } else {
            HomeMode.FEED
        }
        if (tvDevice) {
            // TV 切源先停旧播放会话：旧版不停会话、不取消
            // playerResolveJob，旧源小窗继续播、旧取流链
            // 继续占闸占池，与新源 categories/详情预取抢
            // 冷池，首播卡住。清 mini/play/nowPlaying 状态，
            // 释放持有播放器，取消旧 resolve 链。手机不变
            if (playerResolveKey.isNotEmpty()) {
                cancelInFlightIfSoleWaiter(playerResolveKey)
            }
            playerResolveJob?.cancel()
            playerResolveJob = null
            playerResolveKey = ""
            dismissMiniPlayer()
            clearNowPlaying()
            playDramaId = ""
            playVariants = emptyList()
            playVariantsChapter = -1
            webPlayRequest = null
            externalPlayRequest = null
            runCatching {
                com.lvguo.video.playback.PlaybackHolder
                    .release(appContext)
            }
            DiaryStore.add("TV 切源：已停旧播放会话并取消旧取流链")
        }
        scope.launch {
            withContext(Dispatchers.IO) { moduleStore.setCurrent(module.id) }
            publishModules()
            // 506 切源重发历史合并视图：可见范围随当前源变
            publishHistory()
            if (tvDevice) {
                // TV 预热新源引擎实例池（同冷启动口径）：
                // JS 加载与 categories 并行，首播 resolve
                // 不再付冷池加载；预热只 probeLoad 不打源
                // 业务接口
                repeat(4) {
                    scope.launch(Dispatchers.IO) {
                        runCatching {
                            moduleStore.engineFor(module.id)
                                ?.probeLoad()
                        }
                    }
                }
            }
            clearHomeCaches()
            refreshHome()
            refreshRankingBoards()
        }
    }

    fun setModuleEnabled(module: UiModuleItem, enabled: Boolean) {
        scope.launch {
            val wasCurrent = module.isCurrent
            withContext(Dispatchers.IO) {
                moduleStore.setEnabled(module.id, enabled)
                ensureCurrentModule()
            }
            if (wasCurrent && !enabled) applyCurrentModuleHomeMode()
            publishModules()
            // 当前源可能已变：历史合并视图按新源重发，
            // 旧版禁用当前源后历史仍按旧源合并显示
            publishHistory()
            if (enabled) refreshAccountStatus(module.id)
            if (wasCurrent && !enabled) {
                clearHomeCaches()
                refreshHome()
                refreshRankingBoards()
            }
        }
    }

    fun removeModule(module: UiModuleItem) {
        scope.launch {
            val wasCurrent = module.isCurrent
            withContext(Dispatchers.IO) {
                moduleStore.uninstall(module.id)
                CatalogCache.clear(appContext, module.id)
                ensureCurrentModule()
            }
            if (wasCurrent) applyCurrentModuleHomeMode()
            publishModules()
            publishHistory()
            message = "已删除模块「${module.name}」"
            if (wasCurrent) {
                clearHomeCaches()
                refreshHome()
                refreshRankingBoards()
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

    private suspend fun afterInstall(moduleId: String, moduleName: String): String? {
        val becameCurrent = withContext(Dispatchers.IO) {
            val hadCurrent = moduleStore.currentModule != null
            if (!hadCurrent) moduleStore.setCurrent(moduleId)
            !hadCurrent
        }
        // 375 当前源原地更新后 continuousFeed 可能变化，一并重判
        if (becameCurrent || moduleId == moduleStore.currentSourceId) {
            applyCurrentModuleHomeMode()
        }
        publishModules()
        refreshAccountStatus(moduleId)
        // 安装后探活：把模块代码真正加载一遍，加载不了当场报原因
        // （此前只报「已安装」，进首页才看到空分类/取流失败）。
        var loadError = withContext(Dispatchers.IO) {
            runCatching { moduleStore.engineFor(moduleId)?.probeLoad() }
                .getOrElse { it.message }
        }
        if (loadError != null) {
            // 341 WebView 初始化超时等瞬时失败先作废引擎
            // 用全新实例再探一次，不一次失败就判模块出错。
            DiaryStore.add(
                "模块「$moduleName」安装后首次加载失败，" +
                    "作废引擎重试：$loadError",
            )
            loadError = withContext(Dispatchers.IO) {
                moduleStore.invalidateEngine(moduleId)
                runCatching {
                    moduleStore.engineFor(moduleId)?.probeLoad()
                }.getOrElse { it.message }
            }
        }
        if (loadError != null) {
            DiaryStore.add("模块「$moduleName」安装后加载失败：$loadError")
            // 341 探活失败回滚旧版，不把坏版钉死；无备份
            // （首次安装）才保留并等自动重装/手动重试。
            val rolledBack = withContext(Dispatchers.IO) {
                moduleStore.rollbackPackage(moduleId)
            }
            if (rolledBack) {
                DiaryStore.add("模块「$moduleName」已回滚到更新前版本")
                publishModules()
            }
            message = "模块「$moduleName」新版加载失败：$loadError" +
                if (rolledBack) "，已回滚旧版并将自动重试更新"
                else "（稍后会自动重试）"
            // 不再提前返回：清旧目录缓存并刷新，让下一次
            // 调用走回滚/新引擎，而不是停在旧错误状态。
        } else {
            if (modules.firstOrNull { it.id == moduleId }
                    ?.enabled != false
            ) {
                withContext(Dispatchers.IO) {
                    moduleStore.discardBackup(moduleId)
                }
            }
            message = "已安装模块「$moduleName」" + if (becameCurrent) {
                "，已设为当前源"
            } else {
                "，在资源模块管理里点选它设为当前源"
            }
        }
        // 338 模块更新清落盘目录/流池缓存：此前只清内存，
        // refreshHome 又把旧类别表读回来固化，新版修复
        // 看不见。当前源与非当前源都清。
        withContext(Dispatchers.IO) {
            CatalogCache.clear(appContext, moduleId)
        }
        // 325 覆盖更新当前源也要刷：类别/榜单用新版模块
        // 的，不停在旧版表里等重启。
        if (becameCurrent ||
            moduleId == moduleStore.currentSourceId
        ) {
            clearHomeCaches()
            refreshHome()
            refreshRankingBoards()
        }
        return loadError
    }

    /** 后台线程调用：下载模块 zip，上限与 ModuleStore.PACKAGE_LIMIT 一致。 */
    private fun downloadPackage(url: String): ByteArray {
        val conn = ProxySettings.openHttp(url, null)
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

    // MARK: - 模块源商店（287：仓库索引拉取、一键安装/更新）

    /**
     * 拉取/刷新商店索引（商店页打开与失败重试都调这个）。
     * 已有条目时刷新失败保留旧列表，只记 moduleCatalogError。
     */
    fun refreshModuleCatalog() {
        loadModuleCatalog(autoInstallDefault = false)
    }

    private fun loadModuleCatalog(autoInstallDefault: Boolean) {
        if (moduleCatalogLoading) {
            pendingCatalogRefresh = true
            return
        }
        moduleCatalogLoading = true
        moduleCatalogError = ""
        scope.launch {
            try {
                val list = withContext(Dispatchers.IO) {
                    ModuleCatalog.fetch()
                }
                // 511 旧 triple 不进商店列表
                catalogModules = list.filter { it.id != "triple" }
                publishModuleCatalog()
                DiaryStore.add(
                    "模块商店索引已拉取：${list.size} 个模块" +
                        "（${list.joinToString("、") { it.name }}）",
                )
                // 337 已装模块有新版自动更新：此前只拉索引
                // 不装，用户更新 app 后模块仍旧版，修复
                // “没效果”（日记#288：336启动模块仍4.0.11）。
                // 只更新已装的，不自动装新模块；每会话
                // 每版本只试一次，失败留商店手动重试。
                moduleCatalog.filter { item ->
                    (item.state == CatalogModuleState.UPDATE_AVAILABLE ||
                        item.broken) &&
                        modules.firstOrNull { it.id == item.module.id }
                            ?.enabled != false
                }.forEach { item ->
                    val key = "${item.module.id}@${item.module.version}"
                    if (item.module.id !in catalogInstallingIds &&
                        autoModuleUpdateTried.add(key)
                    ) {
                        DiaryStore.add(
                            "模块自动更新：${item.module.id} " +
                                "${item.installedVersion}→" +
                                item.module.version,
                        )
                        installCatalogModule(
                            item.module,
                            isBootstrap = false,
                            isAutoUpdate = true,
                        )
                    }
                }
                // 527 源全自动：两组默认成员缺失自动
                // 安装（非成人），用户不必先去资源页装源
                run {
                    val wanted = (
                        settings.groupVideoSources +
                            settings.groupShortSources
                        ).distinct()
                    val installedIds = moduleStore.modules
                        .map { it.id }.toSet()
                    list.filter {
                        it.id in wanted && !it.adult &&
                            it.id !in installedIds &&
                            it.id !in catalogInstallingIds
                    }.forEach { mod ->
                        DiaryStore.add(
                            "合并源自动安装默认源：${mod.id}",
                        )
                        installCatalogModule(
                            mod, isBootstrap = false,
                        )
                    }
                }
                if (autoInstallDefault) {
                    // 首启默认源：第一个非成人条目（同
                    // ensureCurrentModule 自动选源口径，
                    // 不默认成人源）；期间已有可用模块
                    // 就不再自动装
                    val first = list.firstOrNull { !it.adult }
                    val hasUsable = withContext(Dispatchers.IO) {
                        moduleStore.modules.any { it.isUsable }
                    }
                    when {
                        hasUsable -> settingsStore.put(
                            "moduleCatalogBootstrapped", true,
                        )
                        first != null -> installCatalogModule(
                            first, isBootstrap = true,
                        )
                        else -> {
                            moduleCatalogError =
                                "商店里没有可默认安装的非成人模块，" +
                                    "请在「我的 → 资源」模块商店手动选择"
                            message = moduleCatalogError
                        }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                moduleCatalogError =
                    e.message ?: "模块商店加载失败（可点重试）"
                DiaryStore.add("模块商店索引拉取失败：$moduleCatalogError")
                if (autoInstallDefault) {
                    message = "默认源安装失败：$moduleCatalogError"
                }
            } finally {
                moduleCatalogLoading = false
                if (pendingCatalogRefresh) {
                    pendingCatalogRefresh = false
                    refreshModuleCatalog()
                }
            }
        }
    }

    /** 商店一键安装/更新（条目版，UI 直接传行数据）。 */
    fun installCatalogModule(item: CatalogModuleItem) {
        installCatalogModule(item.module, isBootstrap = false)
    }

    /**
     * 商店一键安装/更新：包走现有下载+installPackage 链
     * （覆盖安装保留模块状态/登录态），下载前按索引
     * size+sha256 校验、线路竞速（直连+镜像）；失败记
     * 条目 error 供 UI 重试，连点同一条目直接忽略。
     */
    private fun installCatalogModule(
        module: CatalogModule,
        isBootstrap: Boolean,
        isAutoUpdate: Boolean = false,
    ) {
        // 511 旧 triple 已下线，不许再装回
        if (module.id == "triple") return
        if (module.id in catalogInstallingIds) return
        val isUpdate = moduleCatalog.firstOrNull {
            it.module.id == module.id
        }?.state == CatalogModuleState.UPDATE_AVAILABLE
        catalogInstallingIds = catalogInstallingIds + module.id
        catalogInstallErrors = catalogInstallErrors - module.id
        publishModuleCatalog()
        message = if (isUpdate) {
            "正在更新模块「${module.name}」到 ${module.version}…"
        } else {
            "正在下载模块「${module.name}」…"
        }
        scope.launch {
            try {
                val manifest = withContext(Dispatchers.IO) {
                    val bytes = downloadCatalogPackage(module)
                    // 289：落盘前核包内清单与商店条目，
                    // id/版本对不上直接拒绝（索引被镜像
                    // 串包/条目写错时不许装错模块或降级
                    // 覆盖已装新版），不走只记日记放行
                    val peeked = peekPackageManifest(bytes)
                    if (peeked.id != module.id) {
                        throw ModuleException(
                            "模块包与商店索引不一致" +
                                "（包 ${peeked.id}，索引 ${module.id}）" +
                                "，已拒绝安装",
                        )
                    }
                    if (module.version.isNotBlank() &&
                        ModuleCatalog.compareVersions(
                            peeked.version, module.version,
                        ) != 0
                    ) {
                        throw ModuleException(
                            "模块包版本与商店索引不一致" +
                                "（包 ${peeked.version}，" +
                                "索引 ${module.version}），已拒绝安装",
                        )
                    }
                    moduleStore.installPackage(bytes)
                }
                if (isBootstrap) {
                    settingsStore.put("moduleCatalogBootstrapped", true)
                }
                DiaryStore.add(
                    "模块商店${if (isUpdate) "更新" else "安装"}完成：" +
                        "「${manifest.name}」${manifest.version}",
                )
                val loadError = afterInstall(manifest.id, manifest.name)
                if (loadError == null) {
                    autoModuleUpdateAttempts.remove(
                        "${module.id}@${module.version}",
                    )
                    catalogInstallErrors =
                        catalogInstallErrors - module.id
                }
                if (loadError != null) {
                    // 341 探活失败不报成功、不触发同步；
                    // 已回滚旧版时排自动重试更新。
                    catalogInstallErrors =
                        catalogInstallErrors + (module.id to loadError)
                    if (isAutoUpdate) {
                        val key = "${module.id}@${module.version}"
                        val attempt =
                            (autoModuleUpdateAttempts[key] ?: 0) + 1
                        autoModuleUpdateAttempts[key] = attempt
                        if (attempt < 3) {
                            autoModuleUpdateTried.remove(key)
                            scope.launch {
                                delay(attempt * 20_000L)
                                refreshModuleCatalog()
                            }
                        }
                    }
                } else if (isAutoUpdate) {
                    message = "模块「${manifest.name}」已自动更新到 " +
                        "${manifest.version}，类别/同步/头像已刷新"
                    // 337 更新后主动同步一次账号历史，
                    // 不等用户再点同步才验证新版
                    if (manifest.id == moduleStore.currentSourceId) {
                        modules.firstOrNull {
                            it.id == manifest.id
                        }?.let { syncHistory(it) }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val reason = e.message ?: "未知错误"
                catalogInstallErrors =
                    catalogInstallErrors + (module.id to reason)
                DiaryStore.add(
                    "模块商店安装「${module.name}」" +
                        "${module.version} 失败：$reason",
                )
                message = "安装模块「${module.name}」失败：$reason"
                if (isAutoUpdate) {
                    // 341 自动更新失败退避重试（最多 3 次）：
                    // 旧版每会话只试一次，镜像回旧包/截断
                    // 一次就整会话模块出错，只能手动点。
                    val key = "${module.id}@${module.version}"
                    val attempt =
                        (autoModuleUpdateAttempts[key] ?: 0) + 1
                    autoModuleUpdateAttempts[key] = attempt
                    if (attempt < 3) {
                        autoModuleUpdateTried.remove(key)
                        val waitMs = attempt * 20_000L
                        DiaryStore.add(
                            "模块自动更新将在 ${waitMs / 1000} 秒后" +
                                "重试（第 ${attempt + 1} 次）：$key",
                        )
                        scope.launch {
                            delay(waitMs)
                            refreshModuleCatalog()
                        }
                    }
                }
            } finally {
                catalogInstallingIds = catalogInstallingIds - module.id
                publishModuleCatalog()
            }
        }
    }

    /**
     * 后台线程调用：下载商店模块包。直连+镜像并行竞速、
     * 首个 size+sha256 都对上的包胜出（同索引拉取口径，
     * 国内直连 raw 超时不拖整条链）；全部线路失败抛
     * ModuleException，message 可直接展示、UI 可重试。
     */
    private fun downloadCatalogPackage(module: CatalogModule): ByteArray {
        // 341 packageUrls 前一组是不可变版本包、后一组
        // 是同名包：分组竞速，版本包全线失败才试同名包，
        // 不一次开 16 条下载抢带宽。
        val groups = ModuleCatalog.packageUrls(module)
            .chunked(1 + UpdateChecker.MIRROR_PREFIXES.size)
        var lastGroupError: Exception? = null
        for ((groupIndex, urls) in groups.withIndex()) {
            try {
                return downloadCatalogPackageGroup(
                    module, urls,
                    if (groupIndex == 0 && groups.size > 1) 35_000
                    else 60_000,
                )
            } catch (e: Exception) {
                lastGroupError = e
                DiaryStore.add(
                    "模块包一组线路失败，换下一组：" +
                        "${module.id}@${module.version} ${e.message}",
                )
            }
        }
        throw lastGroupError ?: ModuleException(
            "下载模块「${module.name}」失败（可点重试）",
        )
    }

    private fun downloadCatalogPackageGroup(
        module: CatalogModule,
        urls: List<String>,
        timeoutMs: Long = 60_000,
    ): ByteArray {
        val executor = Executors.newFixedThreadPool(urls.size)
        try {
            val futures = urls.map { url ->
                executor.submit(
                    Callable {
                        val bytes = downloadPackage(url)
                        if (module.sizeBytes > 0 &&
                            bytes.size.toLong() != module.sizeBytes
                        ) {
                            throw ModuleException(
                                "安装包大小对不上" +
                                    "（${bytes.size}/${module.sizeBytes}）",
                            )
                        }
                        if (!ModuleCatalog.verifySha256(
                                bytes, module.sha256,
                            )
                        ) {
                            throw ModuleException("安装包校验失败")
                        }
                        bytes
                    },
                )
            }
            val deadline = System.currentTimeMillis() + timeoutMs
            var lastError: Exception? = null
            val pending = futures.toMutableList()
            while (pending.isNotEmpty() &&
                System.currentTimeMillis() < deadline
            ) {
                val iterator = pending.iterator()
                var progressed = false
                while (iterator.hasNext()) {
                    val future = iterator.next()
                    if (!future.isDone) continue
                    progressed = true
                    iterator.remove()
                    try {
                        return future.get()
                    } catch (e: Exception) {
                        lastError = e.cause as? Exception ?: e
                    }
                }
                if (pending.isNotEmpty() && !progressed) {
                    Thread.sleep(50)
                }
            }
            throw ModuleException(
                "下载模块「${module.name}」失败：" +
                    "${lastError?.message ?: "网络错误"}（可点重试）",
            )
        } finally {
            executor.shutdownNow()
        }
    }

    /**
     * 后台线程调用：只读模块 zip 的 manifest.json 并解析
     * （根目录或唯一一层文件夹，同 ModuleStore 口径），
     * 供商店安装落盘前核 id/版本。限读防 zip 炸弹，
     * 解析校验复用 ModuleManifest.parse。
     */
    private fun peekPackageManifest(bytes: ByteArray): ModuleManifest {
        var found: ByteArray? = null
        ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
            var entry = zip.nextEntry
            while (entry != null) {
                val name = entry.name
                val isManifest = !entry.isDirectory &&
                    (name == "manifest.json" ||
                        (name.endsWith("/manifest.json") &&
                            name.removeSuffix("manifest.json")
                                .count { it == '/' } == 1))
                if (isManifest) {
                    if (found != null) {
                        throw ModuleException(
                            "安装包里有多个 manifest.json，已拒绝安装",
                        )
                    }
                    val out = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(16 * 1024)
                    while (true) {
                        val read = zip.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                        if (out.size() > ModuleManifest.MANIFEST_LIMIT) {
                            throw ModuleException("manifest.json 过大")
                        }
                    }
                    found = out.toByteArray()
                }
                entry = zip.nextEntry
            }
        }
        val data = found ?: throw ModuleException(
            "安装包里缺少 manifest.json",
        )
        return ModuleManifest.parse(data)
    }

    // MARK: - 下载

    fun downloadChapter(drama: UiDrama, chapterIndex: Int) {
        if (isVipChapter(drama.id, chapterIndex) && !settings.includeVip) {
            message = "第 ${chapterIndex + 1} 集是 VIP 集，未加入下载" +
                "（可在「我的 → 下载」打开默认包含 VIP 集）"
            return
        }
        message = "正在取下载地址…"
        scope.launch {
            try {
                val variants = resolveVariants(drama, chapterIndex)
                if (variants.any { it.isExternalOrWeb }) {
                    message = "官方网页播放不支持下载"
                    return@launch
                }
                val variant = pickDownloadVariant(variants)
                    ?: throw ModuleException("模块没有返回可下载地址")
                if (variant.decryptionKeyHex.isNotEmpty()) {
                    message = "加密内容暂不支持下载"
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
                        saveBase = episodeSaveBase(drama, chapterIndex),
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
        if (isExternalOrWebSource(drama)) {
            message = "官方网页播放不支持下载"
            return
        }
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
                        if (isVipChapter(drama.id, index) &&
                            !settings.includeVip
                        ) {
                            skipped++
                            continue
                        }
                        val variants = resolveVariants(drama, index)
                        val variant = pickDownloadVariant(variants)
                            ?: continue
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
                                saveBase = episodeSaveBase(drama, index),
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

    fun pauseAllDownloads() = downloadStore.pauseAll()

    fun resumeAllDownloads() = downloadStore.resumeAll()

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
        // 分片形态（.ts/目录）走本地 HLS 服务（5.11，Range 可拖）；
        // mp4 等单文件返回 null，仍 file:// 直播
        val playUrl = com.lvguo.video.playback.LocalHlsServer
            .urlFor(item.localPath) ?: "file://${item.localPath}"
        val variant = UiVariant(
            id = "local", label = "本地", url = playUrl,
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
     * 无 loginEntry 时退化为同步历史。已登录时同一入口即退出
     * 登录（accountEntry("logout")，只清模块会话、保留本机
     * 历史），界面按钮文案随状态切换（登录/退出登录）。
     */
    fun moduleAccountAction(
        module: UiModuleItem?,
        accountId: String = "",
        accountName: String = "",
        forceWebPage: Boolean = false,
        // 332 账号块同 iOS：已登录时「退出登录」与「登录」
        // 双钮并存，点「登录」是重新登录/换账号，不许
        // 误触发退出。
        forceLogin: Boolean = false,
    ) {
        // 312 切换源用该源登录：不传模块时只认当前源，
        // 不再拿第一个带登录的源顶替、更不堆叠多源入口
        val target = module ?: modules.firstOrNull { it.isCurrent } ?: run {
            message = "没有带登录入口的模块"
            return
        }
        // 440 默认本家：三新源空/异平台 accountId
        // 一律本家，登录/退出/核验键统一 platform
        if (target.id in webPlatforms &&
            accountId != target.id
        ) {
            if (accountId.isNotEmpty()) {
                DiaryStore.add(
                    "异平台 accountId 拒绝：模块 " +
                        "${target.id} 收到 $accountId，" +
                        "按本家处理",
                )
            }
            moduleAccountAction(
                target, target.id,
                accountName.ifEmpty { target.name },
                forceWebPage, forceLogin,
            )
            return
        }
        val manifest = manifestFor(target.id)
        // 无账号能力模块（ai2048/taiav 等未导出
        // accountEntry）：不调任何账号入口、不刷失败日记；
        // 残留的已登录资料一并清掉，免得界面假报
        if (!hasAccountCapability(manifest)) {
            if (accountProfiles.remove(target.id) != null) {
                publishModules()
            }
            message = "「${target.name}」不支持账号登录/历史同步"
            return
        }
        // 379 确认期互斥：同模块登录核验/退出确认中
        // （或登录入口唤起中）再点登录/退出直接挡下，
        // 不与确认流程并发打源、不误触发退出
        // 406 点登录没反应：核验/唤起标记卡住时明确
        // 点按即清标记继续，不再挡死（405 被整文件覆盖恢复）
        if (target.id in loginConfirmingModules ||
            target.id in accountActionRunning
        ) {
            loginConfirmingModules.remove(target.id)
            accountActionRunning.remove(target.id)
        }
        val slotLoggedIn = if (accountId.isNotEmpty()) {
            accountProfiles[target.id]?.accounts
                ?.firstOrNull { it.id == accountId }?.loggedIn == true
        } else {
            accountProfiles[target.id]?.loggedIn == true
        }
        if (slotLoggedIn) {
            if (!forceLogin) {
                logoutModuleAccount(target, accountId, accountName)
            } else {
                // 355 防互踢：已登录不再开登录页/短信弹窗
                // 建新会话挤官方；换号先退出再登录
                message = "「${target.name}」已登录，换号请先退出登录"
                refreshAccountStatus(target.id)
            }
            return
        }
        // 312 原生短信登录优先：sendCode/login 直连模块
        // passport，不经登录页网关（日记 #259 登录页主框架
        // 502 两次、显示不全输不了）。网页登录保留为弹窗内
        // 兜底入口（forceWebPage，扫码/安全验证时用）。
        // 315 抖音同样走原生弹窗：门控认 sendCode 能力声明
        // （抖音 1.0.2 起声明，模块内本就有 passport 发码/
        // 验码备路）；红果旧清单无 sendCode 声明，以
        // loginService 兼容认。无发码能力的源不进弹窗。
        if (!forceWebPage && accountId.isEmpty() &&
            manifest != null &&
            "login" in manifest.capabilities &&
            ("sendCode" in manifest.capabilities ||
                manifest.loginServiceBase.isNotEmpty())
        ) {
            pauseFeedPreloadForLogin()
            smsLoginError = ""
            smsLoginNotice = ""
            smsLoginRequest = SmsLoginRequest(target)
            DiaryStore.add(
                "模块登录入口：打开模块 ${target.id} 原生短信登录",
            )
            return
        }
        if (!accountActionRunning.add(target.id)) {
            message = "正在打开「${target.name}」登录…"
            return
        }
        val loginCommand = manifest?.loginEntry?.ifEmpty {
            if (accountId.isNotEmpty()) "loginPage" else ""
        } ?: ""
        if (manifest == null || loginCommand.isEmpty()) {
            accountActionRunning.remove(target.id)
            syncHistory(target)
            return
        }
        // 登录唤起即让路：feed 预载先停，登录页打开/
        // 确认期间 resolveFeed 总闸继续挡新预载
        pauseFeedPreloadForLogin()
        message = "正在打开「${target.name}」登录…"
        DiaryStore.add(
            "模块登录入口：唤起模块 ${target.id} 的登录流程" +
                "（命令 ${manifest.loginEntry}）",
        )
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    val engine = moduleStore.engineFor(target.id)
                        ?: throw ModuleException("模块不可用")
                    val loginPayload = if (accountId.isNotEmpty()) {
                        JSONObject()
                            .put("accountId", accountId)
                            .put("platform", accountId)
                    } else {
                        null
                    }
                    val raw = try {
                        engine.account(loginCommand, loginPayload)
                    } catch (e: Exception) {
                        // 超时换通道重试只会把等待翻倍，直接报
                        if (e.message?.contains("超时") == true) {
                            throw e
                        }
                        engine.accountEntry(
                            loginCommand,
                            loginPayload ?: JSONObject(),
                        )
                    }
                    unwrapAccountEnvelope(raw)
                }
                val dict = result as? JSONObject
                // 日记只记字段名与是否含 url，不记任何值（同 iOS）
                DiaryStore.add(
                    if (dict != null) {
                        val keys = dict.keys().asSequence().sorted()
                            .joinToString(", ")
                        "模块登录返回：字段 [$keys]" +
                            if (ModuleJson.str(dict.opt("url")).isNotEmpty()) {
                                "，含登录页地址"
                            } else {
                                ""
                            }
                    } else if (result == null) {
                        "模块登录返回：空"
                    } else {
                        "模块登录返回：非字典类型"
                    },
                )
                // 355 防互踢：源回 alreadyLoggedIn 不开页
                // 379 不查槽位不报已核验：回源 status 查
                // 目标槽位（单账号查顶层）通过才写已核验，
                // 查不到明说未核验到
                if (ModuleJson.bool(dict?.opt("alreadyLoggedIn")) || ModuleJson.bool(dict?.opt("skipLoginPage"))) {
                    val who = accountName.ifEmpty { target.name }
                    message = "正在核验「$who」登录状态…"
                    loginConfirmingModules.add(target.id)
                    val verified = try {
                        withContext(Dispatchers.IO) {
                            verifyStatusBlocking(target.id, accountId)
                        }
                    } finally {
                        loginConfirmingModules.remove(target.id)
                    }
                    if (verified && accountId.isNotEmpty()) {
                        markSlotVerified(target.id, accountId)
                    }
                    message = if (verified) {
                        "「$who」已登录（已核验）"
                    } else {
                        "未核验到「$who」登录：模块称已登录但" +
                            "状态复查未确认，请重试"
                    }
                    refreshAccountStatus(target.id)
                    return@launch
                }
                val rawUrl = ModuleJson.str(dict?.opt("url"))
                    .ifEmpty {
                        ModuleJson.str(dict?.opt("fallbackUrl"))
                    }
                val text = ModuleJson.str(dict?.opt("message"))
                when {
                    rawUrl.startsWith("http://") ||
                        rawUrl.startsWith("https://") -> {
                        // 按模块清单 loginService 补齐访问校验
                        // 参数：域名带校验时缺 sharecode 服务端
                        // 直接 403「链接不完整」（真机网页无法
                        // 打开 net::ERR_HTTP_RESPONSE_CODE_
                        // FAILURE 即此）。模块 4.0.0 生成的地址
                        // 自带，旧模块/配置被覆盖时宿主按清单补，
                        // 令牌只进地址、不进日记
                        val url = completeLoginUrl(rawUrl, manifest)
                        DiaryStore.add(
                            "登录页地址：host=" +
                                (runCatching {
                                    java.net.URI(url).host
                                }.getOrNull() ?: "?") +
                                " 参数=[" + loginUrlParamNames(url) +
                                "]" + if (url != rawUrl) {
                                    "（已按清单补 sharecode）"
                                } else {
                                    ""
                                },
                        )
                        message = null
                        val loginUa = ModuleJson.str(
                            dict?.opt("userAgent"),
                        ).ifEmpty {
                            ModuleJson.str(dict?.opt("ua"))
                        }
                        val wantCookieExport =
                            dict?.optBoolean("cookieExport") == true ||
                                dict?.optBoolean("exportCookies") == true ||
                                "cookieExport" in manifest.capabilities
                        loginRequest = LoginRequest(
                            target.id, target.name, url,
                            accountId = accountId,
                            accountName = accountName,
                            qrHints = com.lvguo.video.module
                                .QrLoginHints.parse(dict),
                            userAgent = loginUa,
                            // 440 cookie 域优先序：
                            // loginPage > account.
                            // cookieDomains > hosts
                            cookieHosts = if (wantCookieExport) {
                                manifest.cookieDomainsFor(
                                    accountId,
                                    ModuleJson.stringArray(
                                        dict?.opt("cookieDomains")
                                            ?: dict?.opt(
                                                "cookieHosts",
                                            ),
                                    ),
                                )
                            } else {
                                emptyList()
                            },
                        )
                    }
                    text.isNotEmpty() -> message = text
                    result is String && result.isNotEmpty() -> message = result
                    else -> {
                        message = "已唤起「${target.name}」登录流程"
                        refreshAccountStatus(target.id)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                DiaryStore.add("模块登录入口失败：模块 ${target.id}（${e.message}）")
                message = "登录入口失败：${e.message ?: "未知错误"}"
            } finally {
                accountActionRunning.remove(target.id)
                // 没开出登录页（失败/模块直接回文案）即恢复
                // 预载；已开页则 loginRequest 仍在，继续让路
                resumeFeedPreloadAfterLogin()
            }
        }
    }

    /** 关闭原生短信登录弹窗，恢复 feed 预载。 */
    fun dismissSmsLogin() {
        if (smsLoginBusy) return
        smsLoginRequest = null
        smsLoginError = ""
        smsLoginNotice = ""
        resumeFeedPreloadAfterLogin()
    }

    /** 弹窗内改走网页登录（兜底）：关弹窗后走原 loginPage 链。 */
    fun smsLoginUseWebPage() {
        val target = smsLoginRequest?.module ?: return
        if (smsLoginBusy) return
        smsLoginRequest = null
        smsLoginError = ""
        smsLoginNotice = ""
        moduleAccountAction(target, forceWebPage = true)
    }

    /** 原生发码：直调模块 accountEntry sendCode，号码不进日记。 */
    fun sendSmsLoginCode(phone: String) {
        val target = smsLoginRequest?.module ?: return
        if (smsLoginBusy) return
        val digits = phone.filter { it.isDigit() }
        if (digits.length < 11) {
            smsLoginError = "请输入正确的手机号"
            return
        }
        smsLoginBusy = true
        smsLoginError = ""
        smsLoginNotice = "正在发送验证码…"
        scope.launch {
            try {
                val data = withContext(Dispatchers.IO) {
                    val engine = moduleStore.engineFor(target.id)
                        ?: throw ModuleException("模块不可用")
                    // 324 抖音发码系统繁忙：自动重试一次
                    // （参考 iOS 同模块可发，繁忙多为瞬时风控）
                    // 334 宿主不再重试发码：模块内已重试，
                    // 宿主再打只烧日上限加重风控；繁忙直接
                    // 自动切网页登录（见下方 catch）
                    unwrapAccountEnvelope(
                        engine.accountEntry(
                            "sendCode",
                            JSONObject()
                                .put("phone", phone.trim()),
                        ),
                    ) as? JSONObject
                }
                val retrySec = data?.let {
                    ModuleJson.int(it.opt("retryTime"))
                } ?: 0
                smsResendAtMs = System.currentTimeMillis() +
                    (if (retrySec > 0) retrySec else 60) * 1000L
                smsLoginNotice = "验证码已发送，请查收短信"
                DiaryStore.add(
                    "原生短信登录：模块 ${target.id} 发码成功" +
                        "（冷却 ${if (retrySec > 0) retrySec else 60}s）",
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 324 模块冷却文案「已发送，请N秒后再试」
                // 不是失败：起倒计时、提示查收，不报错
                val msg = e.message ?: ""
                val waitSec = Regex("(\\d+)\\s*秒")
                    .find(msg)?.groupValues?.get(1)
                    ?.toIntOrNull()
                if (msg.contains("已发送") && waitSec != null) {
                    smsResendAtMs = System.currentTimeMillis() +
                        waitSec * 1000L
                    smsLoginError = ""
                    smsLoginNotice = "验证码已发送，请查收短信"
                } else if (msg.contains("繁忙")) {
                    // 332 原生发码被官方风控繁忙(抖音 passport
                    // 缺官方 SDK 材料):自动切网页登录完成,
                    // 同 iOS 纯网页路,不让用户卡在弹窗重试
                    smsLoginNotice = ""
                    smsLoginError = ""
                    DiaryStore.add(
                        "原生发码繁忙，自动切网页登录：模块 ${target.id}",
                    )
                    smsLoginBusy = false
                    smsLoginUseWebPage()
                    return@launch
                } else {
                    smsLoginNotice = ""
                    smsLoginError = msg.ifBlank {
                        "发码失败，请稍后再试"
                    }
                }
                DiaryStore.add(
                    "原生短信登录：模块 ${target.id} 发码失败" +
                        "（${e.message}）",
                )
            } finally {
                smsLoginBusy = false
            }
        }
    }

    /** 原生验码登录：直调模块 accountEntry login，验证码不进日记。 */
    fun submitSmsLogin(phone: String, code: String) {
        val target = smsLoginRequest?.module ?: return
        if (smsLoginBusy) return
        if (phone.filter { it.isDigit() }.length < 11) {
            smsLoginError = "请输入正确的手机号"
            return
        }
        if (code.filter { it.isDigit() }.length < 4) {
            smsLoginError = "请输入短信验证码"
            return
        }
        smsLoginBusy = true
        smsLoginError = ""
        smsLoginNotice = "正在登录…"
        scope.launch {
            try {
                val data = withContext(Dispatchers.IO) {
                    val engine = moduleStore.engineFor(target.id)
                        ?: throw ModuleException("模块不可用")
                    unwrapAccountEnvelope(
                        engine.accountEntry(
                            "login",
                            JSONObject()
                                .put("phone", phone.trim())
                                .put("code", code.trim()),
                        ),
                    ) as? JSONObject
                }
                val loggedIn = data != null &&
                    (ModuleJson.bool(data.opt("loggedIn")) ||
                        ModuleJson.str(data.opt("userId")).isNotEmpty())
                if (!loggedIn) {
                    throw ModuleException("登录未完成，请重试")
                }
                // 379 短信登录同门终局复查：验码回 loggedIn
                // 只是提示，status 复查通过才写登录态/报
                // 成功，不乐观写 loggedIn=true（单账号同
                // 口径）；未核验到保留弹窗明说，不假报
                smsLoginNotice = "正在核验登录状态…"
                loginConfirmingModules.add(target.id)
                val verified = try {
                    withContext(Dispatchers.IO) {
                        verifyStatusBlocking(target.id, "")
                    }
                } finally {
                    loginConfirmingModules.remove(target.id)
                }
                if (!verified) {
                    smsLoginNotice = ""
                    smsLoginError = "未核验到「${target.name}」登录：" +
                        "状态复查未确认，请稍后重试或改用网页登录"
                    DiaryStore.add(
                        "原生短信登录：模块 ${target.id} 未核验到" +
                            "（status 复查未确认）",
                    )
                    refreshAccountStatus(target.id)
                    return@launch
                }
                DiaryStore.add(
                    "原生短信登录：模块 ${target.id} 登录成功",
                )
                // 365 日记#335：原生短信登录不走网页票据桥，
                // 登录成功当场把登录态记上；否则紧接着的
                // syncHistory 会去 pullSession 取票，模块回
                // no-ticket 被误判未登录，回推被拦（历史
                // 明明拉合并成功）。资料细节随后 status 补
                accountProfiles[target.id] =
                    (accountProfiles[target.id] ?: AccountProfile())
                        .copy(loggedIn = true)
                smsLoginRequest = null
                smsLoginNotice = ""
                clearSourceCooldown(target.id)
                refreshAccountStatus(target.id)
                // 379 成功文案作 sync 前缀，不被同步提示覆盖
                val successText =
                    "「${target.name}」登录成功（已核验）"
                if (hasHistoryCapability(manifestFor(target.id))) {
                    syncHistory(target, successText)
                } else {
                    message = successText
                }
                resumeFeedPreloadAfterLogin()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                smsLoginNotice = ""
                smsLoginError = e.message ?: "登录失败，请重试"
                DiaryStore.add(
                    "原生短信登录：模块 ${target.id} 登录失败" +
                        "（${e.message}）",
                )
            } finally {
                smsLoginBusy = false
            }
        }
    }

    /**
     * 登录地址补齐 sharecode（见 moduleAccountAction 说明）：
     * 仅当地址 host 与清单 loginService.base 的 host 一致、
     * 地址里还没有 sharecode 参数、清单给了 shareToken 时
     * 才补；其余原样返回，绝不改模块给的其它参数。
     */
    private fun completeLoginUrl(
        url: String,
        manifest: com.lvguo.video.module.ModuleManifest,
    ): String {
        val token = manifest.loginServiceShareToken
        if (token.isEmpty() || manifest.loginServiceBase.isEmpty()) {
            return url
        }
        val uri = runCatching { java.net.URI(url) }.getOrNull()
            ?: return url
        val baseHost = runCatching {
            java.net.URI(manifest.loginServiceBase).host
        }.getOrNull() ?: return url
        val host = uri.host ?: return url
        if (!host.equals(baseHost, ignoreCase = true)) return url
        val query = uri.rawQuery ?: ""
        val parts = query.split("&").filter { it.isNotEmpty() }
        val hasSharecode = parts.any {
            it.substringBefore("=").equals("sharecode", true) &&
                it.substringAfter("=", "").isNotEmpty()
        }
        if (hasSharecode) return url
        // 261: 空 sharecode= 时替换而非追加第二个（服务端
        // 取首个空值仍 403），参数名大小写不敏感
        if (parts.any { it.substringBefore("=").equals("sharecode", true) }) {
            val encoded0 = java.net.URLEncoder.encode(token, "UTF-8")
            val fixed = parts.map {
                if (it.substringBefore("=").equals("sharecode", true)) {
                    "sharecode=" + encoded0
                } else it
            }.joinToString("&")
            val qAt = url.indexOf('?')
            val fragAt = url.indexOf('#')
            val head = url.substring(0, qAt)
            val frag = if (fragAt >= 0) url.substring(fragAt) else ""
            return head + "?" + fixed + frag
        }
        val separator = if (query.isEmpty()) "?" else "&"
        val encoded = java.net.URLEncoder.encode(token, "UTF-8")
        val fragmentAt = url.indexOf('#')
        return if (fragmentAt >= 0) {
            url.substring(0, fragmentAt) + separator +
                "sharecode=" + encoded + url.substring(fragmentAt)
        } else {
            url + separator + "sharecode=" + encoded
        }
    }

    /** 登录地址参数名清单（只记名字不记值，供日记排查）。 */
    private fun loginUrlParamNames(url: String): String {
        val query = runCatching { java.net.URI(url).rawQuery }
            .getOrNull() ?: return ""
        return query.split("&")
            .map { it.substringBefore("=") }
            .filter { it.isNotEmpty() }
            .sorted()
            .joinToString(", ")
    }

    /**
     * 清 WebView CookieManager 中声明域的全部 cookie：
     * 读出 cookie 名后逐个写过期值（裸域/www/通配域都
     * 清），返回清掉的条数。值不进日记。
     */
    private fun clearWebViewCookies(hosts: List<String>): Int {
        val manager = android.webkit.CookieManager.getInstance()
        var cleared = 0
        for (host in hosts) {
            val bare = host.removePrefix("*.")
            for (candidate in listOf(bare, "www.$bare")) {
                val header = manager.getCookie(
                    "https://$candidate/",
                ) ?: continue
                for (part in header.split(";")) {
                    val name = part.trim()
                        .substringBefore("=").trim()
                    if (name.isEmpty()) continue
                    for (domain in listOf(candidate, ".$bare")) {
                        manager.setCookie(
                            "https://$candidate/",
                            name + "=; Domain=" + domain +
                                "; Path=/; Max-Age=0; " +
                                "Expires=Thu, 01 Jan 1970 " +
                                "00:00:00 GMT",
                        )
                    }
                    cleared++
                }
            }
        }
        manager.flush()
        return cleared
    }

    /** 退出登录：调模块 logout 后以 status 复查为准，不假报成功。 */
    private fun logoutModuleAccount(
        module: UiModuleItem,
        accountId: String = "",
        accountName: String = "",
    ) {
        // 无账号能力不调 logout/status（残留资料直接清）
        if (!hasAccountCapability(manifestFor(module.id))) {
            accountProfiles.remove(module.id)
            accountKeepAliveAt.remove(module.id)
            publishModules()
            message = "「${module.name}」不支持账号登录"
            return
        }
        // 379 确认期互斥：核验中不许并发退出；退出
        // 本身也进确认集合，期间再点登录/退出挡下
        if (module.id in loginConfirmingModules) {
            message = "正在核验「${accountName.ifEmpty { module.name }}」" +
                "登录状态，请稍候…"
            return
        }
        loginConfirmingModules.add(module.id)
        message = "正在退出「${module.name}」登录…"
        scope.launch {
            try {
                val stillLoggedIn = withContext(Dispatchers.IO) {
                    val engine = moduleStore.engineFor(module.id)
                        ?: throw ModuleException("模块不可用")
                    val payload = if (accountId.isNotEmpty()) {
                        JSONObject()
                            .put("accountId", accountId)
                            .put("platform", accountId)
                    } else {
                        JSONObject()
                    }
                    val logoutRaw = unwrapAccountEnvelope(
                        engine.accountEntry("logout", payload),
                    ) as? JSONObject
                    // 契约：shouldExport 时墓碑须 PUT 同步
                    if (logoutRaw?.optJSONObject("sessionSync")
                            ?.optBoolean("shouldExport") == true
                    ) {
                        runCatching {
                            sessionSyncFor(module.id).pushExported()
                        }
                    }
                    val status = unwrapAccountEnvelope(
                        engine.accountEntry("status"),
                    ) as? JSONObject
                    if (accountId.isNotEmpty()) {
                        ModuleAccountSlot.parseList(
                            status?.opt("accounts")
                                ?: status?.opt("platforms"),
                        ).firstOrNull { it.id == accountId }
                            ?.loggedIn == true
                    } else {
                        ModuleJson.bool(status?.opt("loggedIn"))
                    }
                }
                DiaryStore.add(
                    "模块退出登录：模块 ${module.id}" +
                        if (stillLoggedIn) "（复查仍为已登录）" else "（已退出）",
                )
                val who = accountName.ifEmpty { module.name }
                message = if (stillLoggedIn) {
                    "退出登录未生效，模块仍显示已登录"
                } else {
                    "已退出「$who」登录"
                }
                if (!stillLoggedIn) {
                    clearSlotVerified(module.id, accountId)
                }
                if (!stillLoggedIn && accountId.isNotEmpty()) {
                    accountProfiles[module.id]?.let { profile ->
                        accountProfiles[module.id] = profile.copy(
                            accounts = profile.accounts.map { slot ->
                                if (slot.id == accountId) {
                                    slot.copy(
                                        loggedIn = false,
                                        accountName = "",
                                        avatarUrl = "",
                                    )
                                } else {
                                    slot
                                }
                            },
                        )
                    }
                }
                if (!stillLoggedIn) {
                    // 309 退出清 cookie：cookieExport 模块
                    // （抖音）登录态在 WebView CookieManager
                    // 里，退出必须连 WebView cookie 一起清，
                    // 否则下次打开登录页仍是已登录、换号
                    // 不了。按声明域逐个过期清掉，只记条数
                    val manifest = manifestFor(module.id)
                    if (manifest != null &&
                        "cookieExport" in manifest.capabilities
                    ) {
                        // 440 退出清 cookie 同优先序
                        // 口径（account.cookieDomains
                        // > hosts，平台过滤不串家）
                        val cleared = clearWebViewCookies(
                            manifest.cookieDomainsFor(
                                accountId,
                            ),
                        )
                        DiaryStore.add(
                            "退出清 WebView cookie：模块 " +
                                module.id + " 条数=" + cleared,
                        )
                    }
                    // 界面立刻落到未登录，不等 status 刷新回来
                    // 才变（期间按钮文案/头像残留会误导）；保活
                    // 计时清零，下次登录后重新探测
                    if (accountId.isEmpty()) {
                        accountProfiles[module.id] = AccountProfile()
                        accountKeepAliveAt.remove(module.id)
                    }
                    publishModules()
                }
                refreshAccountStatus(module.id)
                // 官方双向对账：官方合并结果汇入绿果
                // 总账本（最高），再由总账本分发其他端
                scheduleLvguoSync()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                DiaryStore.add("模块退出登录失败：模块 ${module.id}（${e.message}）")
                message = "退出登录失败：${e.message ?: "未知错误"}"
                refreshAccountStatus(module.id)
            } finally {
                loginConfirmingModules.remove(module.id)
            }
        }
    }

    /**
     * 登录页关闭：模块自取会话（pullSession）。取回结果必须
     * 验明 loggedIn 才算登录成功并同步历史；没取回就把模块
     * 给的真实原因摆出来，不假报、不拿同步的模糊文案糊弄。
     */
    /** 434 账号页资料回传（后台线程）：只回传观察到
     *  的真字段，字段名与源1.2.0契约一致；cookie一并
     *  带cookiesByPlatform供源首次report建会话。
     *  昵称/头像值不进日记，只记有无与会员档位。 */
    private fun reportAccountProfileBlocking(
        moduleId: String,
        rawAccountId: String,
        profileJson: String,
        cookieHeader: String,
    ) {
        runCatching {
            // 440 默认本家：三新源空 accountId 默认
            // moduleId，昵称头像 VIP 不再整份丢弃
            val accountId = defaultAccountId(
                moduleId, rawAccountId,
            )
            if (accountId.isEmpty()) return
            val profile = JSONObject(profileJson)
            val nickname = profile.optString("nickname")
                .trim().take(60)
            val avatar = profile.optString("avatar")
                .trim().takeIf {
                    it.startsWith("https://") &&
                        it.length < 1024
                } ?: ""
            val vip = profile.optJSONObject("vipInfo")
            val isVip = vip?.optBoolean("isVip") == true
            val memberType = vip?.optString("memberType")
                ?.trim()?.take(30) ?: ""
            val expiresAt = vip?.optLong("expiresAt", 0L)
                ?: 0L
            if (nickname.isEmpty() && avatar.isEmpty() &&
                !isVip
            ) {
                return
            }
            val payload = JSONObject()
                .put("accountId", accountId)
                .put("platform", accountId)
            if (nickname.isNotEmpty()) {
                payload.put("nickname", nickname)
            }
            if (avatar.isNotEmpty()) {
                payload.put("avatar", avatar)
            }
            if (isVip) {
                payload.put(
                    "vipInfo",
                    JSONObject()
                        .put("isVip", true)
                        .put("memberType", memberType)
                        .put("expiresAt", expiresAt),
                )
            }
            if (cookieHeader.isNotBlank()) {
                payload.put(
                    "cookiesByPlatform",
                    JSONObject().put(
                        accountId, cookieHeader,
                    ),
                )
            }
            val engine = moduleStore.engineFor(moduleId)
            engine?.accountEntry("reportSession", payload)
            DiaryStore.add(
                "账号页资料回传 平台=" + accountId +
                    " 昵称=" + nickname.isNotEmpty() +
                    " 头像=" + avatar.isNotEmpty() +
                    " isVip=" + isVip +
                    " memberType=" +
                    memberType.ifEmpty { "无" },
            )
        }
    }

    fun onLoginClosed(
        cookieHeader: String = "",
        cookieUserAgent: String = "",
        // 434 账号页观察资料JSON（nickname/avatar/
        // vipInfo），源1.2.0 reportSession契约字段名
        profileJson: String = "",
    ) {
        val request = loginRequest ?: return
        loginRequest = null
        // 确认期间继续算登录进行中：feed 预载保持让路，
        // 退避重试不与预载争抢（日记 #223）
        loginSessionConfirming = true
        loginConfirmingModules.add(request.moduleId)
        pauseFeedPreloadForLogin()
        // 378 登录核验：关页不直接报成功，先回源查
        // 该平台状态，查到才报成功
        val verifyName = request.accountName
            .ifEmpty { request.moduleName }
        message = "正在核验「$verifyName」登录状态…"
        scope.launch {
            try {
                // 总截止 60s：单次 pullSession 宿主超时
                // 180s，旧版退避至多 5 次最坏 5×180s，
                // 期间 loginSessionConfirming 不释放、feed
                // 预载一直让路。每次只等总预算剩余时长；
                // 到点放弃等待（阻塞调用无法被协程取消
                // 打断，转后台自行收口、结果丢弃，同取流
                // 超时摘表口径），finally 按时释放确认态
                // 并恢复预载。
                val confirmDeadlineMs =
                    System.currentTimeMillis() + 60_000L
                val timeoutOutcome = PullSessionOutcome(
                    false,
                    error = "登录确认超时（60 秒），" +
                        "稍后点「同步历史」即可接回",
                    reason = "confirm-timeout",
                )
                var budgetExhausted = false
                suspend fun pullWithinBudget(): PullSessionOutcome {
                    val remainingMs = confirmDeadlineMs -
                        System.currentTimeMillis()
                    if (remainingMs <= 0L) {
                        budgetExhausted = true
                        return timeoutOutcome
                    }
                    // async 挂 scope 而非本协程子任务：
                    // withTimeoutOrNull 到点能真正放弃
                    // 等待，不被结构化并发拖到阻塞 IO
                    // 自己返回（最坏仍吃满 180s）
                    val deferred = scope.async(Dispatchers.IO) {
                        // 313 cookie 一并交 pullSession：抖音
                        // importCookie 严格探活、瞬时失败即拒，
                        // pullLoginSession 带 cookie 时探活
                        // transient 也落盘；旧版 pullSession
                        // 不带 cookie，导入被拒后必然 no-session
                        // （日记 #260 导出 29 条导入=false）
                        pullSessionBlocking(
                            request.moduleId, cookieHeader,
                            cookieUserAgent, request.accountId,
                        )
                    }
                    return withTimeoutOrNull(remainingMs) {
                        deferred.await()
                    } ?: run {
                        deferred.cancel()
                        budgetExhausted = true
                        DiaryStore.add(
                            "登录会话确认总预算到点（60s），" +
                                "放弃等待，恢复 feed 预载",
                        )
                        timeoutOutcome
                    }
                }
                // 309 cookie 导出：登录页 Cookie 交模块
                // importCookie 落盘会话（值不进日记，只记
                // 条数）；导入成功即已登录，不再 pullSession
                var outcome = PullSessionOutcome(false)
                var imported = false
                if (cookieHeader.isNotBlank()) {
                    outcome = withContext(Dispatchers.IO) {
                        importCookieBlocking(
                            request.moduleId, cookieHeader,
                            cookieUserAgent, request.accountId,
                        )
                    }
                    DiaryStore.add(
                        "登录 cookie 导出：模块 ${request.moduleId} " +
                            "条数=" + cookieHeader.split(";")
                                .count { it.contains("=") } +
                            " 导入=" + outcome.loggedIn +
                            // 只记 cookie 名不记值：查 sessionid
                            // 到底有没有导出到
                            " 名=[" + cookieHeader.split(";")
                                .map { it.substringBefore("=").trim() }
                                .filter { it.isNotEmpty() }
                                .sorted().joinToString(",") + "]" +
                            if (!outcome.loggedIn &&
                                outcome.error.isNotEmpty()
                            ) {
                                " error=" + outcome.error
                            } else {
                                ""
                            },
                    )
                    imported = outcome.loggedIn
                }
                if (!imported) outcome = pullWithinBudget()
                // 434 账号页资料/VIP回传：会话已导入/取回
                // 后按源契约字段名reportSession
                // {accountId,nickname,avatar,
                // vipInfo:{isVip,memberType,expiresAt}}，
                // 优酷/爱奇艺无明文真信号靠此回填；
                // 无观察资料不回传、不猜不探活
                if (outcome.loggedIn &&
                    profileJson.isNotBlank()
                ) {
                    withContext(Dispatchers.IO) {
                        reportAccountProfileBlocking(
                            request.moduleId,
                            request.accountId,
                            profileJson, cookieHeader,
                        )
                    }
                }
                // 有界退避（日记 #216/#223：登录页主框架
                // 502 后会话迟迟不到，旧版只对 no-session
                // 隔 2s/5s 重试、502 类 error 一次就停，
                // 且无退避节奏）：no-session 与 502/503/
                // 504/超时/页面不存在等瞬时失败隔
                // 2s→4s→8s→15s 重试，含首问至多 5 次，
                // 成功即停；业务拒绝（风控/验证码等）不
                // 重试。只重问同一模块 pullSession，绝不
                // 扇出到其他域名（红线）。
                val retryDelaysMs =
                    listOf(2_000L, 4_000L, 8_000L, 15_000L)
                for ((index, retryDelayMs) in
                    retryDelaysMs.withIndex()) {
                    if (budgetExhausted || outcome.loggedIn ||
                        !isTransientPullFailure(outcome)
                    ) {
                        break
                    }
                    // 剩余预算连退避等待都不够就停，保留
                    // 上次真实 reason 给文案，不空等到点
                    if (confirmDeadlineMs -
                        System.currentTimeMillis() <= retryDelayMs
                    ) {
                        break
                    }
                    DiaryStore.add(
                        "登录会话取回退避重试：第${index + 2}次" +
                            "（${retryDelayMs}ms 后，reason=" +
                            "${outcome.reason.ifEmpty { "无" }}）",
                    )
                    message = "正在核验「$verifyName」登录…（会话可能" +
                        "还在路上，自动重试 ${index + 2}/" +
                        "${retryDelaysMs.size + 1}）"
                    delay(retryDelayMs)
                    outcome = pullWithinBudget()
                }
                // 379 终局复查：import/pull 回登录只是提示
                // （顶层/任一槽位都可能冒充目标平台），回源
                // status 查目标 accountId 槽位 loggedIn 才
                // 报成功；复查同样吃 60s 总预算，到点未
                // 确认按未核验到处理，不假报、不清 cookie、
                // 不同步
                var verified = false
                if (outcome.loggedIn && !budgetExhausted) {
                    val remainingMs = confirmDeadlineMs -
                        System.currentTimeMillis()
                    if (remainingMs > 0L) {
                        val verifyDeferred =
                            scope.async(Dispatchers.IO) {
                                verifyStatusBlocking(
                                    request.moduleId,
                                    request.accountId,
                                )
                            }
                        verified = withTimeoutOrNull(remainingMs) {
                            verifyDeferred.await()
                        } ?: run {
                            verifyDeferred.cancel()
                            budgetExhausted = true
                            DiaryStore.add(
                                "登录终局复查总预算到点（60s），" +
                                    "放弃等待，按未核验到处理",
                            )
                            false
                        }
                    }
                }
                refreshAccountStatus(request.moduleId)
                when {
                    outcome.loggedIn && verified -> {
                        // 390 核验通过写已核验记录，槽位显示
                        // 已登录的证据（假阳性门认它）
                        markSlotVerified(
                            request.moduleId, request.accountId,
                        )
                        clearSourceCooldown(request.moduleId)
                        // 355 cookie 只留模块一份：导入确认后
                        // 清 WebView 副本，防两份会话分叉互踢
                        manifestFor(request.moduleId)?.let { mf ->
                            // 376 网页播放源靠 WebView cookie
                            // 共享登录态，清了网页播放就掉登录；
                            // 这类源保留副本（同页同会话不分叉）
                            if ("cookieExport" in mf.capabilities &&
                                !mf.hasWebPlayback
                            ) {
                                clearWebViewCookies(
                                    request.cookieHosts
                                        .takeIf { it.isNotEmpty() }
                                        ?: mf.hosts,
                                )
                            }
                        }
                        if (hasHistoryCapability(
                                manifestFor(request.moduleId),
                            )
                        ) {
                            // 379 成功文案作 sync 前缀，
                            // 不被「正在同步…」覆盖
                            val successText =
                                "「$verifyName」登录成功（已核验）"
                            val syncTarget = modules.firstOrNull {
                                it.id == request.moduleId
                            }
                            if (syncTarget != null) {
                                syncHistory(syncTarget, successText)
                            } else {
                                message = successText
                            }
                        } else {
                            message = "「$verifyName」登录成功（已核验）"
                        }
                        DiaryStore.add(
                            "登录核验通过：模块 ${request.moduleId}" +
                                if (request.accountId.isNotEmpty()) {
                                    " 平台 ${request.accountId}"
                                } else {
                                    ""
                                },
                        )
                    }
                    outcome.loggedIn -> message =
                        "未核验到「$verifyName」登录：模块已收到" +
                            "登录会话，但状态复查未确认目标账号" +
                            "已登录。稍后点「同步历史」即可接回；" +
                            "也可以重新打开登录页再试"
                    outcome.reason == "no-account-capability" ->
                        message = "「${request.moduleName}」" +
                            "不支持账号登录"
                    outcome.reason == "no-session" ->
                        message = "未核验到「$verifyName」登录：" +
                            "模块还没收到登录会话。若已在页面里" +
                            "登录成功，稍后点「同步历史」即可" +
                            "接回；也可以重新打开登录页再试"
                    outcome.error.isNotEmpty() ->
                        message = "未核验到「$verifyName」登录：" +
                            outcome.error
                    else -> message = "未核验到「$verifyName」" +
                        "登录，模块仍显示未登录"
                }
            } finally {
                loginSessionConfirming = false
                loginConfirmingModules.remove(request.moduleId)
                resumeFeedPreloadAfterLogin()
            }
        }
    }

    private data class PullSessionOutcome(
        val loggedIn: Boolean,
        val error: String = "",
        /** 模块给的失败分类（no-session 等），无此字段为空。 */
        val reason: String = "",
    )

    /**
     * pullSession 失败是否值得退避重试：no-session（会话
     * 还没落到模块服务端）与网关/网络瞬时失败（502/503/
     * 504/超时/页面不存在——日记 #216 登录页 502 后会话
     * 取回即此类）重试；业务拒绝（风控/验证码/账号问题）
     * 与无账号能力不重试，免得反复打同一入口。判定只看
     * 模块给的 reason/error 文案，不改请求去向。
     */
    private fun isTransientPullFailure(
        outcome: PullSessionOutcome,
    ): Boolean {
        if (outcome.loggedIn) return false
        val reason = outcome.reason.lowercase()
        if (reason == "no-account-capability") return false
        if (reason in setOf(
                "no-session", "service-unavailable",
                "network", "timeout", "gateway",
            )
        ) {
            return true
        }
        val error = outcome.error
        val lower = error.lowercase()
        if (listOf(
                "502", "503", "504", "bad gateway",
                "service unavailable", "gateway timeout",
                "timeout", "timed out", "页面不存在",
                "网络", "超时", "temporarily",
            ).any { lower.contains(it) || error.contains(it) }
        ) {
            return true
        }
        // 业务拒绝明确不重试（其余未知失败也不盲重试）
        return false
    }

    /**
     * 379 多账号槽位按 id 合并：新槽位替换同 id 旧值，
     * 缺失槽位保留旧值、新出现的槽位追加在后。status
     * 部分回 accounts 时不整份替换误伤另两家。
     */
    private fun mergeAccountSlots(
        old: List<ModuleAccountSlot>,
        new: List<ModuleAccountSlot>,
    ): List<ModuleAccountSlot> {
        if (old.isEmpty()) return new
        if (new.isEmpty()) return old
        val merged = old.toMutableList()
        for (slot in new) {
            val index = merged.indexOfFirst { it.id == slot.id }
            if (index >= 0) {
                // 411 已登录新槽位昵称/头像为空保留旧
                // 值不闪没；已退出/失效必须清旧昵称
                // 头像，不许合并把退出前的资料复活
                val oldSlot = merged[index]
                merged[index] = slot.copy(
                    accountName = if (slot.loggedIn) {
                        slot.accountName
                            .ifBlank { oldSlot.accountName }
                    } else {
                        ""
                    },
                    avatarUrl = if (slot.loggedIn) {
                        slot.avatarUrl
                            .ifBlank { oldSlot.avatarUrl }
                    } else {
                        ""
                    },
                    name = slot.name.ifBlank { oldSlot.name },
                    hosts = slot.hosts.ifEmpty { oldSlot.hosts },
                    // 429 新槽位未表态会员保留旧认领，
                    // 退出清会员不复活
                    vipKnown = slot.loggedIn &&
                        (slot.vipKnown || oldSlot.vipKnown),
                    isVip = slot.loggedIn && if (slot.vipKnown) {
                        slot.isVip
                    } else oldSlot.isVip,
                    vipLabel = if (slot.loggedIn) {
                        slot.vipLabel.ifBlank { oldSlot.vipLabel }
                    } else "",
                    vipExpiresAt = if (slot.vipExpiresAt > 0) {
                        slot.vipExpiresAt
                    } else oldSlot.vipExpiresAt,
                )
            } else {
                merged.add(slot)
            }
        }
        return merged
    }

    /**
     * 379 登录终局复查（后台线程调用）：回源查 status，
     * accountId 非空只认 status.accounts/platforms 中
     * 目标槽位 loggedIn——槽位列表缺失/目标槽位缺失
     * 一律未核验到，顶层 loggedIn 与别家已登录都不
     * 冒充；单账号（accountId 空）认顶层 loggedIn
     * （无顶层字段时认任一槽位，单账号源槽位即自身）。
     * 退避重试至多 3 次（间隔 1.5s/3s，同现有退避
     * 量级），查不到返回 false 由调用方明说未核验到，
     * 不假报成功。日记只记模块/平台/结果/尝试次数，
     * 绝不记会话值；只查同一模块 status，不扇出。
     */
    private fun verifyStatusBlocking(
        moduleId: String,
        accountId: String,
    ): Boolean {
        val engine = moduleStore.engineFor(moduleId)
        var attempts = 0
        var verified = false
        if (engine != null) {
            // 10115 TV 核验只重试一次：status 已封顶
            // 20 秒，三次串行占池近一分钟堵详情取流；
            // 两次未核验到如实报未核验，下轮刷新再验
            val retryDelaysMs = if (tvDevice) {
                listOf(1_500L)
            } else {
                listOf(1_500L, 3_000L)
            }
            for (attempt in 0..retryDelaysMs.size) {
                if (attempt > 0) {
                    try {
                        Thread.sleep(retryDelaysMs[attempt - 1])
                    } catch (e: InterruptedException) {
                        Thread.currentThread().interrupt()
                        break
                    }
                }
                attempts++
                verified = runCatching {
                    val data = unwrapAccountEnvelope(
                        engine.accountEntry("status"),
                    ) as? JSONObject ?: return@runCatching false
                    val candidates = listOfNotNull(
                        data,
                        data.optJSONObject("user"),
                        data.optJSONObject("profile"),
                        data.optJSONObject("account"),
                        data.optJSONObject("data"),
                        data.optJSONObject("raw"),
                    )
                    val slots = candidates
                        .firstNotNullOfOrNull { candidate ->
                            ModuleAccountSlot.parseList(
                                candidate.opt("accounts")
                                    ?: candidate.opt("platforms"),
                            ).takeIf { it.isNotEmpty() }
                        } ?: emptyList()
                    if (accountId.isNotEmpty()) {
                        slots.firstOrNull { it.id == accountId }
                            ?.loggedIn == true
                    } else {
                        val topLoggedIn = candidates
                            .firstNotNullOfOrNull { candidate ->
                                if (candidate.has("loggedIn") &&
                                    candidate.opt("loggedIn") !==
                                    JSONObject.NULL
                                ) {
                                    ModuleJson.bool(
                                        candidate.opt("loggedIn"),
                                    )
                                } else {
                                    null
                                }
                            } ?: false
                        topLoggedIn || slots.any { it.loggedIn }
                    }
                }.getOrDefault(false)
                if (verified) break
            }
        }
        DiaryStore.add(
            "登录终局复查：模块 $moduleId" +
                (if (accountId.isNotEmpty()) {
                    " 平台 $accountId"
                } else {
                    ""
                }) + " 结果=" +
                (if (verified) "通过" else "未核验到") +
                " 尝试=$attempts",
        )
        return verified
    }

    /**
     * 后台线程调用：account("pullSession")，缺失时退
     * accountEntry。模块返回 {ok,data:{loggedIn,reason,error,
     * serviceVersion}}，reason 是失败分类枚举（no-session=
     * 会话还没到）。先直接读嵌套 data 再走信封解包：外层
     * ok=false 时解包会抛错把 reason 一起丢掉，日记和重试
     * 判断就都拿不到分类。日记只记 reason/error/
     * serviceVersion，绝不记票据/会话值。
     */
    /**
     * 309 登录桥 cookie 导入：account("importCookie",
     * {cookie, userAgent})，缺失退 accountEntry 同名动作；
     * 返回 loggedIn 判定同 pullSession 口径。cookie 值
     * 只进模块调用，绝不进日记/落盘（模块自己落盘会话）。
     */
    private fun importCookieBlocking(
        moduleId: String,
        cookieHeader: String,
        userAgent: String,
        accountId: String = "",
    ): PullSessionOutcome {
        val engine = moduleStore.engineFor(moduleId)
            ?: return PullSessionOutcome(false, "模块不可用")
        val payload = JSONObject()
            .put("cookie", cookieHeader)
            .put("userAgent", userAgent)
        if (accountId.isNotEmpty()) {
            payload.put("accountId", accountId)
                .put("platform", accountId)
        }
        val raw = try {
            try {
                engine.account("importCookie", payload)
            } catch (e: Exception) {
                if (e.message?.contains("超时") == true) throw e
                engine.accountEntry("importCookie", payload)
            }
        } catch (e: Exception) {
            return PullSessionOutcome(
                false, e.message ?: "cookie 导入失败",
            )
        }
        val nested = (raw as? JSONObject)?.optJSONObject("data")
        val data = nested ?: try {
            unwrapAccountEnvelope(raw)
        } catch (e: Exception) {
            null
        }
        val dict = data as? JSONObject
        // 378 登录核验：多账号只认目标平台槽位，别家
        // 已登录不能冒充这一家核验通过
        val slots = ModuleAccountSlot.parseList(
            dict?.opt("accounts") ?: dict?.opt("platforms"),
        )
        val loggedIn = if (accountId.isNotEmpty() &&
            slots.isNotEmpty()
        ) {
            slots.firstOrNull { it.id == accountId }
                ?.loggedIn == true
        } else {
            dict?.optBoolean("loggedIn") == true ||
                ModuleJson.str(dict?.opt("userId")).isNotEmpty() ||
                slots.any { it.loggedIn }
        }
        return PullSessionOutcome(
            loggedIn,
            error = if (loggedIn) "" else {
                ModuleJson.str(dict?.opt("error"))
                    .ifEmpty { "cookie 导入未确认登录" }
            },
            reason = ModuleJson.str(dict?.opt("reason")),
        )
    }

    private fun pullSessionBlocking(
        moduleId: String,
        cookieHeader: String = "",
        cookieUserAgent: String = "",
        accountId: String = "",
    ): PullSessionOutcome {
        // 无登录能力模块不调 account/accountEntry
        // pullSession、不刷失败日记（日记 #216/#223）
        if (!hasLoginCapability(manifestFor(moduleId))) {
            return PullSessionOutcome(
                false, reason = "no-account-capability",
            )
        }
        val engine = moduleStore.engineFor(moduleId)
            ?: return PullSessionOutcome(false, "模块不可用")
        val payload = if (cookieHeader.isNotBlank() ||
            accountId.isNotEmpty()
        ) {
            JSONObject()
                .put("cookie", cookieHeader)
                .put("userAgent", cookieUserAgent)
                .apply {
                    if (accountId.isNotEmpty()) {
                        put("accountId", accountId)
                        put("platform", accountId)
                    }
                }
        } else {
            null
        }
        val raw = try {
            try {
                engine.account("pullSession", payload)
            } catch (e: Exception) {
                // 超时不是「没导出 account」，换通道重试只会
                // 把等待翻倍，直接报超时
                if (e.message?.contains("超时") == true) throw e
                engine.accountEntry(
                    "pullSession", payload ?: JSONObject(),
                )
            }
        } catch (e: Exception) {
            DiaryStore.add("登录会话取回失败：模块 $moduleId（${e.message}）")
            return PullSessionOutcome(false, e.message ?: "取回登录会话失败")
        }
        val nested = (raw as? JSONObject)?.optJSONObject("data")
        val data = when {
            nested != null &&
                (nested.has("loggedIn") || nested.has("reason")) -> nested
            else -> try {
                unwrapAccountEnvelope(raw)
            } catch (e: Exception) {
                // 解包抛错但嵌套 data 里有分类时仍以分类为准
                if (nested == null) {
                    DiaryStore.add(
                        "登录会话取回失败：模块 $moduleId（${e.message}）",
                    )
                    return PullSessionOutcome(
                        false, e.message ?: "取回登录会话失败",
                    )
                }
                nested
            } as? JSONObject
                ?: return PullSessionOutcome(false, "模块未返回登录会话结果")
        }
        // 契约 1.1.0：pullSession 回 shouldExport 时
        // export 加密 PUT 会话信封（三端共用设备位）
        if (data?.optJSONObject("sessionSync")
                ?.optBoolean("shouldExport") == true &&
            lvguoSync.isLoggedIn
        ) {
            runCatching { sessionSyncFor(moduleId).pushExported() }
        }
        // 378 登录核验：给了 accountId 且模块回了槽位
        // 列表时，只认该平台槽位（顶层 loggedIn 可能是
        // 别家已登录）；没槽位列表才认顶层
        val pullSlots = ModuleAccountSlot.parseList(
            data.opt("accounts") ?: data.opt("platforms"),
        )
        var loggedIn = if (accountId.isNotEmpty() &&
            pullSlots.isNotEmpty()
        ) {
            pullSlots.firstOrNull { it.id == accountId }
                ?.loggedIn == true
        } else {
            ModuleJson.bool(data.opt("loggedIn")) ||
                pullSlots.any { it.loggedIn }
        }
        val count = ModuleJson.int(data.opt("historyCount"))
        val reason = ModuleJson.str(data.opt("reason"))
        // 365 日记#335：no-ticket 只说明没有待完成的网页
        // 登录票据，不等于未登录——原生短信登录的会话
        // 已在模块里落盘。回 status 以模块保存的会话
        // 为准再下结论，status 也说未登录才算未登录
        if (!loggedIn && reason == "no-ticket" &&
            cookieHeader.isBlank()
        ) {
            val statusLoggedIn = runCatching {
                val statusRaw = engine.accountEntry("status")
                val statusData = unwrapAccountEnvelope(statusRaw)
                    as? JSONObject
                // 378 核验：多账号只认目标槽位
                val statusSlots = ModuleAccountSlot.parseList(
                    statusData?.opt("accounts")
                        ?: statusData?.opt("platforms"),
                )
                if (accountId.isNotEmpty() &&
                    statusSlots.isNotEmpty()
                ) {
                    statusSlots.firstOrNull { it.id == accountId }
                        ?.loggedIn == true
                } else {
                    statusData != null &&
                        ModuleJson.bool(statusData.opt("loggedIn"))
                }
            }.getOrDefault(false)
            if (statusLoggedIn) {
                loggedIn = true
                DiaryStore.add(
                    "登录会话取回：模块 $moduleId no-ticket" +
                        " 但 status 已登录，按已登录处理",
                )
            }
        }
        val error = ModuleJson.str(data.opt("error"))
            .ifEmpty { ModuleJson.str(data.opt("message")) }
        val serviceVersion = ModuleJson.str(data.opt("serviceVersion"))
        DiaryStore.add(
            "登录会话取回：模块 $moduleId " +
                if (loggedIn) {
                    "已登录（模块内历史 $count 条）"
                } else {
                    "未登录"
                } +
                (if (reason.isNotEmpty()) " reason=$reason" else "") +
                (if (!loggedIn && error.isNotEmpty()) {
                    " error=$error"
                } else {
                    ""
                }) +
                (if (serviceVersion.isNotEmpty()) {
                    " serviceVersion=$serviceVersion"
                } else {
                    ""
                }),
        )
        return PullSessionOutcome(
            loggedIn = loggedIn,
            error = if (loggedIn) "" else error,
            reason = reason,
        )
    }

    /**
     * 340 头像地址合理性检查：存量截断/坏头像（域名
     * 异常、路径为空、带截断省略号、签名已过期）光看
     * 非空判不出，资料补拉永远不触发、头像长期空白。
     * 可疑即按资料不完整处理，触发短间隔补拉自愈；
     * 判定保守，正常 CDN 地址（无扩展名等）不误伤。
     */
    private fun avatarUrlSuspicious(url: String): Boolean {
        val value = url.trim()
        if (value.isEmpty()) return true
        if (!value.startsWith("http://") &&
            !value.startsWith("https://")
        ) return true
        // 截断残留：省略号/空白/占位字面量
        if (value.contains('…') || value.endsWith("...") ||
            value.any { it.isWhitespace() }
        ) return true
        val uri = runCatching { Uri.parse(value) }.getOrNull()
            ?: return true
        val host = uri.host ?: return true
        // 域名异常：无点（截断/内网名）、下划线、空标签
        if (!host.contains('.') || host.contains('_') ||
            host.startsWith(".") || host.endsWith(".") ||
            host.contains("..")
        ) return true
        // 路径为空：只有域名没有资源，必是截断
        val path = uri.path ?: return true
        if (path.isBlank() || path == "/") return true
        // 占位字面量拼进路径（…/null、…/undefined.jpg）
        if (path.split('/').any {
                it.equals("null", true) ||
                    it.equals("undefined", true) ||
                    it.startsWith("null.", true) ||
                    it.startsWith("undefined.", true)
            }
        ) return true
        // 签名过期：常见过期参数已过当前时刻（秒/毫秒）
        val nowSec = System.currentTimeMillis() / 1000L
        for (key in listOf(
            "expires", "expire", "exp", "x-expires",
            "Expires", "e",
        )) {
            val raw = runCatching {
                uri.getQueryParameter(key)
            }.getOrNull() ?: continue
            val epoch = raw.toLongOrNull() ?: continue
            val epochSec = if (epoch > 10_000_000_000L) {
                epoch / 1000L
            } else {
                epoch
            }
            // 只认像 epoch 的值（2020 年后），防误判普通参数
            if (epochSec in 1_577_836_800L until nowSec) {
                return true
            }
        }
        return false
    }

    /** 340 资料不完整统一口径：待补全/无昵称/头像为空
     *  或可疑（截断坏头像），补拉触发与节流共用。 */
    private fun profileIncomplete(profile: AccountProfile?): Boolean {
        if (profile == null) return true
        // 被证据门降级后整体 loggedIn=false 判完整会
        // 自锁：昵称永不补拉、进我的等 5 分钟。多槽
        // 位任一缺昵称头像即不完整走 45 秒补刷
        if (profile.accounts.size > 1 &&
            profile.accounts.any {
                it.loggedIn &&
                    (it.accountName.isBlank() ||
                        it.avatarUrl.isBlank())
            }
        ) {
            return true
        }
        if (!profile.loggedIn) return false
        // 多账号（爱优腾三平台各自头像昵称）：任一已
        // 登录槽位缺昵称/头像即不完整，进我的 45 秒
        // 短间隔补刷 status/profile，不再因 accounts
        // 非空就判完整、头像昵称长期空白等 5 分钟
        if (profile.accounts.isNotEmpty()) {
            return profile.accounts.any { slot ->
                slot.loggedIn &&
                    (slot.accountName.isBlank() ||
                        avatarUrlSuspicious(slot.avatarUrl))
            }
        }
        return profile.profilePending ||
            profile.name.isBlank() ||
            avatarUrlSuspicious(profile.avatarUrl)
    }

    /**
     * 326 账号资料宽容解析：status/profile 顶层与
     * user/profile/account 嵌套都认，昵称/头像别名给全；
     * 未登录强制清昵称头像，防残留假登录。
     */
    private fun parseAccountProfile(
        data: JSONObject,
        fallback: AccountProfile? = null,
    ): AccountProfile {
        val candidates = listOfNotNull(
            data,
            data.optJSONObject("user"),
            data.optJSONObject("profile"),
            data.optJSONObject("account"),
            data.optJSONObject("data"),
            // 330 红果 profile 原始资料在 raw 里（user_name/
            // expand_avatar_url 等），一并认
            data.optJSONObject("raw"),
        )
        fun firstText(keys: List<String>): String {
            for (candidate in candidates) {
                for (key in keys) {
                    val value = ModuleJson.str(candidate.opt(key))
                    if (value.isNotBlank()) return value
                }
            }
            return ""
        }
        fun firstBool(key: String): Boolean? {
            for (candidate in candidates) {
                if (candidate.has(key) &&
                    candidate.opt(key) !== JSONObject.NULL
                ) {
                    return ModuleJson.bool(candidate.opt(key))
                }
            }
            return null
        }
        // 369 多账号：status.accounts/platforms 给各平台
        // 登录态，任一已登录即整体已登录（对齐 iOS）
        // 379 status 部分回 accounts 时按 id 合并，
        // 缺失槽位保留旧值，不整份替换误伤另两家
        val statusAccounts = mergeAccountSlots(
            fallback?.accounts ?: emptyList(),
            candidates.firstNotNullOfOrNull {
                ModuleAccountSlot.parseList(
                    it.opt("accounts") ?: it.opt("platforms"),
                ).takeIf { slots -> slots.isNotEmpty() }
            } ?: emptyList(),
        )
        val loggedIn = (firstBool("loggedIn")
            ?: fallback?.loggedIn ?: false) ||
            statusAccounts.any { it.loggedIn }
        val name = firstText(
            listOf(
                "name", "nickname", "nickName", "userName",
                "username", "displayName", "user_name",
                "screen_name",
            ),
        ).let { parsed ->
            // 343 模块假昵称不遮蔽 raw 真昵称
            if (parsed == "红果用户") {
                firstText(listOf("user_name", "nickname", "screen_name"))
                    .takeIf { it.isNotBlank() && it != "红果用户" }
                    ?: ""
            } else {
                parsed
            }
        }.ifBlank { fallback?.name?.takeIf { it != "红果用户" } ?: "" }
        // 330 头像优先稳定大图：红果 avatar_url 带签名会过期
        // （过期后图床 403、头像空白），expand_avatar_url /
        // avatarLarge 是稳定地址，必须排在签名地址前面。
        // 340 头像候选按优先级收集，挑第一个不可疑的：
        // 首选字段是截断坏地址时不顶掉后面完好的备选
        // 地址；全可疑才用首个（界面先试，pending 触发
        // 补拉自愈）；新资料无头像时沿用旧的不可疑头像
        val avatarKeys = listOf(
            "expand_avatar_url", "avatarLarge",
            "avatar_large", "avatar", "avatarUrl",
            "avatar_url", "headImg", "headimgurl",
            "head_img", "headUrl", "head_url",
            "avatarThumb", "avatarThumbUrl", "userAvatar",
            "profileImage", "icon",
        )
        val avatarCandidates = avatarKeys.mapNotNull { key ->
            firstText(listOf(key)).takeIf { it.isNotBlank() }
        }.distinct()
        val avatar = (avatarCandidates.firstOrNull {
            !avatarUrlSuspicious(it)
        } ?: avatarCandidates.firstOrNull())?.let { raw ->
            // 343 头像规范化：协议相对补 https、http 升 https
            // （http 图床 301 跨协议重定向加载器不跟，永久占位）
            when {
                raw.startsWith("//") -> "https:$raw"
                raw.startsWith("http://") ->
                    "https://" + raw.removePrefix("http://")
                else -> raw
            }
        }
            ?: fallback?.avatarUrl?.takeIf {
                !avatarUrlSuspicious(it)
            }
            ?: fallback?.avatarUrl ?: ""
        fun firstLong(keys: List<String>): Long? {
            for (candidate in candidates) {
                for (key in keys) {
                    if (candidate.has(key) &&
                        candidate.opt(key) !== JSONObject.NULL
                    ) {
                        return candidate.optLong(key, -1)
                            .takeIf { it >= 0 }
                    }
                }
            }
            return null
        }
        return AccountProfile(
            loggedIn = loggedIn,
            name = if (loggedIn) name else "",
            avatarUrl = if (loggedIn) {
                avatar.takeIf {
                    it.startsWith("http://") ||
                        it.startsWith("https://")
                } ?: ""
            } else {
                ""
            },
            statusText = firstText(
                listOf("statusText", "message"),
            ).ifBlank { fallback?.statusText ?: "" },
            profilePending = loggedIn &&
                (firstBool("profilePending") == true ||
                    name.isBlank() ||
                    avatarUrlSuspicious(avatar)),
            followingCount = if (loggedIn) {
                firstLong(
                    listOf(
                        "followingCount", "following_count",
                        "followCount",
                    ),
                ) ?: fallback?.followingCount ?: -1
            } else {
                -1
            },
            followerCount = if (loggedIn) {
                firstLong(
                    listOf(
                        "followerCount", "follower_count",
                        "fansCount", "fans_count",
                    ),
                ) ?: fallback?.followerCount ?: -1
            } else {
                -1
            },
            accounts = statusAccounts,
        )
    }

    // 390 登录假阳性门：多账号槽位显示已登录须有证据
    // ——槽位昵称非空，或本机持久化的已核验记录（登录
    // 终局核验通过时写、退出时清）。旧模块以游客 cookie
    // 在场报已登录（真机 3/3 假阳性）在此降为未登录；
    // 源 1.0.7 已整组证据判定，本门兜旧版缓存模块。
    private fun verifiedSlotKeys(): Set<String> =
        appContext.getSharedPreferences(
            "verified_account_slots", 0,
        ).getStringSet("keys", emptySet()) ?: emptySet()

    private fun markSlotVerified(moduleId: String, slotId: String) {
        // 440 默认本家：三新源空 slotId 默认
        // moduleId，核验键 platform:platform
        val slot = slotId.ifEmpty {
            if (moduleId in webPlatforms) moduleId
            else ""
        }
        if (slot.isEmpty()) return
        val prefs = appContext.getSharedPreferences(
            "verified_account_slots", 0,
        )
        val keys = (prefs.getStringSet("keys", emptySet())
            ?: emptySet()).toMutableSet()
        keys.add("$moduleId:$slot")
        prefs.edit().putStringSet("keys", keys).apply()
    }

    private fun clearSlotVerified(moduleId: String, slotId: String) {
        val prefs = appContext.getSharedPreferences(
            "verified_account_slots", 0,
        )
        val keys = (prefs.getStringSet("keys", emptySet())
            ?: emptySet()).toMutableSet()
        // 440 默认本家同 mark；非三平台空 slotId
        // 仍清该模块全部核验（退出整源口径不变）
        val slot = slotId.ifEmpty {
            if (moduleId in webPlatforms) moduleId
            else ""
        }
        if (slot.isEmpty()) {
            keys.removeAll { it.startsWith("$moduleId:") }
        } else {
            keys.remove("$moduleId:$slot")
        }
        prefs.edit().putStringSet("keys", keys).apply()
    }

    /** 440 证据门：多账号与单账号同口径——已登录
     *  须有昵称/头像/hasLoginEvidence/核验键任一，
     *  无证据降未登录（旧版 size<=1 直接放行，单
     *  账号游客 cookie 假阳性漏过）。顶层 loggedIn
     *  与槽位对齐在 refreshAccountStatus 发布处。 */
    private fun gateAccountSlots(
        moduleId: String,
        slots: List<ModuleAccountSlot>,
    ): List<ModuleAccountSlot> {
        if (slots.isEmpty()) return slots
        val verified = verifiedSlotKeys()
        return slots.map { slot ->
            if (slot.loggedIn &&
                slot.accountName.isBlank() &&
                slot.avatarUrl.isBlank() &&
                !slot.hasLoginEvidence &&
                "$moduleId:${slot.id}" !in verified
            ) {
                slot.copy(
                    loggedIn = false,
                    accountName = "",
                    avatarUrl = "",
                    vipKnown = false,
                    isVip = false,
                    vipLabel = "",
                )
            } else {
                slot
            }
        }
    }

    /** 406 刷新同步：拉绿果会话自动免登+真刷状态+同步。 */
    fun refreshAccountAndSession() {
        message = "正在刷新同步登录状态…"
        pullSessionSync(force = true)
        refreshAccountStatuses()
        syncLvguoNow()
    }

    fun refreshAccountStatuses() {
        val targets = modules.filter { it.hasLogin }
        if (!tvDevice) {
            targets.forEach { refreshAccountStatus(it.id) }
            return
        }
        // 10115 TV 账号状态刷新错峰：多源 status 同刻
        // 并发各占一份 WebView 实例抢 CPU，导航切换/
        // 焦点移动同帧卡顿；当前源先验，其余每 1.2 秒
        // 放一家，资料晚到几秒不影响浏览播放
        val ordered = targets.sortedByDescending { it.isCurrent }
        scope.launch {
            ordered.forEachIndexed { index, module ->
                if (index > 0) delay(1_200L)
                refreshAccountStatus(module.id)
            }
        }
    }

    /** 330 进「我的」时补刷：头像/昵称缺失或资料过期才查，
     *  不反复打账号接口。 */
    fun refreshAccountStatusesOnMine() {
        // 进我的页先拉会话 import（对齐 iOS 进账号页
        // pullAll），否则别端刚登录本机仍显未登录
        pullSessionSync()
        val now = System.currentTimeMillis()
        modules.filter { it.hasLogin }.forEach { module ->
            val profile = accountProfiles[module.id]
            // 340 不完整（含头像可疑）45 秒短间隔重试，
            // 完整 5 分钟；旧版写反，不完整等 30 分钟
            val incomplete = profileIncomplete(profile)
            val interval = if (incomplete) 45_000L else 300_000L
            if (now - (accountRefreshAt[module.id] ?: 0L) >= interval) {
                // 435 时间戳由refreshAccountStatus内记，
                // 此处预记会触发其60秒降频误拦
                refreshAccountStatus(module.id)
            }
        }
    }

    /** 429 先认VIP：调源vipStatus只读缓存（源不探活
     *  不打会员接口），串行单平台。结果合并进槽位并
     *  记日记；失败/未知不猜、不拦播放。后台线程调用。 */
    private fun fetchVipStatusBlocking(
        moduleId: String,
        rawAccountId: String,
    ): ModuleAccountSlot? {
        // 440 VIP 链默认本家：三新源空 accountId
        // 默认 moduleId（parseVip 本身不改）
        val accountId = defaultAccountId(
            moduleId, rawAccountId,
        )
        val manifest = manifestFor(moduleId) ?: return null
        if (!manifest.hasVipStatus || accountId.isEmpty()) {
            return null
        }
        return runCatching {
            val engine = moduleStore.engineFor(moduleId)
                ?: return@runCatching null
            val payload = JSONObject()
                .put("accountId", accountId)
                .put("platform", accountId)
            val data = unwrapAccountEnvelope(
                engine.accountEntry("vipStatus", payload),
            ) as? JSONObject ?: return@runCatching null
            // 响应形状容忍：顶层平铺/嵌套vip/account/
            // accounts列表找本平台
            val fromList = ModuleAccountSlot.parseList(
                data.opt("accounts") ?: data.opt("platforms"),
            ).firstOrNull { it.id == accountId }
            val vip = ModuleAccountSlot.parseVip(data)
            // 430 容错降级不丢会员：本次未知（源缓存
            // 未认/返回形状怪）时保留旧槽位已认会员，
            // 不拿 unknown 覆盖；本次明确表态才更新
            // （含过期/非会员，known=true 时以本次为准）
            val oldSlot = accountProfiles[moduleId]?.accounts
                ?.firstOrNull { it.id == accountId }
            val newKnown = (vip[0] as Boolean) ||
                fromList?.vipKnown == true
            val known = newKnown || oldSlot?.vipKnown == true
            val isVip = if (newKnown) {
                (vip[1] as Boolean) ||
                    fromList?.isVip == true
            } else {
                oldSlot?.isVip == true
            }
            val label = (vip[2] as String)
                .ifBlank { fromList?.vipLabel ?: "" }
                .ifBlank {
                    if (newKnown) "" else oldSlot?.vipLabel ?: ""
                }
            val expires = (vip[3] as Long).takeIf { it > 0 }
                ?: fromList?.vipExpiresAt?.takeIf { it > 0 }
                ?: oldSlot?.vipExpiresAt ?: 0L
            DiaryStore.add(
                "先认VIP：模块 $moduleId 平台=$accountId" +
                    " known=$known isVip=$isVip" +
                    " label=${label.ifBlank { "未知" }}",
            )
            val old = accountProfiles[moduleId]
            val base = old?.accounts
                ?.firstOrNull { it.id == accountId }
                ?: fromList
                ?: ModuleAccountSlot(
                    id = accountId, name = accountId,
                    loggedIn = true,
                )
            val updated = base.copy(
                vipKnown = known,
                isVip = known && isVip,
                vipLabel = if (known) label else "",
                vipExpiresAt = expires,
            )
            if (old != null) {
                val accounts = if (old.accounts.any {
                        it.id == accountId
                    }) {
                    old.accounts.map {
                        if (it.id == accountId) updated else it
                    }
                } else {
                    old.accounts + updated
                }
                accountProfiles[moduleId] =
                    old.copy(accounts = accounts)
            }
            updated
        }.onFailure { e ->
            DiaryStore.add(
                "先认VIP失败：模块 $moduleId 平台=$accountId" +
                    "（${e.message}）",
            )
        }.getOrElse {
            // 430 失败降级：回旧槽位已认会员，不丢
            accountProfiles[moduleId]?.accounts
                ?.firstOrNull { it.id == accountId }
        }
    }

    private fun refreshAccountStatus(moduleId: String) {
        // 435 降频：#485先认VIP每隔几秒刷一轮三
        // 平台+会话注入反复，播放期尤其刷屏。已有
        // 资料时60秒内不重复刷新（登录/import路径
        // 先清accountRefreshAt，不受影响）
        val nowMs435 = System.currentTimeMillis()
        if (accountProfiles[moduleId] != null &&
            nowMs435 - (accountRefreshAt[moduleId] ?: 0L) <
            60_000L
        ) {
            return
        }
        accountRefreshAt[moduleId] = nowMs435
        // 289：无账号能力模块（hgai/ai2048/taiav 等）
        // 直接跳过，afterInstall/启用/同步后调用都经此门
        val manifest = moduleStore.modules
            .firstOrNull { it.id == moduleId }?.manifest
        // 294：status 只问登录能力模块，纯历史模块未
        // 导出 accountEntry 会刷失败日记
        if (!hasLoginCapability(manifest)) return
        val generation = (accountStatusGeneration[moduleId] ?: 0) + 1
        accountStatusGeneration[moduleId] = generation
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = moduleStore.engineFor(moduleId)
                        ?: throw ModuleException("模块不可用")
                    val raw = engine.accountEntry("status")
                    val data = unwrapAccountEnvelope(raw) as? JSONObject
                        ?: throw ModuleException("模块未返回账号状态")
                    var profile = parseAccountProfile(data)
                    // 379 status 部分回槽位：与旧资料按 id
                    // 合并，缺失槽位保留旧值（另两家不误伤）
                    val oldAccounts =
                        accountProfiles[moduleId]?.accounts
                            ?: emptyList()
                    if (oldAccounts.isNotEmpty()) {
                        val mergedAccounts = mergeAccountSlots(
                            oldAccounts, profile.accounts,
                        )
                        profile = profile.copy(
                            accounts = mergedAccounts,
                            loggedIn = profile.loggedIn ||
                                mergedAccounts.any { it.loggedIn },
                        )
                    }
                    // 369 manifest 槽位补齐 status 没给的平台行
                    val manifestSlots = manifest?.accountSlots
                        ?: emptyList()
                    if (manifestSlots.isNotEmpty()) {
                        val merged = profile.accounts.toMutableList()
                        for (slot in manifestSlots) {
                            if (merged.none { it.id == slot.id }) {
                                merged.add(slot)
                            }
                        }
                        profile = profile.copy(accounts = merged)
                    }
                    // 326 登录时资料没拉到（profilePending/
                    // 无昵称头像）主动补拉 profile，不让我的
                    // 页长期无名无头像；补拉失败保留 status。
                    if (profile.loggedIn &&
                        profileIncomplete(profile)
                    ) {
                        val filled = runCatching {
                            val profileData = unwrapAccountEnvelope(
                                engine.accountEntry("profile"),
                            ) as? JSONObject
                                ?: throw ModuleException(
                                    "模块未返回账号资料",
                                )
                            parseAccountProfile(profileData, profile)
                        }.onFailure { e ->
                            // 336 补拉失败原因记日记，不再静默
                            // 无名无头像查无实据
                            DiaryStore.add(
                                "账号资料补全失败：模块 $moduleId" +
                                    "（${e.message}）",
                            )
                        }.getOrNull()
                        if (filled != null) {
                            profile = filled
                            DiaryStore.add(
                                "账号资料补全：模块 $moduleId " +
                                    "昵称=${profile.name.isNotBlank()} " +
                                    "头像=${profile.avatarUrl.isNotBlank()}",
                            )
                        }
                    }
                    // 429 status后串行先认VIP（只读源缓存，
                    // 已登录槽位逐家，不扇出不探活）
                    if (manifest?.hasVipStatus == true) {
                        var accounts = profile.accounts
                        for (slot in accounts.filter {
                            it.loggedIn
                        }) {
                            val vipSlot = fetchVipStatusBlocking(
                                moduleId, slot.id,
                            ) ?: continue
                            accounts = accounts.map {
                                if (it.id == slot.id) {
                                    it.copy(
                                        vipKnown =
                                            vipSlot.vipKnown,
                                        isVip = vipSlot.isVip,
                                        vipLabel =
                                            vipSlot.vipLabel,
                                        vipExpiresAt =
                                            vipSlot.vipExpiresAt,
                                    )
                                } else it
                            }
                        }
                        profile = profile.copy(
                            accounts = accounts,
                        )
                    }
                    profile
                }
            }
            if (accountStatusGeneration[moduleId] != generation) {
                return@launch
            }
            result.onSuccess { profile ->
                // 361 status晚到不许把myProfile回填的关注/粉丝数
                // 打回-1/0：新值缺失或为0而旧值有数时保留旧数
                val oldProfile = accountProfiles[moduleId]
                accountProfiles[moduleId] = if (oldProfile != null) {
                    // 379 发布前再与最新旧槽位按 id 合并：
                    // status 部分回槽位时缺失的另两家保留
                    // 旧值，不被整份替换打回未登录
                    val mergedAccounts = mergeAccountSlots(
                        oldProfile.accounts, profile.accounts,
                    )
                    val gatedAccounts = gateAccountSlots(
                        moduleId, mergedAccounts,
                    )
                    profile.copy(
                        accounts = gatedAccounts,
                        // 440 顶层与槽位对齐：有槽位只
                        // 认槽位（单账号同口径），无槽位
                        // 才认顶层
                        loggedIn = if (
                            gatedAccounts.isNotEmpty()
                        ) {
                            gatedAccounts.any { it.loggedIn }
                        } else {
                            profile.loggedIn
                        },
                        followingCount = if (
                            profile.followingCount > 0
                        ) {
                            profile.followingCount
                        } else {
                            oldProfile.followingCount
                        },
                        followerCount = if (
                            profile.followerCount > 0
                        ) {
                            profile.followerCount
                        } else {
                            oldProfile.followerCount
                        },
                    )
                } else {
                    val gated = gateAccountSlots(
                        moduleId, profile.accounts,
                    )
                    if (gated.isNotEmpty()) {
                        profile.copy(
                            accounts = gated,
                            loggedIn = gated.any { it.loggedIn },
                        )
                    } else {
                        profile
                    }
                }
                publishModules()
                if (accountProfiles[moduleId]?.loggedIn == true) {
                    maybeKeepAlive(moduleId)
                }
            }.onFailure { e ->
                // 查不到状态不许冒充「未登录」：有旧资料保留旧的，
                // 没有就把失败原因摆到账号卡上，并记日记
                DiaryStore.add(
                    "账号状态查询失败：模块 $moduleId（${e.message}）",
                )
                if (accountProfiles[moduleId] == null) {
                    accountProfiles[moduleId] = AccountProfile(
                        statusText = "状态查询失败：${e.message ?: "未知错误"}",
                    )
                    publishModules()
                }
            }
        }
    }

    /**
     * 会话保活（模块 4.0.0 accountApi keepAlive）：status 只
     * 看本地 cookie 在不在，会话在服务端过期了界面还显示已
     * 登录，直到同步历史才报错。已登录时每 6 小时至多探一
     * 次，模块内部会探测并在失效时经会话桥自动恢复；探完
     * 若掉线立刻刷新状态，不让界面继续假报已登录。失败只
     * 记日记，不打扰用户（网络抖动模块自己不会误踢）。
     */
    private fun maybeKeepAlive(moduleId: String) {
        // 无账号能力不调 keepAlive，也不占 6 小时节流位
        if (!hasAccountCapability(manifestFor(moduleId))) return
        val now = System.currentTimeMillis()
        val last = accountKeepAliveAt[moduleId] ?: 0L
        if (now - last < 6 * 60 * 60 * 1000L) return
        accountKeepAliveAt[moduleId] = now
        scope.launch {
            val stillLoggedIn = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = moduleStore.engineFor(moduleId)
                        ?: return@runCatching null
                    val data = unwrapAccountEnvelope(
                        engine.accountEntry("keepAlive"),
                    ) as? JSONObject ?: return@runCatching null
                    ModuleJson.bool(data.opt("loggedIn"))
                }.getOrNull()
            }
            when (stillLoggedIn) {
                false -> {
                    DiaryStore.add(
                        "会话保活：模块 $moduleId 会话已失效且未能恢复",
                    )
                    refreshAccountStatus(moduleId)
                }
                true -> {
                    DiaryStore.add(
                        "会话保活：模块 $moduleId 会话有效",
                    )
                    val profile = accountProfiles[moduleId]
                    if (profile != null &&
                        profileIncomplete(profile)
                    ) {
                        refreshAccountStatus(moduleId)
                    }
                }
                null -> DiaryStore.add(
                    "会话保活：模块 $moduleId 探测未完成（不影响当前状态）",
                )
            }
        }
    }

    /**
     * 同步历史（6.6 双向）：historySyncEntry 命令优先，否则
     * accountEntry("history") 拉取合并；合并后把本地全量经
     * pushHistory 回推（对齐 iOS 2.2.22），推送失败不影响拉取
     * 结果但要在文案里说清。未登录时先试一次 pullSession
     * （登录页验完码但关页时会话还没到、或上次取回失败，
     * 点同步历史能把会话接回来），仍未登录则模块的真实
     * 错误（「尚未登录…」）原样展示。
     */
    fun syncHistory(
        module: UiModuleItem,
        successPrefix: String = "",
    ) {
        // 379 登录成功后同步：成功文案作前缀保留，
        // 不被「正在同步…」覆盖（完成/失败同样带前缀）
        val prefix = if (successPrefix.isEmpty()) {
            ""
        } else {
            "$successPrefix，"
        }
        if (!hasHistoryCapability(manifestFor(module.id)) ||
            historyLatched(module.id)
        ) {
            // 326 真同步口径：无账号历史能力如实说明，
            // 不再把数本机条数冒充已同步。
            publishHistory()
            val local = historyStore.entries.count {
                it.source == module.id
            }
            DiaryStore.add(
                "历史同步：模块 ${module.id} 不支持账号历史同步，" +
                    "本机该源历史 $local 条未与账号同步",
            )
            message = prefix + (if (historyLatched(module.id)) {
                "「${module.name}」当前模块版本不支持历史同步，" +
                    "请在模块仓库更新模块；本机历史 $local 条未同步"
            } else {
                "「${module.name}」不支持账号历史同步，" +
                    "本机历史 $local 条未与账号同步"
            })
            return
        }
        val nowSync = System.currentTimeMillis()
        if (nowSync - (historySyncAt[module.id] ?: 0L) <
            60_000L
        ) {
            DiaryStore.add(
                "历史同步限频跳过：模块 ${module.id}",
            )
            return
        }
        historySyncAt[module.id] = nowSync
        if (!historySyncRunning.add(module.id)) {
            message = prefix + "「${module.name}」历史正在同步…"
            return
        }
        message = prefix + "正在同步「${module.name}」历史…"
        scope.launch {
            try {
                val outcome = withContext(Dispatchers.IO) {
                    val engine = moduleStore.engineFor(module.id)
                        ?: throw ModuleException("模块不可用")
                    var freshLoggedIn: Boolean? = null
                    if (accountProfiles[module.id]?.loggedIn != true) {
                        freshLoggedIn =
                            pullSessionBlocking(module.id).loggedIn
                    }
                    val manifest = engine.manifest
                    fun fetchHistory(): Any? {
                        val payload = JSONObject().put("limit", 1000) // 342 云端489条，100拉不全
                        return when {
                            manifest.hasHistorySyncEntry ->
                                engine.account(
                                    manifest.historySyncEntry, payload,
                                )
                            hasHistoryCapability(manifest) ->
                                engine.accountEntry("history", payload)
                            else -> throw ModuleException(
                                "该模块未声明历史同步",
                            )
                        }
                    }
                    val raw = try {
                        fetchHistory()
                    } catch (e: Exception) {
                        // 会话刚失效时接回一次再重试一轮。
                        if (hasLoginCapability(manifest) &&
                            (e.message ?: "").contains("未登录")
                        ) {
                            freshLoggedIn =
                                pullSessionBlocking(module.id).loggedIn
                            fetchHistory()
                        } else {
                            throw e
                        }
                    }
                    val data = unwrapAccountEnvelope(raw)
                    // 365 日记#335：云端历史拉取成功本身就证明
                    // 会话有效，覆盖 pullSession 的假阴性
                    // （no-ticket），不让回推门控误拦；
                    // 模块侧 pushHistory 仍有自己的登录门控
                    if (freshLoggedIn == false) {
                        freshLoggedIn = true
                    }
                    // 424 librarySync 拉取 payload 带
                    // warning/results（每平台登录态/条数/
                    // 原因），旧版全吞、空结果只报「没有
                    // 新的观看历史」误导；逐平台记日记，
                    // warning 留给文案。data 是 JSONArray
                    // 时无这些字段，跳过。
                    val dataObj = data as? JSONObject
                    val pullWarning = dataObj?.let {
                        ModuleJson.str(it.opt("warning"))
                    }.orEmpty()
                    val pullResults =
                        dataObj?.optJSONArray("results")
                    if (pullResults != null) {
                        for (i in 0 until pullResults.length()) {
                            val r = pullResults.optJSONObject(i)
                                ?: continue
                            val rItems = r.optJSONArray("items")
                                ?.length()
                                ?: ModuleJson.int(r.opt("items"))
                            DiaryStore.add(
                                "历史同步平台：模块 ${module.id}" +
                                    " platform=" +
                                    ModuleJson.str(
                                        r.opt("platform"),
                                    ) +
                                    " loggedIn=" +
                                    ModuleJson.bool(
                                        r.opt("loggedIn"),
                                    ) +
                                    " supported=" +
                                    ModuleJson.bool(
                                        r.opt("supported"),
                                    ) +
                                    " items=$rItems" +
                                    " warning=" +
                                    ModuleJson.str(
                                        r.opt("warning"),
                                    ).take(120),
                            )
                        }
                    }
                    val hasMore = dataObj
                        ?.opt("hasMore")?.let { ModuleJson.bool(it) }
                        ?: false
                    var merged = mergeSyncedHistory(data, module.id)
                    // 424 librarySync 源收藏与历史分开读：
                    // 历史拉完再拉 favorites，逐条标
                    // favorite=true 合并；失败不影响
                    // 历史结果，只记日记。
                    if ("librarySync" in manifest.capabilities) {
                        runCatching {
                            val favData = unwrapAccountEnvelope(
                                engine.accountEntry(
                                    "favorites",
                                    JSONObject().put("limit", 1000),
                                ),
                            )
                            val favObj = favData as? JSONObject
                            val favRows = when (favData) {
                                is JSONArray -> favData
                                is JSONObject ->
                                    favData.optJSONArray("items")
                                        ?: favData
                                            .optJSONArray("favorites")
                                else -> null
                            }
                            var favMerged = 0
                            if (favRows != null &&
                                favRows.length() > 0
                            ) {
                                val marked = JSONArray()
                                for (i in 0 until favRows.length()) {
                                    val item =
                                        favRows.optJSONObject(i)
                                            ?: continue
                                    marked.put(
                                        JSONObject(item.toString())
                                            .put("favorite", true),
                                    )
                                }
                                if (marked.length() > 0) {
                                    favMerged = mergeSyncedHistory(
                                        marked, module.id,
                                    )
                                }
                            }
                            merged += favMerged
                            DiaryStore.add(
                                "收藏同步：模块 ${module.id}" +
                                    " 并入 $favMerged 条" +
                                    " warning=" +
                                    favObj?.let {
                                        ModuleJson.str(
                                            it.opt("warning"),
                                        )
                                    }.orEmpty().take(120),
                            )
                        }.onFailure {
                            DiaryStore.add(
                                "收藏同步失败：模块 ${module.id}" +
                                    "（${it.message ?: ""}），" +
                                    "历史结果不受影响",
                            )
                        }
                    }
                    HistorySyncOutcome(
                        merged,
                        pushHistoryBlocking(
                            module.id,
                            knownLoggedIn = freshLoggedIn,
                        ),
                        hasMore,
                        pullWarning,
                    )
                }
                val (count, push, hasMore, pullWarning) = outcome
                publishHistory()
                val pushResult = push.result
                val pushedCount = pushResult?.pushed
                val pushText = when {
                    push.state == "failed" ->
                        "，回推失败（下次同步重试）"
                    push.state == "notLoggedIn" ->
                        "，未登录未回推本机历史"
                    push.state == "noItems" -> ""
                    pushResult != null &&
                        pushResult.accepted == 0 && push.sent > 0 ->
                        "，模块未接受本机历史"
                    pushedCount != null && pushedCount < push.sent ->
                        "，账号侧待写回" +
                            (pushResult?.reason?.takeIf {
                                it.isNotBlank()
                            }?.let { "（${it.take(24)}）" } ?: "")
                    pushResult != null ->
                        "，本机历史已合并"
                    else -> ""
                }
                DiaryStore.add(
                    "历史同步：模块 ${module.id} 并入 $count 条" +
                        "，回推状态=${push.state} 发送=${push.sent}" +
                        " accepted=${push.result?.accepted}" +
                        " pushed=${push.result?.pushed}" +
                        " reason=${push.result?.reason ?: ""}" +
                        if (hasMore) "，账号侧还有更多未拉全" else "",
                )
                message = prefix + (if (count > 0) {
                    "已同步 $count 条观看历史"
                } else if (pullWarning.isNotBlank()) {
                    // 424 空结果带源 warning（如未登录）时
                    // 说真实原因，不误导成没有新历史
                    pullWarning.trim().take(60)
                } else {
                    "没有新的观看历史"
                }) + pushText +
                    if (hasMore) "（仅最近一批，未全量）" else ""
                refreshAccountStatus(module.id)
                // 官方双向对账：官方合并结果汇入绿果
                // 总账本（最高），再由总账本分发其他端
                scheduleLvguoSync()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 326：404 也是同步失败，不冒充已同步；
                // 本机历史保留，登录态不作废。
                val msg = e.message ?: ""
                if (msg.contains("未知的账号操作") ||
                    msg.contains("unknown", ignoreCase = true)
                ) {
                    manifestFor(module.id)?.version?.let {
                        historyUnknownLatch[module.id] = it
                    }
                }
                publishHistory()
                val local = historyStore.entries.count {
                    it.source == module.id
                }
                DiaryStore.add(
                    "历史同步失败：模块 ${module.id}（$msg）" +
                        "本机该源历史 $local 条已保留",
                )
                message = prefix + (if (historyLatched(module.id)) {
                    "「${module.name}」当前模块版本不支持历史同步，" +
                        "请在模块仓库更新模块；本机 $local 条已保留"
                } else {
                    "账号历史同步失败：" +
                        msg.ifBlank { "未知错误" } +
                        "，本机 $local 条已保留、未完成同步"
                })
            } finally {
                historySyncRunning.remove(module.id)
            }
        }
    }

    /**
     * 进度回写后的防抖推送（6.6）：同一模块 5 秒内连写只推一轮；
     * 模块未声明历史能力/未实现 pushHistory 时 pushHistoryBlocking
     * 返回 null 静默结束，不打扰播放。
     */
    private fun scheduleHistoryPush(moduleId: String) {
        if (moduleId.isEmpty()) return
        // 无历史能力连防抖任务都不排（pushHistoryBlocking
        // 内另有一道同口径门控兜底）
        if (!hasHistoryCapability(manifestFor(moduleId))) return
        if (historyLatched(moduleId)) return
        historyPushJobs[moduleId]?.cancel()
        historyPushJobs[moduleId] = scope.launch {
            // TV 防抖拉长：旧 5s 与播放进度周期相等等于
            // 播放中每 5s 向源 pushHistory 占池；TV 60s
            delay(60_000)
            withContext(Dispatchers.IO) {
                pushHistoryBlocking(moduleId)
            }
        }
    }

    /**
     * 后台线程调用：本地该模块历史全量 → accountEntry pushHistory。
     * 字段按模块实际契约给全别名（绿果 4.0.0 normalizeSyncItem）：
     * sourceId/seriesId/id 为源内 id、cover 与 coverURL、episode
     * 为 1 基集号（episodeIndex 为 0 基下标）、positionMs/
     * durationMs 为毫秒（positionSeconds/durationSeconds 为秒，
     * 供旧契约模块）、totalEpisodes 与 episodeCount、updatedAt
     * 为 ISO 字符串。返回模块接受条数；本地无条目/模块未声明
     * 能力返回 null；推了但模块未接受返回 -1（调用方明示）。
     */
    private fun pushHistoryBlocking(
        moduleId: String,
        knownLoggedIn: Boolean? = null,
    ): HistoryPushOutcome {
        val loggedIn = knownLoggedIn
            ?: accountProfiles[moduleId]?.loggedIn
        if (loggedIn == false) {
            return HistoryPushOutcome("notLoggedIn")
        }
        val engine = moduleStore.engineFor(moduleId)
            ?: return HistoryPushOutcome("failed")
        if (!hasHistoryCapability(engine.manifest) ||
            historyLatched(moduleId)
        ) {
            return HistoryPushOutcome("unsupported")
        }
        // 342 增量回推：只推水位后变更（首推水位0），单批
        // 200 条；全量回推 300+ 条模块限速写回必超时。
        // 本地修复（未发版）：旧版取最新 200 条却把水位
        // 推进到最新条时间，200 条以外的较旧变更从此
        // 永远 <=水位、再也推不出去（首推 489 条丢 289）。
        // 现按时间升序分批：批量源一轮内逐批推完、水位
        // 逐批推进，失败停在失败批前；librarySync 逐条
        // 单发只取最旧 200 条一轮，水位只推到本批末，
        // 下轮继续，不吞条目。源为空的旧条目按 dramaId
        // 前缀认源（normalized 已补，此处双保险）。
        val watermark = settingsStore.getString(
            "historyPushWatermark:$moduleId",
        ).toLongOrNull() ?: 0L
        val changedAll = historyStore.entries
            .filter {
                (it.source == moduleId ||
                    it.dramaId.startsWith("$moduleId:")) &&
                    // 收藏变更时刻也算变更（取消收藏
                    // 不再靠刷新进度时间才推得出去）
                    maxOf(it.updatedAt, it.favoriteUpdatedAt) >
                        watermark
            }
            .sortedBy {
                maxOf(it.updatedAt, it.favoriteUpdatedAt)
            }
        val isLibrarySync =
            "librarySync" in engine.manifest.capabilities
        val changed = if (isLibrarySync) {
            changedAll.take(200)
        } else {
            changedAll
        }
        val tombstoneEntries = historyStore.tombstones.entries
            .filter { (dramaId, deletedAt) ->
                dramaId.startsWith("$moduleId:") &&
                    deletedAt > watermark
            }.map { it.key to it.value }
        // 424 墓碑时间纳入水位：旧版只算 changed，
        // 只有墓碑的轮次水位不推进、每轮重发删除
        val maxSentAt = maxOf(
            watermark,
            changed.maxOfOrNull {
                maxOf(it.updatedAt, it.favoriteUpdatedAt)
            } ?: watermark,
            tombstoneEntries.maxOfOrNull { it.second } ?: watermark,
        )
        // 424 librarySync 源（triple）是单条写契约：
        // 批量{items}被源拒绝且返回无 accepted，
        // 批量路径必报回推失败，改走逐条单发
        if (isLibrarySync) {
            return pushHistoryLibrarySync(
                moduleId, engine, changed, tombstoneEntries,
                watermark, maxSentAt,
            )
        }
        var sentTotal = 0
        var lastResult: PushHistoryResult? = null
        var pushedTotal: Int? = null
        var currentWatermark = watermark
        val batches = if (changed.isEmpty()) {
            listOf(emptyList())
        } else {
            changed.chunked(200)
        }
        for ((batchIndex, batch) in batches.withIndex()) {
        val items = JSONArray()
        for (entry in batch) {
            items.put(
                JSONObject()
                    .put("id", entry.resolvedSourceId)
                    .put("sourceId", entry.resolvedSourceId)
                    .put("seriesId", entry.resolvedSourceId)
                    .put("dramaId", entry.dramaId)
                    .put("title", entry.title)
                    .put("cover", entry.coverURL)
                    .put("coverURL", entry.coverURL)
                    .put("totalEpisodes", entry.totalEpisodes)
                    .put("episodeCount", entry.totalEpisodes)
                    .put("episode", entry.episodeNumber)
                    .put("episodeIndex", entry.episodeIndex)
                    .put("episodeLabel", entry.episodeLabel)
                    .put("positionMs", (entry.position * 1000).toLong())
                    .put("durationMs", (entry.duration * 1000).toLong())
                    .put("positionSeconds", entry.position)
                    .put("durationSeconds", entry.duration)
                    .put("updatedAt", HistoryEntry.isoString(entry.updatedAt))
                    .put("favorite", entry.favorite)
            )
        }
        // 326 删除墓碑随回推发 deleted 标记（只随首批发
        // 一次）；模块不认时宿主墓碑仍拦本地复活。
        for ((dramaId, deletedAt) in
            if (batchIndex == 0) tombstoneEntries
            else emptyList()) {
            val sourceId = dramaId.substringAfter(":", dramaId)
            items.put(
                JSONObject()
                    .put("id", sourceId)
                    .put("sourceId", sourceId)
                    .put("seriesId", sourceId)
                    .put("dramaId", dramaId)
                    .put("deleted", true)
                    .put("updatedAt", HistoryEntry.isoString(deletedAt))
            )
        }
        if (items.length() == 0) continue
        sentTotal += items.length()
        val result = engine.pushHistory(items)
        if (result == null) {
            DiaryStore.add(
                "历史回推失败：模块 $moduleId（未实现或返回异常），" +
                    "已推 $sentTotal 条中本批失败，水位停在" +
                    "失败批前下次续推，拉取结果不受影响",
            )
            val done = lastResult
            return if (done == null) {
                HistoryPushOutcome("failed", sentTotal)
            } else {
                HistoryPushOutcome(
                    "ok", sentTotal,
                    PushHistoryResult(
                        accepted = done.accepted,
                        pushed = pushedTotal,
                        reason = done.reason,
                    ),
                )
            }
        }
        lastResult = result
        result.pushed?.let {
            pushedTotal = (pushedTotal ?: 0) + it
        }
        val batchMaxAt = maxOf(
            currentWatermark,
            batch.maxOfOrNull {
                maxOf(it.updatedAt, it.favoriteUpdatedAt)
            } ?: currentWatermark,
            if (batchIndex == 0) {
                tombstoneEntries.maxOfOrNull { it.second }
                    ?: currentWatermark
            } else {
                currentWatermark
            },
        )
        // 部分接受不推进水位：旧版 accepted>0 就
        // 把整批时间推进，未接受条目从此推不出去
        if (result.accepted >= items.length() &&
            batchMaxAt > currentWatermark
        ) {
            settingsStore.put(
                "historyPushWatermark:$moduleId",
                batchMaxAt.toString(),
            )
            currentWatermark = batchMaxAt
        }
        }
        if (sentTotal == 0) {
            return HistoryPushOutcome("noItems")
        }
        val done = lastResult
        return HistoryPushOutcome(
            "ok", sentTotal,
            PushHistoryResult(
                accepted = done?.accepted ?: 0,
                pushed = pushedTotal,
                reason = done?.reason ?: "",
            ),
        )
    }

    /**
     * 424 librarySync 单条回推（triple 1.1.5 契约）：
     * changed 逐条 pushHistory（progressSec/durationSec
     * 秒字段、updatedAt 毫秒数，绝不带 favorite——源把
     * favorite:false 判删除）、收藏条目另发 setFavorite、
     * 墓碑逐条 deleteHistory；platform 取 sourceId 冒号
     * 前段，非三平台跳过计 skipped。返回信封
     * {ok,data:{ok,queued,warning,reason}}：ok 计 pushed，
     * ok 或 queued（源持久队列退避重试）计 accepted。
     * sent 计全部单发单元（含收藏另发与跳过），水位只在
     * 非跳过单元全被接受时推进，免失败条目被水位吞掉。
     */
    private fun pushHistoryLibrarySync(
        moduleId: String,
        engine: ModuleEngine,
        changed: List<HistoryEntry>,
        tombstones: List<Pair<String, Long>>,
        watermark: Long,
        maxSentAt: Long,
    ): HistoryPushOutcome {
        var sent = 0
        var accepted = 0
        var pushed = 0
        var skipped = 0
        var reason = ""
        fun noteReason(text: String) {
            if (reason.isEmpty() && text.isNotBlank()) {
                reason = text.trim()
            }
        }
        fun dispatch(action: String, payload: JSONObject) {
            sent++
            val raw = try {
                engine.accountEntry(action, payload)
            } catch (e: Exception) {
                noteReason(e.message ?: (action + "失败"))
                return
            }
            val data = libraryWriteData(raw)
            if (data == null) {
                noteReason(action + "返回异常")
                return
            }
            val ok = ModuleJson.bool(data.opt("ok"))
            val queued = ModuleJson.bool(data.opt("queued"))
            if (ok) pushed++
            if (ok || queued) accepted++
            noteReason(ModuleJson.str(data.opt("warning")))
            noteReason(ModuleJson.str(data.opt("reason")))
            if (!ok && !queued) {
                noteReason(ModuleJson.str(data.opt("error")))
                noteReason(ModuleJson.str(data.opt("message")))
            }
        }
        for (entry in changed) {
            val sourceId = entry.resolvedSourceId
            val platform = sourceId.substringBefore(':')
            if (platform !in LIBRARY_SYNC_PLATFORMS) {
                sent++
                skipped++
                if (entry.favoriteUpdatedAt > watermark) {
                    sent++
                    skipped++
                }
                continue
            }
            dispatch(
                "pushHistory",
                JSONObject()
                    .put("accountId", platform)
                    .put("platform", platform)
                    .put("sourceId", sourceId)
                    .put("title", entry.title)
                    .put("cover", entry.coverURL)
                    .put("episode", entry.episodeNumber)
                    .put("progressSec", entry.position)
                    .put("durationSec", entry.duration)
                    .put("updatedAt", entry.updatedAt),
            )
            // 收藏与取消收藏都发：旧版只发 true，
            // librarySync 源取消收藏永远传不到官方，
            // 下轮拉收藏列表又把标记推回来。只在
            // 收藏变更晚于水位时发，进度推进不冒充
            if (entry.favoriteUpdatedAt > watermark) {
                dispatch(
                    "setFavorite",
                    JSONObject()
                        .put("accountId", platform)
                        .put("platform", platform)
                        .put("sourceId", sourceId)
                        .put("favorite", entry.favorite)
                        .put(
                            "updatedAt",
                            entry.favoriteUpdatedAt,
                        ),
                )
            }
        }
        for ((dramaId, deletedAt) in tombstones) {
            val sourceId = dramaId.substringAfter(":", dramaId)
            val platform = sourceId.substringBefore(':')
            if (platform !in LIBRARY_SYNC_PLATFORMS) {
                sent++
                skipped++
                continue
            }
            dispatch(
                "deleteHistory",
                JSONObject()
                    .put("accountId", platform)
                    .put("platform", platform)
                    .put("sourceId", sourceId)
                    .put("deleted", true)
                    .put("updatedAt", deletedAt),
            )
        }
        if (sent == 0) {
            return HistoryPushOutcome("noItems")
        }
        // 催源把持久队列立即落一轮，失败队列自会退避重试
        runCatching {
            engine.accountEntry("flushLibraryQueue", JSONObject())
        }
        val result = PushHistoryResult(
            accepted = accepted, pushed = pushed, reason = reason,
        )
        if (accepted == 0) {
            DiaryStore.add(
                "历史回推失败：模块 $moduleId 单条回推" +
                    "发送=$sent 跳过=$skipped reason=$reason",
            )
            return HistoryPushOutcome("failed", sent, result)
        }
        if (accepted >= sent - skipped &&
            maxSentAt > watermark
        ) {
            settingsStore.put(
                "historyPushWatermark:$moduleId",
                maxSentAt.toString(),
            )
        }
        return HistoryPushOutcome("ok", sent, result)
    }

    /**
     * librarySync 写返回信封剥到 data 层：内层
     * {ok:false,queued,warning} 是业务结果，unwrap 的
     * 抛错解包会把 warning/reason 全丢，这里只剥层。
     */
    private fun libraryWriteData(raw: Any?): JSONObject? {
        var current = raw as? JSONObject ?: return null
        while (!current.has("queued") &&
            !current.has("warning") &&
            !current.has("reason")
        ) {
            val inner = current.optJSONObject("data") ?: break
            current = inner
        }
        return current
    }

    /**
     * {ok, data, error} 信封解包：ok=false 是模块明确返回的
     * 失败（未登录/会话未到/风控等），把真实原因抛给调用方
     * 展示，绝不转成 {message} 冒充成功结果往下走。
     */
    private fun unwrapAccountEnvelope(raw: Any?): Any? {
        val dict = raw as? JSONObject ?: return raw
        if (!dict.has("ok") && !dict.has("data")) return raw
        if (dict.has("ok") && !ModuleJson.bool(dict.opt("ok"))) {
            throw ModuleException(
                ModuleJson.str(dict.opt("error"))
                    .ifEmpty { ModuleJson.str(dict.opt("message")) }
                    .ifEmpty { "登录入口返回失败" },
            )
        }
        val data = dict.opt("data")
        if (data == null || data === JSONObject.NULL) return dict
        // 342 信封可能双层嵌套 {ok,data:{ok,data:{items}}}，递归解
        val inner = data as? JSONObject
        return if (inner != null && (inner.has("ok") || inner.has("data"))) {
            unwrapAccountEnvelope(inner)
        } else {
            data
        }
    }

    /**
     * 362 不抛信封解包（短视频动作专用）：源业务失败是
     * {ok:true,data:{ok:false,needVerify/needLogin/
     * retryAfterMs/message}}，内层失败字段必须原样透给
     * 评论页按文案提示；抛错解包会全丢。只剥 data 层，
     * 最内层对象原样返回，ok 判断交给调用方。
     */
    private fun unwrapAccountEnvelopeLenient(raw: Any?): Any? {
        val dict = raw as? JSONObject ?: return raw
        val data = dict.opt("data")
        if (data == null || data === JSONObject.NULL) return dict
        val inner = data as? JSONObject ?: return data
        return if (inner.has("data") &&
            inner.opt("data") is JSONObject
        ) {
            unwrapAccountEnvelopeLenient(inner)
        } else {
            inner
        }
    }

    /**
     * 模块历史数组 -> 本地历史合并。字段按模块实际契约宽容
     * 读取（绿果 4.0.0 syncHistory 条目）：episode 为 1 基集号、
     * episodeIndex 为 0 基下标（两者都给时以 episode 为准，
     * 旧宿主契约把 episodeIndex 当 1 基会整体差一集）；
     * positionMs/durationMs 为毫秒（positionSeconds/
     * durationSeconds、position/duration 为秒）；totalEpisodes
     * 兼认 episodeCount；cover 兼认 coverURL；updatedAt 认
     * 毫秒/秒数字与 ISO 字符串。远程条目字段为空/零时保留
     * 本地旧值（只收藏未看过的零进度条目不冲掉本地进度）。
     */
    private fun mergeSyncedHistory(payload: Any?, moduleId: String): Int {
        val rows: JSONArray = when (payload) {
            is JSONArray -> payload
            is JSONObject -> payload.optJSONArray("items")
                ?: payload.optJSONArray("history")
                ?: throw ModuleException("模块历史返回格式异常")
            else -> throw ModuleException("模块历史返回格式异常")
        }
        var merged = 0
        var dropped = 0
        // 本地修复（未发版）：日记曾报丢弃格式异常
        // 122/29 条。旧口径只认顶层 title/sourceId，
        // 标题在 name/dramaTitle 或嵌套 drama/item/video
        // 对象里就整条丢。现宽容别名+嵌套一层读取；
        // 仍丢时记首条样本的字段名（只记键名不记值）
        // 进日记，下次能直接看出源到底回了什么形状。
        var droppedSampleKeys = ""
        fun field(dict: JSONObject, vararg keys: String): String {
            val objs = listOfNotNull(
                dict,
                dict.optJSONObject("drama"),
                dict.optJSONObject("item"),
                dict.optJSONObject("video"),
                dict.optJSONObject("series"),
                dict.optJSONObject("detail"),
            )
            for (obj in objs) {
                for (key in keys) {
                    val value = ModuleJson.str(obj.opt(key))
                    if (value.isNotEmpty()) return value
                }
            }
            return ""
        }
        // 326 按时间升序合并：record 置顶，最终最新在最前；
        // 超量只取最新 1000，不让旧条目挤掉新条目。
        val dicts = (0 until rows.length())
            .mapNotNull { rows.optJSONObject(it) }
            .sortedByDescending { syncedTimeMillis(it) }
            .take(1000)
            .sortedBy { syncedTimeMillis(it) }
        dropped += rows.length() -
            (0 until rows.length()).count {
                rows.optJSONObject(it) != null
            }
        for (dict in dicts) {
            var sourceId = field(
                dict, "sourceId", "seriesId", "id", "dramaId",
                "videoId", "series_id", "video_id",
            )
            sourceId = sourceId.removePrefix("$moduleId:")
            val rawTitle = field(
                dict, "title", "name", "dramaTitle",
                "seriesTitle", "videoTitle", "drama_name",
            )
            if (sourceId.isEmpty() && rawTitle.isEmpty()) {
                dropped++
                continue
            }
            if (sourceId.isEmpty()) sourceId = "title:$rawTitle"
            val dramaId = "$moduleId:$sourceId"
            // 远端删除标记行：记墓碑并传播共用源，
            // 旧版当普通条目合并、已删历史被推回来
            if (ModuleJson.bool(dict.opt("deleted"))) {
                val deletedAt = syncedTimeMillis(dict)
                    .takeIf { it > 0 }
                    ?: System.currentTimeMillis()
                historyStore.applyRemoteTombstones(
                    mapOf(dramaId to deletedAt),
                    mapOf(dramaId to deletedAt),
                )
                merged++
                continue
            }
            val existing = historyStore.entryFor(dramaId)
            // 标题为空但本机有旧条目时保留旧标题，不整条丢弃
            // （进度/收藏更新照常并入）
            val title = rawTitle.ifEmpty { existing?.title ?: "" }
            if (title.isEmpty()) {
                dropped++
                if (droppedSampleKeys.isEmpty()) {
                    val ks = mutableListOf<String>()
                    val iter = dict.keys()
                    while (iter.hasNext()) ks.add(iter.next())
                    droppedSampleKeys =
                        ks.take(12).joinToString(",")
                }
                continue
            }
            val label = ModuleJson.str(dict.opt("episodeLabel"))
            val episode = ModuleJson.int(dict.opt("episode"))
            val episodeIndex: Int
            val episodeLabel: String
            when {
                label.isNotEmpty() -> {
                    episodeLabel = label
                    episodeIndex = maxOf(
                        (label.toIntOrNull() ?: episode) - 1, 0,
                    )
                }
                episode > 0 -> {
                    episodeLabel = episode.toString()
                    episodeIndex = episode - 1
                }
                dict.has("episodeIndex") &&
                    dict.opt("episodeIndex") !== JSONObject.NULL -> {
                    // 模块契约：episodeIndex 是 0 基下标，原样用
                    episodeIndex = maxOf(
                        ModuleJson.int(dict.opt("episodeIndex")), 0,
                    )
                    episodeLabel = (episodeIndex + 1).toString()
                }
                else -> {
                    episodeLabel = existing?.episodeLabel ?: ""
                    episodeIndex = existing?.episodeIndex ?: 0
                }
            }
            val favoriteOnly = ModuleJson.bool(
                dict.opt("favoriteOnly"),
            ) || (dict.has("episode") &&
                ModuleJson.int(dict.opt("episode")) == 0)
            // 进度只前进：官方旧集号不顶本地更远进度
            val finalEpisodeIndex = if (existing != null) {
                maxOf(existing.episodeIndex, episodeIndex)
            } else {
                episodeIndex
            }
            val finalEpisodeLabel = when {
                favoriteOnly && existing != null ->
                    existing.episodeLabel
                existing != null &&
                    finalEpisodeIndex == existing.episodeIndex &&
                    existing.episodeLabel.isNotEmpty() ->
                    existing.episodeLabel
                else -> episodeLabel
            }
            val updatedAt = syncedTimeMillis(dict)
            val tombstone = historyStore.tombstones[dramaId]
            if (tombstone != null && updatedAt <= tombstone) {
                continue
            }
            // 本地更新的进度不被旧同步覆盖；时间相同且关键
            // 字段一致视为无变化跳过——重复同步不许把条目
            // 反复置顶、计数虚高（幂等）
            if (existing != null && updatedAt > 0 &&
                existing.updatedAt > updatedAt
            ) {
                // 收藏独立判定：本地进度更新也不能吞掉
                // 账号侧收藏标记。
                val remoteFavorite = when {
                    dict.has("favorite") &&
                        dict.opt("favorite") !== JSONObject.NULL ->
                        ModuleJson.bool(dict.opt("favorite"))
                    dict.has("isFavorite") &&
                        dict.opt("isFavorite") !== JSONObject.NULL ->
                        ModuleJson.bool(dict.opt("isFavorite"))
                    else -> null
                }
                if (remoteFavorite != null &&
                    existing.favorite != remoteFavorite
                ) {
                    // 带远端时间：store 按收藏时刻/
                    // 墓碑判定，旧收藏不复活、旧取消
                    // 不盖新收藏
                    historyStore.setFavorite(
                        dramaId, remoteFavorite,
                        at = updatedAt,
                    )
                    merged++
                }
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
            val cover = field(
                dict, "cover", "coverURL", "coverUrl",
                "poster", "posterUrl", "image", "thumb",
            )
            val total = listOf(
                "totalEpisodes", "episodeCount", "episode_count",
                "totalEpisode",
            ).firstNotNullOfOrNull { key ->
                ModuleJson.int(dict.opt(key)).takeIf { it > 0 }
            } ?: 0
            // 424 librarySync 条目进度在 progressSec/
            // durationSec，旧版不认、拉取进度全丢
            val position = syncedSeconds(
                dict, "positionMs", "positionSeconds", "position",
                "progressSec",
            )
            val duration = syncedSeconds(
                dict, "durationMs", "durationSeconds", "duration",
                "durationSec",
            )
            val effectivePosition = when {
                existing == null -> position
                finalEpisodeIndex > existing.episodeIndex ->
                    position
                finalEpisodeIndex == existing.episodeIndex ->
                    maxOf(existing.position, position)
                else -> existing.position
            }
            val effectiveDuration = if (duration > 0) {
                duration
            } else {
                existing?.duration ?: 0.0
            }
            if (existing != null && updatedAt > 0 &&
                existing.updatedAt == updatedAt &&
                existing.episodeIndex == finalEpisodeIndex &&
                existing.episodeLabel == finalEpisodeLabel &&
                existing.position == effectivePosition &&
                existing.duration == effectiveDuration &&
                existing.favorite == favoriteValue &&
                existing.title == title &&
                existing.coverURL == cover.ifEmpty {
                    existing.coverURL
                } &&
                existing.totalEpisodes == if (total > 0) {
                    total
                } else {
                    existing.totalEpisodes
                }
            ) {
                continue
            }
            historyStore.record(
                HistoryEntry(
                    dramaId = dramaId,
                    source = moduleId,
                    sourceId = sourceId,
                    title = title,
                    coverURL = cover.ifEmpty { existing?.coverURL ?: "" },
                    totalEpisodes = if (total > 0) {
                        total
                    } else {
                        existing?.totalEpisodes ?: 0
                    },
                    episodeIndex = finalEpisodeIndex,
                    episodeLabel = finalEpisodeLabel,
                    position = effectivePosition,
                    duration = effectiveDuration,
                    // 模块没给时间（updatedAt=0）时不许打上同步
                    // 时刻冒充最新：保留本机旧时间，新条目记 0
                    // 排在最后，下次回推也不会拿假时间赢过账号
                    // 侧真实进度
                    updatedAt = if (updatedAt > 0) {
                        updatedAt
                    } else {
                        existing?.updatedAt ?: 0L
                    },
                    favorite = favoriteValue,
                    favoriteUpdatedAt = if (
                        dict.has("favorite") ||
                        dict.has("isFavorite")
                    ) {
                        updatedAt
                    } else {
                        existing?.favoriteUpdatedAt ?: 0L
                    },
                )
            )
            // record 保留旧收藏标记；模块明确给了收藏状态时以模块为准
            if (dict.has("favorite") || dict.has("isFavorite")) {
                historyStore.setFavorite(
                    dramaId, favoriteValue, at = updatedAt,
                )
            }
            merged++
        }
        if (rows.length() > 0 && dropped >= rows.length()) {
            throw ModuleException("模块历史条目格式异常")
        }
        if (dropped > 0) {
            DiaryStore.add(
                "历史同步：模块 $moduleId 丢弃格式异常条目 " +
                    "$dropped 条" +
                    if (droppedSampleKeys.isNotEmpty()) {
                        "，样本字段=$droppedSampleKeys"
                    } else {
                        ""
                    },
            )
        }
        return merged
    }

    /** 同步条目进度秒数：毫秒 > progressSec 类秒字段
     *  （altSecondsKey，424 librarySync）> 旧秒字段 >
     *  兜底字段。 */
    private fun syncedSeconds(
        dict: JSONObject,
        msKey: String,
        secondsKey: String,
        fallbackKey: String,
        altSecondsKey: String = "",
    ): Double {
        val ms = doubleOf(dict.opt(msKey))
        if (ms > 0) return ms / 1000.0
        if (altSecondsKey.isNotEmpty()) {
            val alt = doubleOf(dict.opt(altSecondsKey))
            if (alt > 0) return alt
        }
        val seconds = doubleOf(dict.opt(secondsKey))
        if (seconds > 0) return seconds
        return doubleOf(dict.opt(fallbackKey))
    }

    private fun doubleOf(value: Any?): Double {
        val v = when (value) {
            is Number -> value.toDouble()
            is String -> value.toDoubleOrNull() ?: 0.0
            else -> 0.0
        }
        return if (v.isFinite()) v else 0.0
    }

    /**
     * 同步条目时间：updatedAt 认 ISO 字符串、毫秒数字、秒数字
     * （绿果模块给毫秒数，旧版只认 ISO 导致全部打上同步时刻、
     * 顺序全乱且本地新进度被旧同步覆盖）；timestamp 同口径。
     */
    private fun syncedTimeMillis(dict: JSONObject): Long {
        val now = System.currentTimeMillis()
        fun clamp(value: Long): Long =
            if (value > now + 5 * 60_000L) now else value
        for (key in listOf(
            "updatedAt", "timestamp", "collectedAt",
            "lastWatchTime", "lastWatchedAt",
        )) {
            HistoryEntry.parseIso(dict.opt(key))?.let {
                return clamp(it)
            }
        }
        for (key in listOf(
            "updatedAt", "timestamp", "collectedAt",
            "lastWatchTime", "lastWatchedAt",
        )) {
            val value = doubleOf(dict.opt(key))
            if (value > 0) {
                return clamp(
                    if (value > 4_000_000_000.0) {
                        value.toLong()
                    } else {
                        (value * 1000).toLong()
                    },
                )
            }
        }
        return 0L
    }

    // MARK: - 备份 / 恢复 / 诊断

    /**
     * 导出备份 zip（9.9，同构 iOS）：清单 + 数据目录全量
     * （排除 downloads/ 媒体），路径经 backupFilePath 供分享。
     */
    fun exportBackup() {
        scope.launch {
            try {
                val file = withContext(Dispatchers.IO) {
                    val historyArray = JSONArray()
                    historyStore.entries.forEach {
                        historyArray.put(it.toJSON())
                    }
                    BackupKit.exportZip(
                        appContext,
                        settingsStore.exportJson().toString(),
                        historyArray.toString(),
                    )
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

    /** 从备份目录最新一份恢复（zip 优先，兼容旧 JSON）。 */
    fun restoreLatestBackup() {
        scope.launch {
            try {
                val file = withContext(Dispatchers.IO) {
                    val dir = File(
                        appContext.getExternalFilesDir(null)
                            ?: appContext.filesDir,
                        "backup",
                    )
                    dir.listFiles { f ->
                        f.name.endsWith(".zip") || f.name.endsWith(".json")
                    }?.maxByOrNull { it.lastModified() }
                        ?: throw ModuleException("备份目录里没有备份文件")
                }
                restoreFromBytes(
                    withContext(Dispatchers.IO) { file.readBytes() },
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "恢复失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun hasBackup(): Boolean {
        val dir = File(
            appContext.getExternalFilesDir(null) ?: appContext.filesDir,
            "backup",
        )
        return dir.listFiles { f ->
            f.name.endsWith(".zip") || f.name.endsWith(".json")
        }?.isNotEmpty() == true
    }

    fun restoreFromUri(uri: Uri) {
        scope.launch {
            try {
                val bytes = withContext(Dispatchers.IO) {
                    appContext.contentResolver.openInputStream(uri)
                        ?.use { it.readBytes() }
                        ?: throw ModuleException("无法读取所选文件")
                }
                restoreFromBytes(bytes)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                message = "恢复失败：${e.message ?: "未知错误"}"
            }
        }
    }

    private fun restoreFromBytes(bytes: ByteArray) {
        val isZip = bytes.size >= 4 &&
            bytes[0] == 'P'.code.toByte() &&
            bytes[1] == 'K'.code.toByte()
        if (!isZip) {
            restoreFromText(bytes.toString(Charsets.UTF_8))
            return
        }
        val result = BackupKit.restoreZip(appContext, bytes)
        result.settingsJson?.let { text ->
            runCatching { JSONObject(text) }.getOrNull()
                ?.let { settingsStore.importJson(it) }
        }
        result.historyJson?.let { text ->
            val array = runCatching { JSONArray(text) }.getOrNull()
            if (array != null) {
                val entries = ArrayList<HistoryEntry>()
                for (i in 0 until array.length()) {
                    array.optJSONObject(i)
                        ?.let { HistoryEntry.fromJSON(it) }
                        ?.let { entries.add(it) }
                }
                historyStore.replaceAll(entries)
            }
        }
        settings = readSettings()
        applyProxySettings(settings)
        downloadStore.wifiOnly = settings.downloadWifiOnly
        downloadStore.maxConcurrent = settings.downloadConcurrency
        downloadStore.bySource = settings.downloadBySource
        // 恢复条目时间多在旧水位前：清官方回推
        // 水位并排绿果同步，恢复完不推等于没恢复
        settingsStore.removeByPrefix("historyPushWatermark:")
        publishHistory()
        scheduleLvguoSync()
        message = "已恢复 ${result.fileCount} 个文件，" +
            "请从后台划掉应用后重新打开"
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
        applyProxySettings(settings)
        downloadStore.wifiOnly = settings.downloadWifiOnly
        settingsStore.removeByPrefix("historyPushWatermark:")
        publishHistory()
        scheduleLvguoSync()
        message = "已恢复备份（历史/收藏 $count 条，设置已还原）"
    }

    /** 存储页分类用量刷新（9.7）。 */
    fun refreshStorage() {
        scope.launch {
            storageBreakdown = withContext(Dispatchers.IO) {
                StorageKit.breakdown(appContext, downloadStore.downloadDir)
            }
        }
    }

    /**
     * 删除全部数据（9.7，同 iOS）：清数据目录内容 + 下载目录 +
     * 缓存 + SharedPreferences，完成后提示划掉应用重开。
     */
    fun deleteAllData() {
        scope.launch {
            withContext(Dispatchers.IO) {
                downloadStore.pauseAll()
                appContext.filesDir.listFiles()?.forEach {
                    it.deleteRecursively()
                }
                downloadStore.downloadDir.listFiles()?.forEach {
                    it.deleteRecursively()
                }
                listOfNotNull(
                    appContext.cacheDir, appContext.externalCacheDir,
                ).forEach { dir ->
                    dir.listFiles()?.forEach { it.deleteRecursively() }
                }
                // 先等在飞落盘写完再撤排队快照+清表，
                // 旧版只撤 pending，在飞 commit 在
                // clear 后落盘把已删历史写回来
                historyStore.flushSync()
                settingsStore.flushSync()
                historyStore.cancelPendingSaves()
                appContext.getSharedPreferences(
                    "lvguo_data", Context.MODE_PRIVATE,
                ).edit().clear().apply()
            }
            CoverLoader.clear()
            message = "数据已删除，请从后台划掉应用后重新打开。"
            refreshStorage()
        }
    }

    // MARK: - 日记自动上报（对齐 iOS DiaryUploader + MineView）

    private var lastForegroundSyncAt = 0L
    private var lvguoSyncRetryCount = 0

    /**
     * 回前台：日记补发 + 自有账号增量同步（since 水位
     * 只拉增量，5 分钟节流，多端同时在线靠 updatedAt
     * 新者胜+墓碑防互相覆盖复活，不全量刷）。
     */
    fun onForeground() {
        diaryUploader.noteForegroundActive()
        // 设备实时心跳（454/TV 1.0.87）：源版本读
        // modules 现值，前台 20 秒一次
        DeviceHeartbeat.start(lvguoSync) {
            val versions = org.json.JSONObject()
            modules.forEach {
                if (it.id.isNotEmpty()) {
                    versions.put(it.id, it.version)
                }
            }
            versions
        }
        DeviceHeartbeat.setForeground(true)
        val now = System.currentTimeMillis()
        if (lvguoSync.isLoggedIn &&
            now - lastForegroundSyncAt >= 5 * 60_000L
        ) {
            lastForegroundSyncAt = now
            syncLvguoNow()
        }
    }

    /** 退后台：心跳报一次 background 后停报。 */
    fun onBackground() {
        DeviceHeartbeat.setForeground(false)
        // 退后台等历史落盘写完，进程被杀不丢最后一笔
        historyStore.flushSync()
        // 共用勾选等设置同步落盘，改完杀进程不回退
        settingsStore.flushSync()
    }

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

    /**
     * 382 我的设备：只拉当前绿果账号登录设备（定规，
     * 不拉全表）。未登录不发请求、列表保持空，UI 提示
     * 先登录；计数与列表同源只数同账号。
     */
    fun loadDevices() {
        val account =
            if (lvguoSync.isLoggedIn) lvguoSync.username else ""
        lvguoAccountName = account
        if (account.isBlank()) {
            devices = emptyList()
            devicesError = ""
            return
        }
        if (devicesLoading) return
        devicesLoading = true
        devicesError = ""
        scope.launch {
            val result = runCatching {
                diaryUploader.loadDevices(account)
            }
            devicesLoading = false
            // 382 换号竞态：拉取在飞时退出/换号，旧账号
            // 结果绝不落到新账号名下；已换新账号则按新
            // 账号重拉，未登录保持空列表
            val current =
                if (lvguoSync.isLoggedIn) {
                    lvguoSync.username
                } else {
                    ""
                }
            if (current != account) {
                devices = emptyList()
                devicesError = ""
                lvguoAccountName = current
                if (current.isNotBlank()) loadDevices()
                return@launch
            }
            result.onSuccess { devices = it }
                .onFailure { e ->
                    devicesError = e.message ?: "拉取失败"
                }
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
                // 指纹走有效令牌（手动优先、其次内置），TV 内置时状态正确
                BuiltinDiaryToken.effectiveToken(appContext),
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
     * 屏蔽词过滤 + 重复合并后回调。本地已下载不走这里。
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
        lines.add("下载任务 ${downloads.size} 个（已完成 " +
            "${downloads.count { it.state.name == "DONE" }}）")
        lines.add("历史 ${historyStore.entries.size} 条，收藏 " +
            "${historyStore.favorites.size} 条")
        lines.add("存储占用：${storageSummary()}")
        lines.add("缓存占用：${formatBytes(AppData.dirSize(appContext.cacheDir))}")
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
        // 封面层连带清（内存 + 磁盘；磁盘在 cacheDir 下本就整目录清）
        CoverLoader.clear()
        scope.launch {
            val freed = withContext(Dispatchers.IO) {
                var total = 0L
                listOfNotNull(appContext.cacheDir, appContext.externalCacheDir)
                    .forEach { dir ->
                        total += AppData.dirSize(dir)
                        dir.listFiles()?.forEach { it.deleteRecursively() }
                    }
                total
            }
            message = "缓存已清理（释放 ${formatBytes(freed)}）"
            refreshDiagnostics()
            settings = settings.copy(
                storageText = withContext(Dispatchers.IO) { storageSummary() }
            )
            refreshStorage()
        }
    }

    private fun storageSummary(): String {
        val internal = AppData.dirSize(appContext.filesDir)
        val external = AppData.dirSize(appContext.getExternalFilesDir(null))
        val cache = AppData.dirSize(appContext.cacheDir)
        return "内部 ${formatBytes(internal)} · 外部 ${formatBytes(external)}" +
            " · 缓存 ${formatBytes(cache)}"
    }

    private fun clearHomeCaches() {
        // 切源：pager 会话重建，落盘流时刻表随旧源清掉
        // 285 旧源竞速/暴增/预取链全回收，不占池堵新源
        feedChangeTimes.clear()
        lastFeedIndex = -1
        cancelAllFeedJobs()
        // 340 切源旧目录/loadMore/详情预取取消，类别
        // 内存缓存与退避随旧源清掉
        homeCatalogJob?.cancel()
        homeLoadMoreJob?.cancel()
        cancelGridDetailPrefetch()
        categoryPageCache.clear()
        homeLoadMoreFailures = 0
        homeLoadMoreRetryAtMs = 0L
        for (key in neighborJobs.keys.toList()) {
            neighborJobs.remove(key)?.cancel()
            cancelInFlightIfSoleWaiter(key)
        }
        feedSessionKey++
        streamSavedAt.clear()
        homeGeneration++
        categories = emptyList()
        selectedCategoryId = ""
        homeItems = emptyList()
        homeHasMore = false
        homeWarning = ""
        itemsModuleId = ""
        feedPageIndex = 0
        feedPageItemId = ""
        resetSearch()
        feedVariants = emptyMap()
        feedErrors = emptyMap()
        feedLoadingIds = emptySet()
        clearSearchSuggestions()
        rankingGeneration++
        rankingBoards = emptyList()
        selectedRankingBoardId = ""
        rankingItems = emptyList()
        rankingHasMore = false
        rankingError = ""
        rankingPage = 0
        // 切源主要缓存全清（旧源条目不串新源、不占内存）：
        // drama/chapters/variant/seasons + 详情新鲜度/种子
        variantCache.clear()
        chaptersRaw.clear()
        dramaRaw.clear()
        seasonsCache.clear()
        seasonsEmptyAt.clear()
        detailFetchedAt.clear()
        feedSeeds.clear()
        // 清空到新源第一页回来之间走骨架，不闪空态；
        // refreshHome 各终局路径负责清（无源/失败/冷却）
        homeLoading = true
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

    private fun DramaItem.toUi(watched: Boolean? = null): UiDrama = UiDrama(
        id = id,
        source = source,
        sourceId = sourceId,
        title = title,
        desc = desc,
        coverUrl = coverURL,
        backdropUrl = backdropURL,
        totalEpisodes = totalEpisodes,
        score = score, year = year, tags = tags,
        author = author, authorId = authorId,
        authorAvatar = authorAvatar, awemeId = awemeId,
        likeCount = likeCount, commentCount = commentCount,
        collectCount = collectCount, shareCount = shareCount,
        liked = liked, collected = collected,
        followingAuthor = followingAuthor,
        contentType = contentType,
        showEpisodeBar = showEpisodeBar,
        finished = finished,
        remark = remark,
        watched = watched ?: (historyStore.entryFor(id) != null),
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
        /** 关于页版本行同 iOS 格式：1.0.1.17 (build 508)。 */
        val VERSION_TEXT: String =
            "$APP_VERSION (build ${BuildConfig.VERSION_CODE})"

        /** 老版本宿主合成「推荐」分类 id，仅供老缓存迁移摘除。 */
        const val LEGACY_MIXED_CATEGORY_ID = "__mixed_recommend__"
    }
}
