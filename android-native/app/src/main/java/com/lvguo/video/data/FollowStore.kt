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

    val entries: List<FollowEntry>
        get() = synchronized(lock) { loadLocked() }

    fun entryFor(dramaId: String): FollowEntry? =
        entries.firstOrNull { it.dramaId == dramaId }

    fun isFollowing(dramaId: String): Boolean = entryFor(dramaId) != null

    /** 关注（已关注则刷新标题/封面，不重置已知集数）。返回落盘后的条目。 */
    fun follow(entry: FollowEntry): FollowEntry = synchronized(lock) {
        val list = loadLocked().toMutableList()
        val index = list.indexOfFirst { it.dramaId == entry.dramaId }
        val saved = if (index >= 0) {
            list[index].copy(
                title = entry.title.ifEmpty { list[index].title },
                coverUrl = entry.coverUrl.ifEmpty { list[index].coverUrl },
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
        val list = loadLocked().filter { it.dramaId != dramaId }
        if (list.size == loadLocked().size) return@synchronized false
        saveLocked(list)
        true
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

    fun clear() = synchronized(lock) { saveLocked(emptyList()) }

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
        val capped = list.distinctBy { it.dramaId }.take(500)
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
        private const val PREFS_NAME = "lvguo_follow"
        private const val KEY_ENTRIES = "entries"

        /** 单条复查间隔（同 Flutter recheck 6 小时）。 */
        const val DEFAULT_RECHECK_MS = 6L * 60 * 60 * 1000

        /** 单轮检查上限（同 Flutter limit 10）。 */
        const val DEFAULT_LIMIT = 10
    }
}
