package com.lvguo.video.data

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * 追剧一条（6.8/12.6，Flutter follow_list/follow_updater 的原生对应）：
 * 关注时记下当时集数，更新检查拿模块 detail 的集数比对，多了即
 * 「有更新」。字段只存展示与比对必需的，不存播放地址。
 */
data class FollowEntry(
    val dramaId: String = "",        // "source:sourceId"
    val source: String = "",         // 模块 id
    val sourceId: String = "",
    val title: String = "",
    val coverUrl: String = "",
    /** 关注/上次确认时的集数（detail 章节数或 totalEpisodes，取大）。 */
    val knownEpisodes: Int = 0,
    /** 最近一次检查到的集数；> knownEpisodes 即有更新。 */
    val latestEpisodes: Int = 0,
    val followedAt: Long = 0L,
    val lastCheckedAt: Long = 0L,
    /** 连续检查失败次数（退避用，同 Flutter FollowCheck.failures）。 */
    val failures: Int = 0,
    /** 已完结标记（detail 明确完结时置，之后不再检查）。 */
    val finished: Boolean = false,
    /**
     * 390 追剧不源隔离：同一剧跨源合并一条。主源为
     * source/sourceId，其余源记 "source:sourceId" 备选，
     * 更新检查主源失败时依次试备选；收藏/历史仍源隔离。
     */
    val alternates: List<String> = emptyList(),
) {
    val hasUpdate: Boolean get() = latestEpisodes > knownEpisodes

    fun toJSON(): JSONObject = JSONObject()
        .put("dramaId", dramaId)
        .put("source", source)
        .put("sourceId", sourceId)
        .put("title", title)
        .put("coverUrl", coverUrl)
        .put("knownEpisodes", knownEpisodes)
        .put("latestEpisodes", latestEpisodes)
        .put("followedAt", followedAt)
        .put("lastCheckedAt", lastCheckedAt)
        .put("failures", failures)
        .put("finished", finished)
        .put("alternates", JSONArray(alternates))

    companion object {
        fun fromJSON(dict: JSONObject): FollowEntry? {
            val dramaId = dict.optString("dramaId")
            if (dramaId.isEmpty()) return null
            return FollowEntry(
                dramaId = dramaId,
                source = dict.optString("source"),
                sourceId = dict.optString("sourceId"),
                title = dict.optString("title"),
                coverUrl = dict.optString("coverUrl"),
                knownEpisodes = dict.optInt("knownEpisodes"),
                latestEpisodes = dict.optInt("latestEpisodes"),
                followedAt = dict.optLong("followedAt"),
                lastCheckedAt = dict.optLong("lastCheckedAt"),
                failures = dict.optInt("failures"),
                finished = dict.optBoolean("finished"),
                alternates = dict.optJSONArray("alternates")
                    ?.let { arr ->
                        (0 until arr.length()).mapNotNull { i ->
                            arr.optString(i).takeIf {
                                it.isNotEmpty()
                            }
                        }
                    } ?: emptyList(),
            )
        }
    }
}

/**
 * 追剧落盘（SharedPreferences 单键 JSON 数组，同 HistoryStore 口径；
 * 备份 zip 全量数据目录会带上 prefs 之外文件——prefs 不在备份内，
 * 与历史/收藏同等待遇，见 AppState 备份说明）。
 * 线程安全：全部方法 synchronized，调用方可在 IO 线程用。
 */
class FollowStore(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val lock = Any()
    private var cached: List<FollowEntry>? = null
    @Volatile private var cachedTombstones: Map<String, Long>? = null

    val entries: List<FollowEntry>
        get() = synchronized(lock) { loadLocked() }

    fun entryFor(dramaId: String): FollowEntry? =
        entries.firstOrNull { it.dramaId == dramaId }

    fun isFollowing(dramaId: String): Boolean = entryFor(dramaId) != null

    /** 390 跨源同剧判定：标题归一（去空白标点）相同即同剧。 */
    fun entryForTitle(title: String): FollowEntry? {
        val key = titleKey(title)
        if (key.isEmpty()) return null
        return entries.firstOrNull { titleKey(it.title) == key }
    }

    fun isFollowingTitle(title: String): Boolean =
        entryForTitle(title) != null

    /**
     * 关注（已关注则刷新标题/封面，不重置已知集数）。
     * 390 跨源同剧（标题归一相同）合并一条：主源保留
     * 先关注的，新源记备选，集数取大、已知取小（更新
     * 标记不丢）。返回落盘后的条目。
     */
    fun follow(entry: FollowEntry): FollowEntry = synchronized(lock) {
        // 明确追剧清同剧墓碑
        val tKey = titleKey(entry.title)
        if (tKey.isNotEmpty() && tKey in tombstoneMap()) {
            saveTombstones(tombstoneMap() - tKey)
        }
        val list = loadLocked().toMutableList()
        var index = list.indexOfFirst { it.dramaId == entry.dramaId }
        if (index < 0 && entry.title.isNotBlank()) {
            val key = titleKey(entry.title)
            if (key.isNotEmpty()) {
                index = list.indexOfFirst {
                    titleKey(it.title) == key
                }
            }
        }
        val saved = if (index >= 0) {
            val old = list[index]
            val knowns = listOf(
                old.knownEpisodes, entry.knownEpisodes,
            ).filter { it > 0 }
            old.copy(
                title = entry.title.ifEmpty { old.title },
                coverUrl = entry.coverUrl.ifEmpty { old.coverUrl },
                knownEpisodes = knowns.minOrNull()
                    ?: old.knownEpisodes,
                latestEpisodes = maxOf(
                    old.latestEpisodes, entry.latestEpisodes,
                    entry.knownEpisodes,
                ),
                alternates = (old.alternates + listOf(
                    entry.dramaId,
                ) + entry.alternates)
                    .filter { it != old.dramaId }
                    .distinct(),
            ).also { list[index] = it }
        } else {
            entry.copy(
                followedAt = if (entry.followedAt > 0) {
                    entry.followedAt
                } else {
                    System.currentTimeMillis()
                },
                latestEpisodes = maxOf(entry.latestEpisodes, entry.knownEpisodes),
            ).also { list.add(0, it) }
        }
        saveLocked(list)
        saved
    }

    fun unfollow(dramaId: String): Boolean = synchronized(lock) {
        val removed = loadLocked()
            .firstOrNull { it.dramaId == dramaId }
        val list = loadLocked().filter { it.dramaId != dramaId }
        if (list.size == loadLocked().size) return@synchronized false
        saveLocked(list)
        // 390 删除墓碑：防源同步/自有同步把取消的追剧
        // 推回来复活；用户明确重新追剧时清墓碑
        if (removed != null) {
            val key = titleKey(removed.title)
            if (key.isNotEmpty()) {
                val tombs = tombstoneMap().toMutableMap()
                tombs[key] = System.currentTimeMillis()
                saveTombstones(tombs)
            }
        }
        true
    }

    /** 追剧墓碑（标题合并键 -> 删除时间），同步防复活用。 */
    fun tombstones(): Map<String, Long> = synchronized(lock) {
        tombstoneMap()
    }

    fun isTombstoned(title: String): Boolean {
        val key = titleKey(title)
        return key.isNotEmpty() && key in tombstoneMap()
    }

    private fun tombstoneMap(): Map<String, Long> {
        cachedTombstones?.let { return it }
        val text = prefs.getString(KEY_TOMBSTONES, "") ?: ""
        val map = if (text.isEmpty()) {
            emptyMap()
        } else {
            runCatching {
                val obj = JSONObject(text)
                obj.keys().asSequence().associateWith {
                    obj.optLong(it)
                }.filterValues { it > 0 }
            }.getOrDefault(emptyMap())
        }
        cachedTombstones = map
        return map
    }

    private fun saveTombstones(map: Map<String, Long>) {
        val obj = JSONObject()
        // 只留最近 500 条墓碑防无限涨
        map.entries.sortedByDescending { it.value }
            .take(500).forEach { obj.put(it.key, it.value) }
        cachedTombstones = map
        prefs.edit().putString(KEY_TOMBSTONES, obj.toString())
            .apply()
    }

    /** 更新一条（检查结果回写）；条目已被取关时不复活。 */
    fun update(entry: FollowEntry): Boolean = synchronized(lock) {
        val list = loadLocked().toMutableList()
        val index = list.indexOfFirst { it.dramaId == entry.dramaId }
        if (index < 0) return@synchronized false
        list[index] = entry
        saveLocked(list)
        true
    }

    /** 用户已看过更新（打开详情/点更新条目）：已知集数追平最新。 */
    fun markSeen(dramaId: String): Boolean = synchronized(lock) {
        val list = loadLocked().toMutableList()
        val index = list.indexOfFirst { it.dramaId == dramaId }
        if (index < 0) return@synchronized false
        val entry = list[index]
        if (!entry.hasUpdate) return@synchronized false
        list[index] = entry.copy(knownEpisodes = entry.latestEpisodes)
        saveLocked(list)
        true
    }

    /** 多选取消追剧：逐条删+逐条标题墓碑，不一键清空。 */
    fun unfollowMany(dramaIds: Collection<String>): Int {
        var removed = 0
        for (id in dramaIds.distinct()) {
            if (unfollow(id)) removed++
        }
        return removed
    }

    /** 远端追剧墓碑并入本地（取新者），清被盖住条目。 */
    fun applyRemoteTombstones(remote: Map<String, Long>) =
        synchronized(lock) {
            if (remote.isEmpty()) return@synchronized
            val tombs = tombstoneMap().toMutableMap()
            var changed = false
            for ((key, at) in remote) {
                if (at > (tombs[key] ?: 0L)) {
                    tombs[key] = at
                    changed = true
                }
            }
            if (changed) saveTombstones(tombs)
            val list = loadLocked().filter { entry ->
                val at = tombs[titleKey(entry.title)] ?: 0L
                at <= maxOf(entry.followedAt, entry.lastCheckedAt)
            }
            if (list.size != loadLocked().size) saveLocked(list)
        }

    /** 自有同步合并后整表写回（墓碑单独保留不清）。 */
    fun replaceAll(next: List<FollowEntry>) =
        synchronized(lock) { saveLocked(next) }

    /**
     * 到期该检查的条目（同 Flutter FollowUpdater._due）：未完结且
     * 距上次检查 ≥ recheck × 2^min(failures,3)，最久未查的优先，
     * 单轮上限 limit 条。
     */
    fun dueEntries(
        nowMs: Long = System.currentTimeMillis(),
        recheckMs: Long = DEFAULT_RECHECK_MS,
        limit: Int = DEFAULT_LIMIT,
    ): List<FollowEntry> = entries
        .filter { entry ->
            if (entry.finished) return@filter false
            val backoff = recheckMs * (1L shl entry.failures.coerceIn(0, 3))
            entry.lastCheckedAt <= 0 || nowMs - entry.lastCheckedAt >= backoff
        }
        .sortedBy { it.lastCheckedAt }
        .take(limit)

    private fun loadLocked(): List<FollowEntry> {
        cached?.let { return it }
        val text = prefs.getString(KEY_ENTRIES, "") ?: ""
        val list = if (text.isEmpty()) {
            emptyList()
        } else {
            runCatching {
                val array = JSONArray(text)
                (0 until array.length()).mapNotNull { i ->
                    array.optJSONObject(i)?.let { FollowEntry.fromJSON(it) }
                }
            }.getOrDefault(emptyList())
        }
        // 390 存量跨源同剧合并一条（标题归一相同）
        val merged = ArrayList<FollowEntry>()
        for (entry in list.distinctBy { it.dramaId }) {
            val key = titleKey(entry.title)
            val idx = if (key.isEmpty()) -1 else {
                merged.indexOfFirst { titleKey(it.title) == key }
            }
            if (idx < 0) {
                merged.add(entry)
            } else {
                val old = merged[idx]
                val knowns = listOf(
                    old.knownEpisodes, entry.knownEpisodes,
                ).filter { it > 0 }
                merged[idx] = old.copy(
                    coverUrl = old.coverUrl.ifEmpty {
                        entry.coverUrl
                    },
                    knownEpisodes = knowns.minOrNull()
                        ?: old.knownEpisodes,
                    latestEpisodes = maxOf(
                        old.latestEpisodes, entry.latestEpisodes,
                    ),
                    followedAt = minOf(
                        old.followedAt.takeIf { it > 0 }
                            ?: Long.MAX_VALUE,
                        entry.followedAt.takeIf { it > 0 }
                            ?: Long.MAX_VALUE,
                    ).takeIf { it != Long.MAX_VALUE } ?: 0L,
                    alternates = (old.alternates +
                        listOf(entry.dramaId) + entry.alternates)
                        .filter { it != old.dramaId }
                        .distinct(),
                )
            }
        }
        val capped = merged.take(500)
        cached = capped
        return capped
    }

    private fun saveLocked(listIn: List<FollowEntry>) {
        val list = listIn.distinctBy { it.dramaId }.take(500)
        cached = list
        val array = JSONArray()
        list.forEach { array.put(it.toJSON()) }
        prefs.edit().putString(KEY_ENTRIES, array.toString()).apply()
    }

    companion object {
        /**
         * 标题归一合并键：去空白标点转小写；季数统一
         * （第二季/第2季/Season 2/S02 同键），无季标记
         * 与有季标记不同键，防同名不同季误合并。
         */
        fun titleKey(title: String): String {
            var t = title.lowercase()
            var season = 0
            SEASON_REGEX.find(t)?.let { m ->
                val raw = m.groupValues.drop(1)
                    .firstOrNull { it.isNotEmpty() } ?: ""
                season = raw.toIntOrNull()
                    ?: raw.mapNotNull { CN_DIGITS[it] }.sum()
                t = t.removeRange(m.range)
            }
            val base = t.filter { it.isLetterOrDigit() }
            return if (season > 0) "$base#s$season" else base
        }

        private val CN_DIGITS = mapOf(
            '一' to 1, '二' to 2, '三' to 3, '四' to 4,
            '五' to 5, '六' to 6, '七' to 7, '八' to 8,
            '九' to 9, '十' to 10,
        )
        private val SEASON_REGEX = Regex(
            "第\\s*([0-9]+|[一二三四五六七八九十]+)\\s*[季部]" +
                "|season\\s*([0-9]+)|\\bs([0-9]{1,2})\\b",
        )

        private const val PREFS_NAME = "lvguo_follow"
        private const val KEY_ENTRIES = "entries"
        private const val KEY_TOMBSTONES = "tombstones"

        /** 单条复查间隔（同 Flutter recheck 6 小时）。 */
        const val DEFAULT_RECHECK_MS = 6L * 60 * 60 * 1000

        /** 单轮检查上限（同 Flutter limit 10）。 */
        const val DEFAULT_LIMIT = 10
    }
}
