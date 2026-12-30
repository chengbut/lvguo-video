package com.lvguo.video.ui

import android.content.Context
import androidx.compose.ui.graphics.Color
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap

/**
 * 519/10129 首页豆瓣热门推荐：拉豆瓣电影+电视热门榜
 * （title/rate），只与当前源 items 按规范化标题匹配，
 * 源内匹配才推、未匹配条目绝不展示。缓存 6 小时
 * （SharedPreferences 存 JSON+时间），拉取失败静默：
 * 有旧缓存用旧缓存，无缓存返回空表，调用方退化
 * 源内 score 排序（hero）/原序（网格），不编评分。
 */
data class DoubanEntry(
    val title: String,
    val rate: Float,
    /** 热榜序（同 type 内 0 起），同分排序用。 */
    val rank: Int,
    val type: String,
)

object DoubanHot {
    private const val PREFS = "lvguo_douban_hot"
    private const val KEY_JSON = "json"
    private const val KEY_TIME = "time"
    private const val CACHE_MS = 6L * 60 * 60 * 1000
    private const val UA =
        "Mozilla/5.0 (Linux; Android 14; Pixel 8) " +
            "AppleWebKit/537.36 (KHTML, like Gecko) " +
            "Chrome/126.0.0.0 Mobile Safari/537.36"

    suspend fun load(context: Context): List<DoubanEntry> =
        withContext(Dispatchers.IO) {
            val prefs = context.applicationContext
                .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val cachedJson = prefs.getString(KEY_JSON, "") ?: ""
            val cachedAt = prefs.getLong(KEY_TIME, 0L)
            val cached = parseStored(cachedJson)
            if (cached.isNotEmpty() &&
                System.currentTimeMillis() - cachedAt < CACHE_MS
            ) {
                return@withContext cached
            }
            val fresh = runCatching {
                coroutineScope {
                    val movie = async { fetchType("movie") }
                    val tv = async { fetchType("tv") }
                    movie.await() + tv.await()
                }
            }.getOrDefault(emptyList())
            if (fresh.isEmpty()) {
                // 失败静默：旧缓存兜底（哪怕过期），无缓存空表
                return@withContext cached
            }
            runCatching {
                prefs.edit()
                    .putString(KEY_JSON, storeJson(fresh))
                    .putLong(KEY_TIME, System.currentTimeMillis())
                    .apply()
            }
            fresh
        }

    private fun fetchType(type: String): List<DoubanEntry> {
        val url = "https://movie.douban.com/j/search_subjects" +
            "?type=$type&tag=%E7%83%AD%E9%97%A8&sort=recommend" +
            "&page_limit=30"
        var conn: HttpURLConnection? = null
        return try {
            conn = URL(url).openConnection() as HttpURLConnection
            conn.connectTimeout = 5_000
            conn.readTimeout = 5_000
            conn.setRequestProperty("User-Agent", UA)
            conn.setRequestProperty(
                "Referer", "https://movie.douban.com/",
            )
            conn.setRequestProperty("Accept", "application/json")
            if (conn.responseCode != 200) {
                emptyList()
            } else {
                val text = conn.inputStream.bufferedReader()
                    .use { it.readText() }
                val subjects = JSONObject(text)
                    .optJSONArray("subjects") ?: JSONArray()
                buildList {
                    for (i in 0 until subjects.length()) {
                        val o = subjects.optJSONObject(i) ?: continue
                        val title = o.optString("title").trim()
                        val rate = o.optString("rate")
                            .toFloatOrNull() ?: 0f
                        if (title.isNotEmpty()) {
                            add(DoubanEntry(title, rate, i, type))
                        }
                    }
                }
            }
        } catch (e: Exception) {
            emptyList()
        } finally {
            conn?.disconnect()
        }
    }

    private fun storeJson(entries: List<DoubanEntry>): String {
        val arr = JSONArray()
        entries.forEach { e ->
            arr.put(
                JSONObject()
                    .put("title", e.title)
                    .put("rate", e.rate.toDouble())
                    .put("rank", e.rank)
                    .put("type", e.type),
            )
        }
        return arr.toString()
    }

    private fun parseStored(json: String): List<DoubanEntry> {
        if (json.isBlank()) return emptyList()
        return runCatching {
            val arr = JSONArray(json)
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val title = o.optString("title").trim()
                    if (title.isEmpty()) continue
                    add(
                        DoubanEntry(
                            title,
                            o.optDouble("rate", 0.0).toFloat(),
                            o.optInt("rank", i),
                            o.optString("type"),
                        ),
                    )
                }
            }
        }.getOrDefault(emptyList())
    }
}

/**
 * 标题规范化：去空格标点、括号后缀、季数后缀
 * （第X季/Season X/Sxx），小写。只做等值匹配，
 * 不做前缀模糊，防同名不同剧误推。
 */
fun normalizeDramaTitle(raw: String): String {
    var t = raw.trim().lowercase()
    // 括号后缀（年份/别名）：全角半角都去
    t = t.replace(Regex("[（(【\\[].*?[）)】\\]]"), "")
    // 副标题分隔后段不参与等值时由调用方另给变体键，
    // 这里只清季数后缀
    t = t.replace(
        Regex("第[一二三四五六七八九十百0-9]+季$"), "",
    )
    t = t.replace(Regex("season\\s*\\d+$"), "")
    t = t.replace(Regex("s\\d{1,2}(e\\d{1,3})?$"), "")
    t = t.replace(Regex("[\\s\\p{Punct}·・:：\\-—_~～!！?？,，.。'’\"“”]"), "")
    return t
}

/** 规范化键集合：全名 + 冒号/破折号前主名（副标题变体）。 */
private fun titleKeys(raw: String): Set<String> {
    val main = raw.split(":", "：", " - ", "—").firstOrNull()
        ?: raw
    return setOf(
        normalizeDramaTitle(raw),
        normalizeDramaTitle(main),
    ).filter { it.isNotEmpty() }.toSet()
}

/**
 * 源 items 与豆瓣榜匹配：drama.id -> 豆瓣条目。
 * 同一规范化键多条豆瓣（电影/电视同名）取评分高者，
 * 同分取热榜序靠前者。
 */
fun matchDouban(
    items: List<UiDrama>,
    entries: List<DoubanEntry>,
): Map<String, DoubanEntry> {
    if (items.isEmpty() || entries.isEmpty()) return emptyMap()
    val byKey = HashMap<String, DoubanEntry>()
    entries.forEach { e ->
        titleKeys(e.title).forEach { key ->
            val old = byKey[key]
            if (old == null || e.rate > old.rate ||
                (e.rate == old.rate && e.rank < old.rank)
            ) {
                byKey[key] = e
            }
        }
    }
    val result = HashMap<String, DoubanEntry>()
    items.forEach { drama ->
        val hit = titleKeys(drama.title)
            .mapNotNull { byKey[it] }
            .maxWithOrNull(
                compareBy<DoubanEntry> { it.rate }
                    .thenBy { -it.rank },
            )
        if (hit != null) result[drama.id] = hit
    }
    return result
}

private fun doubanComparator(
    matches: Map<String, DoubanEntry>,
): Comparator<UiDrama> =
    compareByDescending<UiDrama> { matches[it.id]?.rate ?: -1f }
        .thenBy { matches[it.id]?.rank ?: Int.MAX_VALUE }

/**
 * Hero 顺序：豆瓣匹配项评分降序优先（同分热榜序），
 * 不足补原序；豆瓣拉不到（entries 空）退化源内
 * score 降序（稳定排序，同分保原序）。
 */
fun orderHeroItems(
    items: List<UiDrama>,
    entries: List<DoubanEntry>,
    matches: Map<String, DoubanEntry>,
): List<UiDrama> {
    if (items.isEmpty()) return items
    if (entries.isEmpty()) {
        return items.sortedByDescending {
            it.score.toFloatOrNull() ?: 0f
        }
    }
    if (matches.isEmpty()) return items
    val matched = items.filter { it.id in matches }
        .sortedWith(doubanComparator(matches))
    val rest = items.filter { it.id !in matches }
    return matched + rest
}

/** 子网格顺序：豆瓣匹配项评分降序靠前，其余原序。 */
fun orderGridItems(
    items: List<UiDrama>,
    matches: Map<String, DoubanEntry>,
): List<UiDrama> {
    if (items.isEmpty() || matches.isEmpty()) return items
    val matched = items.filter { it.id in matches }
        .sortedWith(doubanComparator(matches))
    val rest = items.filter { it.id !in matches }
    return matched + rest
}

/**
 * Hero 海报主色取色：小图（160 档）量化分桶，
 * 取饱和加权最高桶的平均色；结果按 URL 缓存。
 * 失败返回 null，调用方退化默认底色。取色走
 * CoverLoader 既有缓存/并发封顶，不抢播放与焦点。
 */
object HeroTint {
    private val cache = ConcurrentHashMap<String, Color>()

    suspend fun tintOf(url: String): Color? {
        if (url.isBlank()) return null
        cache[url]?.let { return it }
        val bmp = runCatching { CoverLoader.load(url, 160) }
            .getOrNull() ?: return null
        val color = runCatching { dominant(bmp) }.getOrNull()
            ?: return null
        if (cache.size > 64) cache.clear()
        cache[url] = color
        return color
    }

    private fun dominant(bmp: android.graphics.Bitmap): Color? {
        val w = bmp.width
        val h = bmp.height
        if (w <= 0 || h <= 0) return null
        val stepX = maxOf(1, w / 24)
        val stepY = maxOf(1, h / 24)
        // 桶键 RGB 各 4bit；值 [count, rSum, gSum, bSum, satSum]
        val buckets = HashMap<Int, LongArray>()
        var y = stepY / 2
        while (y < h) {
            var x = stepX / 2
            while (x < w) {
                val px = bmp.getPixel(x, y)
                val r = android.graphics.Color.red(px)
                val g = android.graphics.Color.green(px)
                val b = android.graphics.Color.blue(px)
                val maxC = maxOf(r, g, b)
                val minC = minOf(r, g, b)
                // 近黑/近白不代表主色，跳过
                if (maxC in 24..244) {
                    val key = ((r shr 4) shl 8) or
                        ((g shr 4) shl 4) or (b shr 4)
                    val sat = if (maxC == 0) 0
                    else (maxC - minC) * 255 / maxC
                    val arr = buckets.getOrPut(key) {
                        LongArray(5)
                    }
                    arr[0]++
                    arr[1] += r
                    arr[2] += g
                    arr[3] += b
                    arr[4] += sat
                }
                x += stepX
            }
            y += stepY
        }
        val best = buckets.values.maxByOrNull { arr ->
            // 面积为主、饱和加权：灰背景不压过主体色
            arr[0] * (64 + arr[4] / maxOf(1L, arr[0]))
        } ?: return null
        val n = maxOf(1L, best[0])
        return Color(
            (best[1] / n).toInt(),
            (best[2] / n).toInt(),
            (best[3] / n).toInt(),
        )
    }

    /** 低饱和化：向灰度靠 45%，渐变不抢内容。 */
    fun desaturate(color: Color): Color {
        val gray = 0.299f * color.red +
            0.587f * color.green + 0.114f * color.blue
        fun mix(c: Float) = c + (gray - c) * 0.45f
        return Color(mix(color.red), mix(color.green), mix(color.blue))
    }

    fun blend(a: Color, b: Color, fractionOfB: Float): Color {
        val f = fractionOfB.coerceIn(0f, 1f)
        return Color(
            a.red + (b.red - a.red) * f,
            a.green + (b.green - a.green) * f,
            a.blue + (b.blue - a.blue) * f,
        )
    }
}
