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

data class CatalogCategory(
    val id: String, val name: String,
    val group: String = "", // 308 模块提供的分组（类型/题材等）
) {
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
                        group = ModuleJson.str(dict.opt("group"))
                            .ifEmpty {
                                ModuleJson.str(dict.opt("kind"))
                            },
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
    val backdropURL: String = "",
    val totalEpisodes: Int = 0,
    // 355 短视频模式（源提供，宿主只呈现）：作者/头像/计数/状态
    val author: String = "",
    val authorId: String = "",
    val authorAvatar: String = "",
    val awemeId: String = "",
    val likeCount: Long = 0,
    val commentCount: Long = 0,
    val collectCount: Long = 0,
    val shareCount: Long = 0,
    val liked: Boolean = false,
    val collected: Boolean = false,
    val followingAuthor: Boolean = false,
    // 358 严格区分：源标记 shortVideo/drama，宿主短视频模式只收 shortVideo
    val contentType: String = "",
    val showEpisodeBar: Boolean = true,
    // CatTV 对齐：源给才呈现的元信息（同 iOS DramaItem
    // year/ratingText/tags 口径，宿主不合成）。旧版 Android
    // 根本不解析，详情/卡片评分年份标签恒空、完结无从判定，
    // 「新集/更新至」只能按年份/集数猜。remark 为源更新口径
    // 原文（如「更新至12集」「全24集」），finished 只认源
    // 明确标记或 remark 明确完结文案，不按集数猜。
    val score: String = "",
    val year: String = "",
    val tags: List<String> = emptyList(),
    val finished: Boolean = false,
    val remark: String = "",
    // 521 演职：actors 与 actorPhotoURLs 同长平行表
    // （无照片处空串），详情演职行/补源/维基补图用；
    // UiDrama 在 HomeScreen 无此字段，详情侧经
    // AppState.detailActors 入参透传，不改 UiDrama。
    val actors: List<String> = emptyList(),
    val actorPhotoURLs: List<String> = emptyList(),
) {
    companion object {
        private val COVER_KEYS = listOf(
            "cover", "coverUrl", "cover_url", "image", "imageUrl", "image_url",
            "img", "pic", "picture", "poster", "thumb", "thumbnail",
        )
        private val BACKDROP_KEYS = listOf(
            "backdrop", "backdropUrl", "backdrop_url", "coverHz",
            "horizontalCover", "horizThumb", "horiz_thumb_url",
            "new_pic_hz", "HzImgURL", "hzImgUrl", "landscape",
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
            var backdrop = ""
            for (key in BACKDROP_KEYS) {
                backdrop = ModuleJson.nativeText(dict.opt(key))
                if (backdrop.isNotEmpty()) break
            }
            var total = 0
            for (key in EPISODE_KEYS) {
                if (dict.has(key)) {
                    total = ModuleJson.int(dict.opt(key))
                    break
                }
            }
            val authorObj = dict.optJSONObject("author")
            val stats = dict.optJSONObject("statistics")
                ?: dict.optJSONObject("stats")
                ?: dict.optJSONObject("statis")
            fun count(vararg keys: String): Long {
                for (key in keys) {
                    val v = ModuleJson.long(dict.opt(key))
                    if (v != 0L) return v
                    val sv = ModuleJson.long(stats?.opt(key))
                    if (sv != 0L) return sv
                }
                return 0L
            }
            fun flag(vararg keys: String): Boolean =
                keys.any { ModuleJson.bool(dict.opt(it)) }
            fun firstText(vararg keys: String): String {
                for (key in keys) {
                    val text = ModuleJson.str(dict.opt(key)).trim()
                    if (text.isNotEmpty()) return text
                }
                return ""
            }
            // 评分：源给才显，0/0.0 零值形态算没给（同 iOS）
            val score = listOf(
                "ratingText", "rating", "score", "doubanScore",
            ).firstNotNullOfOrNull { key ->
                val text = ModuleJson.str(dict.opt(key)).trim()
                text.takeIf {
                    it.isNotEmpty() &&
                        (it.toDoubleOrNull()?.let { v -> v > 0 }
                            ?: true)
                }
            } ?: ""
            val remark = firstText(
                "remark", "updateText", "updateStatus",
                "statusText", "episodeStatus",
            )
            val finished = flag(
                "finished", "isFinished", "completed",
                "isCompleted", "ended", "isEnd",
            ) || remark.contains("完结") ||
                remark.contains("已完") ||
                Regex("全\\s*\\d+\\s*集").containsMatchIn(remark)
            val tags = run {
                for (key in listOf("tags", "tagList", "labels")) {
                    val array = dict.optJSONArray(key)
                    if (array != null) {
                        val list = (0 until array.length())
                            .map { ModuleJson.str(array.opt(it)).trim() }
                            .filter { it.isNotEmpty() }
                        if (list.isNotEmpty()) return@run list
                    }
                    val text = ModuleJson.str(dict.opt(key)).trim()
                    if (text.isNotEmpty()) {
                        return@run text.split(
                            Regex("[,，/、|\\s]+"),
                        ).filter { it.isNotEmpty() }
                    }
                }
                emptyList()
            }
            // 521 演职解析：actors/actor/cast/starring
            // 数组（对象取 name 类键+照片类键、字符串
            // 直取）或分隔字符串；先到先得，任一键给出
            // 非空名单即停，不跨键拼凑不同口径名单。
            val actorPairs = run {
                val nameKeys = listOf(
                    "name", "actorName", "actor", "title",
                    "realName", "personName",
                )
                val photoKeys = listOf(
                    "photo", "photoUrl", "photoURL", "avatar",
                    "avatarUrl", "headshot", "image", "imageUrl",
                    "pic", "cover", "url",
                )
                fun splitNames(text: String): List<String> =
                    text.split(Regex("[,，/、|;；]+"))
                        .map { it.trim() }
                        .filter { it.isNotEmpty() }
                for (key in listOf(
                    "actors", "actor", "cast", "starring",
                )) {
                    val value = dict.opt(key) ?: continue
                    val pairs = ArrayList<Pair<String, String>>()
                    when (value) {
                        is JSONArray -> {
                            for (i in 0 until minOf(
                                value.length(), 30,
                            )) {
                                when (val item = value.opt(i)) {
                                    is String -> splitNames(item)
                                        .forEach {
                                            pairs.add(it to "")
                                        }
                                    is JSONObject -> {
                                        val name = nameKeys
                                            .firstNotNullOfOrNull { k ->
                                                ModuleJson.str(
                                                    item.opt(k),
                                                ).trim()
                                                    .takeIf {
                                                        it.isNotEmpty()
                                                    }
                                            } ?: continue
                                        val photo = photoKeys
                                            .firstNotNullOfOrNull { k ->
                                                ModuleJson.nativeText(
                                                    item.opt(k),
                                                ).takeIf {
                                                    it.startsWith(
                                                        "http",
                                                    )
                                                }
                                            } ?: ""
                                        pairs.add(name to photo)
                                    }
                                }
                            }
                        }
                        is String -> splitNames(value)
                            .forEach { pairs.add(it to "") }
                        is JSONObject -> {
                            // 单对象形态 {name, photo}
                            val name = nameKeys
                                .firstNotNullOfOrNull { k ->
                                    ModuleJson.str(value.opt(k))
                                        .trim()
                                        .takeIf { it.isNotEmpty() }
                                }
                            if (name != null) {
                                val photo = photoKeys
                                    .firstNotNullOfOrNull { k ->
                                        ModuleJson.nativeText(
                                            value.opt(k),
                                        ).takeIf {
                                            it.startsWith("http")
                                        }
                                    } ?: ""
                                pairs.add(name to photo)
                            }
                        }
                    }
                    val deduped = pairs
                        .distinctBy { it.first }
                        .take(30)
                    if (deduped.isNotEmpty()) {
                        return@run deduped
                    }
                }
                emptyList()
            }
            // 平行照片表兜底：名单无照片时认顶层
            // actorPhotoURLs/actorPhotos 同序字符串数组
            val actorPhotos = run {
                val own = actorPairs.map { it.second }
                if (own.any { it.isNotEmpty() }) {
                    return@run own
                }
                for (key in listOf(
                    "actorPhotoURLs", "actorPhotos",
                    "castPhotos",
                )) {
                    val array = dict.optJSONArray(key)
                        ?: continue
                    val list = (0 until array.length())
                        .map {
                            ModuleJson.nativeText(array.opt(it))
                                .takeIf { url ->
                                    url.startsWith("http")
                                } ?: ""
                        }
                    if (list.any { it.isNotEmpty() }) {
                        return@run actorPairs.indices.map {
                            list.getOrElse(it) { "" }
                        }
                    }
                }
                own
            }
            return DramaItem(
                id = id,
                source = source,
                sourceId = sourceId,
                title = title.ifEmpty { name.ifEmpty { "短剧" } },
                desc = ModuleJson.str(dict.opt("desc"))
                    .ifEmpty { ModuleJson.str(dict.opt("intro")) },
                coverURL = cover,
                backdropURL = backdrop,
                totalEpisodes = total,
                author = ModuleJson.str(dict.opt("authorName"))
                    .ifEmpty { ModuleJson.str(authorObj?.opt("nickname")) }
                    .ifEmpty { ModuleJson.str(authorObj?.opt("name")) }
                    .ifEmpty {
                        (dict.opt("author") as? String) ?: ""
                    },
                authorId = ModuleJson.str(dict.opt("authorId"))
                    .ifEmpty { ModuleJson.str(dict.opt("secUid")) }
                    .ifEmpty { ModuleJson.str(authorObj?.opt("sec_uid")) }
                    .ifEmpty { ModuleJson.str(authorObj?.opt("uid")) },
                authorAvatar = ModuleJson.nativeText(dict.opt("authorAvatar"))
                    .ifEmpty {
                        ModuleJson.nativeText(authorObj?.opt("avatar"))
                    }
                    .ifEmpty {
                        ModuleJson.nativeText(authorObj?.opt("avatar_thumb"))
                    }
                    .ifEmpty {
                        ModuleJson.nativeText(authorObj?.opt("avatar_medium"))
                    },
                awemeId = ModuleJson.str(dict.opt("awemeId"))
                    .ifEmpty { ModuleJson.str(dict.opt("aweme_id")) },
                likeCount = count("likeCount", "digg_count", "diggCount"),
                commentCount = count("commentCount", "comment_count"),
                collectCount = count(
                    "collectCount", "collect_count", "favoriteCount",
                ),
                shareCount = count("shareCount", "share_count"),
                liked = flag("liked", "isLiked", "digged"),
                collected = flag("collected", "isCollected", "favorited"),
                followingAuthor = flag(
                    "followingAuthor", "isFollowingAuthor", "followedAuthor",
                ),
                contentType = ModuleJson.str(dict.opt("contentType"))
                    .ifEmpty { ModuleJson.str(dict.opt("contentKind")) }
                    .ifEmpty { ModuleJson.str(dict.opt("mediaType")) }
                    .let {
                        if (it == "shortVideo" ||
                            ModuleJson.bool(dict.opt("isShortVideo"))
                        ) {
                            "shortVideo"
                        } else if (it == "drama" ||
                            ModuleJson.bool(dict.opt("isDrama"))
                        ) {
                            "drama"
                        } else {
                            it
                        }
                    },
                showEpisodeBar = if (dict.has("showEpisodeBar")) {
                    ModuleJson.bool(dict.opt("showEpisodeBar"))
                } else {
                    ModuleJson.str(dict.opt("contentType")) != "shortVideo"
                },
                score = score,
                year = firstText("year", "releaseYear", "publishYear"),
                tags = tags,
                finished = finished,
                remark = remark,
                actors = actorPairs.map { it.first },
                actorPhotoURLs = actorPhotos,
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
    // 362 recommendations 返回的 cursor.offset（已消费条数，
    // 源内补拉多页时 >一页）：宿主据此推下一页码防重复拉；
    // catalogPage 无 cursor 时为 0，调用方按页码走。
    val cursorOffset: Int = 0,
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
                cursorOffset = ModuleJson.int(
                    dict.optJSONObject("cursor")?.opt("offset"),
                ).coerceAtLeast(0),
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
    /** 线路名（网飞猫 超清2/极速蓝光/IK…）：同画质多线路靠它区分切线。 */
    val label: String = "",
    /**
     * 504 线路健康反馈契约：源变体自带 siteId（线路站点
     * 标识）与纯线路名 lineName 原样透传，播放失败重取址
     * 时经 task.failedSiteId/failedLineName 回传模块记
     * 健康账降权。lineName 与 label 同源解析（lineName/
     * label/name），label 可能被宿主拼画质显示，lineName
     * 保持源原名不拼。源未给 siteId 时为空，不编造。
     */
    val siteId: String = "",
    val lineName: String = "",
    /**
     * 366：IP 直连 HTTPS 证书不匹配容忍（网飞猫超清2）。
     * 模块显式声明 tlsInsecure，或地址本身是 IP 字面量
     * HTTPS 时自动为真；播放走 libmpv 关 tls-verify，
     * 探针/取列表单连接放行。普通域名永不自动放行。
     */
    val tlsInsecure: Boolean = false,
    /**
     * 计划自带的 CENC 解密密钥（hex）。红线：只在内存里流转——
     * 绝不落盘、绝不进日志，日志只记「有/无」。
     */
    val decryptionKeyHex: String = "",
    /**
     * 模块声明的容器（variant type/container/format 归一：
     * HLS/DASH/MP4/TS，空=未声明）。网飞猫每线 type:"hls"
     * 但 URL 常无 .m3u8（路径档位段/token 形态，集间不一），
     * 旧版丢弃声明、宿主按扩展名判 UNKNOWN，Exo 无 MIME
     * 按 progressive 嗅探 HLS 文本首帧超时/容器不支持。
     * 声明随变体走，containerOf 在探针结论后优先认它。
     */
    val declaredContainer: String = "",
) {
    val isPlayable: Boolean get() = url.isNotEmpty() || playlistText.isNotEmpty()
}

/** 369 外部播放目标（对齐 iOS ExternalPlayback）：appUrl/
 *  deepLink 优先（官方 App，画质/会员权益由官方决定），
 *  webUrl/url 兜底；packageName 给安卓定点拉起官方包。 */
data class ExternalPlayback(
    val appUrl: String = "",
    val webUrl: String = "",
    val packageName: String = "",
    val platform: String = "",
    val qualityLabel: String = "",
    val message: String = "",
    /** 376 全部官方包名（爱奇艺 phone+pad），逐个试拉起。 */
    val packageNames: List<String> = emptyList(),
) {
    companion object {
        fun parse(media: JSONObject): ExternalPlayback? {
            // 376 内层/外层逐字段合并：内层半空不再遮蔽
            // 外层 pageUrl/app/androidPackages（旧版内层
            // 非空即锁死，少给一份冗余就漏判进播放器）
            val inner = media.optJSONObject("externalPlayback")
                ?.takeIf { it.length() > 0 }
            val kind = listOf("playbackType", "type")
                .firstNotNullOfOrNull { key ->
                    ModuleJson.str(media.opt(key)).trim()
                        .takeIf { it.isNotEmpty() }
                }?.lowercase()?.replace("-", "")?.replace("_", "")
                ?: ""
            val triggered = inner != null ||
                media.opt("externalPlayback") == true ||
                kind == "external" || kind == "externalplayback"
            if (!triggered) return null
            // 合并字典：外层打底、内层覆盖非空值
            val d = JSONObject()
            // 429 playbackInfo/localPlayback/
            // officialPlayback先铺底，webPlayback覆盖
            val playbackInfo = listOf(
                "playbackInfo", "localPlayback",
                "officialPlayback",
            ).firstNotNullOfOrNull { media.optJSONObject(it) }
            for (src in listOf(playbackInfo, media, inner)) {
                if (src == null) continue
                val keys = src.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    val v = src.opt(k)
                    if (v == null || v === JSONObject.NULL) continue
                    if (v is String && v.isBlank() &&
                        d.has(k)
                    ) continue
                    d.put(k, v)
                }
            }
            fun first(keys: List<String>): String =
                keys.firstNotNullOfOrNull { key ->
                    ModuleJson.str(d.opt(key)).trim()
                        .takeIf { it.isNotEmpty() }
                } ?: ""
            val ext = ExternalPlayback(
                appUrl = first(
                    listOf(
                        "appUrl", "appURL", "deepLink", "deeplink",
                        "schemeUrl", "openUrl",
                    ),
                ).ifEmpty {
                    val app = d.optJSONObject("app")
                    if (app == null) {
                        ""
                    } else {
                        listOf(
                            "deepLink", "appUrl", "url", "schemeUrl",
                        ).firstNotNullOfOrNull { key ->
                            ModuleJson.str(app.opt(key)).trim()
                                .takeIf { it.isNotEmpty() }
                        } ?: ""
                    }
                },
                // 爱优腾源字段：pageUrl/fallbackWebUrl 网页
                // 兜底，app.androidPackages 官方包名表
                webUrl = first(
                    listOf(
                        "webUrl", "webURL", "fallbackWebUrl",
                        "pageUrl", "url", "link",
                    ),
                ),
                packageName = first(
                    listOf("packageName", "appPackage", "package"),
                ).ifEmpty { packageNamesOf(d).firstOrNull() ?: "" },
                packageNames = packageNamesOf(d),
                platform = first(
                    listOf("platformName", "platform", "accountId"),
                ),
                qualityLabel = first(
                    listOf("qualityLabel", "qualityText"),
                ),
                message = first(listOf("message")),
            )
            return ext.takeIf {
                it.appUrl.isNotEmpty() || it.webUrl.isNotEmpty() ||
                    it.packageName.isNotEmpty()
            }
        }

        /** app.androidPackages + 顶层 androidPackages 合并去重。 */
        fun packageNamesOf(d: JSONObject): List<String> {
            val out = LinkedHashSet<String>()
            listOf("packageName", "appPackage", "package")
                .forEach { key ->
                    ModuleJson.str(d.opt(key)).trim()
                        .takeIf { it.isNotEmpty() }?.let { out.add(it) }
                }
            for (arr in listOf(
                d.optJSONObject("app")?.optJSONArray("androidPackages"),
                d.optJSONArray("androidPackages"),
            )) {
                if (arr == null) continue
                for (i in 0 until arr.length()) {
                    ModuleJson.str(arr.opt(i)).trim()
                        .takeIf { it.isNotEmpty() }?.let { out.add(it) }
                }
            }
            return out.toList()
        }
    }
}

/**
 * 会话预热（源 1.0.3 sessionWarm）：只解析透传。防封红线：
 * 宿主只提前注入已有 cookie，绝不按 probe/backgroundProbe
 * 后台探活/校验登录态。
 */
data class WebSessionWarm(
    val enabled: Boolean = false,
    val mode: String = "",
    val probe: Boolean = false,
    val backgroundProbe: Boolean = false,
    val accountId: String = "",
    val cookieDomains: List<String> = emptyList(),
    val deviceId: String = "",
)

/**
 * 源下发 CSS（fillCss/loginCss）清洗：上限 4000 字符，
 * 含控制字符/闭合 style/外链与脚本向量一律丢弃整段，
 * 宿主只把清洗后文本塞进 style 元素 textContent。
 */
private fun cleanModuleCss(raw: String): String {
    val v = raw.trim()
    if (v.isEmpty() || v.length > 4000) return ""
    if (v.any { it.isISOControl() && it != '\n' && it != '\t' }) {
        return ""
    }
    val low = v.lowercase()
    val banned = listOf(
        "</style", "<script", "@import", "expression(",
        "javascript:", "url(", "-moz-binding", "behavior:",
    )
    if (banned.any { low.contains(it) }) return ""
    return v
}

/**
 * 源 1.0.9 qrHints.injectScript 清洗：宿主透传注入登录页
 * （只点官方登录入口/扫码 tab）。防风控：上限 8000 字符，
 * 含网络/探活/动态执行向量整段丢弃——注入脚本只许观察
 * DOM 与点击官方选项，不许打接口、不许探活、不许换身份。
 */
private fun cleanModuleInjectScript(raw: String): String {
    val v = raw.trim()
    if (v.isEmpty() || v.length > 8000) return ""
    if (v.any { it.isISOControl() && it != '\n' && it != '\t' }) {
        return ""
    }
    val low = v.lowercase()
    val banned = listOf(
        "fetch(", "xmlhttprequest", "websocket", "sendbeacon",
        "eventsource", "eval(", "import(",
        "document.cookie", "localstorage", "sessionstorage",
        "navigator.sendbeacon", "<script", "</script",
    )
    if (banned.any { low.contains(it) }) return ""
    return v
}

/**
 * 网页播放原生化提示（源 1.0.3 nativeHints，宿主消费）：
 * 隐藏页面 chrome、点播放/画质/全屏/关闭的选择器、播放器/
 * video 容器、画质文案（最高档在前，保序）、预连接 origin
 * 与会话预热。全部经清洗（去空白去重、每类上限 32 条、单条
 * 上限 200 字符、含控制字符丢弃；preload/preconnect 只留
 * https origin 不打业务接口），源给什么宿主都不会原样塞进
 * JS/网络层。
 */
data class WebNativeHints(
    val hideSelectors: List<String> = emptyList(),
    val playSelectors: List<String> = emptyList(),
    val qualitySelectors: List<String> = emptyList(),
    val qualityItemSelectors: List<String> = emptyList(),
    val qualityLabels: List<String> = emptyList(),
    val fullscreenSelectors: List<String> = emptyList(),
    val playerSelectors: List<String> = emptyList(),
    val videoSelectors: List<String> = emptyList(),
    val closeSelectors: List<String> = emptyList(),
    // 三态：源没给=null（宿主默认开通用藏 chrome/锁滚动），
    // 源明确给 true/false 才按源的来；部分 hints 不能把
    // 通用原生化默认关掉
    val hideChrome: Boolean? = null,
    val lockScroll: Boolean? = null,
    val preconnectOrigins: List<String> = emptyList(),
    val sessionWarm: WebSessionWarm? = null,
    /** 1.0.4 无边框路线：embed/lite/page，空=源未表态。 */
    val route: String = "",
    val borderless: Boolean = false,
    /** 390/triple 1.0.6 铺满 CSS：document-start 注入，
     *  防腾讯 txp 视频缩右下角小窗。已清洗（见 cleanCss）。 */
    val fillCss: String = "",
    /** 1.1.4 播放 injectScript：强制 video 可见铺满自动播，
     *  诊断写 __triplePlayDiag。已清洗禁网络/探活。 */
    val injectScript: String = "",
) {

    companion object {
        private const val MAX_PER_KIND = 32
        private const val MAX_LENGTH = 200
        private const val MAX_SCAN = 256

        /**
         * 从 inner（webPlayback 对象）/media 的 nativeHints
         * 对象解析，inner 优先；键名容忍 hints/native。
         * preloadUrls/preconnectOrigins/sessionWarm 可能在
         * nativeHints 内、webPlayback 层、顶层三处，合并
         * 去重（preload 与 preconnect 同为 origin 预连接，
         * 并集后两字段同值，任一口径消费都不漏）。
         * 全部字段清洗后为空时回 null（等于没给提示）。
         */
        fun parseFrom(
            media: JSONObject,
            inner: JSONObject?,
        ): WebNativeHints? {
            val obj = listOf(inner, media)
                .firstNotNullOfOrNull { src ->
                    listOf("nativeHints", "hints", "native")
                        .firstNotNullOfOrNull { key ->
                            src?.optJSONObject(key)
                        }
                }
            fun selectors(keys: List<String>): List<String> =
                obj?.let { strings(it, keys) } ?: emptyList()
            fun origins(keys: List<String>): List<String> {
                val raw = ArrayList<String>()
                for (src in listOf(obj, inner, media)) {
                    if (src != null) raw.addAll(collect(src, keys))
                }
                return raw.mapNotNull { preconnectOrigin(it) }
                    .distinct().take(MAX_PER_KIND)
            }
            // 三处（nativeHints 内/webPlayback 层/顶层）都没给
            // 或给的都是 null 时回 null，表示源未表态，宿主
            // 按默认开处理；任一处明确给值即以首个为准
            fun boolField(key: String): Boolean? {
                for (src in listOf(obj, inner, media)) {
                    if (src == null || !src.has(key)) continue
                    val value = src.opt(key)
                    if (value == null ||
                        value === JSONObject.NULL
                    ) continue
                    return ModuleJson.bool(value)
                }
                return null
            }
            val preload = origins(
                listOf(
                    "preloadUrls", "preload", "preloadOrigins",
                ),
            )
            val preconnect = origins(
                listOf(
                    "preconnectOrigins", "preconnect",
                    "preconnectDomains",
                ),
            )
            val combinedOrigins = (preload + preconnect)
                .distinct().take(MAX_PER_KIND)
            val hints = WebNativeHints(
                hideSelectors = selectors(
                    listOf(
                        "hideSelectors", "hide",
                        "hiddenSelectors", "chromeSelectors",
                    ),
                ),
                playSelectors = selectors(
                    listOf(
                        "playSelectors", "play",
                        "playButtonSelectors",
                    ),
                ),
                qualitySelectors = selectors(
                    listOf(
                        "qualitySelectors", "quality",
                        "qualityButtonSelectors",
                    ),
                ),
                qualityItemSelectors = selectors(
                    listOf(
                        "qualityItemSelectors", "qualityItems",
                        "qualityOptionSelectors",
                        "qualityOptions",
                    ),
                ),
                // 最高档在前：保源序，distinct 只去重不重排
                qualityLabels = selectors(
                    listOf(
                        "qualityLabels", "qualityTexts",
                        "qualityLabel",
                    ),
                ),
                fullscreenSelectors = selectors(
                    listOf(
                        "fullscreenSelectors", "fullscreen",
                        "fullscreenButtonSelectors",
                    ),
                ),
                playerSelectors = selectors(
                    listOf(
                        "playerSelectors", "player",
                        "playerContainerSelectors",
                    ),
                ),
                // videoSelector 单串优先作首候选
                videoSelectors = selectors(
                    listOf(
                        "videoSelector", "videoSelectors",
                        "video",
                    ),
                ),
                closeSelectors = selectors(
                    listOf(
                        "closeSelectors", "close",
                        "closeButtonSelectors",
                        "dismissSelectors",
                    ),
                ),
                hideChrome = boolField("hideChrome"),
                lockScroll = boolField("lockScroll"),
                preconnectOrigins = combinedOrigins,
                sessionWarm = parseSessionWarm(obj, inner, media),
                route = routeField(obj, inner, media),
                borderless = boolField("borderless") ?: false,
                fillCss = cssField(
                    listOf(obj, inner, media), "fillCss",
                ),
                injectScript = listOf(obj, inner, media)
                    .firstNotNullOfOrNull { src ->
                        src?.let {
                            cleanModuleInjectScript(
                                ModuleJson.str(
                                    it.opt("injectScript"),
                                ),
                            ).takeIf { v -> v.isNotEmpty() }
                        }
                    } ?: "",
            )
            val any = listOf(
                hints.hideSelectors, hints.playSelectors,
                hints.qualitySelectors,
                hints.qualityItemSelectors, hints.qualityLabels,
                hints.fullscreenSelectors, hints.playerSelectors,
                hints.videoSelectors, hints.closeSelectors,
                hints.preconnectOrigins,
            // 明确给 false 也是有效表态（关通用原生化），
            // 不能因其余字段为空把整份 hints 判空丢掉
            ).any { it.isNotEmpty() } ||
                hints.hideChrome != null ||
                hints.lockScroll != null ||
                hints.sessionWarm != null ||
                hints.route.isNotEmpty() || hints.borderless ||
                hints.fillCss.isNotEmpty() ||
                hints.injectScript.isNotEmpty()
            return hints.takeIf { any }
        }

        /**
         * 390 源下发 CSS 清洗：只许纯样式。限长 4000，
         * 拒控制字符、</style、@import、url(、expression(、
         * javascript:，防源 CSS 夹带外链/脚本；不合格整份
         * 丢弃回空，宿主走自带铺满逻辑兜底。
         */
        fun cleanCss(raw: String): String {
            val v = raw.trim()
            if (v.isEmpty() || v.length > 4000) return ""
            if (v.any { it.isISOControl() }) return ""
            val lower = v.lowercase()
            if (listOf(
                    "</style", "@import", "url(",
                    "expression(", "javascript:",
                ).any { it in lower }
            ) return ""
            return v
        }

        private fun cssField(
            sources: List<JSONObject?>,
            key: String,
        ): String {
            for (src in sources) {
                if (src == null) continue
                val v = cleanCss(
                    ModuleJson.str(src.opt(key)),
                )
                if (v.isNotEmpty()) return v
            }
            return ""
        }

        /** route 三处取首个合法值（embed/lite/page）。 */
        private fun routeField(
            obj: JSONObject?,
            inner: JSONObject?,
            media: JSONObject,
        ): String {
            for (src in listOf(obj, inner, media)) {
                if (src == null) continue
                val v = ModuleJson.str(src.opt("route"))
                    .trim().lowercase()
                if (v in setOf("embed", "lite", "page")) return v
            }
            return ""
        }

        /**
         * sessionWarm 三处（nativeHints 内/webPlayback 层/
         * 顶层）取首个出现的；容忍布尔简写。只解析透传，
         * 宿主不探活（见 WebSessionWarm 红线）。
         */
        private fun parseSessionWarm(
            obj: JSONObject?,
            inner: JSONObject?,
            media: JSONObject,
        ): WebSessionWarm? {
            fun single(value: Any?): String {
                val text = ModuleJson.str(value).trim()
                return if (text.length > MAX_LENGTH ||
                    text.any { it.isISOControl() }
                ) {
                    ""
                } else {
                    text
                }
            }
            for (src in listOf(obj, inner, media)) {
                if (src == null) continue
                for (key in listOf("sessionWarm", "warmSession")) {
                    val value = src.opt(key) ?: continue
                    if (value === JSONObject.NULL) continue
                    when (value) {
                        is Boolean -> return WebSessionWarm(
                            enabled = value,
                            mode = if (value) {
                                "inject-cookie-only"
                            } else {
                                ""
                            },
                        )
                        is JSONObject -> return WebSessionWarm(
                            enabled = ModuleJson.bool(
                                value.opt("enabled"),
                            ),
                            mode = single(value.opt("mode")),
                            probe = ModuleJson.bool(
                                value.opt("probe"),
                            ),
                            backgroundProbe = ModuleJson.bool(
                                value.opt("backgroundProbe"),
                            ),
                            accountId = single(
                                value.opt("accountId"),
                            ),
                            cookieDomains = strings(
                                value,
                                listOf(
                                    "cookieDomains",
                                    "cookieDomain", "domains",
                                ),
                            ),
                            deviceId = single(
                                value.opt("deviceId"),
                            ),
                        )
                    }
                }
            }
            return null
        }

        /** 别名键合并收集：值容忍字符串或数组（数字转字符串）。 */
        private fun collect(
            obj: JSONObject,
            keys: List<String>,
        ): List<String> {
            val out = ArrayList<String>()
            fun add(raw: String) {
                val value = raw.trim()
                if (value.isEmpty() ||
                    value.length > MAX_LENGTH ||
                    value.any { it.isISOControl() }
                ) return
                out.add(value)
            }
            for (key in keys) {
                when (val value = obj.opt(key)) {
                    is String -> add(value)
                    is Number -> add(ModuleJson.str(value))
                    is JSONArray -> {
                        val limit = minOf(value.length(), MAX_SCAN)
                        for (i in 0 until limit) {
                            when (val item = value.opt(i)) {
                                is String -> add(item)
                                is Number ->
                                    add(ModuleJson.str(item))
                            }
                        }
                    }
                }
            }
            return out
        }

        private fun strings(
            obj: JSONObject,
            keys: List<String>,
        ): List<String> =
            collect(obj, keys).distinct().take(MAX_PER_KIND)

        /**
         * 预连接只留 https://host[:port]：裸域名补 https://，
         * 协议相对 //host 同补，带路径/query 只取 origin，
         * 显式非 https scheme、userinfo、非法 host/端口丢弃。
         */
        private fun preconnectOrigin(raw: String): String? {
            val authority = when {
                raw.startsWith("https://", ignoreCase = true) ->
                    raw.substring("https://".length)
                raw.startsWith("//") -> raw.substring(2)
                "://" in raw -> return null
                else -> raw
            }
            val hostPort = authority.substringBefore('/')
                .substringBefore('?').substringBefore('#')
            if (hostPort.isEmpty() || '@' in hostPort) return null
            val host: String
            val port: Int?
            if (hostPort.startsWith("[")) {
                val end = hostPort.indexOf(']')
                if (end < 0) return null
                val inside = hostPort.substring(1, end)
                if (':' !in inside || !inside.all {
                        it in '0'..'9' || it in 'a'..'f' ||
                            it in 'A'..'F' || it == ':' ||
                            it == '.'
                    }
                ) return null
                host = "[" + inside.lowercase() + "]"
                val rest = hostPort.substring(end + 1)
                port = when {
                    rest.isEmpty() -> null
                    rest.startsWith(":") ->
                        rest.substring(1).toIntOrNull()
                            ?: return null
                    else -> return null
                }
            } else {
                if (hostPort.count { it == ':' } > 1) return null
                host = hostPort.substringBefore(':')
                    .lowercase().removeSuffix(".")
                port = if (':' in hostPort) {
                    hostPort.substringAfter(':').toIntOrNull()
                        ?: return null
                } else {
                    null
                }
                if (host.isEmpty() || host.length > 253) {
                    return null
                }
                val labels = host.split('.')
                if (labels.any { label ->
                        label.isEmpty() || label.length > 63 ||
                            label.first() == '-' ||
                            label.last() == '-' ||
                            !label.all {
                                (it.isLetterOrDigit() &&
                                    it.code < 128) || it == '-'
                            }
                    }
                ) return null
                if (labels.all { label ->
                        label.all { it.isDigit() }
                    }
                ) {
                    // 全数字只认合法 IPv4，防 12345/999.1 混入
                    if (labels.size != 4 ||
                        labels.any {
                            (it.toIntOrNull() ?: 256) > 255
                        }
                    ) return null
                }
            }
            if (port != null && port !in 1..65535) return null
            return "https://" + host +
                if (port != null && port != 443) ":$port" else ""
        }
    }
}

private fun successGroupsArr(
    obj: JSONObject,
): JSONArray? =
    obj.optJSONObject("successHints")
        ?.optJSONArray("requiredCookieGroups")
        ?: obj.optJSONArray("requiredCookieGroups")

/**
 * 爱优腾扫码登录提示（triple 1.0.5 loginPage.qrHints，
 * loginQrHints 别名）：宿主按选择器点登录入口→切扫码→
 * 提取二维码，失效点刷新，成功只观察文案/cookie 不探活。
 * 全部清洗（上限同 WebNativeHints），源给什么都不原样
 * 塞进 JS。
 */
data class QrLoginHints(
    val platformName: String = "",
    val scanApp: String = "",
    val loginTriggerSelectors: List<String> = emptyList(),
    /** 1.0.8 登录入口文案兜底（爱奇艺「立即登录/登录」）：
     *  选择器全 miss 时宿主按文案点入口，旧版解析直接丢弃。 */
    val loginTriggerTexts: List<String> = emptyList(),
    val loginMethodSelectors: List<String> = emptyList(),
    val loginMethodTexts: List<String> = emptyList(),
    val qrSelectors: List<String> = emptyList(),
    val refreshSelectors: List<String> = emptyList(),
    val expiredTexts: List<String> = emptyList(),
    val successTexts: List<String> = emptyList(),
    val successCookieNames: List<String> = emptyList(),
    /** 1.0.7 登录页 CSS（腾讯弹窗居中放大），注入 style。 */
    val loginCss: String = "",
    /** 1.0.7 关键 cookie 整组证据：任一组全部齐全才算
     *  登录成功，单个/设备 cookie 出现不算、不关页。 */
    val requiredCookieGroups: List<List<String>> = emptyList(),
    val pollIntervalMs: Long = 1500L,
    /** 390/triple 1.0.6：二维码 iframe/图选择器（腾讯
     *  ptlogin2 iframe 内 #qrlogin_img），登录页放大 CSS，
     *  桌面视口宽（腾讯 1280）。 */
    val qrIframeSelectors: List<String> = emptyList(),
    val qrImgSelectors: List<String> = emptyList(),
    val viewportWidth: Int = 0,
    /** 1.0.9 源现成注入脚本（爱奇艺：重试点顶栏登录→
     *  扫码 tab，完整鼠标事件链），已清洗禁网络/探活。 */
    val injectScript: String = "",
    /** 1.0.9 宿主回报诊断字段名（triggerFound 等）。 */
    val diagnostics: List<String> = emptyList(),
    /** 1.0.9 等登录入口出现上限（爱奇艺 30000ms）：
     *  SPA 渲染慢，宿主点击重试/兜底揭开不早于此。 */
    val waitForTriggerMs: Long = 0L,
    /** 已登录守卫：源回 false 时宿主不注入、不点登录
     *  入口（不重复登录、不探活），只观察。 */
    val autoOpenQr: Boolean = true,
) {
    companion object {
        fun parse(dict: JSONObject?): QrLoginHints? {
            val obj = dict?.optJSONObject("qrHints")
                ?: dict?.optJSONObject("loginQrHints")
                ?: return null
            fun clean(raw: String): String {
                val v = raw.trim()
                return if (v.length > 200 ||
                    v.any { it.isISOControl() }
                ) {
                    ""
                } else {
                    v
                }
            }
            fun list(src: JSONObject?, key: String): List<String> {
                val out = ArrayList<String>()
                when (val value = src?.opt(key)) {
                    is String -> clean(value)
                        .takeIf { it.isNotEmpty() }
                        ?.let { out.add(it) }
                    is JSONArray -> {
                        val limit = minOf(value.length(), 256)
                        for (i in 0 until limit) {
                            val item = value.opt(i) as? String
                                ?: continue
                            clean(item).takeIf { it.isNotEmpty() }
                                ?.let { out.add(it) }
                        }
                    }
                }
                return out.distinct().take(32)
            }
            fun cookieGroups(): List<List<String>> {
                val arr = successGroupsArr(obj)
                val out = ArrayList<List<String>>()
                if (arr != null) {
                    val nameOk = Regex("[A-Za-z0-9_.-]{1,64}")
                    for (i in 0 until minOf(arr.length(), 8)) {
                        val group = arr.optJSONArray(i)
                            ?: continue
                        val names = ArrayList<String>()
                        for (j in 0 until
                            minOf(group.length(), 8)) {
                            val name = (group.opt(j) as? String)
                                ?.trim() ?: continue
                            if (nameOk.matches(name) &&
                                name !in names
                            ) {
                                names.add(name)
                            }
                        }
                        if (names.isNotEmpty()) out.add(names)
                    }
                }
                return out
            }
            val success = obj.optJSONObject("successHints")
            val poll = obj.optJSONObject("pollHint")
            val viewportWidth = obj.optJSONObject("viewport")
                ?.optInt("width", 0)?.coerceIn(0, 4096) ?: 0
            val diagNameOk = Regex("[A-Za-z][A-Za-z0-9]{0,63}")
            val diagnostics = list(obj, "diagnostics")
                .filter { diagNameOk.matches(it) }
            val interval = poll?.optLong("intervalMs", 1500L)
                ?: 1500L
            val hints = QrLoginHints(
                platformName = clean(
                    ModuleJson.str(obj.opt("platformName")),
                ),
                scanApp = clean(
                    ModuleJson.str(obj.opt("scanApp")),
                ),
                loginTriggerSelectors =
                    list(obj, "loginTriggerSelectors"),
                loginTriggerTexts =
                    list(obj, "loginTriggerTexts"),
                loginMethodSelectors =
                    list(obj, "loginMethodSelectors"),
                loginMethodTexts =
                    list(obj, "loginMethodTexts"),
                qrSelectors = list(obj, "qrSelectors"),
                refreshSelectors =
                    list(obj, "refreshSelectors"),
                expiredTexts = list(obj, "expiredTexts"),
                successTexts = list(success, "texts"),
                successCookieNames =
                    list(success, "cookieNames"),
                loginCss = cleanModuleCss(
                    ModuleJson.str(obj.opt("loginCss")),
                ),
                requiredCookieGroups = cookieGroups(),
                pollIntervalMs = interval.coerceIn(800L, 5000L),
                qrIframeSelectors =
                    list(obj, "qrIframeSelectors"),
                qrImgSelectors = list(obj, "qrImgSelectors"),
                viewportWidth = viewportWidth,
                injectScript = cleanModuleInjectScript(
                    ModuleJson.str(obj.opt("injectScript")),
                ),
                diagnostics = diagnostics,
                waitForTriggerMs = obj.optLong(
                    "waitForTriggerMs", 0L,
                ).coerceIn(0L, 60000L),
                autoOpenQr = obj.optBoolean("autoOpenQr", true) &&
                    dict?.optBoolean("autoOpenQr", true) != false,
            )
            val any = listOf(
                hints.loginTriggerSelectors,
                hints.loginTriggerTexts,
                hints.loginMethodSelectors,
                hints.loginMethodTexts, hints.qrSelectors,
                hints.refreshSelectors, hints.expiredTexts,
                hints.successTexts, hints.successCookieNames,
                hints.qrIframeSelectors, hints.qrImgSelectors,
            ).any { it.isNotEmpty() } ||
                hints.loginCss.isNotEmpty() ||
                hints.injectScript.isNotEmpty() ||
                hints.requiredCookieGroups.isNotEmpty()
            return hints.takeIf { any }
        }
    }
}

/** 376 网页播放（爱优腾改口径：绿果内官方网页无感播放，
 *  不再拉起官方 App；external 只作兜底）。宿主内置
 *  WebView 打开官方播放页，共享登录 cookie、自动播放+
 *  全屏+最高画质。 */
data class WebPlayback(
    val url: String = "",
    val platform: String = "",
    val platformName: String = "",
    val accountId: String = "",
    val cookieDomains: List<String> = emptyList(),
    val qualityLabel: String = "",
    val message: String = "",
    /** 网页播放原生化提示（源下发，清洗后透传播放屏）。 */
    val nativeHints: WebNativeHints? = null,
    /** 1.0.4 原官方播放页：主路线失败/超时回退。 */
    val fallbackUrl: String = "",
    val route: String = "",
    val borderless: Boolean = false,
    /** 429 源1.1.7 playbackInfo会员字段不丢。 */
    val vipKnown: Boolean = false,
    val isVip: Boolean = false,
    val vipLabel: String = "",
    val memberPlayback: Boolean = false,
    val originalPage: Boolean = false,
    /** 433 源1.1.9 trialInfo试看/广告标记：源零请求只给
     *  风险分级（isTrial/trialKnown恒false不假称已试看），
     *  宿主按mayShowTrial/trialRisk门控截流与如实提示。 */
    val trialRisk: String = "",
    val mayShowTrial: Boolean = false,
    val requiresVip: Boolean = false,
    val adMayPlay: Boolean = false,
    val trialNote: String = "",
    /** 434 源1.2.0 embed权益契约：顶层加载不套iframe、
     *  load前注入cookie、桌面UA/1280视口、referer原样
     *  （originalPageUrl）。宿主按契约加载不自创口径。 */
    val loadMode: String = "",
    val iframeAllowed: Boolean = true,
    val injectCookiesBeforeLoad: Boolean = false,
    val referer: String = "",
    val userAgent: String = "",
    val viewportWidth: Int = 0,
) {
    companion object {
        fun parse(media: JSONObject): WebPlayback? {
            val inner = media.optJSONObject("webPlayback")
                ?.takeIf { it.length() > 0 }
            val kind = listOf("playbackType", "type")
                .firstNotNullOfOrNull { key ->
                    ModuleJson.str(media.opt(key)).trim()
                        .takeIf { it.isNotEmpty() }
                }?.lowercase()?.replace("-", "")?.replace("_", "")
                ?: ""
            if (inner == null &&
                media.opt("webPlayback") != true &&
                kind != "web" && kind != "webplayback"
            ) return null
            val d = JSONObject()
            // 429 playbackInfo/localPlayback/
            // officialPlayback先铺底，webPlayback覆盖
            val playbackInfo = listOf(
                "playbackInfo", "localPlayback",
                "officialPlayback",
            ).firstNotNullOfOrNull { media.optJSONObject(it) }
            for (src in listOf(playbackInfo, media, inner)) {
                if (src == null) continue
                val keys = src.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    val v = src.opt(k)
                    if (v == null || v === JSONObject.NULL) continue
                    if (v is String && v.isBlank() && d.has(k)) continue
                    d.put(k, v)
                }
            }
            fun first(keys: List<String>): String =
                keys.firstNotNullOfOrNull { key ->
                    ModuleJson.str(d.opt(key)).trim()
                        .takeIf { it.isNotEmpty() }
                } ?: ""
            // 主 url 优先 url/pageUrl/webUrl（1.0.4 embed/lite
            // 主路线），fallback 绝不作主 url 抢先
            val url = first(listOf("url", "pageUrl", "webUrl"))
            if (!url.startsWith("http://") &&
                !url.startsWith("https://")
            ) return null
            val domains = ArrayList<String>()
            val arr = d.optJSONArray("cookieDomains")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    ModuleJson.str(arr.opt(i)).trim()
                        .takeIf { it.isNotEmpty() }
                        ?.let { domains.add(it) }
                }
            }
            return WebPlayback(
                url = url,
                platform = first(listOf("platform", "accountId")),
                platformName = first(
                    listOf("platformName", "platform"),
                ),
                accountId = first(listOf("accountId", "platform")),
                cookieDomains = domains,
                qualityLabel = first(
                    listOf("qualityLabel", "qualityText"),
                ),
                message = first(listOf("message", "hint")),
                nativeHints = WebNativeHints.parseFrom(media, inner),
                fallbackUrl = first(
                    listOf(
                        "fallbackUrl", "originalPageUrl",
                        "fallbackWebUrl",
                    ),
                ).takeIf {
                    (it.startsWith("http://") ||
                        it.startsWith("https://")) && it != url
                } ?: "",
                route = first(listOf("route", "mode"))
                    .lowercase().let {
                        when {
                            it in setOf(
                                "embed", "lite", "page",
                            ) -> it
                            "original" in it || "page" in it ->
                                "page"
                            else -> ""
                        }
                    },
                borderless = ModuleJson.bool(d.opt("borderless")),
                vipKnown = ModuleAccountSlot.parseVip(d)[0]
                    as Boolean,
                isVip = ModuleAccountSlot.parseVip(d)[1]
                    as Boolean,
                vipLabel = ModuleAccountSlot.parseVip(d)[2]
                    as String,
                memberPlayback = ModuleJson.bool(
                    d.opt("memberPlayback"),
                ),
                originalPage = ModuleJson.bool(
                    d.opt("originalPage"),
                ) || first(listOf("route")) == "page",
                // 433 trialInfo三处容忍：trialInfo对象优先，
                // 平铺mayShowTrial/trialRisk/requiresVip/
                // adMayPlay兜底；note限长清洗防塞长文案
                trialRisk = listOf(
                    d.optJSONObject("trialInfo")
                        ?.opt("trialRisk"),
                    d.opt("trialRisk"),
                ).firstNotNullOfOrNull { v ->
                    ModuleJson.str(v).trim().lowercase()
                        .takeIf {
                            it in setOf("low", "medium", "high")
                        }
                } ?: "",
                mayShowTrial = ModuleJson.bool(
                    d.optJSONObject("trialInfo")
                        ?.opt("mayShowTrial"),
                ) || ModuleJson.bool(d.opt("mayShowTrial")),
                requiresVip = ModuleJson.bool(
                    d.optJSONObject("trialInfo")
                        ?.opt("requiresVip"),
                ) || ModuleJson.bool(d.opt("requiresVip")),
                adMayPlay = ModuleJson.bool(
                    d.optJSONObject("trialInfo")
                        ?.opt("adMayPlay"),
                ) || ModuleJson.bool(d.opt("adMayPlay")),
                trialNote = ModuleJson.str(
                    d.optJSONObject("trialInfo")?.opt("note"),
                ).trim().take(200),
                loadMode = first(listOf("loadMode"))
                    .lowercase().takeIf {
                        it in setOf("top-level", "iframe")
                    } ?: "",
                iframeAllowed = if (d.has("iframeAllowed")) {
                    ModuleJson.bool(d.opt("iframeAllowed"))
                } else {
                    true
                },
                injectCookiesBeforeLoad = ModuleJson.bool(
                    d.opt("injectCookiesBeforeLoad"),
                ),
                referer = first(listOf("referer", "referrer"))
                    .takeIf {
                        it.startsWith("https://") ||
                            it.startsWith("http://")
                    } ?: "",
                userAgent = first(listOf("userAgent"))
                    .takeIf {
                        it.length in 10..300 &&
                            it.none { c -> c.isISOControl() }
                    } ?: "",
                viewportWidth = (
                    d.optJSONObject("viewport")
                        ?.optInt("width", 0)
                        ?: d.optInt("viewportWidth", 0)
                    ).coerceIn(0, 4096),
            )
        }
    }
}

/** resolveMedia 的结果 → 播放计划（对应 iOS MediaPlan）。
 * 全部变体都保留：清晰度切换与备用线路直接用变体重开，不必再问模块。
 */
data class MediaPlan(
    val url: String = "",
    val headers: Map<String, String> = emptyMap(),
    val quality: Int = 0,
    /** 模块只回了内嵌播放列表文本、没有 URL 时非空。 */
    val playlistText: String = "",
    val durationMs: Long = 0,
    /** 所选变体自带的 CENC 密钥（hex；红线同 MediaVariant）。 */
    val decryptionKeyHex: String = "",
    /** 所选变体线路名/tls 容忍（同 MediaVariant 口径）。 */
    val label: String = "",
    /** 504 所选变体 siteId/纯线路名（同 MediaVariant 口径）。 */
    val siteId: String = "",
    val lineName: String = "",
    val tlsInsecure: Boolean = false,
    val variants: List<MediaVariant> = emptyList(),
    /** 369 外部播放（爱优腾官方 App 路线）：非空时宿主
     *  跳转打开，不装载流变体。 */
    val external: ExternalPlayback? = null,
    /** 376 网页播放：非空时宿主内嵌官方网页，不装载流。 */
    val web: WebPlayback? = null,
) {
    val isPlayable: Boolean
        get() = web != null || external != null ||
            url.isNotEmpty() || playlistText.isNotEmpty()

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
            val url = ModuleJson.str(dict.opt("url"))
            // 列表文本字段名：taiav 1.1.6 / finishMedia 下发
            // playlist，宿主内部名 playlistText，也有模块直发
            // playlistText/m3u8——此前只认 playlist，直发
            // playlistText 的模块文本被整段丢弃。变体自己没带、
            // 但与外层主地址同址时回落外层文本（选流选到无
            // playlist 的同址 variant 不许把主文本丢掉，taiav
            // 1.1.5 卡片头广告即此）；异址降档绝不套主列表
            // （分片/密钥是主档的，套上必错档或错钥）。
            fun playlistOf(source: JSONObject?): String {
                if (source == null) return ""
                for (key in listOf("playlist", "playlistText", "m3u8")) {
                    val text = ModuleJson.str(source.opt(key))
                    if (text.isNotBlank()) return text
                }
                return ""
            }
            val sameAsOuter = url.isNotEmpty() && fallback != null &&
                url == ModuleJson.str(fallback.opt("url"))
            val playlistText = playlistOf(dict).ifEmpty {
                if (sameAsOuter) playlistOf(fallback) else ""
            }
            // 同址变体缺 quality/durationMs 时回落外层：否则
            // quality=0 的主档会被降档在选流时压过（文本也
            // 随之被弃）。异址变体不回落，画质如实。
            var quality = ModuleJson.int(dict.opt("quality"))
            if (quality <= 0 && sameAsOuter) {
                quality = ModuleJson.int(fallback?.opt("quality"))
            }
            var durationMs = ModuleJson.long(dict.opt("durationMs"))
            if (durationMs <= 0 && sameAsOuter) {
                durationMs = ModuleJson.long(fallback?.opt("durationMs"))
            }
            // 线路名只认变体自身（lineName/label/name），不回落
            // 外层：外层 name 多是剧名，套到每条线路全同名。
            // 同址变体缺名才回落外层 lineName/label。
            var label = ""
            for (key in listOf("lineName", "label", "name")) {
                label = ModuleJson.str(dict.opt(key)).trim()
                if (label.isNotEmpty()) break
            }
            if (label.isEmpty() && sameAsOuter) {
                for (key in listOf("lineName", "label")) {
                    label = ModuleJson.str(fallback?.opt(key)).trim()
                    if (label.isNotEmpty()) break
                }
            }
            // 504 siteId 只认变体自身（siteId/site_id，数字
            // 亦可），不回落外层：外层 siteId 多是整剧/整源
            // 标识，套到每条线路健康账全串。同址变体缺失才
            // 回落外层（与线路名同口径）。lineName 即上方
            // 解析出的纯线路名（未拼画质），与 label 同值。
            var siteId = ""
            for (key in listOf("siteId", "site_id")) {
                siteId = ModuleJson.str(dict.opt(key)).trim()
                if (siteId.isNotEmpty()) break
            }
            if (siteId.isEmpty() && sameAsOuter) {
                for (key in listOf("siteId", "site_id")) {
                    siteId = ModuleJson.str(fallback?.opt(key)).trim()
                    if (siteId.isNotEmpty()) break
                }
            }
            // 容器声明：变体自身 type/container/format/mimeType
            // 优先，同址变体缺失才回落外层（异址不套外层声明，
            // 外层 type 还可能是 external/web 等非容器值，
            // 归一认不出的一律空，不误判）
            fun declaredOf(source: JSONObject?): String {
                if (source == null) return ""
                for (key in listOf(
                    "type", "container", "format", "mimeType",
                )) {
                    val raw = ModuleJson.str(source.opt(key))
                        .trim().lowercase()
                    val normalized = when (raw) {
                        "hls", "m3u8", "application/x-mpegurl",
                        "application/vnd.apple.mpegurl",
                        "application/mpegurl" -> "HLS"
                        "dash", "mpd", "application/dash+xml" ->
                            "DASH"
                        "mp4", "m4v", "mov", "video/mp4" -> "MP4"
                        "ts", "mpegts", "video/mp2t" -> "TS"
                        else -> ""
                    }
                    if (normalized.isNotEmpty()) return normalized
                }
                return ""
            }
            val declaredContainer = declaredOf(dict).ifEmpty {
                if (sameAsOuter) declaredOf(fallback) else ""
            }
            val tlsInsecure = ModuleJson.bool(field("tlsInsecure")) ||
                ModuleJson.bool(field("insecureTls")) ||
                ModuleJson.bool(field("allowInsecureTls")) ||
                (dict.has("tlsVerify") &&
                    !ModuleJson.bool(dict.opt("tlsVerify"))) ||
                com.lvguo.video.data.TlsCompat.isIpLiteralHttps(url)
            return MediaVariant(
                quality = quality,
                url = url,
                playlistText = absolutizePlaylist(playlistText, url),
                headers = headers,
                durationMs = durationMs,
                label = label,
                siteId = siteId,
                lineName = label,
                tlsInsecure = tlsInsecure,
                decryptionKeyHex = keyHex,
                declaredContainer = declaredContainer,
            )
        }

        /**
         * 播放列表相对地址补绝对（宿主侧兜底，taiav 1.1.6
         * 模块侧已补、finishMedia 原文未补）：EXT-X-KEY /
         * EXT-X-MAP / EXT-X-MEDIA 等标签的 URI="…" 与分片/
         * 子列表行，按变体 URL 解析。只补真实相对地址，
         * 不改 host、不伪造备线；data:/blob:/已绝对原样保留。
         * 补完后文本可脱离原 URL 基准使用（播放器拦截供给
         * 时基准仍是原 URL，双保险）。
         */
        private fun absolutizePlaylist(text: String, baseUrl: String): String {
            if (text.isBlank() || !text.contains("#EXTM3U")) return text
            val base = try {
                java.net.URL(baseUrl)
            } catch (e: Exception) {
                return text
            }
            if (base.protocol != "http" && base.protocol != "https") return text
            fun resolve(ref: String): String {
                val trimmed = ref.trim()
                if (trimmed.isEmpty() || trimmed.startsWith("#") ||
                    trimmed.startsWith("data:", true) ||
                    trimmed.startsWith("blob:", true)
                ) {
                    return ref
                }
                return try {
                    java.net.URL(base, trimmed).toString()
                } catch (e: Exception) {
                    ref
                }
            }
            val uriAttr = Regex("""URI="([^"]+)"""")
            return text.split("\n").joinToString("\n") { rawLine ->
                val line = rawLine.removeSuffix("\r")
                val cr = if (rawLine.endsWith("\r")) "\r" else ""
                val trimmed = line.trim()
                when {
                    trimmed.isEmpty() -> rawLine
                    trimmed.startsWith("#") ->
                        uriAttr.replace(line) { match ->
                            "URI=\"${resolve(match.groupValues[1])}\""
                        } + cr
                    else -> resolve(trimmed) + cr
                }
            }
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
                    // 备用 CDN 不带主档列表文本：文本里分片/密钥
                    // 已补成主 CDN 绝对地址，带着它播备用等于
                    // 仍走主 CDN，备用失去意义；备用自拉列表
                    variants.add(
                        variant.copy(
                            url = url, playlistText = "",
                            // 备用地址自判 tls：主线域名、备线 IP 时
                            // 不许继承主线的严格校验把备线判死
                            tlsInsecure = variant.tlsInsecure ||
                                com.lvguo.video.data.TlsCompat
                                    .isIpLiteralHttps(url),
                        ),
                    )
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
            val outer = variantFrom(media, null)
            // 主列表文本回填同址无文本变体：外层文本或任一
            // 同址变体文本为准（taiav 主 variant 带文本、
            // hostVariants 同址条目可能没带）。异址降档不套。
            val textByUrl = HashMap<String, String>()
            if (outer.url.isNotEmpty() && outer.playlistText.isNotEmpty()) {
                textByUrl[outer.url] = outer.playlistText
            }
            for (variant in variants) {
                if (variant.url.isNotEmpty() &&
                    variant.playlistText.isNotEmpty() &&
                    variant.url !in textByUrl
                ) {
                    textByUrl[variant.url] = variant.playlistText
                }
            }
            for (i in variants.indices) {
                val variant = variants[i]
                if (variant.playlistText.isEmpty()) {
                    textByUrl[variant.url]?.let { text ->
                        variants[i] = variant.copy(playlistText = text)
                    }
                }
            }
            // 367 同址去重：网飞猫把极速蓝光既挂主线
            // backupUrls（复制主变体 label=超清2）又作独立
            // variant 入列，同 url 两条 label 还错位。按 url
            // 去重，保留 label 在全表只出现一次的那条
            // （真实线路名），同名/无名保留先到者。
            val labelCounts = variants.groupingBy { it.label }
                .eachCount()
            val deduped = ArrayList<MediaVariant>()
            for (variant in variants) {
                val existing = deduped.indexOfFirst {
                    it.url.isNotEmpty() && it.url == variant.url
                }
                if (existing < 0) {
                    deduped.add(variant)
                } else if (
                    (labelCounts[variant.label] ?: 0) == 1 &&
                    (labelCounts[deduped[existing].label] ?: 0) > 1
                ) {
                    deduped[existing] = variant
                }
            }
            variants.clear()
            variants.addAll(deduped)
            // 选画质最高且可播的变体（先带 URL，其次带播放列表文本）；都不可用回落外层
            val chosen = variants.filter { it.url.isNotEmpty() }.maxByOrNull { it.quality }
                ?: variants.filter { it.playlistText.isNotEmpty() }.maxByOrNull { it.quality }
            // 所选无文本但与外层同址：计划文本回落外层，
            // 不许选流把已拉好的列表丢掉逼播放器重拉
            val effective = (chosen ?: outer).let { picked ->
                if (picked.playlistText.isEmpty() &&
                    picked.url.isNotEmpty() && picked.url == outer.url &&
                    outer.playlistText.isNotEmpty()
                ) {
                    picked.copy(playlistText = outer.playlistText)
                } else {
                    picked
                }
            }
            return MediaPlan(
                url = effective.url,
                headers = effective.headers,
                quality = effective.quality,
                playlistText = effective.playlistText,
                durationMs = effective.durationMs,
                decryptionKeyHex = effective.decryptionKeyHex,
                label = effective.label,
                siteId = effective.siteId,
                lineName = effective.lineName,
                tlsInsecure = effective.tlsInsecure,
                variants = variants.ifEmpty { listOf(outer) },
                external = ExternalPlayback.parse(media),
                web = WebPlayback.parse(media),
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
        ?: SeriesSeason.normalizeBase(active.title).takeIf { v -> v.isNotEmpty() }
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
    // 342 显式季号优先（对齐 iOS 日记修复）：红果 seasons()
    // 每项带权威 number=index+1，标题常是专辑名不带季标记、
    // remark 是集数；忽略 number 只解析标题时 10 项只建 1 季。
    val explicit = listOf(
        "number", "season", "seasonNumber", "season_number",
        "seasonIndex", "season_index",
    ).firstNotNullOfOrNull { key ->
        val v = ModuleJson.int(item.opt(key))
        v.takeIf { it in 1..999 }
    } ?: item.optJSONObject("drama")?.let { drama ->
        listOf("number", "season", "seasonNumber").firstNotNullOfOrNull { key ->
            ModuleJson.int(drama.opt(key)).takeIf { it in 1..999 }
        }
    }
    val season: Int
    val label: String
    when {
        explicit != null -> {
            season = explicit
            label = "第 $season 季"
        }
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
            )
        }
    }
}
