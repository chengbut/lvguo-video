package com.lvguo.video.data

import android.content.Context
import com.lvguo.video.module.CatalogCategory
import com.lvguo.video.module.DramaItem
import com.lvguo.video.module.ModuleJson
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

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

    fun load(context: Context, moduleId: String): Payload? {
        if (moduleId.isEmpty()) return null
        val file = fileFor(context, moduleId)
        if (!file.isFile) return null
        val dict = runCatching { JSONObject(file.readText()) }.getOrNull()
            ?: return null
        val rawItems = dict.optJSONArray("items") ?: return null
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
                    totalEpisodes = ModuleJson.int(item.opt("totalEpisodes")),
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
                CatalogCategory(id, ModuleJson.str(category.opt("name")))
            )
        }
        return Payload(
            categories = categories,
            selectedCategory = ModuleJson.str(dict.opt("selectedCategory")),
            items = items,
            hasMore = ModuleJson.bool(dict.opt("hasMore")),
        )
    }

    fun save(context: Context, moduleId: String, payload: Payload) {
        if (moduleId.isEmpty()) return
        val dict = JSONObject()
            .put(
                "categories",
                JSONArray().apply {
                    payload.categories.forEach {
                        put(JSONObject().put("id", it.id).put("name", it.name))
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
                                .put("totalEpisodes", item.totalEpisodes)
                        )
                    }
                },
            )
            .put("hasMore", payload.hasMore)
            .put("savedAt", isoString(System.currentTimeMillis()))
        runCatching {
            val file = fileFor(context, moduleId)
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(dict.toString())
            if (!tmp.renameTo(file)) {
                file.writeText(dict.toString())
                tmp.delete()
            }
        }
    }

    /** 模块卸载时清掉它的目录缓存（避免同 id 重装后串旧内容）。 */
    fun clear(context: Context, moduleId: String) {
        if (moduleId.isEmpty()) return
        runCatching { fileFor(context, moduleId).delete() }
    }

    private fun isoString(millis: Long): String {
        val format = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        format.timeZone = TimeZone.getTimeZone("UTC")
        return format.format(Date(millis))
    }
}
