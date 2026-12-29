package com.lvguo.video.data

import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build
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
 * - 记录类只读：状态/历史/收藏/进度/源状态；
 *   515 界面/设置/源管理受控写（白名单，记录类/
 *   凭据/青少年/18+ 不开放），不暴露账号凭据。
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
    // 515 界面/设置/源管理受控（记录类不开放写）：
    // AppState 注入白名单映射，MCP 层不耦合 UI 类型
    @Volatile private var uiProvider: () -> JSONObject =
        { JSONObject() }
    @Volatile private var uiApplier: (JSONObject) -> JSONObject =
        { JSONObject().put("ok", false) }
    @Volatile private var sourceAction:
        (String, String, String) -> JSONObject =
        { _, _, _ -> JSONObject().put("ok", false) }

    // 安全：鉴权失败限速（1 分钟 10 次失败锁 5 分钟）
    @Volatile private var authFailWindowStart = 0L
    @Volatile private var authFailCount = 0
    @Volatile private var authLockedUntil = 0L
    // 安全：写操作留痕（最近 50 条）+ 界面快照回滚
    private val opTrace = ArrayDeque<JSONObject>()
    @Volatile private var lastUiSnapshot: JSONObject? = null
    @Volatile private var platformProvider: () -> String = { "android" }
    @Volatile private var appContext: Context? = null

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
        ui: () -> JSONObject = { JSONObject() },
        uiApply: (JSONObject) -> JSONObject =
            { JSONObject().put("ok", false) },
        sourceAct: (String, String, String) -> JSONObject =
            { _, _, _ -> JSONObject().put("ok", false) },
        platform: () -> String = { "android" },
    ) {
        historyProvider = history
        sourcesProvider = sources
        currentSourceProvider = currentSource
        versionProvider = version
        uiProvider = ui
        uiApplier = uiApply
        sourceAction = sourceAct
        platformProvider = platform
        appContext = context.applicationContext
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
                val nowMs = System.currentTimeMillis()
                if (nowMs < authLockedUntil) {
                    respond(socket, 429, errorJson(null, -32001, "rate limited"))
                    return
                }
                if (!authorized(headers)) {
                    synchronized(this@McpServer) {
                        if (nowMs - authFailWindowStart > 60_000) {
                            authFailWindowStart = nowMs
                            authFailCount = 0
                        }
                        authFailCount++
                        if (authFailCount >= 10) {
                            authLockedUntil = nowMs + 300_000
                            authFailCount = 0
                        }
                    }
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
                val rpcMethod = request.optString("method")
                if (rpcMethod.startsWith("notifications/")) {
                    respond(socket, 202, "")
                } else {
                    respond(socket, 200, handleRpc(request))
                }
            }
        }
    }


    /** 516 安全中继共用分发：本地回环与手机主动
     * 轮询中继走同一 JSON-RPC 处理，工具口径一致。 */
    fun handleRpc(request: JSONObject): String {
        val id = if (request.has("id")) request.opt("id") else null
        val rpcMethod = request.optString("method")
        val params = request.optJSONObject("params") ?: JSONObject()
        return when (rpcMethod) {
            "initialize" -> resultJson(id, JSONObject()
                .put("protocolVersion", "2025-03-26")
                .put("capabilities", JSONObject()
                    .put("tools", JSONObject()))
                .put("serverInfo", JSONObject()
                    .put("name", "lvguo-" + platformProvider())
                    .put("version", versionProvider())
                    .put("platform", platformProvider())))
            "ping" -> resultJson(id, JSONObject())
            "tools/list" -> resultJson(id, JSONObject()
                .put("tools", toolsList()))
            "tools/call" -> {
                val name = params.optString("name")
                val args = params.optJSONObject("arguments")
                    ?: JSONObject()
                val result = callTool(name, args)
                if (result == null) {
                    errorJson(id, -32602, "unknown tool: $name")
                } else {
                    resultJson(id, result)
                }
            }
            else -> errorJson(
                id, -32601, "method not found: $rpcMethod",
            )
        }
    }

    /** 设备信息只读：型号/系统/形态/应用版本，
     * 不取串号/IMEI/位置/通讯录/照片。 */
    private fun deviceJson(): JSONObject {
        val ctx = appContext
        val uiMode = (ctx?.getSystemService(Context.UI_MODE_SERVICE)
            as? UiModeManager)?.currentModeType
        val form = when {
            uiMode == Configuration.UI_MODE_TYPE_TELEVISION -> "tv"
            (ctx?.resources?.configuration
                ?.smallestScreenWidthDp ?: 0) >= 600 -> "pad"
            else -> "phone"
        }
        return JSONObject()
            .put("manufacturer", Build.MANUFACTURER ?: "")
            .put("model", Build.MODEL ?: "")
            .put("brand", Build.BRAND ?: "")
            .put("os", "Android " + (Build.VERSION.RELEASE ?: ""))
            .put("sdkInt", Build.VERSION.SDK_INT)
            .put("form", form)
            .put("platform", platformProvider())
            .put("appVersion", versionProvider())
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
                "lvguo_device",
                "设备信息只读：型号/系统/形态/应用版本（无串号位置）",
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
            .put(tool(
                "lvguo_ui_get",
                "界面/设置当前值（布局/分组/入口显示隐藏/外观/播放设置）",
                JSONObject(),
            ))
            .put(tool(
                "lvguo_ui_set",
                "界面调整受控写：patch 对象只含白名单字段，" +
                    "记录类/凭据/青少年/18+ 不开放",
                JSONObject().put("patch", JSONObject()
                    .put("type", "object")
                    .put("description", "字段名到新值")),
            ))
            .put(tool(
                "lvguo_source_set_current",
                "设当前源（18+ 源拒绝，须应用内过密码门）",
                JSONObject().put("id", JSONObject()
                    .put("type", "string")),
            ))
            .put(tool(
                "lvguo_source_set_enabled",
                "启停源（启用 18+ 源拒绝，停用允许）",
                JSONObject()
                    .put("id", JSONObject().put("type", "string"))
                    .put("enabled", JSONObject()
                        .put("type", "boolean")),
            ))
            .put(tool(
                "lvguo_ops",
                "MCP 写操作留痕（最近 50 条，只读）",
                JSONObject(),
            ))
            .put(tool(
                "lvguo_rollback",
                "回滚上一次界面调整到改前快照",
                JSONObject(),
            ))
            .put(tool(
                "lvguo_layout_snapshot",
                "布局快照只读：屏幕尺寸/形态/版本，发布前自查挤压",
                JSONObject(),
            ))
            .put(tool(
                "lvguo_home_mode_set",
                "首页形态：feed 推荐流 / grid 网格（按源存）",
                JSONObject()
                    .put("id", JSONObject().put("type", "string"))
                    .put("mode", JSONObject()
                        .put("type", "string")
                        .put("enum", JSONArray()
                            .put("feed").put("grid"))),
            ))
    }

    /** 18+ 源条目不进 MCP 结果（隔离口径同界面）。 */
    private fun visibleHistory(): List<HistoryEntry> {
        val adult = sourcesProvider()
            .filter { it.adult }.map { it.id }.toSet()
        return historyProvider().filter { it.source !in adult }
    }

    private fun callTool(name: String, args: JSONObject): JSONObject? {
        val payload: JSONObject = when (name) {
            "lvguo_status" -> {
                val entries = visibleHistory()
                JSONObject()
                    .put("version", versionProvider())
                    .put("platform", platformProvider())
                    .put("currentSource", currentSourceProvider())
                    .put("historyCount", entries.size)
                    .put("favoriteCount",
                        entries.count { it.favorite })
                    .put("sourceCount", sourcesProvider().size)
                    .put("device", deviceJson())
            }
            "lvguo_device" -> deviceJson()
            "lvguo_layout_snapshot" -> {
                val dm = appContext?.resources?.displayMetrics
                val cfg = appContext?.resources?.configuration
                JSONObject()
                    .put("version", versionProvider())
                    .put("platform", platformProvider())
                    .put("screenWidthDp", cfg?.screenWidthDp ?: 0)
                    .put("screenHeightDp", cfg?.screenHeightDp ?: 0)
                    .put("densityDpi", dm?.densityDpi ?: 0)
                    .put("widthPx", dm?.widthPixels ?: 0)
                    .put("heightPx", dm?.heightPixels ?: 0)
                    .put("homeLayout", "tv-preview-v4-grid5")
                    .put("device", deviceJson())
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
            "lvguo_ui_get" -> uiProvider()
            "lvguo_ui_set" -> {
                val before = uiProvider()
                val patch = args.optJSONObject("patch")
                    ?: JSONObject()
                val result = uiApplier(patch)
                if (result.optBoolean("ok")) {
                    lastUiSnapshot = before
                    traceOp("ui_set", patch.toString())
                }
                result
            }
            "lvguo_ops" -> JSONObject().put(
                "items",
                JSONArray().also { arr ->
                    synchronized(opTrace) {
                        opTrace.forEach { arr.put(it) }
                    }
                },
            )
            "lvguo_rollback" -> {
                val snapshot = lastUiSnapshot
                if (snapshot == null) {
                    JSONObject().put("ok", false)
                        .put("error", "no snapshot")
                } else {
                    val current = uiProvider()
                    val result = uiApplier(snapshot)
                    if (result.optBoolean("ok")) {
                        lastUiSnapshot = current
                        traceOp("rollback", "")
                    }
                    result
                }
            }
            "lvguo_source_set_current" -> sourceAction(
                "setCurrent", args.optString("id"), "",
            ).also { traceOp("source_set_current", args.optString("id")) }
            "lvguo_source_set_enabled" -> sourceAction(
                "setEnabled", args.optString("id"),
                args.optBoolean("enabled").toString(),
            ).also {
                traceOp("source_set_enabled", args.optString("id"))
            }
            "lvguo_home_mode_set" -> sourceAction(
                "homeMode", args.optString("id"),
                args.optString("mode"),
            ).also { traceOp("home_mode_set", args.optString("id")) }
            else -> return null
        }
        return JSONObject()
            .put("content", JSONArray().put(JSONObject()
                .put("type", "text")
                .put("text", payload.toString())))
            .put("structuredContent", payload)
            .put("isError", false)
    }

    private fun traceOp(op: String, detail: String) {
        synchronized(opTrace) {
            opTrace.addLast(JSONObject()
                .put("at", System.currentTimeMillis())
                .put("op", op)
                .put("detail", detail.take(512)))
            while (opTrace.size > 50) opTrace.removeFirst()
        }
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
            429 -> "Too Many Requests"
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
