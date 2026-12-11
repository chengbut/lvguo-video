package com.lvguo.video.module

import android.util.Base64
import com.lvguo.video.data.SeriesSeason
import org.json.JSONArray
import org.json.JSONObject

/**
 * 模块返回的宽松 JSON 取值助手：与 iOS ModuleModels.swift 的 JSON 枚举对齐
 * （字段类型不固定，字符串/数字/对象都可能出现）。
 */
object ModuleJson {
    fun str(value: Any?): String = when (value) {
        is String -> value
        is Number -> if (value is Double && value % 1.0 == 0.0) {
            value.toLong().toString()
        } else {
            value.toString()
        }
        else -> ""
    }

    fun int(value: Any?): Int = when (value) {
        is Number -> value.toInt()
        // 模块/站源偶尔把整数写成 "12.0"，toIntOrNull 会整
        // 个丢掉变成 0（集数/总数清零），浮点兜底再截断
        is String -> value.trim().toIntOrNull()
            ?: value.trim().toDoubleOrNull()?.toInt() ?: 0
        else -> 0
    }

    fun long(value: Any?): Long = when (value) {
        is Number -> value.toLong()
        is String -> value.trim().toLongOrNull()
            ?: value.trim().toDoubleOrNull()?.toLong() ?: 0L
        else -> 0L
    }

    fun bool(value: Any?): Boolean = when (value) {
        is Boolean -> value
        is Number -> value.toInt() != 0
        is String -> value.trim().lowercase() in setOf("true", "1")
        else -> false
    }

    fun stringArray(value: Any?): List<String> {
        val array = value as? JSONArray ?: return emptyList()
        val out = ArrayList<String>(array.length())
        for (i in 0 until array.length()) {
            when (val item = array.opt(i)) {
                is String -> out.add(item)
                is Number -> out.add(str(item))
            }
        }
        return out
    }

    /** 对应 Go NativeText：字符串直接用；对象取 url/src/cover/image/pic；数组取第一个能取到的。 */
    fun nativeText(value: Any?, depth: Int = 0): String {
        if (depth >= 8) return ""
        return when (value) {
            is String -> value.trim()
            is JSONObject -> {
                for (key in listOf("url", "src", "cover", "image", "pic")) {
                    val text = nativeText(value.opt(key), depth + 1)
                    if (text.isNotEmpty()) return text
                }
                ""
            }
            is JSONArray -> {
                for (i in 0 until minOf(value.length(), 64)) {
                    val text = nativeText(value.opt(i), depth + 1)
                    if (text.isNotEmpty()) return text
                }
                ""
            }
            is Number -> str(value)
            else -> ""
        }
    }
}

data class CatalogCategory(val id: String, val name: String) {
    companion object {
        fun parseList(value: Any?): List<CatalogCategory> {
            val array = when (value) {
                is JSONArray -> value
                // Go Categories 还接受 {items: [...], incomplete: bool} 形状
                is JSONObject -> value.optJSONArray("items") ?: return emptyList()
                else -> return emptyList()
            }
            val out = ArrayList<CatalogCategory>()
            for (i in 0 until minOf(array.length(), 512)) {
                val dict = array.optJSONObject(i) ?: continue
                out.add(
                    CatalogCategory(
                        id = ModuleJson.str(dict.opt("id")),
                        name = ModuleJson.str(dict.opt("name")),
                    )
                )
            }
            return out
        }
    }
}

/** 首页/搜索的一条剧目：字段对应 Go Drama / iOS DramaItem。 */
data class DramaItem(
    val id: String = "",          // "source:sourceId"
    val source: String = "",
    val sourceId: String = "",
    val title: String = "",
    val desc: String = "",
    val coverURL: String = "",
    val totalEpisodes: Int = 0,
) {
    companion object {
        private val COVER_KEYS = listOf(
            "cover", "coverUrl", "cover_url", "image", "imageUrl", "image_url",
            "img", "pic", "picture", "poster", "thumb", "thumbnail",
        )
        private val EPISODE_KEYS = listOf(
            "totalEpisode", "total_episode", "chapterCount", "chapter_count",
            "episodeCount", "episode_count", "total", "episodes",
        )

        fun parse(dict: JSONObject, fallbackSource: String): DramaItem {
            val source = ModuleJson.str(dict.opt("source")).ifEmpty { fallbackSource }
            val sourceId = ModuleJson.str(dict.opt("sourceId"))
            val id = ModuleJson.str(dict.opt("id")).ifEmpty { "$source:$sourceId" }
            val title = ModuleJson.str(dict.opt("title"))
            val name = ModuleJson.str(dict.opt("name"))
            var cover = ""
            for (key in COVER_KEYS) {
                cover = ModuleJson.nativeText(dict.opt(key))
                if (cover.isNotEmpty()) break
            }
            var total = 0
            for (key in EPISODE_KEYS) {
                if (dict.has(key)) {
                    total = ModuleJson.int(dict.opt(key))
                    break
                }
            }
            return DramaItem(
                id = id,
                source = source,
                sourceId = sourceId,
                title = title.ifEmpty { name.ifEmpty { "短剧" } },
                desc = ModuleJson.str(dict.opt("desc"))
                    .ifEmpty { ModuleJson.str(dict.opt("intro")) },
                coverURL = cover,
                totalEpisodes = total,
            )
        }
    }
}

/**
 * 一集：字段对应 Go Chapter / iOS ChapterItem。[raw] 保留原始 JSON，
 * resolveMedia 时按 Go Task.chapter 的形状原样回传给模块。
 */
data class ChapterItem(
    val id: String = "",
    val title: String = "",
    val episodeLabel: String = "",
    val referer: String = "",
    val mediaType: String = "",
    /** 章节自带的季分组标记（模块 season 字段原样文本，空 = 无分组）。 */
    val season: String = "",
    val raw: JSONObject = JSONObject(),
) {
    companion object {
        fun parse(dict: JSONObject, index: Int): ChapterItem {
            val label = episodeString(dict.opt("currentEpisode"), index + 1)
            return ChapterItem(
                id = ModuleJson.str(dict.opt("id")),
                title = ModuleJson.str(dict.opt("title")).ifEmpty { "第 $label 集" },
                episodeLabel = label,
                referer = ModuleJson.str(dict.opt("referer")),
                mediaType = ModuleJson.str(dict.opt("mediaType")),
                season = ModuleJson.str(dict.opt("season")),
                raw = dict,
            )
        }

        /** 对应 Go Chapter.EpisodeString：字符串原样、数字取整、都没有用序号兜底。 */
        fun episodeString(value: Any?, fallback: Int): String = when (value) {
            is String -> value.trim().ifEmpty { fallback.toString() }
            is Number -> if (value.toDouble() > 0) value.toInt().toString() else fallback.toString()
            else -> fallback.toString()
        }
    }
}

data class DramaPage(
    val items: List<DramaItem> = emptyList(),
    val hasMore: Boolean = false,
    val warning: String = "",
) {
    companion object {
        fun parse(value: Any?, fallbackSource: String): DramaPage {
            val dict = value as? JSONObject ?: return DramaPage()
            val array = dict.optJSONArray("items") ?: JSONArray()
            val items = ArrayList<DramaItem>()
            for (i in 0 until minOf(array.length(), 1000)) {
                val entry = array.optJSONObject(i) ?: continue
                items.add(DramaItem.parse(entry, fallbackSource))
            }
            return DramaPage(
                items = items,
                hasMore = ModuleJson.bool(dict.opt("hasMore")),
                warning = ModuleJson.str(dict.opt("warning")),
            )
        }
    }
}

data class MediaCredentials(
    val cookie: String = "",
    val origin: String = "",
    val referer: String = "",
    val userAgent: String = "",
) {
    companion object {
        fun parse(value: Any?): MediaCredentials? {
            val dict = value as? JSONObject ?: return null
            return MediaCredentials(
                cookie = ModuleJson.str(dict.opt("cookie")),
                origin = ModuleJson.str(dict.opt("origin")),
                referer = ModuleJson.str(dict.opt("referer")),
                userAgent = ModuleJson.str(dict.opt("userAgent")),
            )
        }
    }
}

/**
 * 播放计划里的一个画质变体：凭据在解析时就地展开成请求头
 * （变体缺凭据时回落到外层凭据，同 Go/Dart/iOS）。
 */
data class MediaVariant(
    val quality: Int = 0,
    val url: String = "",
    val playlistText: String = "",
    val headers: Map<String, String> = emptyMap(),
    val durationMs: Long = 0,
    /**
     * 计划自带的 CENC 解密密钥（hex）。红线：只在内存里流转——
     * 绝不落盘、绝不进日志，日志只记「有/无」。
     */
    val decryptionKeyHex: String = "",
) {
    val isPlayable: Boolean get() = url.isNotEmpty() || playlistText.isNotEmpty()
}

/**
 * resolveMedia 的结果 → 播放计划（对应 iOS MediaPlan）。
 * 全部变体都保留：清晰度切换与备用线路直接用变体重开，不必再问模块。
 */
data class MediaPlan(
    val url: String = "",
    val headers: Map<String, String> = emptyMap(),
    val quality: Int = 0,
    val qualities: List<Int> = emptyList(),
    /** 模块只回了内嵌播放列表文本、没有 URL 时非空。 */
    val playlistText: String = "",
    val durationMs: Long = 0,
    /** 所选变体自带的 CENC 密钥（hex；红线同 MediaVariant）。 */
    val decryptionKeyHex: String = "",
    val variants: List<MediaVariant> = emptyList(),
) {
    val isPlayable: Boolean get() = url.isNotEmpty() || playlistText.isNotEmpty()

    companion object {
        /**
         * 计划自带的 CENC 密钥 → hex：只接受能严格解出的 16 字节
         * （32 位 hex 串、base64 串、字节数组）；其余一律当无密钥。
         */
        private fun cencKeyHex(value: Any?): String {
            fun hex(bytes: ByteArray): String =
                if (bytes.size == 16) bytes.joinToString("") { "%02x".format(it) } else ""
            return when (value) {
                is String -> {
                    val trimmed = value.trim()
                    if (trimmed.length == 32 && trimmed.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) {
                        val bytes = ByteArray(16)
                        for (i in 0 until 16) {
                            bytes[i] = trimmed.substring(i * 2, i * 2 + 2).toInt(16).toByte()
                        }
                        hex(bytes)
                    } else {
                        try {
                            hex(Base64.decode(trimmed, Base64.DEFAULT))
                        } catch (e: Exception) {
                            ""
                        }
                    }
                }
                is JSONArray -> {
                    if (value.length() != 16) {
                        ""
                    } else {
                        val bytes = ByteArray(16)
                        var ok = true
                        for (i in 0 until 16) {
                            val n = value.opt(i) as? Number
                            if (n == null) { ok = false; break }
                            bytes[i] = n.toInt().toByte()
                        }
                        if (ok) hex(bytes) else ""
                    }
                }
                else -> ""
            }
        }

        /** 一个媒体字典（外层或某个变体）→ 变体：凭据展开成请求头。 */
        private fun variantFrom(dict: JSONObject, fallback: JSONObject?): MediaVariant {
            fun field(key: String): Any? {
                val own = dict.opt(key)
                if (own != null && own !== JSONObject.NULL) return own
                return fallback?.opt(key)
            }
            var referer = ModuleJson.str(field("referer"))
            val headers = LinkedHashMap<String, String>()
            MediaCredentials.parse(field("credentials"))?.let { cred ->
                if (cred.cookie.isNotEmpty()) headers["Cookie"] = cred.cookie
                if (cred.userAgent.isNotEmpty()) headers["User-Agent"] = cred.userAgent
                if (cred.origin.isNotEmpty()) headers["Origin"] = cred.origin
                if (cred.referer.isNotEmpty()) referer = cred.referer
            }
            // 模块也会把凭据平铺在变体顶层（绿果 officialTiers 每档带
            // userAgent）或直接给 headers 字典：此前只认 credentials，
            // 顶层 UA 被丢、CDN 按 UA 绑定的线路直接 403。顶层补缺、
            // headers 字典最后覆盖（模块显式给的最权威）。
            val topUserAgent = ModuleJson.str(field("userAgent"))
            if (topUserAgent.isNotEmpty() && "User-Agent" !in headers) {
                headers["User-Agent"] = topUserAgent
            }
            val topCookie = ModuleJson.str(field("cookie"))
            if (topCookie.isNotEmpty() && "Cookie" !in headers) {
                headers["Cookie"] = topCookie
            }
            val topOrigin = ModuleJson.str(field("origin"))
            if (topOrigin.isNotEmpty() && "Origin" !in headers) {
                headers["Origin"] = topOrigin
            }
            if (referer.isNotEmpty()) headers["Referer"] = referer
            (field("headers") as? JSONObject)?.let { dict ->
                for (key in dict.keys()) {
                    val value = ModuleJson.str(dict.opt(key))
                    if (key.isNotBlank() && value.isNotEmpty()) {
                        headers[key] = value
                    }
                }
            }
            var keyHex = cencKeyHex(field("cencKey"))
            if (keyHex.isEmpty()) keyHex = cencKeyHex(field("decryptionKey"))
            return MediaVariant(
                quality = ModuleJson.int(dict.opt("quality")),
                url = ModuleJson.str(dict.opt("url")),
                playlistText = ModuleJson.str(dict.opt("playlist")),
                headers = headers,
                durationMs = ModuleJson.long(dict.opt("durationMs")),
                decryptionKeyHex = keyHex,
            )
        }

        /** 画质数字提取：数字直接取；"1920x1080" 取高度；"1080P" 取前导数字；<100 视为无法识别。 */
        private fun tierQuality(value: Any?): Int {
            val number = when (value) {
                is Number -> value.toInt()
                is String -> {
                    val lower = value.trim().lowercase()
                    val x = lower.indexOfFirst { it == 'x' || it == '×' }
                    if (x >= 0) {
                        lower.substring(x + 1).takeWhile { it.isDigit() }.toIntOrNull() ?: 0
                    } else {
                        lower.takeWhile { it.isDigit() }.toIntOrNull() ?: 0
                    }
                }
                else -> 0
            }
            return if (number >= 100) number else 0
        }

        /**
         * officialTiers 补档（iOS 2.3.0）：只并入「画质可识别且带可播地址、
         * 且 variants 里还没有同画质」的条目，合并发生在选流之前。
         */
        private fun mergeOfficialTiers(
            variants: MutableList<MediaVariant>,
            media: JSONObject,
        ) {
            val raw: JSONArray = when (val v = media.opt("officialTiers")) {
                is JSONArray -> v
                is JSONObject -> v.optJSONArray("items")
                    ?: v.optJSONArray("tiers")
                    ?: v.optJSONArray("list")
                    ?: return
                is String -> JSONArray(v.split(",").map { it.trim() })
                else -> return
            }
            val known = variants.map { it.quality }.toMutableSet()
            for (i in 0 until minOf(raw.length(), 64)) {
                val entry = raw.optJSONObject(i) ?: continue
                var quality = 0
                for (key in listOf("quality", "resolution", "qualityLabel", "label", "height", "definition")) {
                    quality = tierQuality(entry.opt(key))
                    if (quality > 0) break
                }
                if (quality <= 0 || quality in known) continue
                // 地址/画质归一化到 variantFrom 认的键
                val dict = JSONObject(entry.toString())
                if (ModuleJson.str(dict.opt("url")).isEmpty()) {
                    for (key in listOf("address", "src", "playUrl", "mediaUrl", "videoUrl")) {
                        val addr = ModuleJson.str(dict.opt(key))
                        if (addr.isNotEmpty()) { dict.put("url", addr); break }
                    }
                }
                if (ModuleJson.str(dict.opt("playlist")).isEmpty()) {
                    for (key in listOf("playlistText", "m3u8")) {
                        val pl = ModuleJson.str(dict.opt(key))
                        if (pl.isNotEmpty()) { dict.put("playlist", pl); break }
                    }
                }
                dict.put("quality", quality)
                if (ModuleJson.long(dict.opt("durationMs")) == 0L) {
                    dict.put("durationMs", ModuleJson.long(media.opt("durationMs")))
                }
                val variant = variantFrom(dict, media)
                if (!variant.isPlayable) continue
                addWithBackups(variants, dict, variant)
                known.add(quality)
            }
        }

        /**
         * 变体 + 其 backupUrls 备用 CDN 地址一并入列（绿果每档
         * main+backup 两条 CDN 指向同一文件）：此前 backupUrls 被
         * 丢弃，主 CDN 挂了恢复链无异主机可换。备用条目同画质、
         * 同请求头/密钥，只换 URL，排在主条目之后。
         */
        private fun addWithBackups(
            variants: MutableList<MediaVariant>,
            dict: JSONObject,
            variant: MediaVariant,
        ) {
            variants.add(variant)
            val backups = dict.optJSONArray("backupUrls") ?: return
            for (i in 0 until minOf(backups.length(), 4)) {
                val url = ModuleJson.str(backups.opt(i)).trim()
                if (url.isNotEmpty() && url != variant.url &&
                    variants.none { it.url == url }
                ) {
                    variants.add(variant.copy(url = url))
                }
            }
        }

        fun parse(media: JSONObject): MediaPlan {
            val rawVariants = media.optJSONArray("variants") ?: JSONArray()
            val variants = ArrayList<MediaVariant>()
            for (i in 0 until minOf(rawVariants.length(), 64)) {
                val entry = rawVariants.optJSONObject(i) ?: continue
                addWithBackups(variants, entry, variantFrom(entry, media))
            }
            mergeOfficialTiers(variants, media)
            // 选画质最高且可播的变体（先带 URL，其次带播放列表文本）；都不可用回落外层
            val chosen = variants.filter { it.url.isNotEmpty() }.maxByOrNull { it.quality }
                ?: variants.filter { it.playlistText.isNotEmpty() }.maxByOrNull { it.quality }
            val outer = variantFrom(media, null)
            val effective = chosen ?: outer
            return MediaPlan(
                url = effective.url,
                headers = effective.headers,
                quality = effective.quality,
                qualities = variants.map { it.quality }.sortedDescending(),
                playlistText = effective.playlistText,
                durationMs = effective.durationMs,
                decryptionKeyHex = effective.decryptionKeyHex,
                variants = variants.ifEmpty { listOf(outer) },
            )
        }
    }
}

/** detail(sourceId) 的结果：{drama, chapters}。 */
data class DramaDetail(
    val drama: DramaItem,
    val chapters: List<ChapterItem>,
)

/** 跨条目合季的一季（对齐 iOS seasons 元组 season/label/entry）。 */
data class SeasonEntry(
    val season: Int,
    val label: String,
    val entry: DramaItem,
)

/**
 * seasons() 结果建菜单（移植 iOS DramaDetailView.buildSeasons/seasonEntry）：
 * 每项用扁平字段直建条目（完整 drama 为底，扁平 id/sourceId/title/cover/
 * totalEpisode 覆盖），季号/标签从 remark/title 解析；同季多条时首条赢、
 * 与当前条目同 id 的那条可替换；当前季不在列表里时补当前条目兜底
 * （无标记的当前条目本身就是第一季）。返回按季号排好的全部可用季，
 * 调用方数够两季才显示选季行。
 */
fun buildSeasonEntries(
    items: List<JSONObject>,
    active: DramaItem,
    fallbackSource: String,
): List<SeasonEntry> {
    val seriesBase = SeriesSeason.parse(active.title)?.base
        ?: SeriesSeason.normalizeBase(active.title).ifEmpty { null }
    val found = LinkedHashMap<Int, SeasonEntry>()
    for (item in items) {
        val built = seasonEntryFrom(item, seriesBase, fallbackSource) ?: continue
        val existing = found[built.season]
        if (existing == null || built.entry.id == active.id) {
            found[built.season] = built
        }
    }
    val parsed = SeriesSeason.parse(active.title)
    if (parsed != null) {
        if (found[parsed.season] == null) {
            found[parsed.season] = SeasonEntry(parsed.season, parsed.label, active)
        }
    } else if (seriesBase != null && found[1] == null) {
        found[1] = SeasonEntry(1, "第 1 季", active)
    }
    return found.values.sortedBy { it.season }
}

/**
 * 单条 seasons() 结果 → 菜单项：季号/标签从 title/remark 解析
 * （remark 只有标记本身时用 seasonNumber），条目用扁平字段覆盖
 * 完整 drama；id 与 sourceId 都拿不到时丢弃（切季要靠 sourceId 拉详情）。
 */
private fun seasonEntryFrom(
    item: JSONObject,
    seriesBase: String?,
    fallbackSource: String,
): SeasonEntry? {
    val title = ModuleJson.str(item.opt("title"))
    val remark = ModuleJson.str(item.opt("remark"))
    val parsed = SeriesSeason.parse(title)
    val season: Int
    val label: String
    when {
        parsed != null -> {
            season = parsed.season
            label = parsed.label
        }
        SeriesSeason.seasonNumber(remark) != null -> {
            season = SeriesSeason.seasonNumber(remark)!!
            label = "第 $season 季"
        }
        SeriesSeason.seasonNumber(title) != null -> {
            season = SeriesSeason.seasonNumber(title)!!
            label = "第 $season 季"
        }
        seriesBase != null && SeriesSeason.isFirstSeasonTitle(title, seriesBase) -> {
            season = 1
            label = "第 1 季"
        }
        else -> return null
    }
    val merged = JSONObject()
    item.optJSONObject("drama")?.let { drama ->
        val keys = drama.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            merged.put(key, drama.opt(key))
        }
    }
    for (key in listOf("id", "dramaId", "sourceId", "title", "cover", "totalEpisode")) {
        val value = item.opt(key)
        if (value != null && value !== JSONObject.NULL) merged.put(key, value)
    }
    var entry = DramaItem.parse(merged, fallbackSource)
    // dramaId 是「模块id:源内id」复合键：sourceId 为空时从它拆源内 id；
    // id 为空时直接用 dramaId
    val dramaId = ModuleJson.str(item.opt("dramaId"))
    if (entry.sourceId.isEmpty() && dramaId.isNotEmpty()) {
        val cut = dramaId.lastIndexOf(':')
        if (cut >= 0) {
            val tail = dramaId.substring(cut + 1)
            if (tail.isNotEmpty()) entry = entry.copy(sourceId = tail)
        }
    }
    // DramaItem.parse 在 sourceId 为空时 id 兜底成「source:」，同样按空处理
    if ((entry.id.isEmpty() || entry.id.endsWith(":")) && dramaId.isNotEmpty()) {
        entry = entry.copy(id = dramaId)
    }
    if (entry.sourceId.isEmpty()) return null
    if (entry.id.isEmpty() || entry.id == "${entry.source}:") {
        entry = entry.copy(id = "${entry.source}:${entry.sourceId}")
    }
    return SeasonEntry(season, label, entry)
}

/** 弹幕条目（对齐 iOS DanmakuItem / Go DanmakuItem）。 */
data class DanmakuItem(
    val id: String,
    val text: String,
    val timeMs: Long,
    var count: Int = 1,
) {
    val displayText: String
        get() = if (count > 1) "$text ×$count" else text
}

/** danmaku(series, video, startMs, durationMs) 的一页结果。 */
data class DanmakuPage(
    val items: List<DanmakuItem> = emptyList(),
    val nextMs: Long = 0,
    val total: Long = 0,
)

/**
 * 榜单板（1.14，对齐 Go ModuleRanking + Flutter RankingBoard）：
 * 清单 rankings 数组声明板，source 由宿主补模块 id（清单里没有）。
 */
data class RankingBoard(
    val id: String = "",
    val source: String = "",
    val name: String = "",
    val description: String = "",
) {
    companion object {
        /** 清单 rankings 数组 → 板列表（无 id 的丢弃，上限 64 防塞满）。 */
        fun parseManifest(value: Any?, source: String): List<RankingBoard> {
            val array = value as? JSONArray ?: return emptyList()
            val out = ArrayList<RankingBoard>()
            for (i in 0 until minOf(array.length(), 64)) {
                val dict = array.optJSONObject(i) ?: continue
                val id = ModuleJson.str(dict.opt("id"))
                if (id.isEmpty()) continue
                out.add(
                    RankingBoard(
                        id = id,
                        source = source,
                        name = ModuleJson.str(dict.opt("name")).ifEmpty { id },
                        description = ModuleJson.str(dict.opt("description")),
                    )
                )
            }
            return out
        }
    }
}

/** 榜单一行：名次 + 剧目 + 可选指标文案（热度/播放量等，模块原样给）。 */
data class RankingItem(
    val rank: Int,
    val drama: DramaItem,
    val metric: String = "",
)

/**
 * rankingPage(boardId, page) 的一页（对齐 Go RankingPage /
 * Flutter RankingPage；stale/updatedText 是 Go 缓存层字段，
 * 模块直返时一般缺席，宽容读取）。
 */
data class RankingPage(
    val items: List<RankingItem> = emptyList(),
    val page: Int = 1,
    val hasMore: Boolean = false,
    val warning: String = "",
    val updatedText: String = "",
    val stale: Boolean = false,
) {
    companion object {
        fun parse(value: Any?, fallbackSource: String, page: Int): RankingPage {
            val dict = value as? JSONObject ?: return RankingPage(page = page)
            val array = dict.optJSONArray("items") ?: JSONArray()
            val items = ArrayList<RankingItem>()
            for (i in 0 until minOf(array.length(), 1000)) {
                val entry = array.optJSONObject(i) ?: continue
                val dramaDict = entry.optJSONObject("drama") ?: continue
                val rank = ModuleJson.int(entry.opt("rank"))
                items.add(
                    RankingItem(
                        rank = if (rank > 0) rank else i + 1,
                        drama = DramaItem.parse(dramaDict, fallbackSource),
                        metric = ModuleJson.str(entry.opt("metric")),
                    )
                )
            }
            val parsedPage = ModuleJson.int(dict.opt("page"))
            return RankingPage(
                items = items,
                page = if (parsedPage > 0) parsedPage else page,
                hasMore = ModuleJson.bool(dict.opt("hasMore")),
                warning = ModuleJson.str(dict.opt("warning")),
                updatedText = ModuleJson.str(dict.opt("updatedText")),
                stale = ModuleJson.bool(dict.opt("stale")),
            )
        }
    }
}
