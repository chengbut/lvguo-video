package com.lvguo.video.data

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import com.lvguo.video.module.ModuleJson
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * 文件源客户端统一接口（对齐 iOS FileSourceClient / Dart
 * FileSourceClient）：浏览页只认这个接口，不感知底层是 WebDAV、
 * FTP、原生网盘还是本地 SAF。全部同步阻塞，调用方放 IO 线程。
 */
interface FileSourceClient {
    /** 列 path 目录（null = 源根目录）。 */
    fun list(path: String?): List<FileEntry>

    /** 取 entry 的可播放地址（原生网盘现取临时地址）。 */
    fun target(entry: FileEntry): FilePlayTarget

    /**
     * entry 的进度键：WebDAV 是解析后的完整 URL，FTP/原生/本地是
     * 「src:<源ID>:<类型>:<定位符>」（同 iOS）。
     */
    fun progressKey(entry: FileEntry): String
}

fun createFileSourceClient(context: Context, source: FileSource): FileSourceClient {
    if (source.nativeMode) {
        return when (source.type) {
            FileSourceType.TIANYI -> TianyiSourceClient(source)
            FileSourceType.QUARK -> QuarkSourceClient(source)
            else -> MobileSourceClient(source)
        }
    }
    return when (source.type) {
        FileSourceType.FTP -> FtpSourceClient(source)
        FileSourceType.LOCAL -> LocalSourceClient(context, source)
        else -> WebDavSourceClient(source)
    }
}

/**
 * 文件源 HTTP 请求统一入口：25 秒级超时（同 iOS FileNetwork），
 * 网络错误翻成 FileSourceFailure 中文文案。返回 (状态码, 正文)。
 * 代理真生效是 Batch 6（9.8），此处不接假开关。
 */
object FileNetwork {
    fun request(
        url: String,
        method: String = "GET",
        headers: Map<String, String> = emptyMap(),
        body: ByteArray? = null,
    ): Pair<Int, String> {
        val conn = try {
            URL(url).openConnection() as HttpURLConnection
        } catch (e: Exception) {
            throw FileSourceFailure("地址无效：${excerptText(url)}")
        }
        conn.requestMethod = method
        conn.connectTimeout = 15_000
        conn.readTimeout = 25_000
        conn.instanceFollowRedirects = true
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
            val text = stream?.use { it.readBytes().toString(Charsets.UTF_8) }
                ?: ""
            return code to text
        } catch (e: SocketTimeoutException) {
            throw FileSourceFailure("连接超时，请检查网络")
        } catch (e: IOException) {
            throw FileSourceFailure("连不上服务器，请检查网络")
        } finally {
            conn.disconnect()
        }
    }
}

/**
 * 原生网盘客户端共用的 JSON 请求（同 iOS jsonRequest）：非 200、
 * 非 JSON、网络错误都翻成 FileSourceFailure，带服务器原始片段。
 */
fun jsonRequest(
    url: String,
    method: String = "GET",
    headers: Map<String, String> = emptyMap(),
    body: ByteArray? = null,
): JSONObject {
    val allHeaders = if (body != null) {
        headers + ("Content-Type" to "application/json")
    } else {
        headers
    }
    val (code, text) = FileNetwork.request(url, method, allHeaders, body)
    if (code != 200) {
        throw FileSourceFailure("服务器返回 $code：${excerptText(text)}")
    }
    return runCatching { JSONObject(text) }.getOrElse {
        throw FileSourceFailure(
            "服务器返回了无法解析的内容：${excerptText(text)}"
        )
    }
}

/** JSON 对象重新序列化成字符串（报错摘录用，同 iOS serializeJSON）。 */
fun serializeJSON(value: Any?): String = value?.toString() ?: ""

/** 目录排序：文件夹在前、名称不分大小写（各客户端共用，同 iOS）。 */
fun sortFileEntries(entries: List<FileEntry>): List<FileEntry> =
    entries.sortedWith(
        compareByDescending<FileEntry> { it.isDirectory }
            .thenBy { it.name.lowercase() }
    )

/** 查询串拼装：键值逐项 URL 编码（空格用 %20 而非 +，同 URLComponents）。 */
fun queryString(params: List<Pair<String, String>>): String =
    params.joinToString("&") { (key, value) ->
        "${encodeQueryComponent(key)}=${encodeQueryComponent(value)}"
    }

fun encodeQueryComponent(value: String): String =
    URLEncoder.encode(value, "UTF-8").replace("+", "%20")

// MARK: - WebDAV

/**
 * 极简 WebDAV 客户端：只做 PROPFIND 列目录，响应 XML 去掉命名
 * 空间前缀后正则解析（逐项对齐 iOS WebDavClient / Dart WebDavClient）。
 * 播放地址带 Basic 认证头，ExoPlayer 按 Range 流式拉取。
 */
class WebDavClient(private val source: FileSource) {

    /** 服务器基址：无 scheme 时补 http://（同 iOS base）。 */
    val base: String
        get() {
            var server = source.server.trim()
            if (!server.contains("://")) server = "http://$server"
            return server
        }

    /**
     * 把 href 拼成完整 URL：href 可能是服务器绝对路径、完整 URL
     * （只取路径）、或相对路径（按源根目录所在目录解析）。href 是
     * URL 编码形态，先解码再统一编码，避免中文/空格被二次编码
     * （同 iOS resolve）。
     */
    fun resolve(href: String): String {
        val baseUri = runCatching { URI(base) }.getOrNull()
            ?: return href
        var path = href
        val parsed = runCatching { URI(href) }.getOrNull()
        if (parsed != null && parsed.scheme != null) {
            path = parsed.rawPath ?: "/"
        }
        if (!path.startsWith("/")) {
            var dir = baseUri.rawPath ?: "/"
            if (!dir.endsWith("/")) {
                val cut = dir.lastIndexOf('/')
                dir = if (cut >= 0) dir.substring(0, cut + 1) else "/"
            }
            path = dir + path
        }
        val decoded = runCatching {
            URLDecoder.decode(path.replace("+", "%2B"), "UTF-8")
        }.getOrDefault(path)
        val encodedPath = decoded.split("/").joinToString("/") { segment ->
            encodePathSegment(segment)
        }
        val authority = buildString {
            append(baseUri.host ?: "")
            if (baseUri.port > 0) append(":").append(baseUri.port)
        }
        return "${baseUri.scheme}://$authority$encodedPath"
    }

    /** 列 href 目录（null 表示源根目录，即服务器地址本身）。 */
    fun list(href: String?): List<FileEntry> {
        val target = if (href == null) base else resolve(href)
        val headers = source.authHeaders +
            ("Depth" to "1") +
            ("Content-Type" to "application/xml; charset=utf-8")
        val body = ("<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<propfind xmlns=\"DAV:\"><prop>" +
            "<displayname/><resourcetype/><getcontenttype/>" +
            "<getcontentlength/></prop></propfind>")
            .toByteArray(Charsets.UTF_8)
        val (code, text) = FileNetwork.request(target, "PROPFIND", headers, body)
        if (code == 401) {
            throw FileSourceFailure("账号或密码不正确（服务器返回 401）")
        }
        if (code != 207 && code != 200) {
            throw FileSourceFailure("服务器返回 $code，无法列出目录")
        }
        return parsePropfind(text, target)
    }

    companion object {
        private val namespaceRegex = Regex("<(/?)[A-Za-z0-9]+:")
        private val blockRegex = Regex(
            "<response>(.*?)</response>",
            setOf(RegexOption.DOT_MATCHES_ALL),
        )

        private fun field(block: String, tag: String): String =
            Regex("<$tag>([^<]*)</$tag>").find(block)
                ?.groupValues?.get(1)?.trim() ?: ""

        private fun normalize(path: String): String {
            var value = runCatching {
                URLDecoder.decode(path.replace("+", "%2B"), "UTF-8")
            }.getOrDefault(path)
            if (value.length > 1 && value.endsWith("/")) {
                value = value.dropLast(1)
            }
            return value
        }

        /** 解析 multistatus 响应（对齐 iOS/Dart parsePropfind）。 */
        fun parsePropfind(xml: String, target: String): List<FileEntry> {
            val plain = namespaceRegex.replace(xml, "<$1")
            val targetPath = runCatching { URI(target).rawPath }
                .getOrNull() ?: "/"
            val selfPath = normalize(targetPath)
            val entries = ArrayList<FileEntry>()
            for (match in blockRegex.findAll(plain)) {
                val block = match.groupValues[1]
                val rawHref = field(block, "href")
                if (rawHref.isEmpty()) continue
                var path = rawHref
                val parsed = runCatching { URI(rawHref) }.getOrNull()
                if (parsed != null && parsed.scheme != null) {
                    path = parsed.rawPath ?: "/"
                }
                if (!path.startsWith("/")) {
                    var dir = targetPath
                    if (!dir.endsWith("/")) {
                        val cut = dir.lastIndexOf('/')
                        dir = if (cut >= 0) dir.substring(0, cut + 1) else "/"
                    }
                    path = dir + path
                }
                val normalizedPath = normalize(path)
                if (normalizedPath == selfPath) continue
                val isDirectory = block.contains("<collection")
                var name = field(block, "displayname")
                name = if (name.isEmpty()) {
                    normalizedPath.split("/").lastOrNull { it.isNotEmpty() }
                        ?: ""
                } else {
                    runCatching {
                        URLDecoder.decode(name.replace("+", "%2B"), "UTF-8")
                    }.getOrDefault(name)
                }
                entries.add(
                    FileEntry(
                        name = name,
                        href = path,
                        isDirectory = isDirectory,
                        contentType = field(block, "getcontenttype"),
                        size = field(block, "getcontentlength")
                            .toLongOrNull() ?: 0L,
                    )
                )
            }
            return sortFileEntries(entries)
        }

        /** 路径段编码：保留 unreserved 与子定界符，其余 %XX。 */
        fun encodePathSegment(segment: String): String {
            val out = StringBuilder()
            for (byte in segment.toByteArray(Charsets.UTF_8)) {
                val c = byte.toInt() and 0xFF
                val unreserved =
                    c in 0x41..0x5A || c in 0x61..0x7A || c in 0x30..0x39 ||
                        c == 0x2D || c == 0x5F || c == 0x2E || c == 0x7E ||
                        c == 0x21 || c == 0x24 || c == 0x26 || c == 0x27 ||
                        c == 0x28 || c == 0x29 || c == 0x2A || c == 0x2B ||
                        c == 0x2C || c == 0x3B || c == 0x3D || c == 0x3A ||
                        c == 0x40
                if (unreserved) {
                    out.append(c.toChar())
                } else {
                    out.append("%%%02X".format(c))
                }
            }
            return out.toString()
        }
    }
}

/** WebDAV 客户端的统一接口包装（含天翼/移动的 WebDAV 挂载模式）。 */
class WebDavSourceClient(private val source: FileSource) : FileSourceClient {
    private val dav = WebDavClient(source)

    override fun list(path: String?): List<FileEntry> = dav.list(path)

    override fun target(entry: FileEntry): FilePlayTarget =
        FilePlayTarget(dav.resolve(entry.href), source.authHeaders)

    override fun progressKey(entry: FileEntry): String =
        dav.resolve(entry.href)
}

// MARK: - 本地（Android 独有，SAF）

/**
 * 本地文件源客户端（7.2，Android 领先保留）：目录树逐层浏览
 * （href = documentId），本地文件集平铺（href = content URI）。
 * 播放地址即 content URI，ExoPlayer 直读。
 */
class LocalSourceClient(
    context: Context,
    private val source: FileSource,
) : FileSourceClient {
    private val appContext = context.applicationContext

    override fun list(path: String?): List<FileEntry> {
        if (source.localKind == "files") return parseLocalFiles()
        val treeUri = Uri.parse(source.localRoot)
        val documentId = path
            ?: runCatching { DocumentsContract.getTreeDocumentId(treeUri) }
                .getOrElse {
                    throw FileSourceFailure("本地目录授权已失效，请重新选择目录")
                }
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri, documentId,
        )
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
        )
        val out = ArrayList<FileEntry>()
        try {
            appContext.contentResolver
                .query(childrenUri, projection, null, null, null)
                ?.use { cursor ->
                    while (cursor.moveToNext()) {
                        val childId = cursor.getString(0) ?: continue
                        val name = cursor.getString(1) ?: continue
                        val mime = cursor.getString(2) ?: ""
                        val size = if (cursor.isNull(3)) {
                            0L
                        } else {
                            cursor.getLong(3)
                        }
                        out.add(
                            FileEntry(
                                name = name,
                                href = childId,
                                isDirectory = mime ==
                                    DocumentsContract.Document.MIME_TYPE_DIR,
                                contentType = mime,
                                size = size,
                            )
                        )
                    }
                }
        } catch (e: SecurityException) {
            throw FileSourceFailure("本地目录授权已失效，请重新选择目录")
        }
        return sortFileEntries(out)
    }

    private fun parseLocalFiles(): List<FileEntry> {
        val array = runCatching { JSONArray(source.localFiles) }
            .getOrNull() ?: return emptyList()
        val out = ArrayList<FileEntry>()
        for (i in 0 until array.length()) {
            val dict = array.optJSONObject(i) ?: continue
            val uri = ModuleJson.str(dict.opt("uri"))
            if (uri.isEmpty()) continue
            out.add(
                FileEntry(
                    name = ModuleJson.str(dict.opt("name")).ifEmpty { "视频" },
                    href = uri,
                    isDirectory = false,
                    contentType = "video/*",
                )
            )
        }
        return out
    }

    override fun target(entry: FileEntry): FilePlayTarget {
        if (source.localKind == "files") return FilePlayTarget(entry.href)
        val treeUri = Uri.parse(source.localRoot)
        val docUri = DocumentsContract.buildDocumentUriUsingTree(
            treeUri, entry.href,
        )
        return FilePlayTarget(docUri.toString())
    }

    override fun progressKey(entry: FileEntry): String =
        "src:${source.id}:local:${entry.href}"
}
