package com.lvguo.video.data

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.lvguo.video.module.DramaItem
import com.lvguo.video.module.ModuleJson
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * 站源观看历史一条：字段语义对齐 iOS StationHistoryEntry / Flutter WatchEntry
 * （drama + 集号 + position/duration 秒 + updatedAt + favorite）。
 */
internal fun finiteSeconds(v: Double): Double =
    if (v.isFinite()) v.coerceIn(0.0, 2_592_000.0) else 0.0

data class HistoryEntry(
    val dramaId: String = "",       // "source:sourceId"
    val source: String = "",        // 模块 id
    val sourceId: String = "",
    val title: String = "",
    val coverURL: String = "",
    val totalEpisodes: Int = 0,
    val episodeIndex: Int = 0,      // 0 基下标（详情页集数列表位置）
    val episodeLabel: String = "",  // 集号文本
    val position: Double = 0.0,     // 秒
    val duration: Double = 0.0,     // 秒
    val updatedAt: Long = System.currentTimeMillis(),
    /** 收藏标记随条目落盘；进度回写（HistoryStore.record）必须保留，不许覆盖掉。 */
    val favorite: Boolean = false,
    /** 506 共用合并键（规范化标题，只增字段旧版忽略）；
     *  空=旧条目，读时按标题现算，原始条目/源内ID保留。 */
    val sharedKey: String = "",
) {
    val resolvedSharedKey: String
        get() = sharedKey.ifEmpty {
            SharedLibrary.normalizeTitle(title)
        }
    val id: String get() = dramaId
    val finished: Boolean get() = duration > 1 && position >= duration - 1
    val episodeNumber: Int get() = episodeLabel.toIntOrNull() ?: episodeIndex + 1

    /** 详情查找用的源内 id：老条目 sourceId 可能为空，从复合键剥出来。 */
    val resolvedSourceId: String
        get() = sourceId.ifEmpty {
            val colon = dramaId.indexOf(':')
            if (colon < 0) dramaId else dramaId.substring(colon + 1)
        }

    fun normalized(): HistoryEntry = copy(
        // 本地修复（未发版）：旧条目 source 可能为空，
        // isVisible 认空源=不可见，历史整条消失；dramaId
        // 本就是「source:sourceId」，从前缀补回源。
        source = source.ifEmpty {
            dramaId.substringBefore(':', "")
        },
        sourceId = resolvedSourceId,
        sharedKey = resolvedSharedKey,
    )

    fun toDramaItem(): DramaItem = DramaItem(
        id = dramaId,
        source = source,
        sourceId = resolvedSourceId,
        title = title,
        coverURL = coverURL,
        totalEpisodes = totalEpisodes,
    )

    fun toJSON(): JSONObject = JSONObject()
        .put("dramaId", dramaId)
        .put("source", source)
        .put("sourceId", sourceId)
        .put("title", title)
        .put("coverURL", coverURL)
        .put("totalEpisodes", totalEpisodes)
        .put("episodeIndex", episodeIndex)
        .put("episodeLabel", episodeLabel)
        .put("position", finiteSeconds(position))
        .put("duration", finiteSeconds(duration))
        .put("updatedAt", isoString(updatedAt))
        .put("favorite", favorite)
        .put("sharedKey", resolvedSharedKey)

    companion object {
        fun fromJSON(dict: JSONObject): HistoryEntry? {
            val dramaId = ModuleJson.str(dict.opt("dramaId"))
            if (dramaId.isEmpty()) return null
            return HistoryEntry(
                dramaId = dramaId,
                source = ModuleJson.str(dict.opt("source")),
                sourceId = ModuleJson.str(dict.opt("sourceId")),
                title = ModuleJson.str(dict.opt("title")),
                coverURL = ModuleJson.str(dict.opt("coverURL")),
                totalEpisodes = ModuleJson.int(dict.opt("totalEpisodes")),
                episodeIndex = ModuleJson.int(dict.opt("episodeIndex")),
                episodeLabel = ModuleJson.str(dict.opt("episodeLabel")),
                position = doubleValue(dict.opt("position")),
                duration = doubleValue(dict.opt("duration")),
                updatedAt = parseIso(dict.opt("updatedAt")) ?: 0L,
                favorite = ModuleJson.bool(dict.opt("favorite")),
                sharedKey = ModuleJson.str(dict.opt("sharedKey")),
            )
        }

        /** 数字或数字字符串都认（备份/旧版本可能存成字符串）。 */
        private fun doubleValue(value: Any?): Double = when (value) {
            is Number -> finiteSeconds(value.toDouble())
            is String -> finiteSeconds(value.trim().toDoubleOrNull() ?: 0.0)
            else -> 0.0
        }

        internal fun isoString(millis: Long): String {
            val format = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
            format.timeZone = TimeZone.getTimeZone("UTC")
            return format.format(Date(millis))
        }

        internal fun parseIso(value: Any?): Long? {
            val text = value as? String ?: return null
            for (pattern in listOf(
                "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'",
                "yyyy-MM-dd'T'HH:mm:ss'Z'",
                "yyyy-MM-dd'T'HH:mm:ss.SSSXXX",
                "yyyy-MM-dd'T'HH:mm:ssXXX",
                // 无冒号时区（+0800）
                "yyyy-MM-dd'T'HH:mm:ss.SSSXX",
                "yyyy-MM-dd'T'HH:mm:ssXX",
            )) {
                try {
                    val format = SimpleDateFormat(pattern, Locale.US)
                    format.timeZone = TimeZone.getTimeZone("UTC")
                    return format.parse(text)?.time
                } catch (e: Exception) {
                    // 换下一种格式
                }
            }
            return null
        }
    }
}

/**
 * 506 共用历史与收藏统一口径（三端一致）：
 * 同一剧=规范化标题合并键（去空格/标点/季集后缀），
 * 保留各源原始条目与源内ID；只有当前源与条目源
 * 同在勾选集才跨源可见，未勾选源绝不串入当前源
 * （首页网格/历史/收藏三处同此过滤，修 505 前手机
 * 首页收藏行不按源过滤串源 bug）；同键合并显示一条
 * （最新更新、进度只进取最大、任一收藏即收藏），
 * 展示条目优先当前源原始条目（点开在本源播），
 * 无当前源条目才用最新共用源条目。取消勾选只改
 * 可见范围，原始条目不删，重新勾选即恢复合并。
 */
object SharedLibrary {
    val DEFAULT_SOURCES: Set<String> = setOf("ncat", "dsxys")

    private val seasonSuffix = Regex(
        "(第[0-9一二三四五六七八九十百]+[季部]|" +
            """season\s*[0-9]+|s[0-9]{1,2}(e[0-9]+)?|""" +
            "第[0-9一二三四五六七八九十百]+集)$",
        RegexOption.IGNORE_CASE,
    )

    fun normalizeTitle(title: String): String {
        var text = title.trim().lowercase()
        // 季/集后缀可能叠加（第2季 第3集），剥到稳定
        repeat(3) {
            val stripped = text.replace(
                Regex("""[\s·:：\-—_()（）\[\]【】]+$"""), "",
            ).replace(seasonSuffix, "")
            if (stripped == text) return@repeat
            text = stripped
        }
        return text.filter { it.isLetterOrDigit() }
    }

    /** 条目在当前源下是否可见：同源恒可见；异源仅
     *  当前源与条目源同在勾选集才可见。 */
    fun isVisible(
        entrySource: String, currentSource: String,
        shared: Set<String>,
    ): Boolean = entrySource.isNotEmpty() &&
        currentSource.isNotEmpty() &&
        (entrySource == currentSource ||
            (currentSource in shared && entrySource in shared))

    fun mergeForDisplay(
        entries: List<HistoryEntry>, currentSource: String,
        shared: Set<String>,
    ): List<HistoryEntry> {
        val visible = entries.filter {
            isVisible(it.source, currentSource, shared)
        }
        val groups = LinkedHashMap<String, MutableList<HistoryEntry>>()
        for (entry in visible) {
            val key = if (currentSource in shared &&
                entry.source in shared &&
                entry.resolvedSharedKey.isNotEmpty()
            ) {
                "shared:" + entry.resolvedSharedKey
            } else {
                "own:" + entry.dramaId
            }
            groups.getOrPut(key) { ArrayList() }.add(entry)
        }
        return groups.values.map { group ->
            if (group.size == 1) {
                group[0]
            } else {
                val latest = group.maxByOrNull { it.updatedAt }!!
                val progress = group.maxWithOrNull(
                    compareBy<HistoryEntry> { it.episodeIndex }
                        .thenBy { it.position },
                )!!
                val base = group.filter {
                    it.source == currentSource
                }.maxByOrNull { it.updatedAt } ?: latest
                base.copy(
                    title = latest.title.ifEmpty { base.title },
                    coverURL = latest.coverURL
                        .ifEmpty { base.coverURL },
                    totalEpisodes = maxOf(
                        base.totalEpisodes,
                        group.maxOf { it.totalEpisodes },
                    ),
                    episodeIndex = progress.episodeIndex,
                    episodeLabel = progress.episodeLabel,
                    position = progress.position,
                    duration = maxOf(
                        progress.duration,
                        group.maxOf { it.duration },
                    ),
                    updatedAt = latest.updatedAt,
                    favorite = group.any { it.favorite },
                    sharedKey = base.resolvedSharedKey,
                )
            }
        }.sortedByDescending { it.updatedAt }
    }
}

/**
 * 历史/收藏存储：SharedPreferences + JSON 数组（对齐 iOS HistoryStore）。
 * 收藏是历史条目的标记位（favorites 为过滤视图），上限 1000 条（342：云端 489 条，300 会截断丢历史），
 * 截断时优先保护收藏条目。方法线程安全，可在任意线程调用。
 */
class HistoryStore(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    /** 506 共用源勾选集（AppState 注入/更新）：删除与
     *  取消收藏墓碑只在勾选源之间跨源传播。 */
    @Volatile var sharedSources: Set<String> =
        SharedLibrary.DEFAULT_SOURCES

    /** 与 entry 同合并键且同在勾选集的原始条目（含自身）。 */
    private fun sharedCounterparts(
        entry: HistoryEntry,
    ): List<HistoryEntry> {
        if (entry.source !in sharedSources ||
            entry.resolvedSharedKey.isEmpty()
        ) {
            return listOf(entry)
        }
        return entries.filter {
            it.source in sharedSources &&
                it.resolvedSharedKey == entry.resolvedSharedKey
        }.ifEmpty { listOf(entry) }
    }

    /** 共用口径收藏判定：本源无条目时同键共用源任一
     *  收藏即收藏（详情页星标与收藏页一致）。 */
    fun isFavoriteShared(
        dramaId: String, title: String, source: String,
    ): Boolean {
        if (isFavorite(dramaId)) return true
        if (source !in sharedSources) return false
        val key = SharedLibrary.normalizeTitle(title)
        if (key.isEmpty()) return false
        return entries.any {
            it.favorite && it.source in sharedSources &&
                it.resolvedSharedKey == key
        }
    }

    /** 共用口径最佳进度条目：本源与同键共用源取
     *  集号/位置最大者（进度只进），续播不回退。 */
    fun bestProgressEntry(
        dramaId: String, title: String, source: String,
    ): HistoryEntry? {
        val own = entryFor(dramaId)
        if (source !in sharedSources) return own
        val key = SharedLibrary.normalizeTitle(title)
            .ifEmpty { own?.resolvedSharedKey ?: "" }
        if (key.isEmpty()) return own
        val pool = entries.filter {
            it.source in sharedSources &&
                it.resolvedSharedKey == key
        }
        if (pool.isEmpty()) return own
        return pool.maxWithOrNull(
            compareBy<HistoryEntry> { it.episodeIndex }
                .thenBy { it.position },
        ) ?: own
    }

    /** 按标题取消/设置共用收藏：同键勾选源条目逐条
     *  摘标记+逐条收藏墓碑（本源无条目也能清共用源）。 */
    @Synchronized
    fun setFavoriteSharedByTitle(
        title: String, source: String, favorite: Boolean,
    ) {
        if (source !in sharedSources) return
        val key = SharedLibrary.normalizeTitle(title)
        if (key.isEmpty()) return
        entries.filter {
            it.source in sharedSources &&
                it.resolvedSharedKey == key
        }.forEach {
            setFavorite(it.dramaId, favorite, touch = true)
        }
    }

    @Volatile var entries: List<HistoryEntry> = load()
        private set

    /** 326 删除墓碑 dramaId -> deletedAt，防同步复活。 */
    @Volatile var tombstones: Map<String, Long> = loadTombstones()
        private set

    /** 收藏墓碑 dramaId -> 取消收藏时刻：取消收藏也要
     *  逐条同步，否则别端/官方旧收藏会把标记推回来。 */
    @Volatile var favoriteTombstones: Map<String, Long> =
        loadFavoriteTombstones()
        private set

    val favorites: List<HistoryEntry> get() = entries.filter { it.favorite }

    fun entryFor(dramaId: String): HistoryEntry? =
        entries.firstOrNull { it.dramaId == dramaId }

    fun isFavorite(dramaId: String): Boolean = entryFor(dramaId)?.favorite == true

    /** 记录/更新观看进度：同 dramaId 覆盖并置顶，收藏标记保留。 */
    @Synchronized
    fun record(entry: HistoryEntry, localExplicit: Boolean = false) {
        var next = entry.normalized()
        // 删除防复活：不比墓碑新的记录（同步旧条目/
        // 迟到进度回调）不许清墓碑把已删历史推回来；
        // 真重新观看 updatedAt 为当前时刻必新于墓碑
        val tomb = tombstones[next.dramaId]
        // 本机真实播放无条件清墓碑：多选删除墓碑时刻
        // base+i 在未来、时钟回拨都会误拦真重看进度；
        // 同步/迟到回调仍按时刻拦截防复活
        if (tomb != null && !localExplicit &&
            next.updatedAt <= tomb) return
        // 重新观看只清本条墓碑：同键共用源墓碑保留，
        // 否则异源旧同步条目会借道复活原始条目
        if (tomb != null) {
            tombstones = tombstones - next.dramaId
            saveTombstones()
        }
        val old = entryFor(next.dramaId)
        if ((old != null && old.favorite) ||
            sharedCounterparts(next).any { it.favorite }
        ) {
            next = next.copy(favorite = true)
        }
        val rest = entries.filter { it.dramaId != next.dramaId }
        entries = capped(listOf(next) + rest)
        save()
    }

    /** 506 收藏/取消收藏跨勾选源传播：同键条目逐条
     *  同步标记与收藏墓碑，合并显示不自相矛盾；
     *  未勾选源条目不动。同步合并路径（touch=false）
     *  只落本条，远端逐条记录自会逐条到达。 */
    @Synchronized
    fun setFavorite(
        dramaId: String, favorite: Boolean,
        touch: Boolean = false, at: Long = 0L,
    ) {
        setFavoriteOne(dramaId, favorite, touch, at)
        if (touch) {
            val entry = entryFor(dramaId) ?: return
            sharedCounterparts(entry)
                .filter { it.dramaId != dramaId }
                .forEach {
                    setFavoriteOne(
                        it.dramaId, favorite, touch = true,
                    )
                }
        }
    }

    @Synchronized
    private fun setFavoriteOne(
        dramaId: String, favorite: Boolean,
        touch: Boolean = false, at: Long = 0L,
    ) {
        val stamp = when {
            at > 0 -> at
            touch -> System.currentTimeMillis()
            else -> 0L
        }
        // 收藏墓碑逐条记：取消记时刻、重新收藏清墓碑；
        // 无条目（只收藏过又取消）也要记，防同步复活
        if (favorite) {
            val tomb = favoriteTombstones[dramaId]
            if (tomb != null && stamp >= tomb) {
                favoriteTombstones = favoriteTombstones - dramaId
                saveFavoriteTombstones()
            }
        } else if (stamp > 0) {
            val tomb = favoriteTombstones[dramaId] ?: 0L
            if (stamp > tomb) {
                favoriteTombstones =
                    favoriteTombstones + (dramaId to stamp)
                saveFavoriteTombstones()
            }
        }
        val index = entries.indexOfFirst { it.dramaId == dramaId }
        if (index < 0) return
        val next = entries.toMutableList()
        // touch：本机收藏改动刷新 updatedAt，模块按新旧合并时
        // 本机值才赢得了账号侧旧状态（同步合并路径不 touch）
        next[index] = next[index].copy(
            favorite = favorite,
            updatedAt = if (touch) {
                maxOf(stamp, next[index].updatedAt)
            } else {
                next[index].updatedAt
            },
        )
        entries = next
        save()
    }

    /** 收藏一条尚不在历史里的剧（详情页收藏）：建条目并置收藏。 */
    @Synchronized
    fun favoriteEntry(entry: HistoryEntry) {
        // 只清本条墓碑（同 record 口径），共用源墓碑
        // 保留防异源旧同步借道复活
        if (entry.dramaId in favoriteTombstones) {
            favoriteTombstones = favoriteTombstones - entry.dramaId
            saveFavoriteTombstones()
        }
        if (entry.dramaId in tombstones) {
            tombstones = tombstones - entry.dramaId
            saveTombstones()
        }
        if (entryFor(entry.dramaId) != null) {
            // 本机收藏动作刷新 updatedAt，同步合并时才赢得了
            // 账号侧旧状态（同 toggle 路径的 touch 口径）
            setFavorite(entry.dramaId, true, touch = true)
            return
        }
        entries = capped(listOf(entry.normalized().copy(favorite = true)) + entries)
        save()
    }

    /** 恢复备份：整表替换（同 dramaId 去重，保留靠前一条）。 */
    @Synchronized
    fun replaceAll(next: List<HistoryEntry>) {
        entries = capped(
            next.map { it.normalized() }.distinctBy { it.dramaId }
                .filter { entry ->
                    (tombstones[entry.dramaId] ?: 0L) <
                        entry.updatedAt
                }
                .map { entry ->
                    val favTomb =
                        favoriteTombstones[entry.dramaId] ?: 0L
                    if (entry.favorite && favTomb >= entry.updatedAt) {
                        entry.copy(favorite = false)
                    } else {
                        entry
                    }
                }
        )
        save()
    }

    /** 远端墓碑并入本地总账本（取新者），并清掉被
     *  墓碑盖住的本地条目/收藏标记，防官方同步复活。 */
    @Synchronized
    fun applyRemoteTombstones(
        history: Map<String, Long>,
        favorite: Map<String, Long>,
    ) {
        // 506 远端墓碑跨勾选源传播：墓碑命中的本地
        // 条目同键共用源条目一并墓碑（同刻），防换源
        // 复活；未勾选源不传播。收藏墓碑同理。
        fun expand(
            tombs: Map<String, Long>,
        ): Map<String, Long> {
            val out = tombs.toMutableMap()
            for ((id, at) in tombs) {
                val entry = entryFor(id) ?: continue
                for (peer in sharedCounterparts(entry)) {
                    if (at > (out[peer.dramaId] ?: 0L)) {
                        out[peer.dramaId] = at
                    }
                }
            }
            return out
        }
        val history = expand(history)
        val favorite = expand(favorite)
        var changed = false
        val nextTombs = tombstones.toMutableMap()
        for ((id, at) in history) {
            if (at > (nextTombs[id] ?: 0L)) {
                nextTombs[id] = at
                changed = true
            }
        }
        if (changed) {
            tombstones = nextTombs
            saveTombstones()
        }
        changed = false
        val nextFavTombs = favoriteTombstones.toMutableMap()
        for ((id, at) in favorite) {
            if (at > (nextFavTombs[id] ?: 0L)) {
                nextFavTombs[id] = at
                changed = true
            }
        }
        if (changed) {
            favoriteTombstones = nextFavTombs
            saveFavoriteTombstones()
        }
        val next = entries.filter { entry ->
            (tombstones[entry.dramaId] ?: 0L) < entry.updatedAt
        }.map { entry ->
            val favTomb = favoriteTombstones[entry.dramaId] ?: 0L
            if (entry.favorite && favTomb >= entry.updatedAt) {
                entry.copy(favorite = false)
            } else {
                entry
            }
        }
        if (next != entries) {
            entries = next
            save()
        }
    }

    @Synchronized
    fun remove(dramaId: String) = removeMany(listOf(dramaId))

    /** 多选删除：逐条删+逐条墓碑（时刻递增保序），
     *  历史/收藏不要一键清空，只单个/多选勾选删。 */
    @Synchronized
    fun removeMany(dramaIds: Collection<String>) {
        // 506 删除合并条目=删同键全部勾选源原始条目，
        // 逐条墓碑跨源传播；未勾选源同名条目保留。
        val expanded = LinkedHashSet<String>()
        for (id in dramaIds) {
            expanded.add(id)
            val entry = entryFor(id) ?: continue
            sharedCounterparts(entry).forEach {
                expanded.add(it.dramaId)
            }
        }
        val ids = expanded.filter { it.isNotEmpty() }
        if (ids.isEmpty()) return
        val base = System.currentTimeMillis()
        entries = entries.filter { it.dramaId !in ids }
        tombstones = tombstones + ids.associateWith { base }
        save()
        saveTombstones()
    }

    private fun capped(list: List<HistoryEntry>): List<HistoryEntry> {
        if (list.size <= LIMIT) return list
        // 按更新时间截断：旧版按列表顺序+收藏优先，
        // 收藏满 1000 时刚记的新进度当场被挤掉；
        // 现最新条目恒保留，收藏在其余名额内优先
        val sorted = list.sortedByDescending { it.updatedAt }
        val newest = sorted.first()
        val rest = sorted.drop(1)
        val keptFavorites = rest.filter { it.favorite }
            .take(LIMIT - 1)
        val keptRest = rest.filter { !it.favorite }
            .take(maxOf(LIMIT - 1 - keptFavorites.size, 0))
        val keptIds = (listOf(newest) + keptFavorites +
            keptRest).map { it.dramaId }.toSet()
        return sorted.filter { it.dramaId in keptIds }
    }

    private fun load(): List<HistoryEntry> {
        val text = prefs.getString(KEY_HISTORY, null) ?: return emptyList()
        val array = try { JSONArray(text) } catch (e: Exception) {
            // 整表损坏不静默清空覆盖：原文隔离备份，
            // 下一次保存不许把可抢救数据冲掉
            runCatching {
                prefs.edit().putString(
                    "history_corrupt_backup", text,
                ).commit()
            }
            DiaryStore.add("历史落盘损坏已隔离备份，条目未覆盖")
            return emptyList()
        }
        val out = ArrayList<HistoryEntry>()
        for (i in 0 until array.length()) {
            val dict = array.optJSONObject(i) ?: continue
            HistoryEntry.fromJSON(dict)
                ?.let { out.add(it.normalized()) }
        }
        // 历史文件若被旧版本写出重复 dramaId，读时去重，
        // 免得界面重复行、capped 按 id 集合截断时误伤
        val tombs = loadTombstoneMap(KEY_TOMBSTONES)
        return capped(
            out.distinctBy { it.dramaId }
                .filter { (tombs[it.dramaId] ?: 0L) < it.updatedAt }
                .sortedByDescending { it.updatedAt }
        )
    }

    // 363 同步 iOS133 首页卡顿修复：历史落盘走后台串行
    // 线程。旧版 save() 在调用线程同步全量序列化（上限
    // 1000 条）再 apply，播放进度回调落在主线程时每记
    // 一次卡一帧。快照（不可变列表引用）后投后台写，
    // 多次 save 只写最新一份（合并），顺序不乱、至多
    // 晚毫秒级落盘；墓碑同路。
    private val saveExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "history-save").apply { isDaemon = true }
    }
    private val pendingEntries =
        AtomicReference<List<HistoryEntry>?>(null)
    private val pendingTombstones =
        AtomicReference<Map<String, Long>?>(null)
    private val pendingFavoriteTombstones =
        AtomicReference<Map<String, Long>?>(null)
    private val saveScheduled = AtomicBoolean(false)

    private fun scheduleSave() {
        if (!saveScheduled.compareAndSet(false, true)) return
        saveExecutor.execute {
            try {
                while (true) {
                    // 原子取走快照：旧版读后置 null 两步
                    // 非原子，间隙内新 record 的快照会被
                    // 置 null 吞掉，磁盘停在旧进度
                    val snapshot = pendingEntries.getAndSet(null)
                    val tombs = pendingTombstones.getAndSet(null)
                    val favTombs =
                        pendingFavoriteTombstones.getAndSet(null)
                    if (snapshot == null && tombs == null &&
                        favTombs == null
                    ) break
                    // 三键单 Editor 一次 commit：旧版三次
                    // apply 非原子且进程被杀丢最后一笔；
                    // 执行器在后台线程，commit 可承受
                    val editor = prefs.edit()
                    if (snapshot != null) {
                        val array = JSONArray()
                        for (entry in snapshot) {
                            array.put(entry.toJSON())
                        }
                        editor.putString(
                            KEY_HISTORY, array.toString(),
                        )
                    }
                    if (tombs != null) {
                        val dict = JSONObject()
                        tombs.entries
                            .sortedByDescending { it.value }
                            .take(2000)
                            .forEach { dict.put(it.key, it.value) }
                        editor.putString(
                            KEY_TOMBSTONES, dict.toString(),
                        )
                    }
                    if (favTombs != null) {
                        val dict = JSONObject()
                        favTombs.entries
                            .sortedByDescending { it.value }
                            .take(2000)
                            .forEach { dict.put(it.key, it.value) }
                        editor.putString(
                            KEY_FAVORITE_TOMBSTONES,
                            dict.toString(),
                        )
                    }
                    if (!editor.commit()) {
                        DiaryStore.add("历史落盘 commit 失败")
                    }
                }
            } catch (e: Exception) {
                DiaryStore.add("历史落盘异常：${e.message}")
            } finally {
                saveScheduled.set(false)
                if (pendingEntries.get() != null ||
                    pendingTombstones.get() != null ||
                    pendingFavoriteTombstones.get() != null
                ) {
                    scheduleSave()
                }
            }
        }
    }

    /** 等排队落盘写完（退后台/退出播放时调用）。 */
    fun flushSync(timeoutMs: Long = 2_000L) {
        if (Thread.currentThread().name == "history-save") return
        scheduleSave()
        val latch = CountDownLatch(1)
        saveExecutor.execute { latch.countDown() }
        runCatching {
            latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        }
    }

    private fun save() {
        pendingEntries.set(entries)
        scheduleSave()
    }

    /** 363 删全部数据前撤掉排队中的落盘快照，防写回。 */
    fun cancelPendingSaves() {
        pendingEntries.set(null)
        pendingTombstones.set(null)
        pendingFavoriteTombstones.set(null)
    }

    private fun loadTombstones(): Map<String, Long> =
        loadTombstoneMap(KEY_TOMBSTONES)

    private fun loadTombstoneMap(prefsKey: String): Map<String, Long> {
        val text = prefs.getString(prefsKey, null)
            ?: return emptyMap()
        val dict = try { JSONObject(text) } catch (e: Exception) {
            return emptyMap()
        }
        val out = LinkedHashMap<String, Long>()
        val keys = dict.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val value = dict.optLong(key, 0L)
            if (value > 0) out[key] = value
        }
        return out
    }

    private fun saveTombstones() {
        pendingTombstones.set(tombstones)
        scheduleSave()
    }

    private fun loadFavoriteTombstones(): Map<String, Long> =
        loadTombstoneMap(KEY_FAVORITE_TOMBSTONES)

    private fun saveFavoriteTombstones() {
        pendingFavoriteTombstones.set(favoriteTombstones)
        scheduleSave()
    }

    companion object {
        private const val PREFS_NAME = "lvguo_data"
        private const val KEY_HISTORY = "history"
        private const val KEY_TOMBSTONES = "history_tombstones"
        private const val KEY_FAVORITE_TOMBSTONES =
            "favorite_tombstones"
        const val LIMIT = 1000
    }
}

/**
 * 507 共用源健康记账（一期）：按源记取流成功/失败
 * 与耗时均值，落盘跨重启；分数 0-100（成功率 70 +
 * 速度 30，无数据中性 50）。只用于勾选共用源之间
 * 起播选优，不串未勾选源；卡顿跨源切备线为二期。
 */
class SourceHealthStore(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences("lvguo_data", Context.MODE_PRIVATE)

    @Synchronized
    fun record(source: String, ok: Boolean, latencyMs: Long) {
        if (source.isEmpty()) return
        val root = load()
        val item = root.optJSONObject(source) ?: JSONObject()
        var okCount = item.optInt("ok")
        var failCount = item.optInt("fail")
        // 计数衰减：旧账不永久压住已恢复的源
        if (okCount + failCount >= 50) {
            okCount /= 2
            failCount /= 2
        }
        if (ok) okCount++ else failCount++
        val prevLat = item.optLong("lat")
        val lat = if (ok && latencyMs > 0) {
            if (prevLat > 0) (prevLat * 3 + latencyMs) / 4
            else latencyMs
        } else {
            prevLat
        }
        item.put("ok", okCount)
        item.put("fail", failCount)
        item.put("lat", lat)
        item.put("last", System.currentTimeMillis())
        root.put(source, item)
        prefs.edit().putString(KEY, root.toString()).apply()
    }

    @Synchronized
    fun score(source: String): Int {
        val item = load().optJSONObject(source) ?: return 50
        val ok = item.optInt("ok")
        val fail = item.optInt("fail")
        if (ok + fail == 0) return 50
        val rate = ok * 70 / (ok + fail)
        val lat = item.optLong("lat")
        val speed = when {
            lat <= 0L -> 15
            lat <= 2_000L -> 30
            lat >= 15_000L -> 0
            else -> (30 * (15_000L - lat) / 13_000L).toInt()
        }
        return (rate + speed).coerceIn(0, 100)
    }

    private fun load(): JSONObject {
        val text = prefs.getString(KEY, null) ?: return JSONObject()
        return try {
            JSONObject(text)
        } catch (e: Exception) {
            JSONObject()
        }
    }

    private companion object {
        const val KEY = "source_health"
    }
}

/**
 * 应用设置：SharedPreferences + JSON 对象，键名与 iOS/Flutter LocalStore 对齐
 * （themeMode / pureBlack / themeColor / displayMode / historyTab /
 * blurCoversButton / blurAllCovers / launchOnFavorites / quality 等）。
 * 未知键原样保留（读改写整包 JSON），新设置加 typed 属性即可。
 */
class SettingsStore(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val dict: JSONObject = load()
    // 写盘防抖增量：batch 内多次 put 只在收尾写一次；
    // 值未变的 put 直接跳过（增量）；落盘再防抖 300ms
    // 合并滑杆连发。读走内存 dict，防抖不影响读一致性。
    // 旧版每次 put 全量序列化整包 JSON，updateSettings
    // 一次约 70 次全量序列化+apply，TV 上改设置发涩
    private var batchDepth = 0
    private var batchDirty = false
    private val saveHandler = Handler(Looper.getMainLooper())
    private val saveRunnable = Runnable { writeNow() }

    /** 批量写：块内 put 只记脏，退出最外层才落盘一次。 */
    fun <T> batch(block: () -> T): T {
        synchronized(this) { batchDepth++ }
        try {
            return block()
        } finally {
            val flush = synchronized(this) {
                batchDepth--
                batchDepth == 0 && batchDirty
            }
            if (flush) save()
        }
    }

    @Synchronized
    private fun putValue(key: String, value: Any) {
        if (dict.opt(key) == value) return
        dict.put(key, value)
        save()
    }

    @Synchronized
    fun getString(key: String, default: String = ""): String =
        ModuleJson.str(dict.opt(key)).ifEmpty { default }

    @Synchronized
    fun getBoolean(key: String, default: Boolean = false): Boolean =
        dict.opt(key) as? Boolean ?: default

    @Synchronized
    fun getInt(key: String, default: Int = 0): Int =
        if (dict.has(key)) ModuleJson.int(dict.opt(key)) else default

    fun put(key: String, value: String) = putValue(key, value)

    fun put(key: String, value: Boolean) = putValue(key, value)

    fun put(key: String, value: Int) = putValue(key, value)

    @Synchronized
    fun getDouble(key: String, default: Double = 0.0): Double {
        val v = (dict.opt(key) as? Number)?.toDouble()
            ?: dict.opt(key)?.toString()?.toDoubleOrNull()
        return if (v != null && v.isFinite()) v else default
    }

    fun put(key: String, value: Double) {
        if (value.isFinite()) putValue(key, value)
    }

    // 外观（对齐 iOS AppearanceStore）
    var themeMode: String
        get() = getString("themeMode", "system")
            .takeIf { it in listOf("light", "dark", "system") } ?: "system"
        set(value) = put("themeMode", value)
    var pureBlack: Boolean
        get() = getBoolean("pureBlack")
        set(value) = put("pureBlack", value)
    var themeColorName: String
        get() = getString("themeColor", "orange")
        set(value) = put("themeColor", value)
    var displayMode: String
        get() = getString("displayMode", "auto")
        set(value) = put("displayMode", value)
    var historyTab: Boolean
        get() = getBoolean("historyTab")
        set(value) = put("historyTab", value)
    var blurCoversButton: Boolean
        get() = getBoolean("blurCoversButton")
        set(value) = put("blurCoversButton", value)
    var blurAllCovers: Boolean
        get() = getBoolean("blurAllCovers")
        set(value) = put("blurAllCovers", value)
    var launchOnFavorites: Boolean
        get() = getBoolean("launchOnFavorites")
        set(value) = put("launchOnFavorites", value)

    // 播放（对齐 iOS「我的→播放」：后台播放默认开、自动小窗默认开、内核三档默认自动）
    var backgroundPlay: Boolean
        get() = getBoolean("backgroundPlay", true)
        set(value) = put("backgroundPlay", value)
    var autoPip: Boolean
        get() = getBoolean("autoPip", true)
        set(value) = put("autoPip", value)
    // playerKernel/quality 死属性已删：内核自动分工不可选、
    // 画质档无消费点（旧存档同名键忽略，不崩）

    /** 506 共用历史与收藏勾选源：键缺失=默认
     *  ncat+dsxys；键存在（含空数组）=用户显式选择，
     *  取消全部勾选不回弹默认。取消勾选不删条目。 */
    var sharedHistorySources: Set<String>
        get() {
            val raw = synchronized(this) {
                dict.opt("sharedHistorySources")
            } ?: return SharedLibrary.DEFAULT_SOURCES
            val array = when (raw) {
                is JSONArray -> raw
                is String -> try {
                    JSONArray(raw)
                } catch (e: Exception) {
                    return SharedLibrary.DEFAULT_SOURCES
                }
                else -> return SharedLibrary.DEFAULT_SOURCES
            }
            val out = LinkedHashSet<String>()
            for (i in 0 until array.length()) {
                ModuleJson.str(array.opt(i))
                    .takeIf { it.isNotEmpty() }?.let { out.add(it) }
            }
            return out
        }
        set(value) {
            val array = JSONArray()
            value.forEach { array.put(it) }
            putValue("sharedHistorySources", array.toString())
        }

    /** 每模块首页展示：moduleId -> "feed"/"grid"
     *  （缺省 feed；网飞猫 ncat 缺省 grid，用户手动
     *  选过 feed/grid 后以显式设置为准）。 */
    var moduleHomeModes: Map<String, String>
        get() = stringMap("moduleHomeModes")
        set(value) = putStringMap("moduleHomeModes", value)

    fun moduleHomeMode(id: String): String =
        when (moduleHomeModes[id]) {
            "grid" -> "grid"
            "feed" -> "feed"
            else -> if (id == "ncat") "grid" else "feed"
        }

    @Synchronized
    private fun stringMap(key: String): Map<String, String> {
        val obj = dict.optJSONObject(key) ?: return emptyMap()
        val out = LinkedHashMap<String, String>()
        obj.keys().forEach { k -> out[k] = ModuleJson.str(obj.opt(k)) }
        return out
    }

    @Synchronized
    private fun putStringMap(key: String, value: Map<String, String>) {
        val obj = JSONObject()
        value.forEach { (k, v) -> obj.put(k, v) }
        if (dict.optJSONObject(key)?.toString() ==
            obj.toString()
        ) return
        dict.put(key, obj)
        save()
    }

    /** 备份导出：整包设置 JSON 副本。 */
    @Synchronized
    fun exportJson(): JSONObject = JSONObject(dict.toString())

    /** 恢复备份：整包替换设置。 */
    @Synchronized
    fun importJson(next: JSONObject) {
        val keys = dict.keys().asSequence().toList()
        keys.forEach { dict.remove(it) }
        next.keys().forEach { key -> dict.put(key, next.opt(key)) }
        save()
    }

    private fun load(): JSONObject {
        val text = prefs.getString(KEY_SETTINGS, null) ?: return JSONObject()
        return try { JSONObject(text) } catch (e: Exception) { JSONObject() }
    }

    private fun save() {
        synchronized(this) {
            if (batchDepth > 0) {
                batchDirty = true
                return
            }
            batchDirty = false
        }
        // 防抖：300ms 内连发只写最后一版
        saveHandler.removeCallbacks(saveRunnable)
        saveHandler.postDelayed(saveRunnable, 300L)
    }

    private fun writeNow() {
        val text = synchronized(this) { dict.toString() }
        prefs.edit().putString(KEY_SETTINGS, text).apply()
    }

    companion object {
        private const val PREFS_NAME = "lvguo_data"
        private const val KEY_SETTINGS = "settings"
    }
}
