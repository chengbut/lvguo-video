package com.lvguo.video.data

import android.util.Base64
import com.lvguo.video.module.ModuleJson
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

// MARK: - 天翼云盘原生（实验）

/**
 * 天翼云盘原生客户端（实验性，未经真实账号验证）：按 Alist 开源
 * 189 驱动公开的网页版接口形态实现——Cookie 会话调 cloud.189.cn
 * 的 listFiles.action 分页列目录、getFileDownloadUrl.action 现取
 * 下载地址（逐项对齐 iOS TianyiSourceClient / Dart TianyiSourceClient）。
 */
class TianyiSourceClient(private val source: FileSource) : FileSourceClient {

    private val headers: Map<String, String>
        get() = mapOf(
            "Cookie" to source.credential,
            "Referer" to "https://cloud.189.cn/web/main/",
            "User-Agent" to BROWSER_USER_AGENT,
            "Accept" to "application/json, text/plain, */*",
        )

    private fun check(json: JSONObject) {
        if (!json.has("res_code") || json.isNull("res_code")) return
        val code = json.opt("res_code")
        val isZero = (code as? Number)?.toInt() == 0 || code == "0"
        if (!isZero) {
            throw FileSourceFailure(
                "天翼云盘接口报错（res_code=${ModuleJson.str(code)}）：" +
                    ModuleJson.str(json.opt("res_message"))
            )
        }
    }

    override fun list(path: String?): List<FileEntry> {
        val folderId = path ?: "-11"
        val entries = ArrayList<FileEntry>()
        var page = 1
        while (page <= 30) {
            val url = "https://cloud.189.cn/api/open/file/listFiles.action?" +
                queryString(
                    listOf(
                        "folderId" to folderId,
                        "pageNum" to page.toString(),
                        "pageSize" to "60",
                        "mediaType" to "0",
                        "orderBy" to "1",
                        "descending" to "true",
                    )
                )
            val json = jsonRequest(url, headers = headers)
            check(json)
            val ao = json.optJSONObject("fileListAO")
                ?: throw FileSourceFailure(
                    "天翼云盘返回结构异常（原始返回：" +
                        "${excerptText(serializeJSON(json))}）"
                )
            ao.optJSONArray("folderList")?.let { folders ->
                for (i in 0 until folders.length()) {
                    val row = folders.optJSONObject(i) ?: continue
                    entries.add(
                        FileEntry(
                            name = ModuleJson.str(row.opt("name")),
                            href = ModuleJson.str(row.opt("id")),
                            isDirectory = true,
                        )
                    )
                }
            }
            var fileCount = 0
            ao.optJSONArray("fileList")?.let { files ->
                fileCount = files.length()
                for (i in 0 until files.length()) {
                    val row = files.optJSONObject(i) ?: continue
                    entries.add(
                        FileEntry(
                            name = ModuleJson.str(row.opt("name")),
                            href = ModuleJson.str(row.opt("id")),
                            isDirectory = false,
                            size = ModuleJson.long(row.opt("size")),
                        )
                    )
                }
            }
            if (fileCount < 60) break
            page++
        }
        return sortFileEntries(entries)
    }

    override fun target(entry: FileEntry): FilePlayTarget {
        val url = "https://cloud.189.cn/api/open/file/" +
            "getFileDownloadUrl.action?" +
            queryString(listOf("fileId" to entry.href))
        val json = jsonRequest(url, headers = headers)
        check(json)
        var download = ModuleJson.str(json.opt("fileDownloadUrl"))
        if (download.isEmpty()) {
            val infoUrl = "https://cloud.189.cn/api/portal/" +
                "getFileInfo.action?" +
                queryString(listOf("fileId" to entry.href))
            val info = jsonRequest(infoUrl, headers = headers)
            check(info)
            download = ModuleJson.str(info.opt("downloadUrl"))
            if (download.startsWith("//")) download = "https:$download"
        }
        if (download.isEmpty()) {
            throw FileSourceFailure(
                "天翼云盘没有返回下载地址（原始返回：" +
                    "${excerptText(serializeJSON(json))}）"
            )
        }
        return FilePlayTarget(download)
    }

    override fun progressKey(entry: FileEntry): String =
        "src:${source.id}:189:${entry.href}"
}

// MARK: - 中国移动云盘原生（实验）

/**
 * 中国移动云盘原生客户端（实验性，未经真实账号验证）：按 OpenList
 * 官方驱动 drivers/139 的 personal_new 形态实现，逐项对齐 iOS
 * MobileSourceClient / Dart MobileSourceClient——先查路由节点
 * （qryRoutePolicy），再在该节点上调 /file/list 与
 * /file/getDownloadUrl；请求体明文 JSON，鉴权靠
 * Authorization: Basic <令牌> + Mcloud-Sign 签名头（calSign：
 * encodeURIComponent → 字符排序 → base64 后与时间戳+随机串一起
 * 三轮 MD5）。令牌本体是 yun.139.com 下名为 authorization 的
 * Cookie 值（base64，解码后冒号分段、第二段是账号名）。
 */
class MobileSourceClient(private val source: FileSource) : FileSourceClient {

    /** 凭据是整段 Cookie 串时，抠其中名为 authorization 的一项。 */
    private val cookieToken: String?
        get() {
            val value = source.credential
            if (!value.contains("=")) return null
            for (part in value.split(";")) {
                val cut = part.indexOf('=')
                if (cut < 0) continue
                val name = part.substring(0, cut).trim().lowercase()
                if (name == "authorization") {
                    val token = part.substring(cut + 1).trim()
                    if (token.isNotEmpty()) return token
                }
            }
            return null
        }

    /** 实际令牌：去掉可能带上的 "Basic " 前缀。 */
    val token: String
        get() {
            var value = (cookieToken ?: source.credential).trim()
            if (value.lowercase().startsWith("basic ")) {
                value = value.substring(6).trim()
            }
            return value
        }

    /** 从令牌解出账号名（base64 解码后冒号分段，第二段是账号）。 */
    private val account: String?
        get() {
            var normalized = token
            val remainder = normalized.length % 4
            if (remainder != 0) {
                normalized += "=".repeat(4 - remainder)
            }
            val data = runCatching {
                Base64.decode(normalized, Base64.DEFAULT)
            }.getOrNull() ?: return null
            // 非 UTF-8 字节以替换字符继续拆分（同 iOS allowMalformed）
            val decoded = String(data, Charsets.UTF_8)
            val splits = decoded.split(":")
            if (splits.size >= 3 && splits[1].isNotEmpty()) {
                return splits[1]
            }
            return null
        }

    /** 带 Mcloud-Sign 的 POST：body 是已规范序列化的字符串（签它、发它）。 */
    private fun signedPost(url: String, body: String, route: Boolean): JSONObject {
        val ts = timestamp()
        val randStr = randomString(16)
        val sign = "$ts,$randStr,${calSign(body, ts, randStr)}"
        val headers = if (route) {
            mapOf(
                "Accept" to "application/json, text/plain, */*",
                "CMS-DEVICE" to "default",
                "Authorization" to "Basic $token",
                "mcloud-channel" to "1000101",
                "mcloud-client" to "10701",
                "mcloud-sign" to sign,
                "mcloud-version" to "7.14.0",
                "Origin" to "https://yun.139.com",
                "Referer" to "https://yun.139.com/w/",
                "x-DeviceInfo" to
                    "||9|7.14.0|chrome|120.0.0.0|||windows 10||zh-CN|||",
                "x-huawei-channelSrc" to "10000034",
                "x-inner-ntwk" to "2",
                "x-m4c-caller" to "PC",
                "x-m4c-src" to "10002",
                "x-SvcType" to "1",
                "Inner-Hcy-Router-Https" to "1",
                "User-Agent" to BROWSER_USER_AGENT,
            )
        } else {
            mapOf(
                "Accept" to "application/json, text/plain, */*",
                "Authorization" to "Basic $token",
                "Caller" to "web",
                "Cms-Device" to "default",
                "Mcloud-Channel" to "1000101",
                "Mcloud-Client" to "10701",
                "Mcloud-Route" to "001",
                "Mcloud-Sign" to sign,
                "Mcloud-Version" to "7.14.0",
                "x-DeviceInfo" to
                    "||9|7.14.0|chrome|120.0.0.0|||windows 10||zh-CN|||",
                "x-huawei-channelSrc" to "10000034",
                "x-inner-ntwk" to "2",
                "x-m4c-caller" to "PC",
                "x-m4c-src" to "10002",
                "x-SvcType" to "1",
                "X-Yun-Api-Version" to "v1",
                "X-Yun-App-Channel" to "10000034",
                "X-Yun-Channel-Source" to "10000034",
                "X-Yun-Client-Info" to
                    "||9|7.14.0|chrome|120.0.0.0|||windows 10||" +
                    "zh-CN|||dW5kZWZpbmVk||",
                "X-Yun-Module-Type" to "100",
                "X-Yun-Svc-Type" to "1",
                "User-Agent" to BROWSER_USER_AGENT,
            )
        }
        return jsonRequest(
            url, method = "POST", headers = headers,
            body = body.toByteArray(Charsets.UTF_8),
        )
    }

    /**
     * 查账号专属的个人云节点：取路由策略里 modName 为 personal 的
     * httpsUrl。查询失败不拦路，回退默认节点继续（对齐 iOS/Dart）。
     */
    private fun resolveHost(): String {
        val currentToken = token
        synchronized(hostCache) {
            hostCache[currentToken]?.let { return it }
        }
        var host = DEFAULT_HOST
        account?.let { accountName ->
            val body = canonicalJson(
                mapOf(
                    "userInfo" to mapOf(
                        "userType" to 1,
                        "accountType" to 1,
                        "accountName" to accountName,
                    ),
                    "modAddrType" to 1,
                )
            )
            val json = runCatching {
                signedPost(ROUTE_URL, body, route = true)
                    .also { check(it) }
            }.getOrNull()
            val policies = json?.optJSONObject("data")
                ?.optJSONArray("routePolicyList")
            if (policies != null) {
                for (i in 0 until policies.length()) {
                    val item = policies.optJSONObject(i) ?: continue
                    if (ModuleJson.str(item.opt("modName")) != "personal") {
                        continue
                    }
                    var url = ModuleJson.str(item.opt("httpsUrl"))
                    while (url.endsWith("/")) url = url.dropLast(1)
                    if (url.isNotEmpty()) host = url
                }
            }
        }
        synchronized(hostCache) { hostCache[currentToken] = host }
        return host
    }

    private fun personalPost(path: String, body: Map<String, Any>): JSONObject =
        signedPost(resolveHost() + path, canonicalJson(body), route = false)

    private fun check(json: JSONObject) {
        // 严格布尔判定，对齐 Dart 的 json['success'] == true：
        // JSON 数字 1 不等于 true（org.json 区分 Boolean/Number）
        val ok = json.opt("success") == true ||
            (json.opt("code") as? Number)?.toInt() == 0 ||
            json.opt("code") == "0"
        if (!ok) {
            val message = ModuleJson.str(json.opt("message"))
                .ifEmpty { ModuleJson.str(json.opt("msg")) }
            throw FileSourceFailure(
                "中国移动云盘接口报错：$message（原始返回：" +
                    "${excerptText(serializeJSON(json))}）"
            )
        }
    }

    override fun list(path: String?): List<FileEntry> {
        val parentId = if (path.isNullOrEmpty()) "/" else path
        val entries = ArrayList<FileEntry>()
        var cursor = ""
        repeat(200) {
            val json = personalPost(
                "/file/list",
                mapOf(
                    "imageThumbnailStyleList" to listOf("Small", "Large"),
                    "orderBy" to "updated_at",
                    "orderDirection" to "DESC",
                    "pageInfo" to mapOf(
                        "pageCursor" to cursor,
                        "pageSize" to 100,
                    ),
                    "parentFileId" to parentId,
                ),
            )
            check(json)
            val data = json.optJSONObject("data")
            val items = data?.optJSONArray("items")
                ?: throw FileSourceFailure(
                    "中国移动云盘返回结构异常（原始返回：" +
                        "${excerptText(serializeJSON(json))}）"
                )
            for (i in 0 until items.length()) {
                val row = items.optJSONObject(i) ?: continue
                entries.add(
                    FileEntry(
                        name = ModuleJson.str(row.opt("name")),
                        href = ModuleJson.str(row.opt("fileId")),
                        isDirectory =
                            ModuleJson.str(row.opt("type")) == "folder",
                        size = ModuleJson.long(row.opt("size")),
                    )
                )
            }
            val next = data?.optString("nextPageCursor", "") ?: ""
            if (next.isEmpty()) return sortFileEntries(entries)
            cursor = next
        }
        return sortFileEntries(entries)
    }

    override fun target(entry: FileEntry): FilePlayTarget {
        val json = personalPost(
            "/file/getDownloadUrl",
            mapOf("fileId" to entry.href),
        )
        check(json)
        val data = json.optJSONObject("data")
        var url = ""
        if (data != null) {
            val cdnUrl = ModuleJson.str(data.opt("cdnUrl"))
            url = if (data.opt("cdnSwitch") == true && cdnUrl.isNotEmpty()) {
                cdnUrl
            } else {
                ModuleJson.str(data.opt("url"))
            }
        }
        if (url.isEmpty()) {
            throw FileSourceFailure(
                "中国移动云盘没有返回下载地址（原始返回：" +
                    "${excerptText(serializeJSON(json))}）"
            )
        }
        return FilePlayTarget(url)
    }

    override fun progressKey(entry: FileEntry): String =
        "src:${source.id}:139:${entry.href}"

    companion object {
        private const val DEFAULT_HOST = "https://personal-kd-njs.yun.139.com"
        private const val ROUTE_URL =
            "https://user-njs.yun.139.com/user/route/qryRoutePolicy"

        /** 按令牌缓存路由下发的个人云节点。 */
        private val hostCache = HashMap<String, String>()

        fun md5Hex(input: String): String =
            MessageDigest.getInstance("MD5")
                .digest(input.toByteArray(Charsets.UTF_8))
                .joinToString("") { "%02x".format(it) }

        /**
         * JS 语义的 encodeURIComponent：只保留 A-Za-z0-9 与
         * - _ . ! ~ * ' ( )，其余字节一律 %XX（大写十六进制）。
         */
        fun encodeURIComponent(input: String): String {
            val out = StringBuilder()
            for (byte in input.toByteArray(Charsets.UTF_8)) {
                val c = byte.toInt() and 0xFF
                val unreserved =
                    c in 0x41..0x5A || c in 0x61..0x7A || c in 0x30..0x39 ||
                        c == 0x2D || c == 0x5F || c == 0x2E || c == 0x21 ||
                        c == 0x7E || c == 0x2A || c == 0x27 || c == 0x28 ||
                        c == 0x29
                if (unreserved) {
                    out.append(c.toChar())
                } else {
                    out.append("%%%02X".format(c))
                }
            }
            return out.toString()
        }

        /**
         * calSign：body 先 encodeURIComponent、字符排序、整体 base64，
         * MD5 后拼 "ts:randStr" 的 MD5，拼接串再 MD5 转大写。
         */
        fun calSign(body: String, ts: String, randStr: String): String {
            val sorted = encodeURIComponent(body).toCharArray()
                .sorted().joinToString("")
            val b64 = Base64.encodeToString(
                sorted.toByteArray(Charsets.UTF_8), Base64.NO_WRAP,
            )
            val res = md5Hex(b64) + md5Hex("$ts:$randStr")
            return md5Hex(res).uppercase()
        }

        fun timestamp(): String =
            SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US)
                .format(Date())

        fun randomString(length: Int): String {
            val charset =
                "0123456789abcdefghijklmnopqrstuvwxyz" +
                    "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            val random = SecureRandom()
            return buildString {
                repeat(length) {
                    append(charset[random.nextInt(charset.length)])
                }
            }
        }

        /**
         * 请求体的规范序列化：对象键字典序递归排序、紧凑输出，
         * 与 Go encoding/json 对 map 的输出一致（对齐 Dart
         * _canonicalJson）；签名与实际发送共用同一份字符串。
         */
        fun canonicalJson(value: Any?): String = when (value) {
            null, JSONObject.NULL -> "null"
            is String -> escapeJsonString(value)
            is Boolean -> if (value) "true" else "false"
            is Number -> {
                val double = value.toDouble()
                if (double == Math.floor(double) &&
                    Math.abs(double) < 1e15
                ) {
                    double.toLong().toString()
                } else {
                    double.toString()
                }
            }
            is List<*> -> value.joinToString(",", "[", "]") {
                canonicalJson(it)
            }
            is JSONArray -> (0 until value.length())
                .joinToString(",", "[", "]") { canonicalJson(value.opt(it)) }
            is Map<*, *> -> {
                val keys = value.keys.map { it.toString() }.sorted()
                keys.joinToString(",", "{", "}") { key ->
                    "${escapeJsonString(key)}:${canonicalJson(value[key])}"
                }
            }
            is JSONObject -> {
                val keys = value.keys().asSequence().toList().sorted()
                keys.joinToString(",", "{", "}") { key ->
                    "${escapeJsonString(key)}:" +
                        canonicalJson(value.opt(key))
                }
            }
            else -> escapeJsonString(value.toString())
        }

        /** Dart jsonEncode 的字符串转义：非 ASCII 原样输出。 */
        fun escapeJsonString(text: String): String {
            val out = StringBuilder("\"")
            for (ch in text) {
                when (ch) {
                    '"' -> out.append("\\\"")
                    '\\' -> out.append("\\\\")
                    '\n' -> out.append("\\n")
                    '\r' -> out.append("\\r")
                    '\t' -> out.append("\\t")
                    '\b' -> out.append("\\b")
                    '\u000C' -> out.append("\\f")
                    else -> if (ch.code < 0x20) {
                        out.append("\\u%04x".format(ch.code))
                    } else {
                        out.append(ch)
                    }
                }
            }
            return out.append('"').toString()
        }
    }
}

// MARK: - 夸克网盘原生（实验）

/**
 * 夸克网盘原生客户端（实验性，未经真实账号验证）：按 OpenList 公开
 * 驱动 drivers/quark_uc 的 Quark 配置逐项核对实现——接口基址
 * https://drive.quark.cn/1/clouddrive，全部请求带 pr=ucpro&fr=pc
 * 查询与 Cookie / Referer 头；列目录 GET /file/sort（pdir_fid
 * 分页，根 fid 为 "0"，条目 file 为 false 即文件夹，页数按
 * metadata._total 走完）；取址 POST /file/download。
 * 播放/下载地址必须带 Cookie + Referer + 桌面端 UA 才能打开，
 * FilePlayTarget.headers 三样带齐（逐项对齐 iOS QuarkSourceClient）。
 */
class QuarkSourceClient(private val source: FileSource) : FileSourceClient {

    private val headers: Map<String, String>
        get() = mapOf(
            "Cookie" to source.credential,
            "Referer" to "https://pan.quark.cn",
            "Accept" to "application/json, text/plain, */*",
        )

    private fun apiURL(
        path: String,
        extra: List<Pair<String, String>> = emptyList(),
    ): String = API_BASE + path + "?" + queryString(
        listOf("pr" to "ucpro", "fr" to "pc") + extra
    )

    /** 响应信封校验（同驱动 Resp：status >= 400 或 code != 0 即报错）。 */
    private fun check(json: JSONObject) {
        val status = (json.opt("status") as? Number)?.toInt() ?: 0
        val code = (json.opt("code") as? Number)?.toInt() ?: 0
        if (status >= 400 || code != 0) {
            throw FileSourceFailure(
                "夸克网盘接口报错：" +
                    "${ModuleJson.str(json.opt("message"))}（原始返回：" +
                    "${excerptText(serializeJSON(json))}）"
            )
        }
    }

    override fun list(path: String?): List<FileEntry> {
        val parent = if (path.isNullOrEmpty()) "0" else path
        val entries = ArrayList<FileEntry>()
        var page = 1
        while (page <= 100) {
            val json = jsonRequest(
                apiURL(
                    "/file/sort",
                    listOf(
                        "pdir_fid" to parent,
                        "_page" to page.toString(),
                        "_size" to "100",
                        "_fetch_total" to "1",
                        "fetch_all_file" to "1",
                        "fetch_risk_file_name" to "1",
                    ),
                ),
                headers = headers,
            )
            check(json)
            val list = json.optJSONObject("data")?.optJSONArray("list")
                ?: throw FileSourceFailure(
                    "夸克网盘返回结构异常（原始返回：" +
                        "${excerptText(serializeJSON(json))}）"
                )
            for (i in 0 until list.length()) {
                val row = list.optJSONObject(i) ?: continue
                val isFile = row.opt("file") == true
                entries.add(
                    FileEntry(
                        name = unescapeHTML(
                            ModuleJson.str(row.opt("file_name"))
                        ),
                        href = ModuleJson.str(row.opt("fid")),
                        isDirectory = !isFile,
                        size = ModuleJson.long(row.opt("size")),
                    )
                )
            }
            val total = (json.optJSONObject("metadata")
                ?.opt("_total") as? Number)?.toInt() ?: 0
            if (total > 0 && page * 100 >= total) break
            if (list.length() < 100) break
            page++
        }
        return sortFileEntries(entries)
    }

    override fun target(entry: FileEntry): FilePlayTarget {
        val body = JSONObject()
            .put("fids", JSONArray().put(entry.href))
            .toString().toByteArray(Charsets.UTF_8)
        val json = jsonRequest(
            apiURL("/file/download"),
            method = "POST", headers = headers, body = body,
        )
        check(json)
        val first = json.optJSONArray("data")?.optJSONObject(0)
        val download = ModuleJson.str(first?.opt("download_url"))
        if (download.isEmpty()) {
            throw FileSourceFailure(
                "夸克网盘没有返回下载地址（原始返回：" +
                    "${excerptText(serializeJSON(json))}）"
            )
        }
        return FilePlayTarget(
            download,
            mapOf(
                "Cookie" to source.credential,
                "Referer" to "https://pan.quark.cn",
                "User-Agent" to USER_AGENT,
            ),
        )
    }

    override fun progressKey(entry: FileEntry): String =
        "src:${source.id}:quark:${entry.href}"

    companion object {
        private const val API_BASE = "https://drive.quark.cn/1/clouddrive"
        private const val USER_AGENT =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) quark-cloud-drive/2.5.20 " +
                "Chrome/100.0.4896.160 Electron/18.3.5.4-b478491100 " +
                "Safari/537.36 Channel/pckk_other_ch"

        /** 文件名 HTML 反转义（驱动对 file_name 做 html.UnescapeString）。 */
        fun unescapeHTML(text: String): String = text
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace("&#39;", "'")
            .replace("&apos;", "'")
            .replace("&amp;", "&")
    }
}
