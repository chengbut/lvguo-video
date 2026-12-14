package com.lvguo.video.data

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.lvguo.video.module.ModuleJson
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import kotlin.coroutines.coroutineContext

/**
* 刮削片库（对齐 iOS Files/ScrapeLibrary.swift，Batch 5）：
* 文件源按文件夹刮削成片库——递归读文件名（只读名、不动文件）
* → 清洗解析剧名/季/集 → TMDB 主源 + Bangumi/豆瓣/猫眼/
* Bilibili 五源匹配封面与剧集信息 → 入库供首页文件模式呈
* 海报墙。TMDB 需用户自填免费 API Key（片库设置里可加多个，
* 按顺序尝试），没填或不通时自动只走其余各源，不卡死刮削。
*/

/** 片库里的一集：元数据标题 + 绑定的文件定位符（同 iOS）。 */
data class ScrapedEpisode(
val season: Int = 1,
val number: Int = 0,
val title: String = "",
val fileName: String = "",
val fileRef: String = "",
) {
val id: String get() = fileRef

fun toJSON(): JSONObject = JSONObject()
.put("season", season).put("number", number).put("title", title)
.put("fileName", fileName).put("fileRef", fileRef)

companion object {
fun fromJSON(dict: JSONObject): ScrapedEpisode {
val season = ModuleJson.int(dict.opt("season"))
return ScrapedEpisode(
season = if (season <= 0) 1 else season,
number = ModuleJson.int(dict.opt("number")),
title = ModuleJson.str(dict.opt("title")),
fileName = ModuleJson.str(dict.opt("fileName")),
fileRef = ModuleJson.str(dict.opt("fileRef")),
)
}
}
}

/**
* 片库里的一部剧：元数据（可空，匹配不上也有条目，用文件
* 夹名兜底）+ 全部已绑定的集（同 iOS ScrapedShow，JSON 同构）。
*/
data class ScrapedShow(
val id: String = UUID.randomUUID().toString(),
val sourceId: String = "",
val folderRef: String = "",
val folderName: String = "",
/** 解析出的检索名（改绑时的默认搜索词）。 */
val queryTitle: String = "",
val title: String = "",
val originalTitle: String = "",
val overview: String = "",
val coverURL: String = "",
val year: String = "",
/** tmdb / bangumi / douban / maoyan / bilibili / ""（未匹配）。 */
val metaSource: String = "",
val externalId: String = "",
/** tv / movie。 */
val mediaKind: String = "tv",
val episodes: List<ScrapedEpisode> = emptyList(),
val updatedAt: Long = System.currentTimeMillis(),
) {
val seasons: List<Int> get() = episodes.map { it.season}.distinct().sorted()

fun episodesInSeason(season: Int): List<ScrapedEpisode> =
episodes.filter { it.season == season}
.sortedWith(compareBy({ it.number}, { it.fileName}))

fun toJSON(): JSONObject {
val array = JSONArray()
episodes.forEach { array.put(it.toJSON())}
return JSONObject()
.put("id", id).put("sourceId", sourceId)
.put("folderRef", folderRef).put("folderName", folderName)
.put("queryTitle", queryTitle).put("title", title)
.put("originalTitle", originalTitle).put("overview", overview)
.put("coverURL", coverURL).put("year", year)
.put("metaSource", metaSource).put("externalId", externalId)
.put("mediaKind", mediaKind).put("episodes", array)
.put("updatedAt", FileProgress.isoString(updatedAt))
}

companion object {
fun fromJSON(dict: JSONObject): ScrapedShow? {
val id = ModuleJson.str(dict.opt("id"))
val sourceId = ModuleJson.str(dict.opt("sourceId"))
if (id.isEmpty() || sourceId.isEmpty()) return null
val episodes = ArrayList<ScrapedEpisode>()
val rows = dict.optJSONArray("episodes")
if (rows!= null) {
for (i in 0 until rows.length()) {
rows.optJSONObject(i)?.let {
episodes.add(ScrapedEpisode.fromJSON(it))
}
}
}
return ScrapedShow(
id = id,
sourceId = sourceId,
folderRef = ModuleJson.str(dict.opt("folderRef")),
folderName = ModuleJson.str(dict.opt("folderName")),
queryTitle = ModuleJson.str(dict.opt("queryTitle")),
title = ModuleJson.str(dict.opt("title")),
originalTitle = ModuleJson.str(dict.opt("originalTitle")),
overview = ModuleJson.str(dict.opt("overview")),
coverURL = ModuleJson.str(dict.opt("coverURL")),
year = ModuleJson.str(dict.opt("year")),
metaSource = ModuleJson.str(dict.opt("metaSource")),
externalId = ModuleJson.str(dict.opt("externalId")),
mediaKind = ModuleJson.str(dict.opt("mediaKind"))
.ifEmpty { "tv"},
episodes = episodes,
updatedAt = FileProgress.parseIso(
ModuleJson.str(dict.opt("updatedAt"))
),
)
}
}
}

/** 文件名清洗与解析（逐项对齐 iOS ScrapeNameParser）。 */
object ScrapeNameParser {
data class Parsed(
val title: String = "",
val season: Int = 1,
val episode: Int = 0,
)

private val noiseTokens = setOf(
"2160p", "1080p", "720p", "480p", "4k", "8k", "uhd", "fhd", "hd",
"x264", "x265", "h264", "h265", "hevc", "avc", "av1",
"aac", "ac3", "dts", "flac", "mp3", "opus",
"bluray", "blu-ray", "bdrip", "web-dl", "webdl", "webrip",
"hdtv", "dvdrip", "remux", "10bit", "8bit", "hdr", "sdr",
"chs", "cht", "简繁", "简体", "繁体", "中字", "双语", "国配",
"完结", "全集", "合集", "更新", "发布", "压制", "字幕组",
)

private fun stem(name: String): String =
name.substringBeforeLast('.', name)

fun parse(fileName: String, folderName: String): Parsed {
var season = 1
var episode = 0
var work = stem(fileName)

Regex("(?i)S(\\d{1,2})\\s*E(\\d{1,3})").find(work)?.let { match ->
season = match.groupValues[1].toIntOrNull()?: 1
episode = match.groupValues[2].toIntOrNull()?: 0
work = work.removeRange(match.range)
}
if (season == 1) {
Regex("第\\s*(\\d{1,2})\\s*季").find(work)?.let { match ->
season = match.groupValues[1].toIntOrNull()?: 1
work = work.removeRange(match.range)
}
}
if (season == 1) {
Regex("(?i)Season\\s*(\\d{1,2})").find(work)?.let { match ->
season = match.groupValues[1].toIntOrNull()?: 1
work = work.removeRange(match.range)
}
}
if (episode == 0) {
Regex("第\\s*(\\d{1,3})\\s*[集话話]").find(work)?.let { match ->
episode = match.groupValues[1].toIntOrNull()?: 0
work = work.removeRange(match.range)
}
}
if (episode == 0) {
Regex("(?i)\\bEP\\s*(\\d{1,3})\\b").find(work)?.let { match ->
episode = match.groupValues[1].toIntOrNull()?: 0
work = work.removeRange(match.range)
}
}
if (episode == 0) {
Regex("\\[\\s*(\\d{1,3})(?:v\\d)?\\s*\\]").find(work)?.let { match ->
episode = match.groupValues[1].toIntOrNull()?: 0
work = work.removeRange(match.range)
}
}
if (episode == 0) {
Regex("\\s-\\s(\\d{1,3})(?=\\s|$)").find(work)?.let { match ->
episode = match.groupValues[1].toIntOrNull()?: 0
work = work.removeRange(match.range)
}
}
var title = cleanTitle(work)
if (episode == 0) {
// 结尾独立数字兜底（如「剧名 12」「剧名_12」）
Regex("[\\s._](\\d{1,3})$").find(title)?.let { match ->
episode = match.groupValues[1].toIntOrNull()?: 0
title = title.removeRange(match.range).trim()
}
}
if (title.isEmpty()) title = cleanTitle(folderName)
return Parsed(title = title, season = season, episode = episode)
}

/**
* 文件夹名是否为纯数字/季集标记形态（如「45」「第2季」
* 「Season 2」「S02」）：这类名字不是剧名、只携带季/集号
* 信息。season/episode 为 0 表示该项无信息；四位年份数
* 只认形态、不当集号（同 iOS numericFolderInfo）。
*/
fun numericFolderInfo(rawName: String): Triple<Boolean, Int, Int> {
val raw = rawName.trim()
Regex("^(\\d{1,4})$").find(raw)?.let { match ->
val number = match.groupValues[1].toIntOrNull()?: 0
return if (number in 1900..2099) {
Triple(true, 0, 0)
} else {
Triple(true, 0, number)
}
}
val cleaned = cleanTitle(rawName)
Regex("^第\\s*(\\d{1,2})\\s*季$").find(cleaned)?.let {
return Triple(true, it.groupValues[1].toIntOrNull()?: 0, 0)
}
Regex("^第\\s*(\\d{1,3})\\s*[集话話]$").find(cleaned)?.let {
return Triple(true, 0, it.groupValues[1].toIntOrNull()?: 0)
}
Regex("(?i)^Season\\s*(\\d{1,2})$").find(cleaned)?.let {
return Triple(true, it.groupValues[1].toIntOrNull()?: 0, 0)
}
Regex("(?i)^S(\\d{1,2})$").find(cleaned)?.let {
return Triple(true, it.groupValues[1].toIntOrNull()?: 0, 0)
}
return Triple(false, 0, 0)
}

/**
* 带文件夹链的解析：folderChain 是从刮削根到文件所在
* 文件夹的名字序列（末位是所在文件夹）。纯数字/季集标记
* 文件夹不当剧名：数字转季/集号，剧名向上继承最近的非
* 数字祖先文件夹（同 iOS）。
*/
fun parse(fileName: String, folderChain: List<String>): Parsed {
var parsed = parse(fileName, folderChain.lastOrNull()?: "")
if (parsed.title.isNotEmpty()) {
val (isNumeric, _, infoEpisode) = numericFolderInfo(parsed.title)
if (isNumeric) {
parsed = parsed.copy(
title = "",
episode = if (parsed.episode == 0) {
infoEpisode
} else {
parsed.episode
},
)
}
}
val fileStem = stem(fileName)
val fileHasSeason =
Regex("(?i)S\\d{1,2}\\s*E\\d{1,3}").containsMatchIn(fileStem) ||
Regex("第\\s*\\d{1,2}\\s*季").containsMatchIn(fileStem) ||
Regex("(?i)Season\\s*\\d{1,2}").containsMatchIn(fileStem)
var inheritedTitle = ""
var folderSeason = 0
var folderEpisode = 0
for (name in folderChain.asReversed()) {
val (isNumeric, infoSeason, infoEpisode) = numericFolderInfo(name)
if (isNumeric) {
if (folderSeason == 0) folderSeason = infoSeason
if (folderEpisode == 0) folderEpisode = infoEpisode
continue
}
val cleaned = cleanTitle(name)
if (cleaned.isEmpty()) continue
inheritedTitle = cleaned
break
}
var season = parsed.season
var episode = parsed.episode
var title = parsed.title
if (!fileHasSeason && season == 1 && folderSeason > 0) {
season = folderSeason
}
if (episode == 0 && folderEpisode > 0) episode = folderEpisode
if (title.isEmpty()) title = inheritedTitle
return Parsed(title = title, season = season, episode = episode)
}

/** 标题清洗：去括号段、噪声词、分隔符与年份尾巴（同 iOS）。 */
fun cleanTitle(raw: String): String {
var text = raw
for (pattern in listOf(
Regex("\\[[^\\]]*\\]"),
Regex("\\([^)]*\\)"),
Regex("]*】"),
Regex("（[^）]*）"),
)) {
text = pattern.replace(text, " ")
}
text = text.replace(".", " ").replace("_", " ")
var words = text.split(Regex("\\s+")).filter { it.isNotEmpty()}
words = words.filter { it.lowercase()!in noiseTokens}
val last = words.lastOrNull()
if (last!= null && last.length == 4) {
val year = last.toIntOrNull()
if (year!= null && year in 1900..2099) {
words = words.dropLast(1)
}
}
return words.joinToString(" ").trim()
}

/** 归一化比较键：小写 + 去空格/标点（同 iOS normalize）。 */
fun normalize(text: String): String =
text.lowercase().filter { it.isLetterOrDigit()}
}

/** 一条元数据候选（搜索结果/改绑列表共用，同 iOS MetaCandidate）。 */
data class MetaCandidate(
    val source: String = "", // tmdb/bangumi/douban/maoyan/bilibili
    val externalId: String = "",
    val kind: String = "tv", // tv / movie
    val title: String = "",
    val originalTitle: String = "",
    val overview: String = "",
    val coverURL: String = "",
    val year: String = "",
) {
    val id: String get() = "$source:$kind:$externalId"
}

/** 元数据源标识 → 展示名（同 iOS metaSourceLabel）。 */
fun metaSourceLabel(source: String): String = when (source) {
    "tmdb" -> "TMDB"
    "bangumi" -> "Bangumi"
    "douban" -> "豆瓣"
    "maoyan" -> "猫眼"
    "bilibili" -> "Bilibili"
    else -> ""
}

/**
 * 刮削用的极简 HTTP：JSON 进出，20 秒超时（同 iOS ScrapeHTTP）。
 * 阻塞调用，调用方放 IO。非 2xx 也返回正文（TMDB 报错体要
 * 靠 success 字段判错换 Key）；网络层失败抛 IOException。
 */
object ScrapeHTTP {
    fun getJSON(url: String): JSONObject =
        runCatching { JSONObject(request(url)) }.getOrDefault(JSONObject())

    /** 顶层是数组的 JSON（豆瓣搜索）：可选 Referer。 */
    fun getJSONArray(url: String, referer: String? = null): JSONArray {
        val headers = if (referer != null) {
            mapOf("Referer" to referer)
        } else {
            emptyMap()
        }
        return runCatching { JSONArray(request(url, headers = headers)) }
            .getOrDefault(JSONArray())
    }

    fun postJSON(url: String, body: JSONObject): JSONObject =
        runCatching {
            JSONObject(
                request(
                    url,
                    method = "POST",
                    headers = mapOf("Content-Type" to "application/json"),
                    body = body.toString().toByteArray(Charsets.UTF_8),
                )
            )
        }.getOrDefault(JSONObject())

    private fun request(
        url: String,
        method: String = "GET",
        headers: Map<String, String> = emptyMap(),
        body: ByteArray? = null,
    ): String {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.requestMethod = method
        conn.connectTimeout = 20_000
        conn.readTimeout = 20_000
        conn.instanceFollowRedirects = true
        conn.setRequestProperty("User-Agent", BROWSER_USER_AGENT)
        headers.forEach { (key, value) -> conn.setRequestProperty(key, value) }
        try {
            if (body != null) {
                conn.doOutput = true
                conn.outputStream.use { it.write(body) }
            }
            val code = conn.responseCode
            val stream = if (code in 200..299) {
                conn.inputStream
            } else {
                conn.errorStream
            }
            return stream?.use { it.readBytes().toString(Charsets.UTF_8) }
                ?: ""
        } finally {
            conn.disconnect()
        }
    }
}

/**
 * 多源元数据服务（同 iOS MetadataService）：TMDB 主 + 豆瓣/
 * 猫眼补真人剧电影 + Bangumi/Bilibili 补动漫。每源独立失败
 * 互不拖累；TMDB 无 Key 或请求失败时上层自动只用其余各源。
 */
object MetadataService {

    /**
     * 多源搜索：五源并发，合并顺序 TMDB → Bangumi → 豆瓣 →
     * 猫眼 → Bilibili（同 iOS）。返回候选 + TMDB 是否全 Key 失败。
     */
    suspend fun searchAll(
        title: String,
        tmdbKeys: List<String>,
    ): Pair<List<MetaCandidate>, Boolean> = coroutineScope {
        suspend fun tmdbPart(): Pair<List<MetaCandidate>, Boolean> {
            val keys = tmdbKeys.filter { it.isNotEmpty() }
            for (key in keys) {
                try {
                    return withContext(Dispatchers.IO) {
                        tmdbSearch(title, key)
                    } to false
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    continue
                }
            }
            return emptyList<MetaCandidate>() to keys.isNotEmpty()
        }
        val tmdb = async { tmdbPart() }
        val bangumi = async {
            runCatching {
                withContext(Dispatchers.IO) { bangumiSearch(title) }
            }.getOrDefault(emptyList())
        }
        val douban = async {
            runCatching {
                withContext(Dispatchers.IO) { doubanSearch(title) }
            }.getOrDefault(emptyList())
        }
        val maoyan = async {
            runCatching {
                withContext(Dispatchers.IO) { maoyanSearch(title) }
            }.getOrDefault(emptyList())
        }
        val bilibili = async {
            runCatching {
                withContext(Dispatchers.IO) { bilibiliSearch(title) }
            }.getOrDefault(emptyList())
        }
        val (tmdbList, tmdbFailed) = tmdb.await()
        val candidates = (tmdbList + bangumi.await() + douban.await() +
            maoyan.await() + bilibili.await())
            .filter { it.externalId.isNotEmpty() && it.externalId != "0" }
            .distinctBy { it.id }
        candidates to tmdbFailed
    }

    /**
     * 自动匹配挑条：标题归一化相等优先，其次按源偏好
     * TMDB → 豆瓣 → 猫眼 → Bangumi → Bilibili（同 iOS pick）。
     */
    fun pick(
        candidates: List<MetaCandidate>,
        queryTitle: String,
    ): MetaCandidate? {
        val key = ScrapeNameParser.normalize(queryTitle)
        if (key.isNotEmpty()) {
            candidates.firstOrNull {
                ScrapeNameParser.normalize(it.title) == key ||
                    ScrapeNameParser.normalize(it.originalTitle) == key
            }?.let { return it }
        }
        candidates.firstOrNull { it.source == "tmdb" }?.let { return it }
        for (source in listOf("douban", "maoyan", "bangumi", "bilibili")) {
            candidates.firstOrNull { it.source == source }?.let { return it }
        }
        return candidates.firstOrNull()
    }

    /** 拉某候选的集标题表：[季: [集: 标题]]（同 iOS episodeTitles）。 */
    suspend fun episodeTitles(
        candidate: MetaCandidate,
        seasons: List<Int>,
        tmdbKeys: List<String>,
    ): Map<Int, Map<Int, String>> = withContext(Dispatchers.IO) {
        if (candidate.source == "tmdb") {
            if (candidate.kind != "tv") {
                return@withContext emptyMap()
            }
            val result = LinkedHashMap<Int, Map<Int, String>>()
            for (season in seasons) {
                coroutineContext.ensureActive()
                var json: JSONObject? = null
                for (key in tmdbKeys) {
                    if (key.isEmpty()) continue
                    val url = "https://api.themoviedb.org/3/tv/" +
                        "${candidate.externalId}/season/$season" +
                        "?api_key=$key&language=zh-CN"
                    val fetched = runCatching { ScrapeHTTP.getJSON(url) }
                        .getOrNull() ?: continue
                    if (fetched.opt("success") != false) {
                        json = fetched
                        break
                    }
                }
                val seasonJson = json ?: continue
                val titles = LinkedHashMap<Int, String>()
                val rows = seasonJson.optJSONArray("episodes")
                if (rows != null) {
                    for (i in 0 until rows.length()) {
                        val dict = rows.optJSONObject(i) ?: continue
                        val number = ModuleJson.int(
                            dict.opt("episode_number")
                        )
                        val name = ModuleJson.str(dict.opt("name"))
                        if (number > 0 && name.isNotEmpty()) {
                            titles[number] = name
                        }
                    }
                }
                if (titles.isNotEmpty()) result[season] = titles
            }
            return@withContext result
        }
        if (candidate.source == "bangumi") {
            // Bangumi 条目按单部计，集标题只对第 1 季
            val titles = LinkedHashMap<Int, String>()
            var offset = 0
            while (offset < 1000) {
                coroutineContext.ensureActive()
                val url = "https://api.bgm.tv/v0/episodes?subject_id=" +
                    "${candidate.externalId}&type=0&limit=100&offset=$offset"
                val json = runCatching { ScrapeHTTP.getJSON(url) }
                    .getOrNull() ?: break
                val rows = json.optJSONArray("data") ?: break
                if (rows.length() == 0) break
                for (i in 0 until rows.length()) {
                    val row = rows.optJSONObject(i) ?: continue
                    val number = ModuleJson.int(row.opt("ep"))
                    val cn = ModuleJson.str(row.opt("name_cn"))
                    val name = ModuleJson.str(row.opt("name"))
                    val title = cn.ifEmpty { name }
                    if (number > 0 && title.isNotEmpty()) {
                        titles[number] = title
                    }
                }
                if (rows.length() < 100) break
                offset += 100
            }
            return@withContext if (titles.isEmpty()) {
                emptyMap()
            } else {
                mapOf(1 to titles)
            }
        }
        // 豆瓣/猫眼/Bilibili 无免 Key 的集标题接口，不取
        emptyMap()
    }

    // MARK: TMDB

    private fun tmdbSearch(title: String, key: String): List<MetaCandidate> {
        val query = encodeQueryComponent(title)
        val url = "https://api.themoviedb.org/3/search/multi" +
            "?api_key=$key&language=zh-CN&query=$query"
        val json = ScrapeHTTP.getJSON(url)
        // TMDB 报错体：无效 Key 返回 success=false，显式判错
        // 抛出去，调用点才能换下一个 Key（同 iOS）
        if (json.opt("success") == false) {
            throw IOException("TMDB 请求失败")
        }
        val candidates = ArrayList<MetaCandidate>()
        val rows = json.optJSONArray("results") ?: return candidates
        for (i in 0 until rows.length()) {
            val dict = rows.optJSONObject(i) ?: continue
            val mediaType = ModuleJson.str(dict.opt("media_type"))
            if (mediaType != "tv" && mediaType != "movie") continue
            val poster = ModuleJson.str(dict.opt("poster_path"))
            val dateText = ModuleJson.str(
                dict.opt(
                    if (mediaType == "tv") "first_air_date" else "release_date"
                )
            )
            val candidate = MetaCandidate(
                source = "tmdb",
                externalId = ModuleJson.int(dict.opt("id")).toString(),
                kind = mediaType,
                title = ModuleJson.str(
                    dict.opt(if (mediaType == "tv") "name" else "title")
                ),
                originalTitle = ModuleJson.str(
                    dict.opt(
                        if (mediaType == "tv") {
                            "original_name"
                        } else {
                            "original_title"
                        }
                    )
                ),
                overview = ModuleJson.str(dict.opt("overview")),
                coverURL = if (poster.isEmpty()) {
                    ""
                } else {
                    "https://image.tmdb.org/t/p/w500$poster"
                },
                year = dateText.take(4),
            )
            if (candidate.title.isNotEmpty()) candidates.add(candidate)
            if (candidates.size >= 8) break
        }
        return candidates
    }

    // MARK: Bangumi

    private fun bangumiSearch(title: String): List<MetaCandidate> {
        val body = JSONObject()
            .put("keyword", title)
            .put("sort", "match")
            .put(
                "filter",
                JSONObject().put("type", JSONArray(listOf(2, 6))),
            )
        val json = ScrapeHTTP.postJSON(
            "https://api.bgm.tv/v0/search/subjects", body,
        )
        val candidates = ArrayList<MetaCandidate>()
        val rows = json.optJSONArray("data") ?: return candidates
        for (i in 0 until rows.length()) {
            val dict = rows.optJSONObject(i) ?: continue
            val cn = ModuleJson.str(dict.opt("name_cn"))
            val candidate = MetaCandidate(
                source = "bangumi",
                externalId = ModuleJson.int(dict.opt("id")).toString(),
                kind = "tv",
                title = cn.ifEmpty { ModuleJson.str(dict.opt("name")) },
                originalTitle = ModuleJson.str(dict.opt("name")),
                overview = ModuleJson.str(dict.opt("summary")),
                coverURL = dict.optJSONObject("images")
                    ?.let { ModuleJson.str(it.opt("large")) } ?: "",
                year = ModuleJson.str(dict.opt("date")).take(4),
            )
            if (candidate.title.isNotEmpty()) candidates.add(candidate)
            if (candidates.size >= 8) break
        }
        return candidates
    }

    // MARK: 豆瓣

    private fun doubanSearch(title: String): List<MetaCandidate> {
        val query = encodeQueryComponent(title)
        val url = "https://movie.douban.com/j/search_subjects?type=all" +
            "&sort=recommend&page_limit=20&query=$query"
        val rows = ScrapeHTTP.getJSONArray(
            url, referer = "https://movie.douban.com/",
        )
        val candidates = ArrayList<MetaCandidate>()
        for (i in 0 until rows.length()) {
            val dict = rows.optJSONObject(i) ?: continue
            val titleText = ModuleJson.str(dict.opt("title"))
            val subTitle = ModuleJson.str(dict.opt("sub_title"))
            val candidate = MetaCandidate(
                source = "douban",
                externalId = ModuleJson.str(dict.opt("id")),
                kind = "tv",
                title = titleText,
                originalTitle = if (subTitle == titleText) "" else subTitle,
                coverURL = ModuleJson.str(dict.opt("cover")),
                year = ModuleJson.str(dict.opt("year")),
            )
            if (candidate.title.isNotEmpty()) candidates.add(candidate)
            if (candidates.size >= 8) break
        }
        return candidates
    }

    // MARK: 猫眼

    private fun maoyanSearch(title: String): List<MetaCandidate> {
        val query = encodeQueryComponent(title)
        val url = "https://i.maoyan.com/ajax/search?kw=$query&cityId=1"
        val json = ScrapeHTTP.getJSON(url)
        val candidates = ArrayList<MetaCandidate>()
        for ((section, kind) in listOf("movies" to "movie", "tv" to "tv")) {
            val list = json.optJSONObject(section)
                ?.optJSONArray("list") ?: continue
            for (i in 0 until list.length()) {
                val dict = list.optJSONObject(i) ?: continue
                val candidate = MetaCandidate(
                    source = "maoyan",
                    externalId = ModuleJson.int(dict.opt("id")).toString(),
                    kind = kind,
                    title = ModuleJson.str(dict.opt("nm")),
                    originalTitle = ModuleJson.str(dict.opt("enm")),
                    coverURL = ModuleJson.str(dict.opt("img"))
                        .replace("/w.h/", "/128.180/"),
                    year = ModuleJson.str(dict.opt("rt")).take(4),
                )
                if (candidate.title.isNotEmpty()) candidates.add(candidate)
                if (candidates.size >= 8) break
            }
            if (candidates.size >= 8) break
        }
        return candidates
    }

    // MARK: Bilibili

    private fun bilibiliSearch(title: String): List<MetaCandidate> {
        val query = encodeQueryComponent(title)
        val url = "https://api.bilibili.com/x/web-interface/search/type" +
            "?search_type=media_bangumi&keyword=$query&page=1"
        val json = ScrapeHTTP.getJSON(url)
        val rows = json.optJSONObject("data")
            ?.optJSONArray("result") ?: return emptyList()
        val yearFormat = SimpleDateFormat("yyyy", Locale.US)
        val candidates = ArrayList<MetaCandidate>()
        for (i in 0 until rows.length()) {
            val dict = rows.optJSONObject(i) ?: continue
            var cover = ModuleJson.str(dict.opt("cover"))
            if (cover.startsWith("//")) cover = "https:$cover"
            val pubdate = ModuleJson.long(dict.opt("pubdate"))
            val candidate = MetaCandidate(
                source = "bilibili",
                externalId = ModuleJson.int(
                    dict.opt("season_id")
                ).toString(),
                kind = "tv",
                title = stripTags(ModuleJson.str(dict.opt("title"))),
                overview = ModuleJson.str(dict.opt("desc")),
                coverURL = cover,
                year = if (pubdate > 0) {
                    yearFormat.format(Date(pubdate * 1000))
                } else {
                    ""
                },
            )
            if (candidate.title.isNotEmpty()) candidates.add(candidate)
            if (candidates.size >= 8) break
        }
        return candidates
    }

    /** 剥 HTML 标签（Bilibili 搜索标题的高亮 em 等，同 iOS）。 */
    private fun stripTags(text: String): String {
        val result = StringBuilder()
        var inTag = false
        for (character in text) {
            when (character) {
                '<' -> inTag = true
                '>' -> inTag = false
                else -> if (!inTag) result.append(character)
            }
        }
        return result.toString()
    }
}

/** 一次刮削的结果汇总（同 iOS ScrapeOutcome）。 */
data class ScrapeOutcome(
    val showCount: Int = 0,
    val fileCount: Int = 0,
    val matchedCount: Int = 0,
    val notes: List<String> = emptyList(),
)

/**
 * 片库存储 + 后台刮削队列 + 持续刮削（对齐 iOS LibraryStore）：
 * shows 落 SharedPreferences 的 library 键（JSON 数组，形状与
 * iOS library.json 一致）、持续名单落 scrape-watched 键
 * （[{sourceId,folderRef,folderName}]，同 scrape-watched.json）。
 * 同一源同一文件夹同一检索名重刮即整部替换。
 */
class LibraryStore(context: Context) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(
        "lvguo_library", Context.MODE_PRIVATE,
    )
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    var shows by mutableStateOf<List<ScrapedShow>>(emptyList())
        private set

    var watchedFolders by mutableStateOf<List<Map<String, String>>>(emptyList())
        private set

    data class ScrapeJob(
        val id: String = UUID.randomUUID().toString(),
        val source: FileSource,
        val folderRef: String?,
        val folderName: String,
        val tmdbKeys: List<String>,
        /** 手动重刮为真时已匹配条目也重新匹配（同 iOS force）。 */
        val force: Boolean = false,
        val phase: String = "排队中",
    )

    /** 正在刮的任务（片库头部进度行读它）。 */
    var activeScrapeJob by mutableStateOf<ScrapeJob?>(null)
        private set

    /** 还在排队的任务数。 */
    var queuedScrapeCount by mutableStateOf(0)
        private set

    /** 最近一次刮削的结果一句话（片库头部展示）。 */
    var lastScrapeNote by mutableStateOf<String?>(null)

    private val scrapeQueue = ArrayDeque<ScrapeJob>()
    private var scrapeWorker: Job? = null
    private var scrapeGeneration = 0
    private var continuousChecked = false
    private val normalizedQueryCache =
        HashMap<String, Pair<String, String>>()

    init {
        shows = loadShows()
        watchedFolders = loadWatched()
    }

    fun showsForSource(sourceId: String): List<ScrapedShow> =
        shows.filter { it.sourceId == sourceId }

    private fun normalizedQueryTitle(show: ScrapedShow): String {
        val cached = normalizedQueryCache[show.id]
        if (cached != null && cached.first == show.queryTitle) {
            return cached.second
        }
        val normalized = ScrapeNameParser.normalize(show.queryTitle)
        normalizedQueryCache[show.id] = show.queryTitle to normalized
        return normalized
    }

    /**
     * 刮削结果入库：同一部剧旧条目整部替换（同源+同文件夹+
     * 同归一化检索名），persist 为假时只更新内存、批量收口
     * flushSave 一次落盘（同 iOS upsert）。
     */
    @Synchronized
    fun upsert(show: ScrapedShow, persist: Boolean = true) {
        val identity = ScrapeNameParser.normalize(show.queryTitle)
        val next = shows.filter { existing ->
            if (existing.id == show.id) {
                false
            } else {
                val sameWork = existing.sourceId == show.sourceId &&
                    existing.folderRef == show.folderRef &&
                    identity.isNotEmpty() &&
                    normalizedQueryTitle(existing) == identity
                !sameWork
            }
        } + show
        shows = next.sortedBy { it.title }
        if (persist) save()
    }

    @Synchronized
    fun removeShow(id: String, persist: Boolean = true) {
        shows = shows.filter { it.id != id }
        normalizedQueryCache.remove(id)
        if (persist) save()
    }

    /** 批量入库收口（同 iOS flushSave）。 */
    fun flushSave() = save()

    private fun save() {
        val array = JSONArray()
        shows.forEach { array.put(it.toJSON()) }
        prefs.edit().putString(KEY_LIBRARY, array.toString()).apply()
    }

    private fun loadShows(): List<ScrapedShow> {
        val text = prefs.getString(KEY_LIBRARY, null) ?: return emptyList()
        val array = runCatching { JSONArray(text) }.getOrNull()
            ?: return emptyList()
        val out = ArrayList<ScrapedShow>()
        for (i in 0 until array.length()) {
            array.optJSONObject(i)?.let { dict ->
                ScrapedShow.fromJSON(dict)?.let { out.add(it) }
            }
        }
        return out.sortedBy { it.title }
    }

    private fun loadWatched(): List<Map<String, String>> {
        val text = prefs.getString(KEY_WATCHED, null) ?: return emptyList()
        val array = runCatching { JSONArray(text) }.getOrNull()
            ?: return emptyList()
        val out = ArrayList<Map<String, String>>()
        for (i in 0 until array.length()) {
            val dict = array.optJSONObject(i) ?: continue
            out.add(
                mapOf(
                    "sourceId" to ModuleJson.str(dict.opt("sourceId")),
                    "folderRef" to ModuleJson.str(dict.opt("folderRef")),
                    "folderName" to ModuleJson.str(dict.opt("folderName")),
                )
            )
        }
        return out
    }

    private fun saveWatched() {
        val array = JSONArray()
        watchedFolders.forEach { entry ->
            val dict = JSONObject()
            entry.forEach { (key, value) -> dict.put(key, value) }
            array.put(dict)
        }
        prefs.edit().putString(KEY_WATCHED, array.toString()).apply()
    }

    // MARK: - 后台刮削队列与持续刮削

    private fun scrapeKey(sourceId: String, folderRef: String?): String =
        sourceId + "|" + (folderRef ?: "")

    /**
     * 点即开刮：入队后台串行执行、点按立刻返回；同一夹已在
     * 刮或已排队则不重复入队。刮过的文件夹记入持续名单
     * （同 iOS enqueueScrape）。
     */
    @Synchronized
    fun enqueueScrape(
        source: FileSource,
        folderRef: String?,
        folderName: String,
        tmdbKeys: List<String>,
        force: Boolean = false,
    ): Boolean {
        val key = scrapeKey(source.id, folderRef)
        val active = activeScrapeJob
        if (active != null &&
            scrapeKey(active.source.id, active.folderRef) == key
        ) {
            DiaryStore.add("刮削跳过：「$folderName」已在刮或已排队")
            return false
        }
        if (scrapeQueue.any { scrapeKey(it.source.id, it.folderRef) == key }) {
            DiaryStore.add("刮削跳过：「$folderName」已在刮或已排队")
            return false
        }
        DiaryStore.add("刮削入队：「$folderName」(源「${source.name}」)")
        rememberWatched(source.id, folderRef ?: "", folderName)
        scrapeQueue.addLast(
            ScrapeJob(
                source = source,
                folderRef = folderRef,
                folderName = folderName,
                tmdbKeys = tmdbKeys,
                force = force,
            )
        )
        queuedScrapeCount = scrapeQueue.size
        startScrapeWorkerIfNeeded()
        return true
    }

    /**
     * 取消全部刮削：清排队、取消正在刮的，已入库保留；
     * 持续名单不动（同 iOS cancelAllScrapes）。
     */
    @Synchronized
    fun cancelAllScrapes() {
        if (scrapeWorker == null && scrapeQueue.isEmpty()) return
        scrapeGeneration += 1
        scrapeQueue.clear()
        queuedScrapeCount = 0
        activeScrapeJob = null
        scrapeWorker?.cancel()
        scrapeWorker = null
        lastScrapeNote = "刮削已取消"
        DiaryStore.add("刮削取消：用户取消全部刮削任务")
    }

    private fun startScrapeWorkerIfNeeded() {
        if (scrapeWorker != null) return
        val generation = scrapeGeneration
        scrapeWorker = scope.launch {
            while (true) {
                val job = synchronized(this@LibraryStore) {
                    if (generation != scrapeGeneration ||
                        scrapeQueue.isEmpty()
                    ) {
                        null
                    } else {
                        val next = scrapeQueue.removeFirst()
                        queuedScrapeCount = scrapeQueue.size
                        activeScrapeJob = next
                        next
                    }
                } ?: break
                val outcome = ScrapeEngine.run(
                    context = appContext,
                    source = job.source,
                    folderRef = job.folderRef,
                    folderName = job.folderName,
                    tmdbKeys = job.tmdbKeys,
                    force = job.force,
                    library = this@LibraryStore,
                ) { phase ->
                    synchronized(this@LibraryStore) {
                        if (activeScrapeJob?.id == job.id) {
                            activeScrapeJob =
                                activeScrapeJob?.copy(phase = phase)
                        }
                    }
                }
                val cancelled = synchronized(this@LibraryStore) {
                    if (generation != scrapeGeneration) {
                        if (activeScrapeJob?.id == job.id) {
                            activeScrapeJob = null
                        }
                        true
                    } else {
                        false
                    }
                }
                if (cancelled) break
                synchronized(this@LibraryStore) {
                    DiaryStore.add(
                        "刮削完成：「${job.folderName}」" +
                            "${outcome.showCount} 部剧 / " +
                            "${outcome.fileCount} 个文件，匹配 " +
                            "${outcome.matchedCount} 部" +
                            if (outcome.notes.isEmpty()) {
                                ""
                            } else {
                                "；注：" + outcome.notes.joinToString("；")
                            }
                    )
                    lastScrapeNote = if (
                        outcome.fileCount == 0 && outcome.notes.isNotEmpty()
                    ) {
                        "「${job.folderName}」${outcome.notes.first()}"
                    } else {
                        "「${job.folderName}」刮削完成：" +
                            "${outcome.showCount} 部剧 / " +
                            "${outcome.fileCount} 个文件，匹配 " +
                            "${outcome.matchedCount} 部"
                    }
                    activeScrapeJob = null
                }
            }
            synchronized(this@LibraryStore) {
                if (generation == scrapeGeneration) scrapeWorker = null
            }
        }
    }

    private fun rememberWatched(
        sourceId: String,
        folderRef: String,
        folderName: String,
    ) {
        val exists = watchedFolders.any {
            it["sourceId"] == sourceId && it["folderRef"] == folderRef
        }
        if (!exists) {
            watchedFolders = watchedFolders + mapOf(
                "sourceId" to sourceId,
                "folderRef" to folderRef,
                "folderName" to folderName,
            )
            saveWatched()
        }
    }

    /** 当前源的可刮削文件夹（片库设置列表读它，同 iOS）。 */
    fun watchedFoldersForSource(sourceId: String): List<Map<String, String>> =
        watchedFolders.filter { it["sourceId"] == sourceId }

    /** 从持续名单移除：只停回查，已入库剧目不动（同 iOS）。 */
    @Synchronized
    fun removeWatched(sourceId: String, folderRef: String) {
        val removedName = watchedFolders.firstOrNull {
            it["sourceId"] == sourceId && it["folderRef"] == folderRef
        }?.get("folderName")
        watchedFolders = watchedFolders.filter {
            !(it["sourceId"] == sourceId && it["folderRef"] == folderRef)
        }
        saveWatched()
        if (removedName != null) {
            DiaryStore.add("刮削名单移除：「$removedName」不再自动回查")
        }
    }

    /**
     * 持续回查：每进程只查一轮，逐个回查刮过的文件夹，
     * 发现库里没有的新文件就自动入队重刮；失败静默跳过
     * （同 iOS kickContinuousScrape）。
     */
    fun kickContinuousScrape(sources: List<FileSource>, tmdbKeys: List<String>) {
        synchronized(this) {
            if (continuousChecked) return
            continuousChecked = true
        }
        val watched = watchedFolders
        DiaryStore.add("持续刮削回查：已刮过的文件夹 ${watched.size} 个")
        if (watched.isEmpty()) return
        scope.launch {
            for (entry in watched) {
                coroutineContext.ensureActive()
                val sourceId = entry["sourceId"] ?: continue
                val folderRef = entry["folderRef"] ?: continue
                val folderName = entry["folderName"] ?: continue
                val source = sources.firstOrNull { it.id == sourceId }
                    ?: continue
                val client = createFileSourceClient(appContext, source)
                val files = runCatching {
                    ScrapeEngine.collectFiles(
                        client = client,
                        rootPath = folderRef.ifEmpty { null },
                        rootName = folderName,
                    )
                }.getOrNull() ?: continue
                val knownRefs = shows
                    .filter {
                        it.sourceId == sourceId && it.folderRef == folderRef
                    }
                    .flatMap { show -> show.episodes.map { it.fileRef } }
                    .toSet()
                if (files.any { it.entry.href !in knownRefs }) {
                    enqueueScrape(
                        source = source,
                        folderRef = folderRef.ifEmpty { null },
                        folderName = folderName,
                        tmdbKeys = tmdbKeys,
                    )
                }
            }
        }
    }

    companion object {
        private const val KEY_LIBRARY = "library"
        private const val KEY_WATCHED = "scrape-watched"
    }
}

/** 刮削引擎（对齐 iOS ScrapeEngine）。 */
object ScrapeEngine {
    private const val MAX_DEPTH = 5
    private const val MAX_FILES = 3000

    data class CollectedFile(
        val entry: FileEntry,
        val folderName: String,
        val folderChain: List<String>,
    )

    private data class Folder(
        val path: String?,
        val name: String,
        val depth: Int,
        val chain: List<String>,
    )

    /**
     * 递归收集文件夹下全部视频文件（只读文件名）；同层最多
     * 3 路并发列举、已访文件夹去重防环、限深 5、限 3000
     * （同 iOS collectFiles）。任一夹失败整批抛错。
     */
    suspend fun collectFiles(
        client: FileSourceClient,
        rootPath: String?,
        rootName: String,
    ): List<CollectedFile> = coroutineScope {
        val collected = ArrayList<CollectedFile>()
        var frontier = listOf(Folder(rootPath, rootName, 0, listOf(rootName)))
        val visited = HashSet<String>()
        visited.add(rootPath ?: "")
        while (frontier.isNotEmpty()) {
            coroutineContext.ensureActive()
            val nextFrontier = ArrayList<Folder>()
            var index = 0
            while (index < frontier.size) {
                coroutineContext.ensureActive()
                val chunk = frontier.subList(
                    index, minOf(index + 3, frontier.size),
                )
                index += chunk.size
                val listings = chunk.map { folder ->
                    async(Dispatchers.IO) { client.list(folder.path) }
                }.awaitAll()
                for ((folder, entries) in chunk.zip(listings)) {
                    for (entry in entries) {
                        if (entry.isDirectory) {
                            if (folder.depth < MAX_DEPTH &&
                                visited.add(entry.href)
                            ) {
                                nextFrontier.add(
                                    Folder(
                                        path = entry.href,
                                        name = entry.name,
                                        depth = folder.depth + 1,
                                        chain = folder.chain + entry.name,
                                    )
                                )
                            }
                        } else if (entry.isVideo) {
                            collected.add(
                                CollectedFile(entry, folder.name, folder.chain)
                            )
                            if (collected.size >= MAX_FILES) {
                                return@coroutineScope collected
                            }
                        }
                    }
                }
            }
            frontier = nextFrontier
        }
        collected
    }

    private class Group(val queryTitle: String) {
        val items = ArrayList<Pair<FileEntry, ScrapeNameParser.Parsed>>()
    }

    /**
     * 完整刮削：收集 → 解析分组 → 五源匹配 → 入库。已匹配
     * 条目默认锁定沿用、只增量更新文件列表；force 才重新
     * 匹配（同 iOS ScrapeEngine.run）。
     */
    suspend fun run(
        context: Context,
        source: FileSource,
        folderRef: String?,
        folderName: String,
        tmdbKeys: List<String>,
        force: Boolean = false,
        library: LibraryStore,
        progress: (String) -> Unit,
    ): ScrapeOutcome {
        val notes = ArrayList<String>()
        var showCount = 0
        var matchedCount = 0
        val client = createFileSourceClient(context, source)
        progress("正在读取「$folderName」的文件列表…")
        val files = try {
            collectFiles(client, folderRef, folderName)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            notes.add("读取文件列表失败：${e.message ?: "未知错误"}")
            return ScrapeOutcome(notes = notes)
        }
        if (files.isEmpty()) {
            notes.add("这个文件夹里没有找到视频文件。")
            return ScrapeOutcome(fileCount = 0, notes = notes)
        }
        if (tmdbKeys.isEmpty()) {
            notes.add(
                "未填 TMDB Key，本次只用 Bangumi 匹配" +
                    "（真人剧/电影可能匹配不到，可在片库设置里填 Key 后重刮）。"
            )
        }

        val groups = LinkedHashMap<String, Group>()
        for (file in files) {
            val parsed = ScrapeNameParser.parse(
                file.entry.name, file.folderChain,
            )
            val key = ScrapeNameParser.normalize(parsed.title)
            val groupKey = key.ifEmpty { "folder:${file.folderName}" }
            val group = groups.getOrPut(groupKey) {
                Group(
                    queryTitle = parsed.title.ifEmpty {
                        ScrapeNameParser.cleanTitle(file.folderName)
                    }
                )
            }
            group.items.add(file.entry to parsed)
        }

        val preExisting = library.showsForSource(source.id)
            .filter { it.folderRef == (folderRef ?: "") }
        val existingByIdentity = LinkedHashMap<String, ScrapedShow>()
        for (show in preExisting) {
            val identity = ScrapeNameParser.normalize(show.queryTitle)
            if (identity !in existingByIdentity) {
                existingByIdentity[identity] = show
            }
        }

        var tmdbFailedNoted = false
        var unsavedCount = 0
        for (group in groups.values) {
            if (runCatching { coroutineContext.ensureActive() }.isFailure) {
                if (unsavedCount > 0) library.flushSave()
                notes.add("刮削已取消。")
                return ScrapeOutcome(
                    showCount, files.size, matchedCount, notes,
                )
            }
            val existing = existingByIdentity[
                ScrapeNameParser.normalize(group.queryTitle)
            ]
            var show = ScrapedShow(
                id = existing?.id ?: UUID.randomUUID().toString(),
                sourceId = source.id,
                folderRef = folderRef ?: "",
                folderName = folderName,
                queryTitle = group.queryTitle,
                title = group.queryTitle,
            )

            // 集列表先建好（集号 0 的按文件名序在季内补号）
            val sortedItems = group.items.sortedBy { it.first.name }
            val maxNumberBySeason = HashMap<Int, Int>()
            for ((_, parsed) in sortedItems) {
                if (parsed.episode > 0) {
                    maxNumberBySeason[parsed.season] = maxOf(
                        maxNumberBySeason[parsed.season] ?: 0,
                        parsed.episode,
                    )
                }
            }
            val episodes = sortedItems.map { (entry, parsed) ->
                val number = if (parsed.episode > 0) {
                    parsed.episode
                } else {
                    val next = (maxNumberBySeason[parsed.season] ?: 0) + 1
                    maxNumberBySeason[parsed.season] = next
                    next
                }
                ScrapedEpisode(
                    season = parsed.season,
                    number = number,
                    fileName = entry.name,
                    fileRef = entry.href,
                )
            }
            show = show.copy(episodes = episodes)

            // 锁定沿用：已匹配条目不重新搜索，元数据整套
            // 沿用、已有集按文件绑定原样保留（同 iOS）
            if (existing != null && existing.metaSource.isNotEmpty() &&
                !force
            ) {
                val oldByRef = existing.episodes
                    .associateBy { it.fileRef }
                show = show.copy(
                    title = existing.title,
                    originalTitle = existing.originalTitle,
                    overview = existing.overview,
                    coverURL = existing.coverURL,
                    year = existing.year,
                    metaSource = existing.metaSource,
                    externalId = existing.externalId,
                    mediaKind = existing.mediaKind,
                    episodes = show.episodes.map {
                        oldByRef[it.fileRef] ?: it
                    },
                    updatedAt = System.currentTimeMillis(),
                )
                DiaryStore.add(
                    "刮削锁定：《${existing.title}》已匹配过，" +
                        "沿用既有元数据、仅增量更新文件列表"
                )
                matchedCount += 1
                library.upsert(show, persist = false)
                unsavedCount += 1
                showCount += 1
                continue
            }
            // 纯数字检索名不送匹配，只建未匹配条目（同 iOS）
            if (ScrapeNameParser.numericFolderInfo(group.queryTitle).first) {
                DiaryStore.add(
                    "刮削跳过匹配：《${group.queryTitle}》是纯数字名、" +
                        "无可继承的剧名，只建未匹配条目"
                )
                show = show.copy(updatedAt = System.currentTimeMillis())
                library.upsert(show, persist = false)
                unsavedCount += 1
                showCount += 1
                continue
            }

            progress("正在匹配《${group.queryTitle}》…")
            val search = MetadataService.searchAll(group.queryTitle, tmdbKeys)
            if (search.second && !tmdbFailedNoted) {
                tmdbFailedNoted = true
                notes.add(
                    "TMDB 连接失败，已自动转 Bangumi 匹配" +
                        "（可在片库设置里检查 Key 或网络后重刮）。"
                )
            }
            var candidate = MetadataService.pick(
                search.first, group.queryTitle,
            )
            if (candidate == null) {
                // 换词重试：去季标记名与系列头名（同 iOS）
                val variants = ArrayList<String>()
                SeriesSeason.searchQuery(group.queryTitle)?.let { stripped ->
                    if (stripped != group.queryTitle) variants.add(stripped)
                }
                SeriesSeason.headQuery(group.queryTitle)?.let { head ->
                    if (head != group.queryTitle && head !in variants) {
                        variants.add(head)
                    }
                }
                for (variant in variants) {
                    DiaryStore.add(
                        "刮削换词重试：《${group.queryTitle}》改用「$variant」"
                    )
                    val retry = MetadataService.searchAll(variant, tmdbKeys)
                    val hit = MetadataService.pick(retry.first, variant)
                    if (hit != null) {
                        candidate = hit
                        break
                    }
                }
            }
            if (candidate != null) {
                val titles = MetadataService.episodeTitles(
                    candidate, show.seasons, tmdbKeys,
                )
                show = apply(candidate, titles, show)
                matchedCount += 1
            }
            show = show.copy(updatedAt = System.currentTimeMillis())
            library.upsert(show, persist = false)
            unsavedCount += 1
            showCount += 1
        }

        // 旧碎片清理：文件已被归并进新条目的旧条目删除（同 iOS）
        val scannedRefs = files.map { it.entry.href }.toSet()
        val groupIdentities = groups.values
            .map { ScrapeNameParser.normalize(it.queryTitle) }
            .toSet()
        for (old in preExisting) {
            val identity = ScrapeNameParser.normalize(old.queryTitle)
            if (identity.isNotEmpty() && identity in groupIdentities) {
                continue
            }
            if (old.episodes.isEmpty() ||
                !old.episodes.all { it.fileRef in scannedRefs }
            ) {
                continue
            }
            DiaryStore.add(
                "刮削归并：旧碎片条目《${old.title}》的文件已并入新条目，移除"
            )
            library.removeShow(old.id, persist = false)
            unsavedCount += 1
        }
        if (unsavedCount > 0) library.flushSave()
        progress("刮削完成")
        return ScrapeOutcome(showCount, files.size, matchedCount, notes)
    }

    /**
     * 把候选元数据套到一部剧上（自动匹配与手动改绑共用）：
     * 只换元数据与集标题，文件绑定不动（同 iOS apply）。
     */
    fun apply(
        candidate: MetaCandidate,
        titles: Map<Int, Map<Int, String>>,
        show: ScrapedShow,
    ): ScrapedShow = show.copy(
        title = candidate.title,
        originalTitle = candidate.originalTitle,
        overview = candidate.overview,
        coverURL = candidate.coverURL,
        year = candidate.year,
        metaSource = candidate.source,
        externalId = candidate.externalId,
        mediaKind = candidate.kind,
        episodes = show.episodes.map { episode ->
            val title = titles[episode.season]?.get(episode.number)
            if (title != null) episode.copy(title = title) else episode
        },
    )
}
