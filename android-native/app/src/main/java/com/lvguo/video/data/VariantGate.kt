package com.lvguo.video.data

import com.lvguo.video.ui.UiVariant
import java.io.InputStream
import java.net.SocketTimeoutException
import java.net.URL
import java.util.concurrent.Callable
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/**
 * 变体门控（4.22，对齐 iOS PlaybackEngine 的 MediaFormatProbe /
 * MP4StructureProbe / 明文优先重选）：模块给的默认变体不一定能播——
 * 可能是加密流（HLS AES-128 / SAMPLE-AES、CENC sinf/tenc）或死链。
 * 播放前对每个变体做一次轻量探测（Range 取头 64KB），按
 * 「明文可达 > 探测未知 > 加密可达 > 不可达」稳定重排，原顺序
 * （模块的清晰度/默认偏好）在同分内保留；胜者标 isDefault。
 *
 * 阻塞调用，调用方须在 IO 线程。探测失败绝不阻断播放：异常一律
 * 降级为「未知」参与排序。日志只记主机名，不记完整 URL/请求头
 * （URL 可能带签名凭证）。探测结果按 URL 缓存 5 分钟（预热缓存，
 * 同集重进/切集回来不重复探测）。
 */
object VariantGate {

    private const val PROBE_BYTES = 64 * 1024
    private const val CONNECT_TIMEOUT_MS = 3_000
    private const val READ_TIMEOUT_MS = 3_000
    private const val TOTAL_CAP_MS = 4_000L
    private const val CACHE_TTL_MS = 5 * 60 * 1_000L
    private const val MAX_PARALLEL = 6

    enum class Container { HLS, MP4, TS, UNKNOWN }

    /**
     * 单变体探测结论。encrypted/reachable 为 null 表示探测未能判定
     * （未知），与明确的 true/false 区分开参与评分。
     */
    data class ProbeResult(
        val container: Container = Container.UNKNOWN,
        val encrypted: Boolean? = null,
        val reachable: Boolean? = null,
        val status: Int = 0,
        val host: String = "?",
    ) {
        /**
         * 评分（越小越优先）：明文可达 0，未知 +1，加密 +2，
         * 不可达 +4，可叠加（如加密且不可达 6、加密但可达未知 3）。
         */
        val score: Int
            get() = (if (reachable == false) 4 else if (reachable == null) 1 else 0) +
                (if (encrypted == true) 2 else 0)
    }

    /** 纯分类结果：childUrl 仅主播放列表时给出（待下钻一层）。 */
    internal data class Classification(
        val container: Container,
        val encrypted: Boolean?,
        val childUrl: String? = null,
    )

    // 预热缓存：url -> (写入时刻, 原始探测结论)。decryptionKeyHex
    // 的加密覆盖在取用时叠加，不进缓存（同 URL 不同密钥不串扰）。
    private val cache = ConcurrentHashMap<String, Pair<Long, ProbeResult>>()

    /**
     * 对 variants 探测并重排，返回新列表（首项 isDefault=true，
     * 其余 false）。单变体/空列表原样返回、不探测。
     */
    fun order(variants: List<UiVariant>, sourceId: String?): List<UiVariant> {
        if (variants.size <= 1) return variants
        val probes = probeAll(variants, sourceId)
        // 稳定排序：同分保持模块给的原顺序（清晰度/默认偏好）
        val ranked = variants.indices.sortedBy { probes[it].score }
        val winnerIndex = ranked.first()
        val oldIndex = variants.indexOfFirst { it.isDefault }
            .takeIf { it >= 0 } ?: 0
        DiaryStore.add(
            "变体门控探测：" + variants.indices.joinToString("；") { i ->
                val p = probes[i]
                val enc = when (p.encrypted) {
                    true -> "加密"; false -> "明文"; null -> "加密未知"
                }
                val reach = when (p.reachable) {
                    true -> "可达(${p.status})"
                    false -> "不可达(${p.status})"
                    null -> "可达未知"
                }
                "${variants[i].label.ifBlank { "变体${i + 1}" }}" +
                    "[${p.container}/$enc/$reach 主机 ${p.host}]"
            }
        )
        if (winnerIndex != oldIndex) {
            val old = probes[oldIndex]
            val reason = when {
                old.reachable == false -> "不可达"
                old.encrypted == true -> "加密流"
                else -> "探测未知"
            }
            DiaryStore.add(
                "变体门控：明文优先改选 " +
                    "${variants[winnerIndex].label.ifBlank { "变体${winnerIndex + 1}" }}" +
                    "（主机 ${probes[winnerIndex].host}），原默认 " +
                    "${variants[oldIndex].label.ifBlank { "变体${oldIndex + 1}" }}" +
                    "（$reason）"
            )
        }
        return ranked.mapIndexed { rank, i ->
            variants[i].copy(isDefault = rank == 0)
        }
    }

    /** 并行探测全部变体，总时长封顶 [TOTAL_CAP_MS]，超时者记未知。 */
    private fun probeAll(
        variants: List<UiVariant>,
        sourceId: String?,
    ): List<ProbeResult> {
        val pool = Executors.newFixedThreadPool(
            minOf(variants.size, MAX_PARALLEL),
        ) { runnable ->
            Thread(runnable, "variant-gate").apply { isDaemon = true }
        }
        try {
            val futures = variants.map { variant ->
                pool.submit(Callable { probe(variant, sourceId) })
            }
            val deadline = System.nanoTime() +
                TimeUnit.MILLISECONDS.toNanos(TOTAL_CAP_MS)
            return futures.mapIndexed { i, future ->
                val remainingMs = TimeUnit.NANOSECONDS.toMillis(
                    deadline - System.nanoTime(),
                )
                try {
                    if (remainingMs <= 0) throw TimeoutException()
                    future.get(remainingMs, TimeUnit.MILLISECONDS)
                } catch (e: Exception) {
                    // 超时/中断/探测内部异常：记未知，绝不阻断播放
                    future.cancel(true)
                    unknownOf(variants[i])
                }
            }
        } finally {
            pool.shutdownNow()
        }
    }

    private fun unknownOf(variant: UiVariant): ProbeResult = ProbeResult(
        encrypted = if (variant.decryptionKeyHex.isNotBlank()) true else null,
        reachable = null,
        host = hostOf(variant.url),
    )

    private fun hostOf(url: String): String =
        runCatching { URL(url).host }.getOrNull()?.ifBlank { null } ?: "?"

    /** 单变体探测（带缓存）；任何异常都收敛为未知/不可达结论。 */
    private fun probe(variant: UiVariant, sourceId: String?): ProbeResult {
        val url = variant.url.trim()
        // 本地文件/content 直达：无从探测，按可达处理，加密只看密钥
        if (!url.startsWith("http://", true) &&
            !url.startsWith("https://", true)
        ) {
            return ProbeResult(
                encrypted = variant.decryptionKeyHex.isNotBlank(),
                reachable = true,
                host = hostOf(url),
            )
        }
        val now = System.currentTimeMillis()
        val cached = cache[url]?.takeIf { now - it.first < CACHE_TTL_MS }
        val raw = cached?.second ?: probeHttp(variant, url, sourceId).also {
            // 未知结论不缓存，下次给它重新探测的机会
            if (it.reachable != null) {
                if (cache.size > 256) {
                    cache.entries.removeIf { e ->
                        now - e.value.first >= CACHE_TTL_MS
                    }
                }
                cache[url] = now to it
            }
        }
        // 模块给了 CENC 密钥 = 加密流，无条件覆盖探测结论
        return if (variant.decryptionKeyHex.isNotBlank()) {
            raw.copy(encrypted = true)
        } else {
            raw
        }
    }

    private fun probeHttp(
        variant: UiVariant,
        url: String,
        sourceId: String?,
    ): ProbeResult {
        val host = hostOf(url)
        return try {
            val fetched = fetchHead(url, variant.headers, sourceId)
            if (fetched.status != 200 && fetched.status != 206) {
                // 403/404/5xx 等：不可达（容器/加密无从判定）
                return ProbeResult(
                    reachable = false, status = fetched.status, host = host,
                )
            }
            var classification = classify(
                fetched.bytes, fetched.contentType, fetched.finalUrl,
            )
            // HLS 主播放列表：下钻一层子列表查 EXT-X-KEY（同请求头）
            val child = classification.childUrl
            if (classification.container == Container.HLS &&
                classification.encrypted == null && child != null
            ) {
                classification = runCatching {
                    val sub = fetchHead(child, variant.headers, sourceId)
                    if (sub.status == 200 || sub.status == 206) {
                        val subClass = classify(
                            sub.bytes, sub.contentType, sub.finalUrl,
                        )
                        classification.copy(encrypted = subClass.encrypted)
                    } else {
                        classification
                    }
                }.getOrDefault(classification)
            }
            ProbeResult(
                container = classification.container,
                encrypted = classification.encrypted,
                reachable = true,
                status = fetched.status,
                host = host,
            )
        } catch (e: SocketTimeoutException) {
            // 连接/读超时按不可达计（同 iOS 门控口径）
            ProbeResult(reachable = false, status = 0, host = host)
        } catch (e: Exception) {
            // 其余异常（DNS/TLS/重置等）记未知，不误杀可能可播的源
            ProbeResult(reachable = null, status = 0, host = host)
        }
    }

    private class Fetched(
        val status: Int,
        val bytes: ByteArray,
        val contentType: String?,
        val finalUrl: String,
    )

    /** Range 取头 [PROBE_BYTES] 字节；请求头透传模块给的 headers。 */
    private fun fetchHead(
        url: String,
        headers: Map<String, String>,
        sourceId: String?,
    ): Fetched {
        val conn = ProxySettings.openHttp(url, sourceId)
        try {
            conn.connectTimeout = CONNECT_TIMEOUT_MS
            conn.readTimeout = READ_TIMEOUT_MS
            conn.instanceFollowRedirects = true
            headers.forEach { (name, value) ->
                // Range 由探测自己定，Host/Content-Length 交给连接层
                if (name.isNotBlank() &&
                    !name.equals("Range", true) &&
                    !name.equals("Host", true) &&
                    !name.equals("Content-Length", true)
                ) {
                    conn.setRequestProperty(name, value)
                }
            }
            conn.setRequestProperty("Range", "bytes=0-${PROBE_BYTES - 1}")
            conn.setRequestProperty("Accept-Encoding", "identity")
            val status = conn.responseCode
            val bytes = if (status == 200 || status == 206) {
                conn.inputStream.use { readUpTo(it, PROBE_BYTES) }
            } else {
                ByteArray(0)
            }
            return Fetched(
                status = status,
                bytes = bytes,
                contentType = conn.contentType,
                // 重定向后的最终 URL 作相对子列表的解析基准
                finalUrl = conn.url?.toString() ?: url,
            )
        } finally {
            conn.disconnect()
        }
    }

    private fun readUpTo(input: InputStream, max: Int): ByteArray {
        val buffer = ByteArray(max)
        var total = 0
        while (total < max) {
            val read = input.read(buffer, total, max - total)
            if (read < 0) break
            total += read
        }
        return if (total == max) buffer else buffer.copyOf(total)
    }

    /**
     * 纯分类（无 IO，可单测）：按字节头/Content-Type 判容器与加密。
     * [baseUrl] 用于把主播放列表里的相对子列表地址解析为绝对地址。
     */
    internal fun classify(
        bytes: ByteArray,
        contentType: String?,
        baseUrl: String,
    ): Classification {
        if (bytes.isEmpty()) {
            return Classification(Container.UNKNOWN, encrypted = null)
        }
        // ISO-8859-1 一字节一字符，子串搜索不丢字节
        val text = String(bytes, Charsets.ISO_8859_1)
        val isHls = text.trimStart().startsWith("#EXTM3U") ||
            contentType?.contains("mpegurl", ignoreCase = true) == true
        if (isHls) return classifyHls(text, baseUrl)
        if (bytes.size >= 8 &&
            text.substring(4, 8) == "ftyp"
        ) {
            // MP4：sinf/tenc 盒名出现 = CENC 加密（同 iOS 结构探测）
            val encrypted = text.contains("sinf") || text.contains("tenc")
            return Classification(Container.MP4, encrypted = encrypted)
        }
        if (bytes[0] == 0x47.toByte()) {
            return Classification(Container.TS, encrypted = false)
        }
        return Classification(Container.UNKNOWN, encrypted = null)
    }

    private val keyMethodRegex = Regex(
        """#EXT-X-(?:SESSION-)?KEY:[^\r\n]*?METHOD=([A-Za-z0-9-]+)""",
    )

    private fun classifyHls(text: String, baseUrl: String): Classification {
        val methods = keyMethodRegex.findAll(text)
            .map { it.groupValues[1].uppercase() }
            .toList()
        // METHOD=NONE 是明文声明；AES-128/SAMPLE-AES(-CTR) 等皆加密
        if (methods.any { it != "NONE" }) {
            return Classification(Container.HLS, encrypted = true)
        }
        if (methods.isNotEmpty()) {
            return Classification(Container.HLS, encrypted = false)
        }
        val isMaster = text.contains("#EXT-X-STREAM-INF")
        if (!isMaster) {
            // 媒体列表无 EXT-X-KEY = 明文
            return Classification(Container.HLS, encrypted = false)
        }
        // 主列表本身判不出加密：取第一个子列表地址待下钻一层
        val lines = text.lineSequence().map { it.trim() }.toList()
        val streamInfIndex = lines.indexOfFirst {
            it.startsWith("#EXT-X-STREAM-INF")
        }
        val childRef = lines.drop(streamInfIndex + 1)
            .firstOrNull { it.isNotEmpty() && !it.startsWith("#") }
        val childUrl = childRef?.let { ref ->
            runCatching { URL(URL(baseUrl), ref).toString() }.getOrNull()
        }
        return Classification(
            Container.HLS, encrypted = null, childUrl = childUrl,
        )
    }
}
