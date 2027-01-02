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
 * 评分重排（见 scoreOf）；同分先尊重所选（isDefault），
 * 再比清晰度高低，最后才看原顺序；胜者标 isDefault。
 * 所选变体自带密钥且未判不可达时不改选（对齐 iOS
 * runVariantGate：明文优先只服务所选无密钥的情况，
 * 带钥加密流按原计划打开、解密层/ClearKey 可解）。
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
    private const val TOTAL_CAP_MS = 2_000L
    private const val CACHE_TTL_MS = 5 * 60 * 1_000L
    // 不可达结论只短缓存：403/超时可能是瞬时风控，长缓存会把
    // 已恢复的源一直判死（恢复链也不许选它）
    private const val UNREACHABLE_CACHE_TTL_MS = 30 * 1_000L
    private const val MAX_REDIRECTS = 5
    private val REDIRECT_CODES = setOf(301, 302, 303, 307, 308)

    enum class Container { HLS, DASH, MP4, TS, UNKNOWN }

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
        /** MP4 tenc 默认 KID hex（只在内存流转，绝不进日志）。 */
        val kidHex: String = "",
        /** schm scheme_type（如 cenc/cbc1），只记方案名进日记。 */
        val scheme: String = "",
        /** 探针耗时（线路测速缓存记账用）。 */
        val latencyMs: Long = 0L,
    )

    /**
     * 评分（越小越优先）。旧口径「未知 1 < 加密可达 2」会让没探明
     * 的死链压过已确认可达、且带 CENC 密钥能解的流——改成：
     * 明文可达 0 < 加密可达带密钥 1（解密层/ClearKey 可解）< 加密可达
     * 无密钥 2（HLS AES-128 尚可播，CENC 无钥必挂）< 未知 3 <
     * 不可达 4（403 等明确拒绝，恢复链也不许再选）。
     */
    private fun scoreOf(variant: UiVariant, probe: ProbeResult): Int = when {
        probe.reachable == false -> 4
        probe.reachable == null -> 3
        probe.encrypted == true ->
            if (variant.decryptionKeyHex.isNotBlank()) 1 else 2
        else -> 0
    }

    /** 纯分类结果：childUrl 仅主播放列表时给出（待下钻一层）。 */
    internal data class Classification(
        val container: Container,
        val encrypted: Boolean?,
        val childUrl: String? = null,
        val kidHex: String = "",
        val scheme: String = "",
    )

    // 预热缓存：缓存键 -> (写入时刻, 原始探测结论)。键含
    // URL+站源+请求头哈希：同 URL 不同 Cookie/UA/代理可能
    // 回不同文件/不同可达结论，只按 URL 缓存会串扰。
    // decryptionKeyHex 的加密覆盖在取用时叠加，不进缓存。
    private val cache = ConcurrentHashMap<String, Pair<Long, ProbeResult>>()
    // 同键探针进行中锁：feed 当前页/下一页/详情同变体并发
    // 探测时只发一遍请求，后来者等结论进缓存直接复用
    private val probeLocks = ConcurrentHashMap<String, Any>()

    private fun cacheKeyOf(variant: UiVariant, url: String, sourceId: String?): String {
        val material = buildString {
            append(url).append('|').append(sourceId ?: "")
            // 366 tls 容忍与否结论不同（IP 证书线严格探必
            // TLS 异常记未知被降权），缓存键必须区分
            append("|tls=").append(variant.tlsInsecure)
            for ((k, v) in variant.headers.entries
                .sortedBy { it.key.lowercase() }) {
                append('|').append(k.lowercase()).append('=').append(v)
            }
        }
        val hash = java.security.MessageDigest.getInstance("SHA-256")
            .digest(material.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        return hash
    }

    /**
     * 对 variants 探测并重排，返回新列表（首项 isDefault=true，
     * 其余 false）。单变体/空列表原样返回、不探测。
     */
    fun order(variants: List<UiVariant>, sourceId: String?): List<UiVariant> {
        if (variants.isEmpty()) return variants
        // 单变体也要探一次：带 CENC 密钥时必须拿到 tenc 真实 KID，
        // 否则 ClearKey 全零 kid 解密必挂；无密钥单变体无从改选，
        // 省掉探测直接播
        if (variants.size == 1 &&
            variants[0].decryptionKeyHex.isBlank()
        ) {
            return variants
        }
        // 259 取流快路：所选带密钥且非 HLS/DASH（按地址判）走
        // libmpv 解密，探针结论不改选（chosenPinned）、KID 也
        // 用不上——旧版仍全量探针堵住 resolve 最长 4 秒，刷
        // 视频每条都等。直接按原计划返回，死链由播放恢复链
        // 顺位换源。HLS/DASH 带钥走 ClearKey 仍需探 KID。
        val chosen0 = variants.indexOfFirst { it.isDefault }
            .takeIf { it >= 0 } ?: 0
        val chosenUrl = variants[chosen0].url.lowercase()
        if (variants[chosen0].decryptionKeyHex.isNotBlank() &&
            ".m3u8" !in chosenUrl && ".mpd" !in chosenUrl
        ) {
            DiaryStore.add("变体门控快路：所选带密钥走libmpv，跳过探针直接取流")
            return listOf(chosen0).plus(
                variants.indices.filter { it != chosen0 }
            ).mapIndexed { rank, i ->
                variants[i].copy(isDefault = rank == 0)
            }
        }
        val probes = probeAll(variants, sourceId)
        val oldIndex = variants.indexOfFirst { it.isDefault }
            .takeIf { it >= 0 } ?: 0
        // 同分 tie-break：所选（isDefault）优先，其次清晰度高
        // 者优先，最后原顺序——旧口径只看列表顺序，模块把低
        // 清晰度排前面就会压过所选/高清同分变体
        val byRank = compareBy<Int>(
            { scoreOf(variants[it], probes[it]) },
            { if (variants[it].isDefault) 0 else 1 },
            // 线路测速缓存：同档快线优先
            { -LineSpeedCache.score(probes[it].host) },
            // 同分带已拉好列表文本者优先：起播少拉一遍列表
            // （taiav 主 variant），不压过评分/默认选择
            { if (variants[it].playlistText.isNotBlank()) 0 else 1 },
            { -variants[it].quality },
            { it },
        )
        // 所选自带密钥且未明确不可达：钉住不改选（对齐 iOS
        // 「所选自带密钥排在明文优先之前」）。明文变体评分
        // 更低也不许把带钥所选换掉——模块选它自有原因
        // （清晰度/线路），且解密层可解；只有探针明确判死
        // （403 等 reachable=false）才放行改选
        val chosenPinned = variants[oldIndex].decryptionKeyHex.isNotBlank() &&
            probes[oldIndex].reachable != false
        val ranked = if (chosenPinned) {
            listOf(oldIndex) + variants.indices
                .filter { it != oldIndex }
                .sortedWith(byRank)
        } else {
            variants.indices.sortedWith(byRank)
        }
        val winnerIndex = ranked.first()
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
                    "[${p.container}/$enc/$reach 主机 ${p.host}" +
                    (if (p.scheme.isNotBlank()) " ${p.scheme}" else "") +
                    // 只记 KID 有无，绝不记值（ClearKey 注入成败关键）
                    (if (p.container == Container.MP4 && p.encrypted == true) {
                        if (p.kidHex.isNotBlank()) " KID有" else " KID无"
                    } else "") + "]"
            }
        )
        if (chosenPinned && variants.indices.any { i ->
                i != oldIndex &&
                    scoreOf(variants[i], probes[i]) <
                    scoreOf(variants[oldIndex], probes[oldIndex])
            }
        ) {
            DiaryStore.add(
                "变体门控：所选 " +
                    "${variants[oldIndex].label.ifBlank { "变体${oldIndex + 1}" }}" +
                    " 自带密钥，按原计划打开，不改选明文变体"
            )
        }
        if (winnerIndex != oldIndex) {
            val old = probes[oldIndex]
            val reason = when {
                old.reachable == false -> "不可达"
                old.encrypted == true -> "加密流"
                else -> "探测未知"
            }
            DiaryStore.add(
                "变体门控：改选 " +
                    "${variants[winnerIndex].label.ifBlank { "变体${winnerIndex + 1}" }}" +
                    "（主机 ${probes[winnerIndex].host}），原默认 " +
                    "${variants[oldIndex].label.ifBlank { "变体${oldIndex + 1}" }}" +
                    "（$reason）"
            )
        }
        // 胜者无列表文本但与带文本变体同址：回填主文本，
        // 选流不许把模块已拉好的列表丢掉（异址不套）
        val textByUrl = variants
            .filter { it.url.isNotEmpty() && it.playlistText.isNotBlank() }
            .associate { it.url to it.playlistText }
        return ranked.mapIndexed { rank, i ->
            variants[i].copy(
                isDefault = rank == 0,
                playlistText = variants[i].playlistText.ifBlank {
                    textByUrl[variants[i].url] ?: ""
                },
                // 探到的真实 KID 随变体走，ClearKey JWK 用它而非全零
                decryptionKidHex = probes[i].kidHex
                    .ifBlank { variants[i].decryptionKidHex },
                probeReachable = probes[i].reachable,
                probeContainer = probes[i].container.name,
                decryptionScheme = probes[i].scheme
                    .ifBlank { variants[i].decryptionScheme },
            )
        }
    }

    /**
     * 串行探测全部变体（522：聚合源 11 线并行探会同时打
     * 11 个站、慢且易触发风控，对齐 iOS 串行口径），
     * 总时长封顶 [TOTAL_CAP_MS]，超时者记未知。
     * 单线程池逐个提交逐个等：前一条没探完不发下一条；
     * 单条卡住由剩余预算超时取消，后续直接记未知不排队空等。
     */
    private fun probeAll(
        variants: List<UiVariant>,
        sourceId: String?,
    ): List<ProbeResult> {
        val pool = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "variant-gate").apply { isDaemon = true }
        }
        try {
            val deadline = System.nanoTime() +
                TimeUnit.MILLISECONDS.toNanos(TOTAL_CAP_MS)
            return variants.map { variant ->
                val remainingMs = TimeUnit.NANOSECONDS.toMillis(
                    deadline - System.nanoTime(),
                )
                if (remainingMs <= 0) return@map unknownOf(variant)
                val startedAt = System.currentTimeMillis()
                val future = pool.submit(Callable { probe(variant, sourceId) })
                try {
                    val result = future.get(
                        remainingMs, TimeUnit.MILLISECONDS,
                    )
                    val latency =
                        System.currentTimeMillis() - startedAt
                    // 线路测速缓存：探针结论记账供下次选线
                    LineSpeedCache.record(
                        result.host, latency,
                        result.reachable == true,
                    )
                    result.copy(latencyMs = latency)
                } catch (e: Exception) {
                    // 超时/中断/探测内部异常：记未知，绝不阻断播放
                    future.cancel(true)
                    unknownOf(variant)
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
        // 带已拉好列表文本（taiav 1.1.6 主 variant）：本地
        // 分类判容器/加密，不再发探针请求重拉同一列表
        // （省一趟网络，也免探针把刚拉通的主档误判不可达
        // 改选降档丢文本）。文本是模块刚拉到的，可达按真；
        // 分片死活由播放恢复链处理。主列表判不出加密时
        // 不下钻子列表，encrypted=null 参与评分。
        if (variant.playlistText.contains("#EXTM3U")) {
            val classification = classify(
                variant.playlistText.toByteArray(Charsets.UTF_8),
                "application/vnd.apple.mpegurl",
                url,
            )
            return ProbeResult(
                container = Container.HLS,
                encrypted = if (variant.decryptionKeyHex.isNotBlank()) {
                    true
                } else {
                    classification.encrypted
                },
                reachable = true,
                status = 200,
                host = hostOf(url),
            )
        }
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
        val cacheKey = cacheKeyOf(variant, url, sourceId)
        fun cachedResult(): ProbeResult? {
            val now = System.currentTimeMillis()
            return cache[cacheKey]?.takeIf { (at, result) ->
                val ttl = if (result.reachable == false) {
                    UNREACHABLE_CACHE_TTL_MS
                } else {
                    CACHE_TTL_MS
                }
                now - at < ttl
            }?.second
        }
        val raw = cachedResult() ?: synchronized(
            probeLocks.putIfAbsent(cacheKey, Any()) ?: probeLocks.getValue(cacheKey),
        ) {
            // 锁内复查：等锁期间先行者多半已把结论入缓存
            cachedResult() ?: probeHttp(variant, url, sourceId).also {
                // 未知结论不缓存，下次给它重新探测的机会
                if (it.reachable != null) {
                    val now = System.currentTimeMillis()
                    if (cache.size > 256) {
                        cache.entries.removeIf { e ->
                            now - e.value.first >= CACHE_TTL_MS
                        }
                        if (probeLocks.size > 512) probeLocks.clear()
                    }
                    cache[cacheKey] = now to it
                }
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
            val fetched = fetchHead(
                url, variant.headers, sourceId, variant.tlsInsecure,
            )
            if (fetched.status != 200 && fetched.status != 206) {
                // 3xx（重定向跟随失败）/429/5xx 是瞬时或未知状态，
                // 记未知不判死；只有 403/404 等明确拒绝才记不可达
                val unknown = fetched.status in 300..399 ||
                    fetched.status == 429 || fetched.status >= 500
                return ProbeResult(
                    reachable = if (unknown) null else false,
                    status = fetched.status, host = host,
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
                    val sub = fetchHead(
                        child, variant.headers, sourceId,
                        variant.tlsInsecure,
                    )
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
                kidHex = classification.kidHex,
                scheme = classification.scheme,
            )
        } catch (e: SocketTimeoutException) {
            // 超时记未知不判死：慢源/瞬时抖动不该被门控误杀，
            // 播放器自身的超时与恢复链会处理真死链
            ProbeResult(reachable = null, status = 0, host = host)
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

    /**
     * Range 取头 [PROBE_BYTES] 字节；请求头透传模块给的 headers。
     * 手动跟随重定向（含 http<->https 跨协议，HttpURLConnection
     * 自动跟随不跨协议）；跨主机时不带 Cookie/Authorization。
     * 跟随失败/超限时返回末次 3xx 状态，由调用方记未知不判死。
     */
    private fun fetchHead(
        url: String,
        headers: Map<String, String>,
        sourceId: String?,
        tlsInsecure: Boolean = false,
    ): Fetched {
        var currentUrl = url
        var previousHost: String? = null // 309 同播放源口径
        var redirects = 0
        while (true) {
            val conn = ProxySettings.openHttp(currentUrl, sourceId)
            // 366 IP 证书线单连接放行（含 302 跳另一 IP）；
            // 标记或当前地址本身 IP-HTTPS 才放行
            TlsCompat.applyIfNeeded(
                conn,
                tlsInsecure || TlsCompat.isIpLiteralHttps(currentUrl),
            )
            try {
                conn.connectTimeout = CONNECT_TIMEOUT_MS
                conn.readTimeout = READ_TIMEOUT_MS
                conn.instanceFollowRedirects = false
                val currentHost = hostOf(currentUrl)
                val sameHost = previousHost == null ||
                    currentHost == previousHost
                previousHost = currentHost
                headers.forEach { (name, value) ->
                    // Range 由探测自己定，Host/Content-Length 交给连接层
                    if (name.isNotBlank() && value.isNotBlank() &&
                        !name.equals("Range", true) &&
                        !name.equals("Host", true) &&
                        !name.equals("Content-Length", true) &&
                        !name.equals("Accept-Encoding", true) &&
                        !name.equals("Connection", true) &&
                        !name.equals("Transfer-Encoding", true) &&
                        (sameHost ||
                            (!name.equals("Cookie", true) &&
                                !name.equals("Authorization", true)))
                    ) {
                        conn.setRequestProperty(name, value)
                    }
                }
                conn.setRequestProperty("Range", "bytes=0-${PROBE_BYTES - 1}")
                conn.setRequestProperty("Accept-Encoding", "identity")
                val status = conn.responseCode
                if (status in REDIRECT_CODES) {
                    val location = conn.getHeaderField("Location")
                    if (!location.isNullOrBlank() &&
                        ++redirects <= MAX_REDIRECTS
                    ) {
                        currentUrl = URL(URL(currentUrl), location).toString()
                        continue
                    }
                    return Fetched(status, ByteArray(0), null, currentUrl)
                }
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
                    finalUrl = currentUrl,
                )
            } finally {
                conn.disconnect()
            }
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
        // UTF-8 BOM 在 ISO-8859-1 下是 ï»¿ 三字符，trimStart
        // 去不掉，带 BOM 的播放列表会被漏判
        val head = text.removePrefix("\u00EF\u00BB\u00BF").trimStart()
        val isHls = head.startsWith("#EXTM3U") ||
            contentType?.contains("mpegurl", ignoreCase = true) == true
        if (isHls) return classifyHls(text, baseUrl)
        // <MPD 只在文件头附近认（XML 声明之后）：MP4 二进制
        // 64KB 内偶然出现 "<MPD" 字节串不许误判 DASH 定错源
        if (head.take(1024).contains("<MPD") ||
            contentType?.contains("dash+xml", ignoreCase = true) == true
        ) {
            // DASH：ContentProtection 出现 = CENC 加密（走 ClearKey）
            return Classification(
                Container.DASH,
                encrypted = text.contains("ContentProtection"),
            )
        }
        if (bytes.size >= 8 &&
            text.substring(4, 8) == "ftyp"
        ) {
            // MP4：sinf/tenc 盒名出现 = CENC 加密（同 iOS 结构探测）
            val encrypted = text.contains("sinf") || text.contains("tenc")
            return Classification(
                Container.MP4, encrypted = encrypted,
                kidHex = if (encrypted) tencKidHex(bytes) else "",
                scheme = schmScheme(text),
            )
        }
        // TS 同步字节 0x47 须在 188/192/204 间隔上复现，
        // 单首字节 'G'（错误页/文本）不许误判 TS 定错源
        if (bytes[0] == 0x47.toByte() &&
            (bytes.size <= 188 ||
                bytes.getOrNull(188) == 0x47.toByte() ||
                bytes.getOrNull(192) == 0x47.toByte() ||
                bytes.getOrNull(204) == 0x47.toByte())
        ) {
            return Classification(Container.TS, encrypted = false)
        }
        return Classification(Container.UNKNOWN, encrypted = null)
    }

    /**
     * 从 MP4 头字节里解析 tenc 的 default_KID（16 字节 hex）。
     * tenc 盒：size(4)+type(4)+version/flags(4)+reserved(1)+
     * [v1 多 1 字节 crypt/skip]+isProtected(1)+IVSize(1)+KID(16)。
     * 多轨多个 tenc 取第一个非全零；解析不到回空串（注入回落全零）。
     * KID 只在内存流转，调用方绝不许记日志。
     */
    internal fun tencKidHex(bytes: ByteArray): String {
        var from = 0
        while (true) {
            val idx = indexOfAscii(bytes, "tenc", from)
            if (idx < 0) return ""
            // 校验盒形态，防 mdat 里偶然出现的 "tenc" 字节串
            // 产出垃圾 KID 覆盖真值：盒大小合理、version 0/1、
            // isProtected 0/1、IVSize 0/8/16
            val boxSize = if (idx >= 4) {
                ((bytes[idx - 4].toInt() and 0xFF) shl 24) or
                    ((bytes[idx - 3].toInt() and 0xFF) shl 16) or
                    ((bytes[idx - 2].toInt() and 0xFF) shl 8) or
                    (bytes[idx - 1].toInt() and 0xFF)
            } else {
                0
            }
            val version = bytes.getOrNull(idx + 4)?.toInt()?.and(0xFF) ?: -1
            val fieldsStart = idx + 4 + 4 + if (version == 1) 2 else 1
            val isProtected = bytes.getOrNull(fieldsStart)
                ?.toInt()?.and(0xFF) ?: -1
            val ivSize = bytes.getOrNull(fieldsStart + 1)
                ?.toInt()?.and(0xFF) ?: -1
            if (boxSize < 32 || version !in 0..1 ||
                isProtected !in 0..1 || ivSize !in setOf(0, 8, 16)
            ) {
                from = idx + 4
                continue
            }
            val kidStart = fieldsStart + 2
            if (kidStart + 16 <= bytes.size) {
                val kid = bytes.copyOfRange(kidStart, kidStart + 16)
                if (kid.any { it != 0.toByte() }) {
                    return kid.joinToString("") { "%02x".format(it) }
                }
            }
            from = idx + 4
        }
    }

    /** schm 盒的 scheme_type（4 字符，如 cenc/cbc1）；无则空串。 */
    private fun schmScheme(text: String): String {
        val idx = text.indexOf("schm")
        if (idx < 0 || idx + 12 > text.length) return ""
        // type(4)+version/flags(4)+scheme_type(4)
        val scheme = text.substring(idx + 8, idx + 12)
        return scheme.takeIf { s -> s.all { it.isLetterOrDigit() } } ?: ""
    }

    private fun indexOfAscii(bytes: ByteArray, needle: String, from: Int): Int {
        if (needle.isEmpty() || bytes.size < needle.length) return -1
        var i = maxOf(from, 0)
        while (i <= bytes.size - needle.length) {
            var matched = true
            for (j in needle.indices) {
                if (bytes[i + j] != needle[j].code.toByte()) {
                    matched = false
                    break
                }
            }
            if (matched) return i
            i++
        }
        return -1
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
