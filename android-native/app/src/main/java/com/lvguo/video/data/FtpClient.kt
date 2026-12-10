package com.lvguo.video.data

import java.io.BufferedReader
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.URLEncoder
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlin.concurrent.thread

/**
 * FTP 客户端（对齐 iOS FtpSourceClient / Dart FtpSourceClient）：
 * 每次操作开一条新连接（USER/PASS 登录、PASV 被动模式、LIST 解析
 * Unix/DOS 两种格式），用完即断。iOS 把 ftp:// 地址交给播放器；
 * ExoPlayer 不支持 ftp://，Android 改走本地回环 HTTP 代理
 * （FtpProxy，Range → REST+RETR），流式播放与拖动都可用。
 * 全部同步阻塞，调用方放 IO 线程。
 */
class FtpSourceClient(private val source: FileSource) : FileSourceClient {

    val port: Int get() = if (source.port == 0) 21 else source.port

    val rootPath: String
        get() {
            var path = source.path.trim()
            if (path.isEmpty()) return "/"
            if (!path.startsWith("/")) path = "/$path"
            if (path.length > 1 && path.endsWith("/")) {
                path = path.dropLast(1)
            }
            return path
        }

    private fun connect(): FtpConnection = FtpConnection.connect(
        host = source.server.trim(),
        port = port,
        username = source.username,
        password = source.password,
    )

    override fun list(path: String?): List<FileEntry> {
        val dir = path ?: rootPath
        val connection = connect()
        try {
            val lines = connection.list(dir)
            return parseFtpList(lines, dir)
        } finally {
            connection.close()
        }
    }

    override fun target(entry: FileEntry): FilePlayTarget =
        FilePlayTarget(FtpProxy.urlFor(source, entry))

    override fun progressKey(entry: FileEntry): String =
        "src:${source.id}:ftp:${entry.href}"

    /** ftp:// 形式地址（iOS 同款拼装；Android 播放走代理，此处供展示/兜底）。 */
    fun playUrl(path: String): String {
        val auth = if (source.username.isNotEmpty()) {
            val user = URLEncoder.encode(source.username, "UTF-8")
                .replace("+", "%20")
            val pass = URLEncoder.encode(source.password, "UTF-8")
                .replace("+", "%20")
            "$user:$pass@"
        } else {
            ""
        }
        val portPart = if (port == 21) "" else ":$port"
        val encodedPath = "/" + path.split("/")
            .filter { it.isNotEmpty() }
            .joinToString("/") { WebDavClient.encodePathSegment(it) }
        return "ftp://$auth${source.server.trim()}$portPart$encodedPath"
    }

    /** 把文件下载到本地（PASV + RETR；供下载模块用，同 iOS download）。 */
    fun download(
        entry: FileEntry,
        destination: File,
        progress: (Long) -> Unit,
        shouldContinue: () -> Boolean = { true },
    ) {
        val connection = connect()
        try {
            connection.download(
                entry.href, destination, progress, shouldContinue,
            )
        } finally {
            connection.close()
        }
    }

    companion object {
        private val unixPattern = Regex(
            "^([bcdlps-])[\\wxsStT-]{9}\\s+\\d+\\s+\\S+\\s+\\S+\\s+" +
                "(\\d+)\\s+\\w{3}\\s+\\d{1,2}\\s+" +
                "(?:\\d{1,2}:\\d{2}|\\d{4})\\s+(.+)$"
        )
        private val dosPattern = Regex(
            "^\\d{2}-\\d{2}-\\d{2,4}\\s+\\d{1,2}:\\d{2}\\s*" +
                "(?:AM|PM)\\s+(<DIR>|\\d+)\\s+(.+)$",
            RegexOption.IGNORE_CASE,
        )

        /** 解析 LIST 输出（Unix 为主，兼 DOS；对齐 iOS/Dart parseFtpList）。 */
        fun parseFtpList(lines: List<String>, dir: String): List<FileEntry> {
            val entries = ArrayList<FileEntry>()
            for (raw in lines) {
                val line = raw.trim()
                var name: String? = null
                var isDirectory = false
                var size = 0L
                val unix = unixPattern.find(line)
                val dos = if (unix == null) dosPattern.find(line) else null
                when {
                    unix != null -> {
                        isDirectory = unix.groupValues[1] == "d"
                        size = unix.groupValues[2].toLongOrNull() ?: 0L
                        var value = unix.groupValues[3]
                        val arrow = value.indexOf(" -> ")
                        if (arrow >= 0) value = value.substring(0, arrow)
                        name = value
                    }
                    dos != null -> {
                        isDirectory =
                            dos.groupValues[1].uppercase() == "<DIR>"
                        size = dos.groupValues[1].toLongOrNull() ?: 0L
                        name = dos.groupValues[2]
                    }
                    else -> continue
                }
                val entryName = name
                if (entryName.isNullOrEmpty() ||
                    entryName == "." || entryName == ".."
                ) {
                    continue
                }
                entries.add(
                    FileEntry(
                        name = entryName,
                        href = if (dir == "/") {
                            "/$entryName"
                        } else {
                            "$dir/$entryName"
                        },
                        isDirectory = isDirectory,
                        size = size,
                    )
                )
            }
            return sortFileEntries(entries)
        }
    }
}

/**
 * FTP 控制连接（登录 + 命令）：Socket 行协议，多行响应、PASV 数据
 * 通道、25 秒响应超时（同 iOS FtpConnection 的看门狗口径；
 * Socket soTimeout 实现）。
 */
class FtpConnection private constructor(
    private val socket: Socket,
    private val reader: BufferedReader,
    private val writer: OutputStream,
    /** 控制连接的服务器地址：PASV 回 0.0.0.0 时回退用它。 */
    private val serverHost: String,
) {
    private fun readResponse(
        timeoutMs: Int = 25_000,
    ): Pair<Int, String> {
        socket.soTimeout = timeoutMs
        val first = try {
            reader.readLine()
        } catch (e: SocketTimeoutException) {
            throw FileSourceFailure("FTP 服务器响应超时")
        } catch (e: IOException) {
            throw FileSourceFailure("FTP 连接已断开")
        } ?: throw FileSourceFailure("FTP 连接已断开")
        val match = Regex("^(\\d{3})([ -])").find(first)
            ?: throw FileSourceFailure(
                "FTP 服务器响应异常：${excerptText(first)}"
            )
        val code = match.groupValues[1].toInt()
        val lines = mutableListOf(first)
        if (match.groupValues[2] == "-") {
            while (true) {
                val line = try {
                    reader.readLine()
                } catch (e: SocketTimeoutException) {
                    throw FileSourceFailure("FTP 服务器响应超时")
                } ?: throw FileSourceFailure("FTP 连接已断开")
                lines.add(line)
                if (line.startsWith("$code ")) break
            }
        }
        return code to lines.joinToString("\n")
    }

    private fun raw(command: String): Int {
        send(command)
        return readResponse().first
    }

    private fun send(command: String) {
        try {
            writer.write("$command\r\n".toByteArray(Charsets.UTF_8))
            writer.flush()
        } catch (e: IOException) {
            throw FileSourceFailure("FTP 连接已断开")
        }
    }

    private fun expect(ok: Set<Int>) {
        val (code, text) = readResponse()
        if (code !in ok) {
            throw FileSourceFailure(
                "FTP 服务器返回 $code：${excerptText(text)}"
            )
        }
    }

    /**
     * PASV 开数据连接。元组里的地址是 0.0.0.0（或 0. 开头的不可
     * 路由地址）时回退到控制连接的服务器地址——不少 NAT 后的 FTP
     * 服务器会回这种占位地址（同 iOS）。
     */
    private fun openData(): Socket {
        send("PASV")
        val (code, text) = readResponse()
        if (code != 227) {
            throw FileSourceFailure("FTP 服务器不支持被动模式（返回 $code）")
        }
        val match = Regex("\\((\\d+),(\\d+),(\\d+),(\\d+),(\\d+),(\\d+)\\)")
            .find(text)
            ?: throw FileSourceFailure(
                "FTP 被动模式响应无法解析：${excerptText(text)}"
            )
        fun group(index: Int): Int =
            match.groupValues[index].toIntOrNull() ?: 0
        var dataHost = listOf(group(1), group(2), group(3), group(4))
            .joinToString(".")
        if (dataHost == "0.0.0.0" || dataHost.startsWith("0.")) {
            dataHost = serverHost
        }
        val dataPort = group(5) * 256 + group(6)
        if (dataPort !in 1..65535) {
            throw FileSourceFailure("FTP 数据端口无效")
        }
        val dataSocket = Socket()
        try {
            dataSocket.connect(InetSocketAddress(dataHost, dataPort), 20_000)
        } catch (e: SocketTimeoutException) {
            throw FileSourceFailure("连接 FTP 服务器超时，请检查主机和网络")
        } catch (e: IOException) {
            throw FileSourceFailure("连不上 FTP 服务器，请检查主机和网络")
        }
        // 数据空闲超时（同 iOS 25 秒看门狗）：无新数据即作废
        dataSocket.soTimeout = 25_000
        return dataSocket
    }

    fun list(dir: String): List<String> {
        val data = openData()
        try {
            send("LIST $dir")
            val (prelim, prelimText) = readResponse()
            if (prelim !in listOf(150, 125, 226, 250)) {
                throw FileSourceFailure(
                    "FTP 列目录失败（$prelim）：${excerptText(prelimText)}"
                )
            }
            val bytes = try {
                data.getInputStream().readBytes()
            } catch (e: SocketTimeoutException) {
                throw FileSourceFailure("FTP 数据传输超时")
            }
            if (prelim == 150 || prelim == 125) {
                val (done, doneText) = readResponse()
                if (done !in listOf(226, 250)) {
                    throw FileSourceFailure(
                        "FTP 列目录未完成（$done）：${excerptText(doneText)}"
                    )
                }
            }
            val text = String(bytes, Charsets.UTF_8)
            return text.split("\n").map { it.removeSuffix("\r") }
        } finally {
            runCatching { data.close() }
        }
    }

    fun download(
        path: String,
        destination: File,
        progress: (Long) -> Unit,
        shouldContinue: () -> Boolean = { true },
    ) {
        streamTo(path, offset = 0L) { input, _ ->
            var written = 0L
            try {
                FileOutputStream(destination).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (!shouldContinue()) {
                            throw FtpCancelledException()
                        }
                        val read = input.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        written += read
                        progress(written)
                    }
                }
            } catch (e: FtpCancelledException) {
                throw e
            } catch (e: IOException) {
                throw FileSourceFailure("本地文件写入失败")
            }
        }
    }

    /**
     * RETR 流式读取：offset > 0 时先 REST（服务器拒绝则从头读并
     * 跳过 offset 字节）。consumer 收到数据流与实际起始偏移，
     * 返回后校验完成响应。供下载与回环代理共用。
     */
    fun streamTo(
        path: String,
        offset: Long,
        consumer: (InputStream, Long) -> Unit,
    ) {
        val data = openData()
        try {
            var actualOffset = 0L
            if (offset > 0) {
                val rest = raw("REST $offset")
                if (rest == 350) actualOffset = offset
            }
            send("RETR $path")
            val (prelim, prelimText) = readResponse()
            if (prelim !in listOf(150, 125, 226, 250)) {
                throw FileSourceFailure(
                    "FTP 下载失败（$prelim）：${excerptText(prelimText)}"
                )
            }
            val input = data.getInputStream()
            if (offset > 0 && actualOffset == 0L) {
                // REST 被拒：从头读，跳过 offset 字节再交给消费方
                var remaining = offset
                val skipBuffer = ByteArray(64 * 1024)
                while (remaining > 0) {
                    val read = input.read(
                        skipBuffer, 0,
                        minOf(skipBuffer.size.toLong(), remaining).toInt(),
                    )
                    if (read < 0) break
                    remaining -= read
                }
                actualOffset = offset - remaining
            }
            consumer(input, actualOffset)
            if (prelim == 150 || prelim == 125) {
                val (done, doneText) = readResponse()
                if (done !in listOf(226, 250)) {
                    throw FileSourceFailure(
                        "FTP 下载未完成（$done）：${excerptText(doneText)}"
                    )
                }
            }
        } catch (e: SocketTimeoutException) {
            throw FileSourceFailure("FTP 数据传输超时")
        } finally {
            runCatching { data.close() }
        }
    }

    fun close() {
        runCatching {
            send("QUIT")
            readResponse(timeoutMs = 3_000)
        }
        runCatching { socket.close() }
    }

    companion object {
        fun connect(
            host: String,
            port: Int,
            username: String,
            password: String,
        ): FtpConnection {
            if (port !in 1..65535) {
                throw FileSourceFailure("FTP 端口无效")
            }
            val socket = Socket()
            try {
                socket.connect(InetSocketAddress(host, port), 20_000)
            } catch (e: SocketTimeoutException) {
                throw FileSourceFailure(
                    "连接 FTP 服务器超时，请检查主机和网络"
                )
            } catch (e: IOException) {
                throw FileSourceFailure(
                    "连不上 FTP 服务器，请检查主机和网络"
                )
            }
            val connection = FtpConnection(
                socket = socket,
                reader = BufferedReader(
                    InputStreamReader(
                        socket.getInputStream(), Charsets.UTF_8,
                    )
                ),
                writer = socket.getOutputStream(),
                serverHost = host,
            )
            try {
                connection.expect(setOf(220))
                val user = connection.raw(
                    "USER ${username.ifEmpty { "anonymous" }}"
                )
                if (user == 331) {
                    val pass = connection.raw("PASS $password")
                    if (pass != 230) {
                        throw FileSourceFailure(
                            "账号或密码不正确（服务器返回 $pass）"
                        )
                    }
                } else if (user != 230) {
                    throw FileSourceFailure(
                        "FTP 登录失败（服务器返回 $user）"
                    )
                }
                runCatching { connection.raw("OPTS UTF8 ON") }
                runCatching { connection.raw("TYPE I") }
                return connection
            } catch (e: Exception) {
                runCatching { socket.close() }
                throw e
            }
        }
    }
}

/** FTP 下载被暂停/取消（下载模块翻译成 CancellationException）。 */
class FtpCancelledException : Exception("cancelled")

/**
 * FTP 回环 HTTP 代理：ExoPlayer 不支持 ftp://，把每个文件登记成
 * http://127.0.0.1:<port>/<token>/<文件名>，Range 请求翻译成
 * FTP REST+RETR 流式转发。仅绑回环地址，token 随机不可猜；
 * 登记表只在内存，进程死后地址失效（重新点播现取，同云盘直链）。
 */
object FtpProxy {
    private data class Registration(
        val source: FileSource,
        val entry: FileEntry,
    )

    private val registrations = ConcurrentHashMap<String, Registration>()

    @Volatile private var serverSocket: ServerSocket? = null

    fun urlFor(source: FileSource, entry: FileEntry): String {
        val port = ensureServer()
        val token = UUID.randomUUID().toString().replace("-", "")
        registrations[token] = Registration(source, entry)
        val name = WebDavClient.encodePathSegment(entry.name)
        return "http://127.0.0.1:$port/$token/$name"
    }

    @Synchronized
    private fun ensureServer(): Int {
        serverSocket?.let { if (!it.isClosed) return it.localPort }
        val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        serverSocket = server
        thread(isDaemon = true, name = "lvguo-ftp-proxy") {
            while (!server.isClosed) {
                val client = try {
                    server.accept()
                } catch (e: IOException) {
                    break
                }
                thread(isDaemon = true, name = "lvguo-ftp-proxy-conn") {
                    runCatching { handle(client) }
                    runCatching { client.close() }
                }
            }
        }
        return server.localPort
    }

    private fun handle(client: Socket) {
        client.soTimeout = 30_000
        val reader = BufferedReader(
            InputStreamReader(client.getInputStream(), Charsets.UTF_8)
        )
        val requestLine = reader.readLine() ?: return
        val parts = requestLine.split(" ")
        if (parts.size < 2) return
        val method = parts[0].uppercase()
        val path = parts[1].substringBefore('?')
        var rangeStart = 0L
        var rangeEnd = -1L
        while (true) {
            val line = reader.readLine() ?: break
            if (line.isEmpty()) break
            if (line.lowercase().startsWith("range:")) {
                val match = Regex("bytes=(\\d*)-(\\d*)").find(line)
                if (match != null) {
                    rangeStart = match.groupValues[1].toLongOrNull() ?: 0L
                    rangeEnd = match.groupValues[2].toLongOrNull() ?: -1L
                }
            }
        }
        val token = path.trimStart('/').substringBefore('/')
        val registration = registrations[token]
        val output = client.getOutputStream()
        if (registration == null) {
            writeStatus(output, 404, "Not Found")
            return
        }
        val entry = registration.entry
        val total = entry.size
        if (method == "HEAD") {
            writeHeaders(
                output, entry, total,
                start = 0L, end = if (total > 0) total - 1 else -1L,
                partial = false,
            )
            return
        }
        val client2 = FtpSourceClient(registration.source)
        var headersSent = false
        try {
            val connection = FtpConnection.connect(
                host = registration.source.server.trim(),
                port = client2.port,
                username = registration.source.username,
                password = registration.source.password,
            )
            try {
                connection.streamTo(entry.href, rangeStart) { input, actual ->
                    val end = when {
                        rangeEnd >= 0 -> rangeEnd
                        total > 0 -> total - 1
                        else -> -1L
                    }
                    writeHeaders(
                        output, entry, total,
                        start = actual, end = end,
                        partial = actual > 0 || rangeEnd >= 0,
                    )
                    headersSent = true
                    var remaining = if (end >= actual) {
                        end - actual + 1
                    } else {
                        Long.MAX_VALUE
                    }
                    val buffer = ByteArray(64 * 1024)
                    while (remaining > 0) {
                        val read = input.read(
                            buffer, 0,
                            minOf(buffer.size.toLong(), remaining).toInt(),
                        )
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        remaining -= read
                    }
                    output.flush()
                }
            } finally {
                connection.close()
            }
        } catch (e: Exception) {
            // 头已发出（流中断）直接断开；未发出时给 502
            if (!headersSent) {
                runCatching { writeStatus(output, 502, "Bad Gateway") }
            }
        }
    }

    private fun writeStatus(output: OutputStream, code: Int, text: String) {
        output.write(
            ("HTTP/1.1 $code $text\r\nContent-Length: 0\r\n" +
                "Connection: close\r\n\r\n").toByteArray(Charsets.UTF_8)
        )
        output.flush()
    }

    private fun writeHeaders(
        output: OutputStream,
        entry: FileEntry,
        total: Long,
        start: Long,
        end: Long,
        partial: Boolean,
    ) {
        val length = if (end >= start) end - start + 1 else -1L
        val builder = StringBuilder()
        builder.append(
            if (partial) {
                "HTTP/1.1 206 Partial Content\r\n"
            } else {
                "HTTP/1.1 200 OK\r\n"
            }
        )
        builder.append("Content-Type: ${contentTypeOf(entry.name)}\r\n")
        builder.append("Accept-Ranges: bytes\r\n")
        if (length >= 0) builder.append("Content-Length: $length\r\n")
        if (partial && total > 0 && end >= start) {
            builder.append("Content-Range: bytes $start-$end/$total\r\n")
        }
        builder.append("Connection: close\r\n\r\n")
        output.write(builder.toString().toByteArray(Charsets.UTF_8))
        output.flush()
    }

    private fun contentTypeOf(name: String): String =
        when (name.substringAfterLast('.', "").lowercase()) {
            "mp4", "m4v" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "mov" -> "video/quicktime"
            "webm" -> "video/webm"
            "ts" -> "video/mp2t"
            "avi" -> "video/x-msvideo"
            "flv" -> "video/x-flv"
            "m3u8" -> "application/vnd.apple.mpegurl"
            else -> "application/octet-stream"
        }
}
