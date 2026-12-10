package com.lvguo.video.playback

import com.lvguo.video.data.DiaryStore
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * 本地 HLS 播放服务（5.11，对齐 iOS LocalFileServer）：
 * 回环 HTTP 服务把分片形态的已下载内容喂给播放器，
 * 支持 Range。两种形态：
 * - 单个 .ts 文件（合并失败保留的分片形态）：生成
 *   单分片 VOD 播放列表，分片即该文件（Range 拖动）。
 * - 目录形态（目录内有 .m3u8 + 分片文件）：原样服务
 *   播放列表与同目录分片，路径穿越一律拒绝。
 *
 * 只绑 127.0.0.1、随机端口、路径带不可猜 token；
 * 进程内单例懒启动，空闲不占端口（首次 urlFor 才起）。
 * 播放器侧用法：本地路径是 .ts 或含 m3u8 的目录时，
 * 先 LocalHlsServer.urlFor(localPath) 拿 http URL 再
 * 交给 ExoPlayer（mp4 等单文件不需要走这里）。
 */
object LocalHlsServer {
    private val roots = ConcurrentHashMap<String, File>()
    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile private var port: Int = 0
    private val pool = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "local-hls").apply { isDaemon = true }
    }

    /**
     * 为本地分片形态内容生成播放 URL；不是分片形态
     * （mp4/mkv 等单文件、文件不存在）返回 null，
     * 调用方按原路径播。
     */
    @Synchronized
    fun urlFor(localPath: String): String? {
        val file = File(localPath)
        val root = when {
            file.isDirectory &&
                file.listFiles()?.any {
                    it.isFile && it.name.endsWith(".m3u8", true)
                } == true -> file
            file.isFile &&
                file.name.endsWith(".ts", ignoreCase = true) -> file
            else -> return null
        }
        if (!ensureStarted()) return null
        val token = tokenFor(root)
        roots[token] = root
        return "http://127.0.0.1:$port/hls/$token/index.m3u8"
    }

    fun isRunning(): Boolean = serverSocket?.isClosed == false

    @Synchronized
    fun stop() {
        runCatching { serverSocket?.close() }
        serverSocket = null
        port = 0
        roots.clear()
    }

    private fun tokenFor(root: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(root.absolutePath.toByteArray(Charsets.UTF_8))
        return digest.take(12).joinToString("") { "%02x".format(it) }
    }

    private fun ensureStarted(): Boolean {
        if (isRunning()) return true
        return runCatching {
            val socket = ServerSocket(
                0, 16, InetAddress.getByName("127.0.0.1"),
            )
            serverSocket = socket
            port = socket.localPort
            pool.execute {
                while (!socket.isClosed) {
                    val client = runCatching { socket.accept() }
                        .getOrNull() ?: break
                    pool.execute { handle(client) }
                }
            }
            true
        }.getOrElse {
            DiaryStore.add("本地 HLS 服务启动失败：${it.message}")
            false
        }
    }

    private fun handle(client: Socket) {
        client.use { socket ->
            runCatching {
                socket.soTimeout = 15_000
                val reader = BufferedReader(
                    InputStreamReader(
                        socket.getInputStream(), Charsets.ISO_8859_1,
                    ),
                )
                val requestLine = reader.readLine() ?: return
                var rangeHeader: String? = null
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    if (line.startsWith("Range:", ignoreCase = true)) {
                        rangeHeader = line.substringAfter(':').trim()
                    }
                }
                val parts = requestLine.split(' ')
                if (parts.size < 2 || parts[0] != "GET") {
                    respond(socket, 405, "text/plain", "method")
                    return
                }
                val path = URLDecoder.decode(
                    parts[1].substringBefore('?'), "UTF-8",
                )
                serve(socket, path, rangeHeader)
            }
        }
    }

    private fun serve(socket: Socket, path: String, range: String?) {
        // /hls/{token}/{name}
        val segments = path.trim('/').split('/')
        if (segments.size != 3 || segments[0] != "hls") {
            respond(socket, 404, "text/plain", "not found")
            return
        }
        val root = roots[segments[1]]
        if (root == null) {
            respond(socket, 404, "text/plain", "unknown token")
            return
        }
        val name = segments[2]
        if (root.isFile) {
            // 单 .ts 形态：index.m3u8 生成单分片列表，
            // media.ts 服务文件本体（Range）
            when (name) {
                "index.m3u8" -> {
                    // 时长用 MediaMetadataRetriever 实测，
                    // 测不出才回落大值（进度条不准但可播可拖）
                    val seconds = probeDurationSeconds(root)
                    val target = maxOf(1L, seconds.toLong() + 1)
                    respond(
                        socket, 200,
                        "application/vnd.apple.mpegurl",
                        "#EXTM3U\n#EXT-X-VERSION:3\n" +
                            "#EXT-X-TARGETDURATION:$target\n" +
                            "#EXT-X-MEDIA-SEQUENCE:0\n" +
                            "#EXT-X-PLAYLIST-TYPE:VOD\n" +
                            "#EXTINF:$seconds,\nmedia.ts\n" +
                            "#EXT-X-ENDLIST\n",
                    )
                }
                "media.ts" -> serveFile(socket, root, range)
                else -> respond(socket, 404, "text/plain", "not found")
            }
            return
        }
        // 目录形态：index.m3u8 映射到目录内首个播放列表，
        // 其余名字只允许目录内直属文件（防穿越）
        val target = if (name == "index.m3u8") {
            root.listFiles()?.firstOrNull {
                it.isFile && it.name.endsWith(".m3u8", true)
            }
        } else {
            val candidate = File(root, name)
            if (candidate.parentFile?.canonicalPath ==
                root.canonicalPath
            ) {
                candidate
            } else {
                null
            }
        }
        if (target == null || !target.isFile) {
            respond(socket, 404, "text/plain", "not found")
            return
        }
        serveFile(socket, target, range)
    }

    private fun probeDurationSeconds(file: File): Double {
        val retriever = android.media.MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            val ms = retriever.extractMetadata(
                android.media.MediaMetadataRetriever
                    .METADATA_KEY_DURATION,
            )?.toLongOrNull() ?: 0L
            if (ms > 0) ms / 1000.0 else 36000.0
        } catch (e: Exception) {
            36000.0
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun serveFile(socket: Socket, file: File, range: String?) {
        val length = file.length()
        var start = 0L
        var end = length - 1
        var partial = false
        if (!range.isNullOrBlank() && length > 0) {
            val match = Regex("""bytes=(\d*)-(\d*)""")
                .find(range.trim())
            if (match != null) {
                val (fromText, toText) = match.destructured
                when {
                    fromText.isNotEmpty() -> {
                        start = fromText.toLong()
                        end = toText.toLongOrNull() ?: (length - 1)
                    }
                    toText.isNotEmpty() -> {
                        // 后缀范围 bytes=-N
                        val suffix = toText.toLong()
                        start = maxOf(0L, length - suffix)
                        end = length - 1
                    }
                }
                if (start >= length) {
                    val out = socket.getOutputStream()
                    out.write(
                        (
                            "HTTP/1.1 416 Range Not Satisfiable\r\n" +
                                "Content-Range: bytes */$length\r\n" +
                                "Content-Length: 0\r\n" +
                                "Connection: close\r\n\r\n"
                            ).toByteArray(Charsets.ISO_8859_1),
                    )
                    out.flush()
                    return
                }
                end = minOf(end, length - 1)
                partial = true
            }
        }
        val count = if (length == 0L) 0L else end - start + 1
        val out = socket.getOutputStream()
        val header = StringBuilder()
            .append(
                if (partial) {
                    "HTTP/1.1 206 Partial Content\r\n"
                } else {
                    "HTTP/1.1 200 OK\r\n"
                },
            )
            .append("Content-Type: ${contentTypeOf(file.name)}\r\n")
            .append("Accept-Ranges: bytes\r\n")
            .append("Content-Length: $count\r\n")
        if (partial) {
            header.append(
                "Content-Range: bytes $start-$end/$length\r\n",
            )
        }
        header.append("Connection: close\r\n\r\n")
        out.write(header.toString().toByteArray(Charsets.ISO_8859_1))
        if (count > 0) {
            file.inputStream().use { input ->
                var skipped = 0L
                while (skipped < start) {
                    val n = input.skip(start - skipped)
                    if (n <= 0) break
                    skipped += n
                }
                copyBounded(input, out, count)
            }
        }
        out.flush()
    }

    private fun copyBounded(
        input: java.io.InputStream,
        out: OutputStream,
        count: Long,
    ) {
        val buffer = ByteArray(64 * 1024)
        var remaining = count
        while (remaining > 0) {
            val read = input.read(
                buffer, 0, minOf(buffer.size.toLong(), remaining).toInt(),
            )
            if (read < 0) break
            out.write(buffer, 0, read)
            remaining -= read
        }
    }

    private fun contentTypeOf(name: String): String = when {
        name.endsWith(".m3u8", true) ->
            "application/vnd.apple.mpegurl"
        name.endsWith(".ts", true) -> "video/mp2t"
        name.endsWith(".m4s", true) -> "video/iso.segment"
        name.endsWith(".mp4", true) -> "video/mp4"
        name.endsWith(".aac", true) -> "audio/aac"
        else -> "application/octet-stream"
    }

    private fun respond(
        socket: Socket,
        code: Int,
        type: String,
        body: String,
    ) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val out = socket.getOutputStream()
        out.write(
            (
                "HTTP/1.1 $code\r\nContent-Type: $type\r\n" +
                    "Content-Length: ${bytes.size}\r\n" +
                    "Connection: close\r\n\r\n"
                ).toByteArray(Charsets.ISO_8859_1),
        )
        out.write(bytes)
        out.flush()
    }
}
