package com.lvguo.video.data

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.util.Base64
import com.lvguo.video.module.ModuleJson
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLDecoder

/** 文件源一条目（本地 SAF / WebDAV 通用）。uriOrUrl 可直接交给播放器。 */
data class FileEntry(
val name: String,
val uriOrUrl: String,
val isDirectory: Boolean = false,
val sizeBytes: Long = 0L,
val headers: Map<String, String> = emptyMap(),
)

/** 一个文件源：本地目录树 / 本地文件集 / WebDAV。 */
data class FileSource(
val id: String,
val kind: String, // localTree / localFiles / webdav
val name: String,
val root: String = "", // tree uri 或 WebDAV 地址
val username: String = "",
val password: String = "",
val filesJson: String = "", // localFiles: [{name, uri}]
) {
fun toJSON(): JSONObject = JSONObject()
.put("id", id).put("kind", kind).put("name", name).put("root", root)
.put("username", username).put("password", password)
.put("filesJson", filesJson)

companion object {
fun fromJSON(dict: JSONObject): FileSource? {
val id = ModuleJson.str(dict.opt("id"))
if (id.isEmpty()) return null
return FileSource(
id = id,
kind = ModuleJson.str(dict.opt("kind")),
name = ModuleJson.str(dict.opt("name")),
root = ModuleJson.str(dict.opt("root")),
username = ModuleJson.str(dict.opt("username")),
password = ModuleJson.str(dict.opt("password")),
filesJson = ModuleJson.str(dict.opt("filesJson")),
)
}
}
}

/** 刮削分组：同剧多集归一组（本地文件名解析，无 TMDB key 时的片库形态）。 */
data class ScrapeGroup(
val title: String,
val episodes: List<FileEntry>,
)

/**
* 文件源存储与浏览：本地目录（SAF 树，递归列视频）、本地文件集、
* WebDAV（PROPFIND 列目录、Basic 认证播放）。刮削按文件名归一化分组：
* 去扩展名/季集标记/年份/画质词后同名归组，集号从 SxxExx/第x集/EPx 提取。
*/
class FileSourceStore(context: Context) {
private val appContext = context.applicationContext
private val prefs = appContext.getSharedPreferences(
"lvguo_filesources", Context.MODE_PRIVATE,
)

@Volatile var sources: List<FileSource> = load()
private set

@Synchronized
fun add(source: FileSource) {
sources = sources.filter { it.id!= source.id} + source
save()
}

@Synchronized
fun remove(id: String) {
sources = sources.filter { it.id!= id}
save()
}

/** 列一个源的全部视频条目（本地递归 / WebDAV 当前目录一层+子目录递归限深）。 */
fun listEntries(source: FileSource): List<FileEntry> = when (source.kind) {
"localTree" -> listLocalTree(Uri.parse(source.root))
"localFiles" -> parseLocalFiles(source.filesJson)
"webdav" -> listWebDav(source, source.root, depth = 0)
else -> emptyList()
}

private fun parseLocalFiles(json: String): List<FileEntry> {
val array = runCatching { JSONArray(json)}.getOrNull()?: return emptyList()
val out = ArrayList<FileEntry>()
for (i in 0 until array.length()) {
val dict = array.optJSONObject(i)?: continue
val uri = ModuleJson.str(dict.opt("uri"))
if (uri.isEmpty()) continue
out.add(
FileEntry(
name = ModuleJson.str(dict.opt("name")).ifEmpty { "视频"},
uriOrUrl = uri,
)
)
}
return out
}

private fun listLocalTree(treeUri: Uri): List<FileEntry> {
val out = ArrayList<FileEntry>()
val rootId = DocumentsContract.getTreeDocumentId(treeUri)
walkLocal(treeUri, rootId, depth = 0, out = out)
return out.sortedBy { it.name.lowercase()}
}

private fun walkLocal(
treeUri: Uri,
documentId: String,
depth: Int,
out: MutableList<FileEntry>,
) {
if (depth > 4 || out.size >= 1000) return
val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
treeUri, documentId,
)
val projection = arrayOf(
DocumentsContract.Document.COLUMN_DOCUMENT_ID,
DocumentsContract.Document.COLUMN_DISPLAY_NAME,
DocumentsContract.Document.COLUMN_MIME_TYPE,
DocumentsContract.Document.COLUMN_SIZE,
)
appContext.contentResolver.query(childrenUri, projection, null, null, null)
?.use { cursor ->
while (cursor.moveToNext()) {
val childId = cursor.getString(0)?: continue
val name = cursor.getString(1)?: continue
val mime = cursor.getString(2)?: ""
val size = if (cursor.isNull(3)) 0L else cursor.getLong(3)
if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
walkLocal(treeUri, childId, depth + 1, out)
} else if (isVideoName(name) || mime.startsWith("video/")) {
val docUri = DocumentsContract.buildDocumentUriUsingTree(
treeUri, childId,
)
out.add(FileEntry(name, docUri.toString(), false, size))
}
if (out.size >= 1000) return
}
}
}

private fun listWebDav(
source: FileSource,
url: String,
depth: Int,
): List<FileEntry> {
if (depth > 3) return emptyList()
val entries = propfind(source, url)
val out = ArrayList<FileEntry>()
for (entry in entries) {
if (entry.uriOrUrl.trimEnd('/') == url.trimEnd('/')) continue
if (entry.isDirectory) {
out.addAll(listWebDav(source, entry.uriOrUrl, depth + 1))
} else if (isVideoName(entry.name)) {
out.add(entry)
}
if (out.size >= 1000) break
}
return out
}

/** WebDAV PROPFIND（Depth: 1），命名空间无关的宽松解析。 */
fun propfind(source: FileSource, url: String): List<FileEntry> {
val conn = URL(url).openConnection() as HttpURLConnection
conn.requestMethod = "PROPFIND"
conn.connectTimeout = 15_000
conn.readTimeout = 30_000
conn.setRequestProperty("Depth", "1")
conn.setRequestProperty("Content-Type", "application/xml; charset=utf-8")
authHeader(source)?.let { conn.setRequestProperty("Authorization", it)}
try {
conn.doOutput = true
conn.outputStream.use {
it.write(
("<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
"<propfind xmlns=\"DAV:\"><prop><displayname/>" +
"<resourcetype/><getcontentlength/></prop></propfind>")
.toByteArray(Charsets.UTF_8)
)
}
val code = conn.responseCode
if (code !in 200..299) throw Exception("WebDAV HTTP $code")
val text = conn.inputStream.use {
it.readBytes().toString(Charsets.UTF_8)
}
return parsePropfind(text, url, source)
} finally {
conn.disconnect()
}
}

private fun parsePropfind(
xml: String,
baseUrl: String,
source: FileSource,
): List<FileEntry> {
val out = ArrayList<FileEntry>()
val responses = Regex(
"<(?:\\w+:)?response[\\s>].*?</(?:\\w+:)?response>",
setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
).findAll(xml)
for (match in responses) {
val block = match.value
val href = tagText(block, "href")?: continue
val decodedHref = runCatching {
URLDecoder.decode(href, "UTF-8")
}.getOrDefault(href)
val absolute = runCatching {
URL(URL(baseUrl), href).toString()
}.getOrDefault(href)
val display = tagText(block, "displayname")
?.let { runCatching { URLDecoder.decode(it, "UTF-8")}.getOrDefault(it)}
?.ifEmpty { null}
?: decodedHref.trimEnd('/').substringAfterLast('/')
val isDir = Regex(
"<(?:\\w+:)?collection\\s*/>|<(?:\\w+:)?collection>",
RegexOption.IGNORE_CASE,
).containsMatchIn(block) || href.endsWith("/")
val size = tagText(block, "getcontentlength")?.toLongOrNull()?: 0L
val headers = authHeader(source)
?.let { mapOf("Authorization" to it)}?: emptyMap()
out.add(FileEntry(display, absolute, isDir, size, headers))
}
return out
}

private fun tagText(xml: String, tag: String): String? =
Regex(
"<(?:\\w+:)?$tag[^>]*>(.*?)</(?:\\w+:)?$tag>",
setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
).find(xml)?.groupValues?.get(1)?.trim()
?.replace("&amp;", "&")?.replace("&lt;", "<")?.replace("&gt;", ">")

private fun authHeader(source: FileSource): String? {
if (source.username.isEmpty()) return null
val raw = "${source.username}:${source.password}"
return "Basic " + Base64.encodeToString(
raw.toByteArray(Charsets.UTF_8), Base64.NO_WRAP,
)
}

private fun load(): List<FileSource> {
val text = prefs.getString(KEY, null)?: return emptyList()
val array = runCatching { JSONArray(text)}.getOrNull()?: return emptyList()
val out = ArrayList<FileSource>()
for (i in 0 until array.length()) {
array.optJSONObject(i)?.let { FileSource.fromJSON(it)}?.let { out.add(it)}
}
return out
}

private fun save() {
val array = JSONArray()
sources.forEach { array.put(it.toJSON())}
prefs.edit().putString(KEY, array.toString()).apply()
}

companion object {
private const val KEY = "sources"
private val VIDEO_EXTS = listOf(
"mp4", "mkv", "mov", "webm", "ts", "avi", "m4v", "flv", "wmv",
)

fun isVideoName(name: String): Boolean =
name.substringAfterLast('.', "").lowercase() in VIDEO_EXTS

/** 文件名 → (剧名, 集号)。无集号时集号 0。 */
fun scrapeTitle(name: String): Pair<String, Int> {
var base = name.substringBeforeLast('.', name)
var episode = 0
val patterns = listOf(
Regex("(?i)S\\d{1,2}E(\\d{1,3})"),
Regex("第\\s*(\\d{1,3})\\s*[集话回]"),
Regex("(?i)EP?(\\d{1,3})(?![0-9])"),
Regex("[\\[\\(](\\d{1,3})[\\]\\)]"),
Regex("[-_](\\d{1,3})$"),
)
for (pattern in patterns) {
val match = pattern.find(base)?: continue
episode = match.groupValues[1].toIntOrNull()?: 0
base = base.removeRange(match.range)
break
}
base = base
.replace(Regex("(?i)\\b(19|20)\\d{2}\\b"), " ")
.replace(
Regex("(?i)\\b(1080p|720p|480p|2160p|4k|hd|fhd|uhd|web-?dl|bluray|h264|h265|x264|x265|hevc|aac)\\b"),
" ",
)
.replace(Regex("[\\[\\]()（）]"), " ")
.replace(Regex("[._\\-]+"), " ")
.replace(Regex("\\s+"), " ")
.trim()
return (base.ifEmpty { name.substringBeforeLast('.', name)}) to episode
}

/** 刮削分组：同剧归组、组内按集号排序，单文件也成组（电影）。 */
fun scrape(entries: List<FileEntry>): List<ScrapeGroup> {
val groups = LinkedHashMap<String, MutableList<Pair<Int, FileEntry>>>()
for (entry in entries) {
val (title, episode) = scrapeTitle(entry.name)
groups.getOrPut(title.lowercase()) { mutableListOf()}
.add(episode to entry)
}
return groups.values.map { list ->
val sorted = list.sortedWith(
compareBy({ it.first}, { it.second.name.lowercase()})
)
ScrapeGroup(
title = scrapeTitle(sorted.first().second.name).first,
episodes = sorted.map { it.second},
)
}.sortedBy { it.title.lowercase()}
}
}
}
