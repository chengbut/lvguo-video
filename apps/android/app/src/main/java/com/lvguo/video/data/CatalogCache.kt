package com.lvguo.video.data

import android.content.Context
import com.lvguo.video.module.CatalogCategory
import com.lvguo.video.module.ChapterItem
import com.lvguo.video.module.DramaItem
import com.lvguo.video.module.ModuleJson
import com.lvguo.video.ui.UiVariant
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * 首页目录落盘缓存（对齐 iOS StationFeed.swift 的 HomeCatalogCache）：
 * 上次成功的首页载荷（分类 + 选中分类 + 第一页条目 + hasMore）按模块 id
 * 落盘 filesDir/home-cache-<moduleId>.json。冷启动先渲染缓存、后台刷新
 * 替换，模块慢/断网时首页不再整屏转圈；刷新失败保留缓存内容。
 * 只存第一页——分页结果不进缓存（冷启动看到最新第一页即可，后续页由
 * 刷新与滚动重新拉取）。分类表含合成「推荐」项时原样存（与 iOS 一致，
 * 靠它区分老版本缓存做选中迁移）。
 * load/save 均为同步 IO，调用方须在 Dispatchers.IO 上调用。
 */
object CatalogCache {

    data class Payload(
        val categories: List<CatalogCategory>,
        val selectedCategory: String,
        val items: List<DramaItem>,
        val hasMore: Boolean,
    )

    private fun fileFor(context: Context, moduleId: String): File {
        val safe = moduleId.map { ch ->
            if (ch.isLetterOrDigit() || ch == '-') ch else '_'
        }.joinToString("")
        return File(context.filesDir, "home-cache-$safe.json")
    }

    private val saveLock = Any()

    /** 439 按分类读：categoryId 非空且 byCategory 有该
     *  分类存档时回该分类条目（分类表/选中仍顶层口径）；
     *  无存档回顶层最近一次（兼容老文件）。 */
    fun load(
        context: Context,
        moduleId: String,
        categoryId: String = "",
    ): Payload? {
        if (moduleId.isEmpty()) return null
        val file = fileFor(context, moduleId)
        if (!file.isFile) return null
        if (file.length() > 4 * 1024 * 1024) { file.delete(); return null }
        val dict = runCatching { JSONObject(file.readText()) }.getOrNull()
            ?: return null
        // 439 优先该分类自己的存档，不拿别分类条目冒充
        val catEntry = if (categoryId.isNotEmpty()) {
            dict.optJSONObject("byCategory")
                ?.optJSONObject(categoryId)
        } else {
            null
        }
        val rawItems = catEntry?.optJSONArray("items")
            ?: dict.optJSONArray("items") ?: return null
        val items = ArrayList<DramaItem>(rawItems.length())
        for (i in 0 until rawItems.length()) {
            val item = rawItems.optJSONObject(i) ?: continue
            items.add(
                DramaItem(
                    id = ModuleJson.str(item.opt("id")),
                    source = ModuleJson.str(item.opt("source")),
                    sourceId = ModuleJson.str(item.opt("sourceId")),
                    title = ModuleJson.str(item.opt("title")),
                    desc = ModuleJson.str(item.opt("desc")),
                    coverURL = ModuleJson.str(item.opt("coverURL")),
                    backdropURL = ModuleJson.str(item.opt("backdropURL")),
                    totalEpisodes = ModuleJson.int(item.opt("totalEpisodes")),
                    score = ModuleJson.str(item.opt("score")),
                    year = ModuleJson.str(item.opt("year")),
                    tags = item.optJSONArray("tags")?.let { arr ->
                        (0 until arr.length()).map {
                            ModuleJson.str(arr.opt(it))
                        }.filter { it.isNotEmpty() }
                    } ?: emptyList(),
                    finished = ModuleJson.bool(item.opt("finished")),
                    remark = ModuleJson.str(item.opt("remark")),
                    contentType = ModuleJson.str(item.opt("contentType")),
                    showEpisodeBar = if (item.has("showEpisodeBar")) {
                        ModuleJson.bool(item.opt("showEpisodeBar"))
                    } else {
                        ModuleJson.str(item.opt("contentType")) != "shortVideo"
                    },
                )
            )
        }
        // 与 iOS 一致：条目为空的缓存不算命中（走骨架加载态）
        if (items.isEmpty()) return null
        val rawCategories = dict.optJSONArray("categories") ?: JSONArray()
        val categories = ArrayList<CatalogCategory>(rawCategories.length())
        for (i in 0 until rawCategories.length()) {
            val category = rawCategories.optJSONObject(i) ?: continue
            val id = ModuleJson.str(category.opt("id"))
            if (id.isEmpty()) continue
            categories.add(
                CatalogCategory(
                    id, ModuleJson.str(category.opt("name")),
                    ModuleJson.str(category.opt("group")),
                )
            )
        }
        return Payload(
            categories = categories,
            selectedCategory = if (catEntry != null) {
                categoryId
            } else {
                ModuleJson.str(dict.opt("selectedCategory"))
            },
            items = items,
            hasMore = if (catEntry != null) {
                ModuleJson.bool(catEntry.opt("hasMore"))
            } else {
                ModuleJson.bool(dict.opt("hasMore"))
            },
        )
    }

    fun save(context: Context, moduleId: String, payload: Payload) {
        if (moduleId.isEmpty()) return
        // 439 空条目不落盘：不拿空覆盖已有好缓存
        if (payload.items.isEmpty()) return
        val dict = JSONObject()
            .put(
                "categories",
                JSONArray().apply {
                    payload.categories.forEach {
                        put(JSONObject().put("id", it.id).put("name", it.name).put("group", it.group))
                    }
                },
            )
            .put("selectedCategory", payload.selectedCategory)
            .put(
                "items",
                JSONArray().apply {
                    payload.items.forEach { item ->
                        put(
                            JSONObject()
                                .put("id", item.id)
                                .put("source", item.source)
                                .put("sourceId", item.sourceId)
                                .put("title", item.title)
                                .put("desc", item.desc)
                                .put("coverURL", item.coverURL)
                                .put("backdropURL", item.backdropURL)
                                .put("totalEpisodes", item.totalEpisodes)
                                .put("score", item.score)
                                .put("year", item.year)
                                .put("tags", JSONArray(item.tags))
                                .put("finished", item.finished)
                                .put("remark", item.remark)
                                .put("contentType", item.contentType)
                                .put("showEpisodeBar", item.showEpisodeBar)
                        )
                    }
                },
            )
            .put("hasMore", payload.hasMore)
        // 439 按分类存：合并旧 byCategory，本分类条目
        // 单独存档（上限12分类摘最旧），切分类冷启动/
        // 切回都有本分类缓存秒显，不串别分类内容
        synchronized(saveLock) {
        runCatching {
            val file = fileFor(context, moduleId)
            val byCategory = runCatching {
                if (file.isFile && file.length() <= 4 * 1024 * 1024) {
                    JSONObject(file.readText())
                        .optJSONObject("byCategory")
                } else {
                    null
                }
            }.getOrNull() ?: JSONObject()
            if (payload.selectedCategory.isNotEmpty()) {
                byCategory.put(
                    payload.selectedCategory,
                    JSONObject()
                        .put(
                            "items",
                            dict.optJSONArray("items"),
                        )
                        .put("hasMore", payload.hasMore)
                        .put(
                            "savedAtMs",
                            System.currentTimeMillis(),
                        ),
                )
                while (byCategory.length() > 12) {
                    var oldestKey: String? = null
                    var oldestAt = Long.MAX_VALUE
                    val keys = byCategory.keys()
                    while (keys.hasNext()) {
                        val k = keys.next()
                        if (k == payload.selectedCategory) {
                            continue
                        }
                        val at = byCategory
                            .optJSONObject(k)
                            ?.optLong("savedAtMs", 0L) ?: 0L
                        if (at < oldestAt) {
                            oldestAt = at
                            oldestKey = k
                        }
                    }
                    if (oldestKey == null) break
                    byCategory.remove(oldestKey)
                }
            }
            dict.put("byCategory", byCategory)
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(dict.toString())
            if (!tmp.renameTo(file)) {
                file.writeText(dict.toString())
                tmp.delete()
            }
        }
        }
    }

    /** 模块卸载时清掉它的目录缓存（避免同 id 重装后串旧内容）。 */
    fun clear(context: Context, moduleId: String) {
        if (moduleId.isEmpty()) return
        runCatching { fileFor(context, moduleId).delete() }
        runCatching { feedPoolFileFor(context, moduleId).delete() }
    }

    // MARK: - 275 推荐流池 + 流地址落盘缓存
    //
    // 目录缓存只有条目没有流，冷启动首条仍要现 resolve（日记
    // #171：冷启动首帧 15.9s，resolve 占 9.9s）。流池缓存把
    // 上次会话的 feed 条目池（至多 60 条）与已 resolve 的第 1
    // 集变体一起落盘，冷启动洗牌后首条带流直接起播，后台再
    // 刷新合并到尾部。安全口径（硬规矩）：解密密钥/KID/方案
    // 永不落盘——带密钥变体整条不存（冷启动现取走 libmpv）；
    // headers 只留 Referer/User-Agent/Origin 等非凭据头，
    // Cookie/Authorization/token 类一律剔除（需要凭据头的流
    // 冷启动会失败并走强制重取，不拿凭据换速度）。

    /** 一条剧的落盘流：变体表（已剔密钥/凭据头）+ 落盘时刻。 */
    data class CachedStream(
        val variants: List<UiVariant>,
        val savedAtMs: Long,
    )

    data class FeedPool(
        val categoryId: String,
        val items: List<DramaItem>,
        val hasMore: Boolean,
        val streams: Map<String, CachedStream>,
        // 279 第1集种子：冷启动跳过 detail 直接 resolve
        val seeds: Map<String, ChapterItem> = emptyMap(),
    )

    private fun feedPoolFileFor(context: Context, moduleId: String): File {
        val safe = moduleId.map { ch ->
            if (ch.isLetterOrDigit() || ch == '-') ch else '_'
        }.joinToString("")
        return File(context.filesDir, "feed-pool-$safe.json")
    }

    /** 凭据类 header 名（小写比对）：落盘前整头剔除。 */
    private val SENSITIVE_HEADERS = setOf(
        "cookie", "authorization", "proxy-authorization",
        "x-token", "token", "x-auth-token", "x-api-key",
    )

    /**
     * 变体落盘清洗：带解密密钥的变体整条丢弃（密钥永不落盘，
     * 无密钥的同集异线路仍可存）；其余只留播放必需字段，
     * probe 结论不存（冷启动按未探处理，异步探针补）。
     */
    private fun sanitizedVariants(
        variants: List<UiVariant>,
    ): List<UiVariant> = variants
        .filter { it.url.isNotEmpty() && it.decryptionKeyHex.isBlank() }
        .map { v ->
            UiVariant(
                id = v.id,
                label = v.label,
                // 504 siteId/纯线路名随流池走（非凭据）：
                // 冷启动 feed 变体失败反馈不丢线路标识
                siteId = v.siteId,
                lineName = v.lineName,
                url = v.url,
                headers = v.headers.filterKeys { name ->
                    name.lowercase() !in SENSITIVE_HEADERS
                },
                isDefault = v.isDefault,
                quality = v.quality,
                // 366 tls 标记随流池走，冷启动 IP 证书线不丢路由
                tlsInsecure = v.tlsInsecure,
            )
        }

    fun loadFeedPool(context: Context, moduleId: String): FeedPool? {
        if (moduleId.isEmpty()) return null
        val file = feedPoolFileFor(context, moduleId)
        if (!file.isFile) return null
        if (file.length() > 4 * 1024 * 1024) { file.delete(); return null }
        val dict = runCatching { JSONObject(file.readText()) }.getOrNull()
            ?: return null
        val rawItems = dict.optJSONArray("items") ?: return null
        val items = ArrayList<DramaItem>(rawItems.length())
        for (i in 0 until rawItems.length()) {
            val item = rawItems.optJSONObject(i) ?: continue
            val id = ModuleJson.str(item.opt("id"))
            if (id.isEmpty()) continue
            items.add(
                DramaItem(
                    id = id,
                    source = ModuleJson.str(item.opt("source")),
                    sourceId = ModuleJson.str(item.opt("sourceId")),
                    title = ModuleJson.str(item.opt("title")),
                    desc = ModuleJson.str(item.opt("desc")),
                    coverURL = ModuleJson.str(item.opt("coverURL")),
                    backdropURL = ModuleJson.str(item.opt("backdropURL")),
                    totalEpisodes = ModuleJson.int(item.opt("totalEpisodes")),
                    score = ModuleJson.str(item.opt("score")),
                    year = ModuleJson.str(item.opt("year")),
                    tags = item.optJSONArray("tags")?.let { arr ->
                        (0 until arr.length()).map {
                            ModuleJson.str(arr.opt(it))
                        }.filter { it.isNotEmpty() }
                    } ?: emptyList(),
                    finished = ModuleJson.bool(item.opt("finished")),
                    remark = ModuleJson.str(item.opt("remark")),
                    contentType = ModuleJson.str(item.opt("contentType")),
                    showEpisodeBar = if (item.has("showEpisodeBar")) {
                        ModuleJson.bool(item.opt("showEpisodeBar"))
                    } else {
                        ModuleJson.str(item.opt("contentType")) != "shortVideo"
                    },
                )
            )
        }
        if (items.isEmpty()) return null
        val streams = HashMap<String, CachedStream>()
        val rawStreams = dict.optJSONObject("streams")
        if (rawStreams != null) {
            val keys = rawStreams.keys()
            while (keys.hasNext()) {
                val dramaId = keys.next()
                val entry = rawStreams.optJSONObject(dramaId) ?: continue
                val rawVariants = entry.optJSONArray("variants")
                    ?: continue
                val variants = ArrayList<UiVariant>(rawVariants.length())
                for (i in 0 until rawVariants.length()) {
                    val v = rawVariants.optJSONObject(i) ?: continue
                    val url = ModuleJson.str(v.opt("url"))
                    if (url.isEmpty()) continue
                    val headers = HashMap<String, String>()
                    val rawHeaders = v.optJSONObject("headers")
                    if (rawHeaders != null) {
                        val names = rawHeaders.keys()
                        while (names.hasNext()) {
                            val name = names.next()
                            // 读回再剔一遍：老文件/手改文件里的
                            // 凭据头也不许进播放链
                            if (name.lowercase() in SENSITIVE_HEADERS) {
                                continue
                            }
                            headers[name] =
                                ModuleJson.str(rawHeaders.opt(name))
                        }
                    }
                    variants.add(
                        UiVariant(
                            id = ModuleJson.str(v.opt("id")),
                            label = ModuleJson.str(v.opt("label")),
                            // 504 老缓存无此二字段时为空，
                            // 失败反馈只回传线路名兜底
                            siteId = ModuleJson.str(v.opt("siteId")),
                            lineName = ModuleJson.str(v.opt("lineName")),
                            url = url,
                            headers = headers,
                            isDefault = ModuleJson.bool(v.opt("isDefault")),
                            quality = ModuleJson.int(v.opt("quality")),
                            // 老缓存无标记时按地址重判 IP-HTTPS
                            tlsInsecure = ModuleJson.bool(
                                v.opt("tlsInsecure"),
                            ) || TlsCompat.isIpLiteralHttps(url),
                        )
                    )
                }
                if (variants.isNotEmpty()) {
                    streams[dramaId] = CachedStream(
                        variants = variants,
                        savedAtMs = entry.optLong("savedAtMs", 0L),
                    )
                }
            }
        }
        val seeds = HashMap<String, ChapterItem>()
        val rawSeeds = dict.optJSONObject("seeds")
        if (rawSeeds != null) {
            val keys = rawSeeds.keys()
            while (keys.hasNext()) {
                val dramaId = keys.next()
                val entry = rawSeeds.optJSONObject(dramaId) ?: continue
                val raw = entry.optJSONObject("raw") ?: JSONObject()
                seeds[dramaId] = ChapterItem(
                    id = ModuleJson.str(entry.opt("id")),
                    title = ModuleJson.str(entry.opt("title")),
                    episodeLabel = ModuleJson.str(entry.opt("episodeLabel")),
                    referer = ModuleJson.str(entry.opt("referer")),
                    mediaType = ModuleJson.str(entry.opt("mediaType")),
                    season = ModuleJson.str(entry.opt("season")),
                    raw = raw,
                )
            }
        }
        return FeedPool(
            categoryId = ModuleJson.str(dict.opt("categoryId")),
            items = items,
            hasMore = ModuleJson.bool(dict.opt("hasMore")),
            streams = streams,
            seeds = seeds,
        )
    }

    fun saveFeedPool(
        context: Context,
        moduleId: String,
        categoryId: String,
        items: List<DramaItem>,
        hasMore: Boolean,
        streams: Map<String, CachedStream>,
        seeds: Map<String, ChapterItem> = emptyMap(),
    ) {
        if (moduleId.isEmpty() || items.isEmpty()) return
        val now = System.currentTimeMillis()
        val poolItems = items.take(60)
        val poolIds = poolItems.mapTo(HashSet()) { it.id }
        val dict = JSONObject()
            .put("categoryId", categoryId)
            .put("hasMore", hasMore)
            .put(
                "items",
                JSONArray().apply {
                    poolItems.forEach { item ->
                        put(
                            JSONObject()
                                .put("id", item.id)
                                .put("source", item.source)
                                .put("sourceId", item.sourceId)
                                .put("title", item.title)
                                .put("desc", item.desc)
                                .put("coverURL", item.coverURL)
                                .put("backdropURL", item.backdropURL)
                                .put("totalEpisodes", item.totalEpisodes)
                                .put("score", item.score)
                                .put("year", item.year)
                                .put("tags", JSONArray(item.tags))
                                .put("finished", item.finished)
                                .put("remark", item.remark)
                                .put("contentType", item.contentType)
                                .put("showEpisodeBar", item.showEpisodeBar)
                        )
                    }
                },
            )
            .put(
                "streams",
                JSONObject().apply {
                    streams.forEach { (dramaId, stream) ->
                        if (dramaId !in poolIds) return@forEach
                        val clean = sanitizedVariants(stream.variants)
                        if (clean.isEmpty()) return@forEach
                        put(
                            dramaId,
                            JSONObject()
                                .put("savedAtMs", stream.savedAtMs.takeIf { it > 0 } ?: now)
                                .put(
                                    "variants",
                                    JSONArray().apply {
                                        clean.forEach { v ->
                                            put(
                                                JSONObject()
                                                    .put("id", v.id)
                                                    .put("label", v.label)
                                                    .put("siteId", v.siteId)
                                                    .put("lineName", v.lineName)
                                                    .put("url", v.url)
                                                    .put(
                                                        "headers",
                                                        JSONObject().apply {
                                                            v.headers.forEach {
                                                                (name, value) ->
                                                                put(name, value)
                                                            }
                                                        },
                                                    )
                                                    .put("isDefault", v.isDefault)
                                                    .put("quality", v.quality)
                                                    .put("tlsInsecure", v.tlsInsecure)
                                            )
                                        }
                                    },
                                ),
                        )
                    }
                },
            )
            .put(
                "seeds",
                JSONObject().apply {
                    seeds.forEach { (dramaId, chapter) ->
                        if (dramaId !in poolIds) return@forEach
                        // raw 剔凭据类键，种子只留取流必需字段
                        val raw = JSONObject()
                        val names = chapter.raw.keys()
                        while (names.hasNext()) {
                            val name = names.next()
                            val lower = name.lowercase()
                            if ("token" in lower || "cookie" in lower ||
                                "auth" in lower || "password" in lower ||
                                lower == "key" || lower.endsWith("_key")
                            ) continue
                            raw.put(name, chapter.raw.opt(name))
                        }
                        put(
                            dramaId,
                            JSONObject()
                                .put("id", chapter.id)
                                .put("title", chapter.title)
                                .put("episodeLabel", chapter.episodeLabel)
                                .put("referer", chapter.referer)
                                .put("mediaType", chapter.mediaType)
                                .put("season", chapter.season)
                                .put("raw", raw),
                        )
                    }
                },
            )
        runCatching {
            val file = feedPoolFileFor(context, moduleId)
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(dict.toString())
            if (!tmp.renameTo(file)) {
                file.writeText(dict.toString())
                tmp.delete()
            }
        }
    }

}
