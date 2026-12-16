package com.lvguo.video.playback

import android.content.Context
import android.net.wifi.WifiManager
import com.lvguo.video.data.DiaryStore
import com.lvguo.video.data.ProxySettings
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.DatagramPacket
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.URL
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * 投屏（4.27）：DLNA/UPnP AVTransport 真实现——SSDP 发现
 * MediaRenderer、拉设备描述找 AVTransport controlURL、SOAP
 * SetAVTransportURI/Play/Pause/Seek/Stop/GetPositionInfo。
 * Chromecast 需 Play Services Cast 依赖（build.gradle 不在本批
 * 可改范围），未做，见批次报告；DLNA 覆盖绝大多数电视/盒子。
 * 全部同步阻塞，调用方须在后台线程（Dispatchers.IO）调用。
 */
data class CastDevice(
    val name: String,
    val location: String,          // 设备描述 XML 地址
    val controlUrl: String,        // AVTransport controlURL（绝对地址）
)

object DlnaCast {
    private const val SSDP_ADDRESS = "239.255.255.250"
    private const val SSDP_PORT = 1900
    private const val AV_TRANSPORT = "urn:schemas-upnp-org:service:AVTransport:1"

    /**
     * SSDP M-SEARCH 发现（默认等 3 秒收齐应答）：搜 MediaRenderer
     * 与 AVTransport 两种 ST，去重后逐个拉描述 XML 解析
     * friendlyName + AVTransport controlURL；解析失败的设备丢弃
     * （没 controlURL 投不了，不给假设备）。
     */
    fun discover(context: Context, timeoutMs: Int = 3_000): List<CastDevice> {
        val locations = LinkedHashSet<String>()
        // 部分机型不持 MulticastLock 收不到组播应答
        val wifi = context.applicationContext
            .getSystemService(Context.WIFI_SERVICE) as? WifiManager
        val lock = wifi?.createMulticastLock("lvguo-cast")?.apply {
            setReferenceCounted(false)
        }
        runCatching { lock?.acquire() }
        try {
            MulticastSocket().use { socket ->
                socket.soTimeout = 400
                val group = InetAddress.getByName(SSDP_ADDRESS)
                for (st in listOf(
                    "urn:schemas-upnp-org:device:MediaRenderer:1",
                    AV_TRANSPORT,
                )) {
                    val request = (
                        "M-SEARCH * HTTP/1.1\r\n" +
                            "HOST: $SSDP_ADDRESS:$SSDP_PORT\r\n" +
                            "MAN: \"ssdp:discover\"\r\n" +
                            "MX: 2\r\n" +
                            "ST: $st\r\n\r\n"
                        ).toByteArray(Charsets.US_ASCII)
                    runCatching {
                        socket.send(
                            DatagramPacket(request, request.size, group, SSDP_PORT)
                        )
                    }
                }
                val deadline = System.currentTimeMillis() + timeoutMs
                val buffer = ByteArray(4096)
                while (System.currentTimeMillis() < deadline) {
                    val packet = DatagramPacket(buffer, buffer.size)
                    try {
                        socket.receive(packet)
                    } catch (e: Exception) {
                        continue // soTimeout 到点，循环判总时限
                    }
                    val text = String(
                        packet.data, 0, packet.length, Charsets.US_ASCII,
                    )
                    headerValue(text, "LOCATION")?.let { locations.add(it) }
                }
            }
        } catch (e: Exception) {
            DiaryStore.add("投屏发现失败：${e.message ?: e.javaClass.simpleName}")
        } finally {
            runCatching { if (lock?.isHeld == true) lock.release() }
        }
        val devices = ArrayList<CastDevice>()
        for (location in locations.take(32)) {
            describe(location)?.let { device ->
                if (devices.none { it.controlUrl == device.controlUrl }) {
                    devices.add(device)
                }
            }
        }
        return devices.sortedBy { it.name }
    }

    private fun headerValue(headers: String, name: String): String? {
        for (line in headers.split("\r\n", "\n")) {
            val colon = line.indexOf(':')
            if (colon <= 0) continue
            if (line.substring(0, colon).trim().equals(name, ignoreCase = true)) {
                return line.substring(colon + 1).trim().ifEmpty { null }
            }
        }
        return null
    }

    /** 拉设备描述 XML：friendlyName/UDN + AVTransport 的 controlURL。 */
    private fun describe(location: String): CastDevice? {
        val xml = runCatching {
            val conn = URL(location).openConnection() as HttpURLConnection
            conn.connectTimeout = 4_000
            conn.readTimeout = 4_000
            try {
                if (conn.responseCode !in 200..299) return@runCatching null
                conn.inputStream.use { input ->
                    val bytes = input.readBytes()
                    if (bytes.size > 512 * 1024) null
                    else String(bytes, Charsets.UTF_8)
                }
            } finally {
                conn.disconnect()
            }
        }.getOrNull() ?: return null
        // 找 AVTransport service 块里的 controlURL（块内顺序不固定，
        // 以 serviceType 定位后在块内取 controlURL）
        val serviceBlocks = Regex(
            "<service>(.*?)</service>",
            setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
        ).findAll(xml)
        var controlPath: String? = null
        for (block in serviceBlocks) {
            val body = block.groupValues[1]
            if (body.contains("AVTransport", ignoreCase = true)) {
                controlPath = xmlTag(body, "controlURL")
                if (controlPath != null) break
            }
        }
        val path = controlPath ?: return null
        val controlUrl = runCatching { URL(URL(location), path).toString() }
            .getOrNull() ?: return null
        return CastDevice(
            name = xmlTag(xml, "friendlyName")?.ifBlank { null } ?: "电视",
            location = location,
            controlUrl = controlUrl,
        )
    }

    private fun xmlTag(xml: String, tag: String): String? {
        val match = Regex(
            "<$tag>(.*?)</$tag>",
            setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
        ).find(xml) ?: return null
        return match.groupValues[1].trim()
            .replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">")
            .ifEmpty { null }
    }

    // MARK: - AVTransport 动作（SOAP）

    /** 投放并播放：SetAVTransportURI（带 DIDL 元数据）后 Play。 */
    fun play(device: CastDevice, url: String, title: String): Boolean {
        val metadata = didlMetadata(url, title)
        val set = soap(
            device, "SetAVTransportURI",
            "<InstanceID>0</InstanceID>" +
                "<CurrentURI>${xmlEscape(url)}</CurrentURI>" +
                "<CurrentURIMetaData>${xmlEscape(metadata)}</CurrentURIMetaData>",
        )
        if (!set) return false
        return soap(device, "Play", "<InstanceID>0</InstanceID><Speed>1</Speed>")
    }

    fun pause(device: CastDevice): Boolean =
        soap(device, "Pause", "<InstanceID>0</InstanceID>")

    fun resume(device: CastDevice): Boolean =
        soap(device, "Play", "<InstanceID>0</InstanceID><Speed>1</Speed>")

    fun stop(device: CastDevice): Boolean =
        soap(device, "Stop", "<InstanceID>0</InstanceID>")

    /** 相对时间跳转（REL_TIME，H:MM:SS）。 */
    fun seek(device: CastDevice, positionMs: Long): Boolean = soap(
        device, "Seek",
        "<InstanceID>0</InstanceID><Unit>REL_TIME</Unit>" +
            "<Target>${formatHms(positionMs)}</Target>",
    )

    /** 当前进度/总时长（GetPositionInfo）；查不到返回 null。 */
    fun position(device: CastDevice): Pair<Long, Long>? {
        val body = soapBody(device, "GetPositionInfo", "<InstanceID>0</InstanceID>")
            ?: return null
        val rel = xmlTag(body, "RelTime") ?: return null
        val duration = xmlTag(body, "TrackDuration") ?: ""
        return parseHms(rel) to parseHms(duration)
    }

    /** 传输状态（PLAYING/PAUSED_PLAYBACK/STOPPED…）；查不到返回空串。 */
    fun transportState(device: CastDevice): String {
        val body = soapBody(device, "GetTransportInfo", "<InstanceID>0</InstanceID>")
            ?: return ""
        return xmlTag(body, "CurrentTransportState") ?: ""
    }

    private fun soap(device: CastDevice, action: String, args: String): Boolean =
        soapBody(device, action, args) != null

    private fun soapBody(device: CastDevice, action: String, args: String): String? {
        val envelope = "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
            "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
            "<s:Body><u:$action xmlns:u=\"$AV_TRANSPORT\">$args</u:$action>" +
            "</s:Body></s:Envelope>"
        return runCatching {
            val conn = URL(device.controlUrl).openConnection() as HttpURLConnection
            conn.requestMethod = "POST"
            conn.connectTimeout = 5_000
            conn.readTimeout = 8_000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "text/xml; charset=\"utf-8\"")
            conn.setRequestProperty("SOAPAction", "\"$AV_TRANSPORT#$action\"")
            try {
                conn.outputStream.use { it.write(envelope.toByteArray(Charsets.UTF_8)) }
                val stream = if (conn.responseCode in 200..299) {
                    conn.inputStream
                } else {
                    conn.errorStream
                }
                val body = stream?.use { String(it.readBytes(), Charsets.UTF_8) }
                    ?: ""
                // UPnP 错误走 500 + SOAP Fault；200 且无 Fault 才算成功
                if (conn.responseCode in 200..299 &&
                    !body.contains("Fault", ignoreCase = true)
                ) {
                    body
                } else {
                    DiaryStore.add(
                        "投屏 $action 失败：HTTP ${conn.responseCode}"
                    )
                    null
                }
            } finally {
                conn.disconnect()
            }
        }.getOrNull()
    }

    private fun didlMetadata(url: String, title: String): String {
        val mime = when {
            url.contains(".m3u8", ignoreCase = true) ->
                "application/vnd.apple.mpegurl"
            url.contains(".mkv", ignoreCase = true) -> "video/x-matroska"
            url.contains(".mp3", ignoreCase = true) -> "audio/mpeg"
            url.contains(".m4a", ignoreCase = true) -> "audio/mp4"
            else -> "video/mp4"
        }
        return "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" " +
            "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" " +
            "xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">" +
            "<item id=\"0\" parentID=\"-1\" restricted=\"1\">" +
            "<dc:title>${xmlEscape(title.ifBlank { "绿果视频" })}</dc:title>" +
            "<upnp:class>object.item.videoItem</upnp:class>" +
            "<res protocolInfo=\"http-get:*:$mime:DLNA.ORG_OP=01;DLNA.ORG_CI=0\">" +
            "${xmlEscape(url)}</res></item></DIDL-Lite>"
    }

    private fun xmlEscape(text: String): String = text
        .replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        .replace("\"", "&quot;")

    private fun formatHms(ms: Long): String {
        val total = (ms / 1000).coerceAtLeast(0)
        return "%d:%02d:%02d".format(total / 3600, total % 3600 / 60, total % 60)
    }

    private fun parseHms(text: String): Long {
        val parts = text.trim().split(":")
        if (parts.size != 3) return 0L
        val h = parts[0].toLongOrNull() ?: return 0L
        val m = parts[1].toLongOrNull() ?: return 0L
        val s = parts[2].substringBefore(".").toLongOrNull() ?: return 0L
        return ((h * 60 + m) * 60 + s) * 1000
    }
}

/**
 * 带头资源回环媒体代理（4.24 剩余部分）：把「需要 Referer/Cookie
 * 等请求头才能拉的流」登记成本机地址，请求进来时带头转发上游
 * （Range 透传、状态/关键响应头回传、HLS 播放列表内相对地址改写
 * 回代理）。消费方：投屏——电视拉不了带头地址，经局域网
 * 地址（lanUrl）拉代理。
 * 安全口径：登记令牌随机 UUID、只认登记过的令牌（不做开放代理）、
 * 上游只许 http(s)；绑定通配地址是为了电视能拉，令牌即门禁。
 * 进程内单例，首次登记时起服务，stop() 全停并清登记。
 */
object HeadedMediaProxy {
    private data class Entry(
        val url: String,
        val headers: Map<String, String>,
        val sourceId: String?,
    )

    private val entries = ConcurrentHashMap<String, Entry>()
    private const val MAX_ENTRIES = 2048
    private const val MAX_PLAYLIST_BYTES = 8 * 1024 * 1024
    private val executor = Executors.newCachedThreadPool { r ->
        Thread(r, "lvguo-media-proxy").apply { isDaemon = true }
    }
    @Volatile private var server: ServerSocket? = null
    private val startLock = Any()

    /** 登记一条带头流，返回令牌；同 url+headers 重复登记复用令牌。 */
    fun register(
        url: String,
        headers: Map<String, String>,
        sourceId: String? = null,
    ): String {
        ensureStarted()
        for ((token, entry) in entries) {
            if (entry.url == url && entry.headers == headers) return token
        }
        // 登记表封顶：每集分片逐个登记、从不回收会随投屏
        // 集数无界增长（且上方复用扫描 O(n) 越来越慢）
        while (entries.size >= MAX_ENTRIES) {
            val eldest = entries.keys.firstOrNull() ?: break
            entries.remove(eldest)
        }
        val token = UUID.randomUUID().toString().replace("-", "")
        entries[token] = Entry(url, headers, sourceId)
        return token
    }

    /** 局域网地址（投屏给电视拉）；拿不到局域网 IP 返回 null。 */
    fun lanUrl(token: String): String? {
        val port = server?.localPort ?: return null
        val host = lanAddress() ?: return null
        return "http://$host:$port/$token"
    }

    fun stop() {
        entries.clear()
        runCatching { server?.close() }
        server = null
    }

    private fun ensureStarted() {
        if (server != null) return
        synchronized(startLock) {
            if (server != null) return
            val socket = ServerSocket()
            socket.reuseAddress = true
            socket.bind(InetSocketAddress(0))
            server = socket
            executor.execute {
                while (!socket.isClosed) {
                    val client = try {
                        socket.accept()
                    } catch (e: Exception) {
                        break
                    }
                    executor.execute { handle(client) }
                }
            }
        }
    }

    private fun lanAddress(): String? = runCatching {
        val interfaces = NetworkInterface.getNetworkInterfaces()
        var fallback: String? = null
        while (interfaces.hasMoreElements()) {
            val iface = interfaces.nextElement()
            if (!iface.isUp || iface.isLoopback) continue
            val addresses = iface.inetAddresses
            while (addresses.hasMoreElements()) {
                val address = addresses.nextElement()
                if (address.isLoopbackAddress || address.hostAddress == null) {
                    continue
                }
                val host = address.hostAddress!!
                if (host.contains(":")) continue // 只用 IPv4，电视兼容最好
                if (host.startsWith("192.168.") || host.startsWith("10.") ||
                    host.startsWith("172.")
                ) {
                    return@runCatching host
                }
                if (fallback == null) fallback = host
            }
        }
        fallback
    }.getOrNull()

    private fun handle(client: Socket) {
        client.use { socket ->
            socket.soTimeout = 15_000
            val reader = BufferedReader(
                InputStreamReader(socket.getInputStream(), Charsets.US_ASCII)
            )
            val requestLine = reader.readLine() ?: return
            val parts = requestLine.split(" ")
            if (parts.size < 2) return
            val method = parts[0].uppercase()
            val path = parts[1].substringBefore("?")
            val requestHeaders = HashMap<String, String>()
            while (true) {
                val line = reader.readLine() ?: break
                if (line.isEmpty()) break
                val colon = line.indexOf(':')
                if (colon > 0) {
                    requestHeaders[line.substring(0, colon).trim().lowercase()] =
                        line.substring(colon + 1).trim()
                }
            }
            val out = socket.getOutputStream()
            fun respondError(status: Int, text: String) {
                out.write(
                    ("HTTP/1.1 $status $text\r\nContent-Length: 0\r\n" +
                        "Connection: close\r\n\r\n").toByteArray(Charsets.US_ASCII)
                )
                out.flush()
            }
            if (method != "GET" && method != "HEAD") {
                respondError(405, "Method Not Allowed")
                return
            }
            // 路径形如 /<token> 或 /<token>/<子资源登记令牌>（HLS 分片）
            val segments = path.trim('/').split("/")
            val token = segments.getOrNull(0).orEmpty()
            val entry = entries[token]
            if (entry == null) {
                respondError(404, "Not Found")
                return
            }
            forward(socket, entry, method, requestHeaders["range"])
        }
    }

    private fun forward(
        socket: Socket,
        entry: Entry,
        method: String,
        range: String?,
    ) {
        val out = socket.getOutputStream()
        var conn: HttpURLConnection? = null
        try {
            conn = ProxySettings.openHttp(entry.url, entry.sourceId).also {
                // 366 IP 证书线投屏转发单连接放行（子资源同口径）
                com.lvguo.video.data.TlsCompat.applyIfNeeded(
                    it,
                    com.lvguo.video.data.TlsCompat
                        .isIpLiteralHttps(entry.url),
                )
            }.apply {
                requestMethod = method
                connectTimeout = 15_000
                readTimeout = 30_000
                instanceFollowRedirects = true
                for ((name, value) in entry.headers) {
                    if (name.isNotBlank()) setRequestProperty(name, value)
                }
                if (!range.isNullOrEmpty()) setRequestProperty("Range", range)
            }
            val status = conn.responseCode
            val contentType = conn.contentType ?: ""
            val isPlaylist = contentType.contains("mpegurl", ignoreCase = true) ||
                entry.url.substringBefore("?").endsWith(".m3u8", ignoreCase = true)
            val head = StringBuilder()
            head.append("HTTP/1.1 $status ${conn.responseMessage ?: ""}\r\n")
            if (isPlaylist && method == "GET" && status in 200..299) {
                // HLS：子列表/分片/密钥地址逐行登记改写回代理，
                // 否则电视/播放器直拉子资源又丢请求头
                // 播放列表封顶读：URL 伪装 .m3u8 实为大文件时
                // readBytes 无界读会 OOM
                val text = conn.inputStream.use { input ->
                    val buffer = ByteArray(MAX_PLAYLIST_BYTES + 1)
                    var total = 0
                    while (total < buffer.size) {
                        val read = input.read(buffer, total, buffer.size - total)
                        if (read < 0) break
                        if (read == 0) throw java.io.IOException("playlist read 0")
                        total += read
                    }
                    if (total > MAX_PLAYLIST_BYTES) {
                        throw java.io.IOException("playlist too large")
                    }
                    String(buffer, 0, total, Charsets.UTF_8)
                }
                val rewritten = rewritePlaylist(text, entry)
                val bytes = rewritten.toByteArray(Charsets.UTF_8)
                head.append("Content-Type: application/vnd.apple.mpegurl\r\n")
                head.append("Content-Length: ${bytes.size}\r\n")
                head.append("Connection: close\r\n\r\n")
                out.write(head.toString().toByteArray(Charsets.US_ASCII))
                out.write(bytes)
                out.flush()
                return
            }
            if (contentType.isNotEmpty()) {
                head.append("Content-Type: $contentType\r\n")
            }
            val length = conn.contentLengthLong
            if (length >= 0) head.append("Content-Length: $length\r\n")
            conn.getHeaderField("Content-Range")?.let {
                head.append("Content-Range: $it\r\n")
            }
            head.append("Accept-Ranges: bytes\r\n")
            head.append("Connection: close\r\n\r\n")
            out.write(head.toString().toByteArray(Charsets.US_ASCII))
            if (method == "GET") {
                val stream = if (status >= 400) conn.errorStream else conn.inputStream
                stream?.use { input ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                    }
                }
            }
            out.flush()
        } catch (e: Exception) {
            runCatching {
                out.write(
                    ("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n" +
                        "Connection: close\r\n\r\n").toByteArray(Charsets.US_ASCII)
                )
                out.flush()
            }
        } finally {
            conn?.disconnect()
        }
    }

    /** 播放列表非注释行与 URI="..." 属性改写为代理登记地址。 */
    private fun rewritePlaylist(text: String, entry: Entry): String {
        val base = runCatching { URL(entry.url) }.getOrNull() ?: return text
        fun proxied(ref: String): String {
            val absolute = runCatching { URL(base, ref).toString() }
                .getOrNull() ?: return ref
            if (!absolute.startsWith("http://") &&
                !absolute.startsWith("https://")
            ) {
                return ref
            }
            val token = register(absolute, entry.headers, entry.sourceId)
            // 相对路径形式：同 host:port 下换令牌即可，电视/本机都认
            return "/$token"
        }
        return text.lineSequence().joinToString("\n") { line ->
            val trimmed = line.trim()
            when {
                trimmed.isEmpty() -> line
                trimmed.startsWith("#") -> Regex("URI=\"([^\"]+)\"")
                    .replace(line) { match ->
                        "URI=\"${proxied(match.groupValues[1])}\""
                    }
                else -> proxied(trimmed)
            }
        }
    }
}
