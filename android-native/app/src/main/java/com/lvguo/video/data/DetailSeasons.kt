package com.lvguo.video.data

import com.lvguo.video.module.DramaItem
import com.lvguo.video.module.ModuleEngine
import com.lvguo.video.module.SeasonEntry
import com.lvguo.video.module.buildSeasonEntries
import com.lvguo.video.ui.UiDrama

/** 详情页选季行的一季（UI 形态）：季号/标签 + 切季目标条目。 */
data class UiSeasonEntry(
    val season: Int,
    val label: String,
    val drama: UiDrama,
)

fun SeasonEntry.toUi(): UiSeasonEntry = UiSeasonEntry(
    season = season,
    label = label,
    drama = UiDrama(
        id = entry.id,
        source = entry.source,
        sourceId = entry.sourceId,
        title = entry.title,
        desc = entry.desc,
        coverUrl = entry.coverURL,
        totalEpisodes = entry.totalEpisodes,
    ),
)

fun UiDrama.toDramaItem(): DramaItem = DramaItem(
    id = id,
    source = source,
    sourceId = sourceId,
    title = title,
    desc = desc,
    coverURL = coverUrl,
    totalEpisodes = totalEpisodes,
)

/**
 * 跨条目合季查找（移植 iOS DramaDetailView.lookupSeasons）：
 * 优先调模块 seasons() 建菜单；不可用/报错/不足两季时回退
 * 标题搜索——命中判定 = 系列名一致，或系列头一致（各季副标题
 * 常不同，只靠全名互相搜不到）；查询三路：系列全名 2 页 +
 * 全标题原样 2 页 + 系列头 4 页。选季行非必需：每路只查
 * 一次、任一调用失败（多为模块超时）立即停查不重试、其余
 * 路也不再打（同模块大概率同超时，续打等于换路重试）；
 * 全程总预算 15s、单次至多 8s、最低优先借池（见
 * ModuleEngine.searchForSeasons/fetchSeasons），不堵播放
 * 取流。失败/空结果由 AppState 负缓存 10 分钟，不反复打。
 * 同季多条时优先与当前条目同 id 的那条。不足两季返回空列表
 * （选季行不出现）。失败静默，但全程记日记（同 iOS 文案），
 * 下次不出选季行时凭日记定位卡在哪一环。
 *
 * 同步阻塞（模块调用串行），调用方须在后台线程调用；
 * 引擎必须用 AppState 持有的同一实例（模块调用串行语义，
 * 不可另建 ModuleStore/引擎并发调用同一模块）。
 */
object DetailSeasons {

    /** 选季查找总预算：seasons()+标题搜索全程封顶。 */
    private const val TOTAL_BUDGET_MS = 15_000L
    /** 单次模块调用上限（与引擎侧收窄口径一致）。 */
    private const val PER_CALL_MS = 8_000L
    /** 剩余不足此值不再发起新调用，免刚借池就超时报废实例。 */
    private const val MIN_REMAINING_MS = 1_000L

    fun lookup(
        engine: ModuleEngine,
        active: DramaItem,
        log: (String) -> Unit = { DiaryStore.add(it) },
    ): List<SeasonEntry> {
        val deadlineMs = System.currentTimeMillis() + TOTAL_BUDGET_MS
        fun remainingMs(): Long =
            deadlineMs - System.currentTimeMillis()
        if (engine.supportsSeasons) {
            val fetched = engine.fetchSeasons(
                active.sourceId,
                timeoutMs = minOf(PER_CALL_MS, remainingMs()),
            )
            if (fetched != null) {
                val built = buildSeasonEntries(fetched, active, engine.manifest.id)
                if (built.size >= 2) {
                    log("选季：模块 seasons() 取回 ${fetched.size} 项，建菜单 ${built.size} 季")
                    return built
                }
                log(
                    "选季：模块 seasons() 取回 ${fetched.size} 项、" +
                        "可用 ${built.size} 季，回退标题搜索"
                )
            } else {
                log("选季：模块 seasons() 调用失败，回退标题搜索")
            }
        }
        // 当前季：有标记按标记；无标记时当前条目本身就是第一季
        // （剧名即系列名），用它当查询词找其他季
        val seriesBase = SeriesSeason.parse(active.title)?.base
            ?: SeriesSeason.normalizeBase(active.title).ifEmpty { null }
        val parsed: SeriesSeason.Parsed
        val baseQuery: String
        val marked = SeriesSeason.parse(active.title)
        if (marked != null) {
            val query = SeriesSeason.searchQuery(active.title)
            if (query == null) {
                log("选季查找：解析为第 ${marked.season} 季但查询词为空，不查")
                return emptyList()
            }
            parsed = marked
            baseQuery = query
            log("选季查找开始：《${active.title}》解析为第 ${marked.season} 季")
        } else if (seriesBase != null) {
            parsed = SeriesSeason.firstSeason(seriesBase)
            val query = active.title.trim()
            if (query.isEmpty()) {
                log("选季查找：标题为空，不查")
                return emptyList()
            }
            baseQuery = query
            log("选季查找开始：《${active.title}》无季标记，按第一季查")
        } else {
            log("选季查找开始：《${active.title}》标题无季标记，不查")
            return emptyList()
        }

        val found = LinkedHashMap<Int, SeasonEntry>()
        found[parsed.season] = SeasonEntry(parsed.season, parsed.label, active)
        val queries = ArrayList<Pair<String, Int>>()
        queries.add(baseQuery to 2)
        // 全标题原样再搜一路：有的模块搜索只认完整标题
        val fullTitle = active.title.trim()
        if (fullTitle != baseQuery) queries.add(fullTitle to 2)
        val head = SeriesSeason.headQuery(active.title)
            ?: SeriesSeason.headPart(baseQuery)
        if (head != null && head != baseQuery && head != fullTitle) {
            queries.add(head to 4)
        }
        // 当前条系列头只算一次，逐候选只算候选侧
        val activeHead = SeriesSeason.headQuery(active.title)
            ?.let { SeriesSeason.normalizeBase(it) }
        var scanned = 0
        // 每路只查一次：失败即停全部路（不重试，见类注释）
        queriesLoop@ for ((query, maxPage) in queries) {
            try {
                var page = 1
                var hasMore = true
                while (hasMore && page <= maxPage) {
                    if (remainingMs() < MIN_REMAINING_MS) {
                        log(
                            "选季查找超总预算 ${TOTAL_BUDGET_MS / 1000}s，" +
                                "停查不堵播放"
                        )
                        break@queriesLoop
                    }
                    val result = engine.searchForSeasons(
                        page, query,
                        timeoutMs = minOf(PER_CALL_MS, remainingMs()),
                    )
                    scanned += result.items.size
                    for (candidate in result.items) {
                        val hit = SeriesSeason.parse(candidate.title)
                        val hitSeason: Int
                        val hitLabel: String
                        val hitBase: String
                        if (hit != null) {
                            hitSeason = hit.season
                            hitLabel = hit.label
                            hitBase = hit.base
                        } else if (SeriesSeason.isFirstSeasonTitle(
                                candidate.title, parsed.base
                            )
                        ) {
                            hitSeason = 1
                            hitLabel = "第 1 季"
                            hitBase = parsed.base
                        } else {
                            continue
                        }
                        val sameHead = activeHead != null &&
                            activeHead.length >= 2 &&
                            SeriesSeason.headQuery(candidate.title)
                                ?.let { SeriesSeason.normalizeBase(it) } == activeHead
                        if (hitBase != parsed.base && !sameHead) continue
                        val existing = found[hitSeason]
                        if (existing != null) {
                            if (candidate.id == active.id) {
                                found[hitSeason] =
                                    SeasonEntry(hitSeason, hitLabel, candidate)
                            }
                            // 同季已有条目且候选不是当前条目：首条赢，不替换
                        } else {
                            found[hitSeason] =
                                SeasonEntry(hitSeason, hitLabel, candidate)
                        }
                    }
                    hasMore = result.hasMore
                    page++
                }
            } catch (e: Exception) {
                // 调用方已取消（线程中断）：直接收口，
                // 结果无人再用，也不记负缓存口径的失败
                if (Thread.currentThread().isInterrupted) {
                    return emptyList()
                }
                // 不重试、不续打其余路：已命中>=2季的
                // 部分结果照常返回，否则空结果进负缓存
                log(
                    "选季查找失败（不重试，停查）：" +
                        (e.message ?: "未知错误")
                )
                break@queriesLoop
            }
        }
        log("选季查找：《${active.title}》扫 $scanned 条、命中 ${found.size} 季")
        val sorted = found.values.sortedBy { it.season }
        if (sorted.size >= 2) return sorted
        log("选季不足两季（命中 ${sorted.size} 季），不显示选季行")
        return emptyList()
    }
}
