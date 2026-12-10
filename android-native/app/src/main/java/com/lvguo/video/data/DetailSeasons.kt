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
 * 全标题原样 2 页 + 系列头 4 页，每路失败重试至多 3 次。
 * 同季多条时优先与当前条目同 id 的那条。不足两季返回空列表
 * （选季行不出现）。失败静默，但全程记日记（同 iOS 文案），
 * 下次不出选季行时凭日记定位卡在哪一环。
 *
 * 同步阻塞（模块调用串行），调用方须在后台线程调用；
 * 引擎必须用 AppState 持有的同一实例（模块调用串行语义，
 * 不可另建 ModuleStore/引擎并发调用同一模块）。
 */
object DetailSeasons {

    fun lookup(
        engine: ModuleEngine,
        active: DramaItem,
        log: (String) -> Unit = { DiaryStore.add(it) },
    ): List<SeasonEntry> {
        if (engine.supportsSeasons) {
            val fetched = engine.fetchSeasons(active.sourceId)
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
        for ((query, maxPage) in queries) {
            var attempt = 0
            while (attempt < 3) {
                try {
                    var page = 1
                    var hasMore = true
                    while (hasMore && page <= maxPage) {
                        val result = engine.search(page, query)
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
                    break
                } catch (e: Exception) {
                    log("选季查找失败（第 ${attempt + 1} 次）：${e.message ?: "未知错误"}")
                    if (attempt < 2) {
                        try {
                            Thread.sleep(300)
                        } catch (ie: InterruptedException) {
                            Thread.currentThread().interrupt()
                            return emptyList()
                        }
                    }
                }
                attempt++
            }
        }
        log("选季查找：《${active.title}》扫 $scanned 条、命中 ${found.size} 季")
        val sorted = found.values.sortedBy { it.season }
        if (sorted.size >= 2) return sorted
        log("选季不足两季（命中 ${sorted.size} 季），不显示选季行")
        return emptyList()
    }
}
