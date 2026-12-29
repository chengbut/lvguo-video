package com.lvguo.video.data

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors

/**
 * 514 本地 MCP 服务（配置全内置，老板零手动填写）：
 * - 只绑 127.0.0.1:18765，局域网/公网一律够不到；
 *   黄豆接入走 adb forward / 同机回环。
 * - 鉴权令牌首次启动自动生成（SecureRandom 32 字节），
 *   存本机 SharedPreferences，不进日记/界面/同步。
 * - 只读工具：状态/历史/收藏/进度/源状态，
 *   不暴露账号凭据、不提供写操作。
 * - 协议：MCP Streamable HTTP 子集（JSON-RPC 2.0，
 *   initialize / ping / tools/list / tools/call）。
 */
object McpServer {
    const val PORT = 18765
    private const val PREFS_NAME = "lvguo_data"
    private const val KEY_TOKEN = "mcp_token"
    private const val MAX_BODY = 64 * 1024

    /** 一行源状态（AppState 注入，避免 MCP 层耦合模块层）。 */
    data class SourceRow(
        val id: String,
        val name: String,
        val version: String,
        val enabled: Boolean,
        val current: Boolean,
        val adult: Boolean,
    )

    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile private var token: String = ""
    @Volatile private var historyProvider: () -> List<HistoryEntry> =
        { emptyList() }
    @Volatile private var sourcesProvider: () -> List<SourceRow> =
        { emptyList() }
    @Volatile private var currentSourceProvider: () -> String = { "" }
    @Volatile private var versionProvider: () -> String = { "" }

    private val pool = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "lvguo-mcp").apply { isDaemon = true }
    }

    /** 内置配置启动：令牌自动生成/复用，端口固定回环。 */
    @Synchronized
    fun start(
        context: Context,
        history: () -> List<HistoryEntry>,
        sources: () -> List<SourceRow>,
        currentSource: () -> String,
        version: () -> String,
    ) {
        historyProvider = history
        sourcesProvider = sources
        currentSourceProvider = currentSource
        versionProvider = version
        if (serverSocket?.isClosed == false) return
        token = loadOrCreateToken(context)
        runCatching {
            val socket = ServerSocket(
                PORT, 16, InetAddress.getByName("127.0.0.1"),
            )
            serverSocket = socket
            pool.execute {
                while (!socket.isClosed) {
                    val client = runCatching { socket.accept() }
                        .getOrNull() ?: break
                    pool.execute { handle(client) }
                }
            }
        }.onFailure {
            Unit
        }
    }

    private fun loadOrCreateToken(context: Context): String {
        val prefs = context.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val existing = prefs.getString(KEY_TOKEN, "") ?: ""
        if (existing.length >= 32) return existing
        val bytes = ByteArray(32)
        SecureRandom().nextBytes(bytes)
        val created = bytes.joinToString("") { "%02x".format(it) }
        prefs.edit().putString(KEY_TOKEN, created).apply()
        return created
    }

    private fun authorized(headers: Map<String, String>): Boolean {
        if (token.isEmpty()) return false
        val bearer = headers["authorization"]
            ?.removePrefix("Bearer ")?.trim() ?: ""
        val header = headers["x-mcp-token"]?.trim() ?: ""
        val presented = bearer.ifEmpty { header }
        if (presented.isEmpty()) return false
        return MessageDigest.isEqual(
            presented.toByteArray(Charsets.UTF_8),
            token.toByteArray(Charsets.UTF_8),
        )
    }

    private fun handle(client: Socket) {
        client.use { socket ->
            runCatching {
                socket.soTimeout = 15_000
                // 头按 ISO-8859-1 读、体按字节数读再 UTF-8 解：
                // 中文剧名查询时 content-length 是字节数，
                // 按字符数读会多等超时（514 审计修）
                val rawIn = socket.getInputStream()
                fun readHeaderLine(): String? {
                    val buf = java.io.ByteArrayOutputStream()
                    while (true) {
                        val b = rawIn.read()
                        if (b < 0) return if (buf.size() == 0) null
                            else buf.toString("ISO-8859-1")
                        if (b == '\n'.code) break
                        if (b != '\r'.code) buf.write(b)
                        if (buf.size() > 8192) break
                    }
                    return buf.toString("ISO-8859-1")
                }
                val requestLine = readHeaderLine() ?: return
                val headers = HashMap<String, String>()
                while (true) {
                    val line = readHeaderLine() ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0) {
                        headers[line.substring(0, colon)
                            .trim().lowercase()] =
                            line.substring(colon + 1).trim()
                    }
                }
                val parts = requestLine.split(' ')
                if (parts.size < 2) {
                    respond(socket, 400, errorJson(null, -32700, "bad request"))
                    return
                }
                val method = parts[0]
                val path = parts[1].substringBefore('?')
                // 浏览器请求一律拒绝 + Host 只认回环（防 DNS
                // rebinding / 网页探测本机服务，514 审计修）
                if (headers.containsKey("origin")) {
                    respond(socket, 403, errorJson(null, -32001, "origin denied"))
                    return
                }
                val host = headers["host"]
                    ?.substringBefore(':')?.lowercase() ?: ""
                if (host != "127.0.0.1" && host != "localhost") {
                    respond(socket, 403, errorJson(null, -32001, "bad host"))
                    return
                }
                if (path == "/health" && method == "GET") {
                    respond(socket, 200, "{\"ok\":true,\"service\":\"lvguo-mcp\"}")
                    return
                }
                if (path != "/mcp") {
                    respond(socket, 404, errorJson(null, -32601, "not found"))
                    return
                }
                if (method != "POST") {
                    respond(socket, 405, errorJson(null, -32600, "method not allowed"))
                    return
                }
                if (!authorized(headers)) {
                    respond(socket, 401, errorJson(null, -32001, "unauthorized"))
                    return
                }
                val length = headers["content-length"]
                    ?.toIntOrNull() ?: 0
                if (length <= 0 || length > MAX_BODY) {
                    respond(socket, 413, errorJson(null, -32600, "body size"))
                    return
                }
                val buffer = ByteArray(length)
                var read = 0
                while (read < length) {
                    val n = rawIn.read(buffer, read, length - read)
                    if (n < 0) break
                    read += n
                }
                val body = String(buffer, 0, read, Charsets.UTF_8)
                val request = runCatching { JSONObject(body) }
                    .getOrNull()
                if (request == null) {
                    respond(socket, 400, errorJson(null, -32700, "parse error"))
                    return
                }
                val id = if (request.has("id")) request.opt("id") else null
                val rpcMethod = request.optString("method")
                val params = request.optJSONObject("params")
                    ?: JSONObject()
                when (rpcMethod) {
                    "initialize" -> respond(
                        socket, 200,
                        resultJson(id, JSONObject()
                            .put("protocolVersion", "2025-03-26")
                            .put("capabilities", JSONObject()
                                .put("tools", JSONObject()))
                            .put("serverInfo", JSONObject()
                                .put("name", "lvguo-android")
                                .put("version", versionProvider()))),
                    )
                    "notifications/initialized",
                    "notifications/cancelled" ->
                        respond(socket, 202, "")
                    "ping" -> respond(
                        socket, 200, resultJson(id, JSONObject()),
                    )
                    "tools/list" -> respond(
                        socket, 200,
                        resultJson(id, JSONObject()
                            .put("tools", toolsList())),
                    )
                    "tools/call" -> {
                        val name = params.optString("name")
                        val args = params.optJSONObject("arguments")
                            ?: JSONObject()
                        val result = callTool(name, args)
                        if (result == null) {
                            respond(socket, 200, errorJson(
                                id, -32602, "unknown tool: $name",
                            ))
                        } else {
                            respond(socket, 200, resultJson(id, result))
                        }
                    }
                    else -> respond(socket, 200, errorJson(
                        id, -32601, "method not found: $rpcMethod",
                    ))
                }
            }
        }
    }

    private fun toolsList(): JSONArray {
        fun tool(
            name: String,
            description: String,
            properties: JSONObject,
        ): JSONObject = JSONObject()
            .put("name", name)
            .put("description", description)
            .put("inputSchema", JSONObject()
                .put("type", "object")
                .put("properties", properties))
        val limitProp = JSONObject()
            .put("limit", JSONObject()
                .put("type", "integer")
                .put("description", "最多返回条数，默认 50，上限 200"))
        return JSONArray()
            .put(tool(
                "lvguo_status",
                "绿果状态：版本、当前源、历史/收藏计数（只读）",
                JSONObject(),
            ))
            .put(tool(
                "lvguo_history",
                "观看历史列表，按最近观看排序（只读）",
                JSONObject(limitProp.toString())
                    .put("source", JSONObject()
                        .put("type", "string")
                        .put("description", "可选，只看某个源 id")),
            ))
            .put(tool(
                "lvguo_favorites",
                "收藏列表，按收藏/观看最新时刻排序（只读）",
                JSONObject(limitProp.toString()),
            ))
            .put(tool(
                "lvguo_progress",
                "按剧名或 dramaId 查观看进度（只读）",
                JSONObject().put("query", JSONObject()
                    .put("type", "string")
                    .put("description", "剧名关键词或 dramaId")),
            ))
            .put(tool(
                "lvguo_sources",
                "已安装源状态：启用/当前/版本（只读）",
                JSONObject(),
            ))
    }

    /** 18+ 源条目不进 MCP 结果（隔离口径同界面）。 */
    private fun visibleHistory(): List<HistoryEntry> {
        val adult = sourcesProvider()
            .filter { it.adult }.map { it.id }.toSet()
        return visibleHistory().filter { it.source !in adult }
    }

    private fun callTool(name: String, args: JSONObject): JSONObject? {
        val payload: JSONObject = when (name) {
            "lvguo_status" -> {
                val entries = visibleHistory()
                JSONObject()
                    .put("version", versionProvider())
                    .put("currentSource", currentSourceProvider())
                    .put("historyCount", entries.size)
                    .put("favoriteCount",
                        entries.count { it.favorite })
                    .put("sourceCount", sourcesProvider().size)
            }
            "lvguo_history" -> {
                val limit = args.optInt("limit", 50)
                    .coerceIn(1, 200)
                val source = args.optString("source")
                val rows = visibleHistory()
                    .filter { source.isEmpty() || it.source == source }
                    .sortedByDescending { it.updatedAt }
                    .take(limit)
                JSONObject().put("items", JSONArray().also { arr ->
                    rows.forEach { arr.put(entryJson(it)) }
                })
            }
            "lvguo_favorites" -> {
                val limit = args.optInt("limit", 50)
                    .coerceIn(1, 200)
                val rows = visibleHistory()
                    .filter { it.favorite }
                    .sortedByDescending {
                        maxOf(it.updatedAt, it.favoriteUpdatedAt)
                    }
                    .take(limit)
                JSONObject().put("items", JSONArray().also { arr ->
                    rows.forEach { arr.put(entryJson(it)) }
                })
            }
            "lvguo_progress" -> {
                val query = args.optString("query").trim()
                val rows = if (query.isEmpty()) {
                    emptyList()
                } else {
                    visibleHistory().filter {
                        it.dramaId == query ||
                            it.title.contains(query, ignoreCase = true)
                    }.sortedByDescending { it.updatedAt }
                        .take(20)
                }
                JSONObject().put("items", JSONArray().also { arr ->
                    rows.forEach { arr.put(entryJson(it)) }
                })
            }
            "lvguo_sources" -> JSONObject().put(
                "items",
                JSONArray().also { arr ->
                    sourcesProvider().forEach { row ->
                        arr.put(JSONObject()
                            .put("id", row.id)
                            .put("name", row.name)
                            .put("version", row.version)
                            .put("enabled", row.enabled)
                            .put("current", row.current)
                            .put("adult", row.adult))
                    }
                },
            )
            else -> return null
        }
        return JSONObject()
            .put("content", JSONArray().put(JSONObject()
                .put("type", "text")
                .put("text", payload.toString())))
            .put("structuredContent", payload)
            .put("isError", false)
    }

    private fun entryJson(entry: HistoryEntry): JSONObject =
        JSONObject()
            .put("dramaId", entry.dramaId)
            .put("source", entry.source)
            .put("title", entry.title)
            .put("totalEpisodes", entry.totalEpisodes)
            .put("episodeIndex", entry.episodeIndex)
            .put("episodeNumber", entry.episodeNumber)
            .put("episodeLabel", entry.episodeLabel)
            .put("positionSeconds", entry.position)
            .put("durationSeconds", entry.duration)
            .put("favorite", entry.favorite)
            .put("updatedAt", entry.updatedAt)
            .put("favoriteUpdatedAt", entry.favoriteUpdatedAt)

    private fun resultJson(id: Any?, result: JSONObject): String =
        JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", id ?: JSONObject.NULL)
            .put("result", result)
            .toString()

    private fun errorJson(
        id: Any?,
        code: Int,
        message: String,
    ): String = JSONObject()
        .put("jsonrpc", "2.0")
        .put("id", id ?: JSONObject.NULL)
        .put("error", JSONObject()
            .put("code", code)
            .put("message", message))
        .toString()

    private fun respond(socket: Socket, status: Int, body: String) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val reason = when (status) {
            200 -> "OK"
            202 -> "Accepted"
            400 -> "Bad Request"
            401 -> "Unauthorized"
            403 -> "Forbidden"
            404 -> "Not Found"
            405 -> "Method Not Allowed"
            413 -> "Payload Too Large"
            else -> "Error"
        }
        val out = socket.getOutputStream()
        val head = "HTTP/1.1 $status $reason\r\n" +
            "Content-Type: application/json\r\n" +
            "Content-Length: ${bytes.size}\r\n" +
            "Connection: close\r\n\r\n"
        out.write(head.toByteArray(Charsets.UTF_8))
        out.write(bytes)
        out.flush()
    }
}
