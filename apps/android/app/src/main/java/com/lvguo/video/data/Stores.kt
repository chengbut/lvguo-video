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
) {
    val id: String get() = dramaId
    val finished: Boolean get() = duration > 1 && position >= duration - 1
    val episodeNumber: Int get() = episodeLabel.toIntOrNull() ?: episodeIndex + 1

    /** 详情查找用的源内 id：老条目 sourceId 可能为空，从复合键剥出来。 */
    val resolvedSourceId: String
        get() = sourceId.ifEmpty {
            val colon = dramaId.indexOf(':')
            if (colon < 0) dramaId else dramaId.substring(colon + 1)
        }

    fun normalized(): HistoryEntry =
        if (sourceId.isEmpty()) copy(sourceId = resolvedSourceId) else this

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
 * 历史/收藏存储：SharedPreferences + JSON 数组（对齐 iOS HistoryStore）。
 * 收藏是历史条目的标记位（favorites 为过滤视图），上限 1000 条（342：云端 489 条，300 会截断丢历史），
 * 截断时优先保护收藏条目。方法线程安全，可在任意线程调用。
 */
class HistoryStore(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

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
    fun record(entry: HistoryEntry) {
        var next = entry.normalized()
        if (tombstones.containsKey(next.dramaId)) {
            tombstones = tombstones - next.dramaId
            saveTombstones()
        }
        val old = entryFor(next.dramaId)
        if (old != null && old.favorite) next = next.copy(favorite = true)
        val rest = entries.filter { it.dramaId != next.dramaId }
        entries = capped(listOf(next) + rest)
        save()
    }

    @Synchronized
    fun setFavorite(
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
        if (favoriteTombstones.containsKey(entry.dramaId)) {
            favoriteTombstones =
                favoriteTombstones - entry.dramaId
            saveFavoriteTombstones()
        }
        if (tombstones.containsKey(entry.dramaId)) {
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
        val ids = dramaIds.distinct().filter { it.isNotEmpty() }
        if (ids.isEmpty()) return
        val base = System.currentTimeMillis()
        entries = entries.filter { it.dramaId !in ids }
        tombstones = tombstones + ids.mapIndexed { i, id ->
            id to (base + i)
        }
        save()
        saveTombstones()
    }

    private fun capped(list: List<HistoryEntry>): List<HistoryEntry> {
        if (list.size <= LIMIT) return list
        val keptFavorites = list.filter { it.favorite }.take(LIMIT)
        val keptRest = list.filter { !it.favorite }
            .take(maxOf(LIMIT - keptFavorites.size, 0))
        val keptIds = (keptFavorites + keptRest).map { it.dramaId }.toSet()
        return list.filter { it.dramaId in keptIds }
    }

    private fun load(): List<HistoryEntry> {
        val text = prefs.getString(KEY_HISTORY, null) ?: return emptyList()
        val array = try { JSONArray(text) } catch (e: Exception) { return emptyList() }
        val out = ArrayList<HistoryEntry>()
        for (i in 0 until array.length()) {
            val dict = array.optJSONObject(i) ?: continue
            HistoryEntry.fromJSON(dict)?.let { out.add(it) }
        }
        // 历史文件若被旧版本写出重复 dramaId，读时去重，
        // 免得界面重复行、capped 按 id 集合截断时误伤
        return capped(out.distinctBy { it.dramaId })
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
    @Volatile private var pendingEntries: List<HistoryEntry>? = null
    @Volatile private var pendingTombstones: Map<String, Long>? = null
    @Volatile private var pendingFavoriteTombstones:
        Map<String, Long>? = null
    private val saveScheduled = AtomicBoolean(false)

    private fun scheduleSave() {
        if (!saveScheduled.compareAndSet(false, true)) return
        saveExecutor.execute {
            try {
                while (true) {
                    val snapshot = pendingEntries
                    pendingEntries = null
                    val tombs = pendingTombstones
                    pendingTombstones = null
                    val favTombs = pendingFavoriteTombstones
                    pendingFavoriteTombstones = null
                    if (snapshot == null && tombs == null &&
                        favTombs == null
                    ) break
                    if (snapshot != null) {
                        val array = JSONArray()
                        for (entry in snapshot) array.put(entry.toJSON())
                        prefs.edit()
                            .putString(KEY_HISTORY, array.toString())
                            .apply()
                    }
                    if (tombs != null) {
                        val dict = JSONObject()
                        // 墓碑只留最近 500 条，防无限膨胀。
                        tombs.entries.sortedByDescending { it.value }
                            .take(500)
                            .forEach { dict.put(it.key, it.value) }
                        prefs.edit()
                            .putString(KEY_TOMBSTONES, dict.toString())
                            .apply()
                    }
                    if (favTombs != null) {
                        val dict = JSONObject()
                        favTombs.entries
                            .sortedByDescending { it.value }
                            .take(500)
                            .forEach { dict.put(it.key, it.value) }
                        prefs.edit()
                            .putString(
                                KEY_FAVORITE_TOMBSTONES,
                                dict.toString(),
                            )
                            .apply()
                    }
                }
            } finally {
                saveScheduled.set(false)
                if (pendingEntries != null ||
                    pendingTombstones != null ||
                    pendingFavoriteTombstones != null
                ) {
                    scheduleSave()
                }
            }
        }
    }

    private fun save() {
        pendingEntries = entries
        scheduleSave()
    }

    /** 363 删全部数据前撤掉排队中的落盘快照，防写回。 */
    fun cancelPendingSaves() {
        pendingEntries = null
        pendingTombstones = null
        pendingFavoriteTombstones = null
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
        pendingTombstones = tombstones
        scheduleSave()
    }

    private fun loadFavoriteTombstones(): Map<String, Long> =
        loadTombstoneMap(KEY_FAVORITE_TOMBSTONES)

    private fun saveFavoriteTombstones() {
        pendingFavoriteTombstones = favoriteTombstones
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
    /** auto / system / software。 */
    var playerKernel: String
        get() = getString("playerKernel", "auto")
            .takeIf { it in listOf("auto", "system", "software") } ?: "auto"
        set(value) = put("playerKernel", value)
    /** 画质档位（0 = 自动最高）。 */
    var quality: Int
        get() = getInt("quality", 0)
        set(value) = put("quality", value)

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
