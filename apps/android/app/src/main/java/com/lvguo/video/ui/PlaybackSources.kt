package com.lvguo.video.ui

import android.content.Context
import android.util.Base64
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManagerProvider
import androidx.media3.exoplayer.drm.FrameworkMediaDrm
import androidx.media3.exoplayer.drm.LocalMediaDrmCallback
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import com.lvguo.video.data.DiaryStore
import com.lvguo.video.data.ProxySettings
import com.lvguo.video.data.TlsCompat
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL

/**
 * variant -> MediaSource：模块 resolveMedia 给的 headers（Cookie/Referer/
 * Origin/User-Agent 等）经 DefaultHttpDataSourceFactory 的
 * setDefaultRequestProperties 注入，HLS 分片请求同样带上；
 * DefaultDataSource 包一层使 file:// / content:// 本地播放同样可用。
 * 推荐流与全屏播放页共用，避免两处注入方式不一致。
 *
 * CENC 分流（密钥/KID 只在内存流转，不落盘、不进日志）：
 * - 带密钥的 MP4（progressive，含容器未探明的 UNKNOWN）：
 *   不走本函数——调用方先用 [usesMpvKernel] 分流到 libmpv
 *   内核（FFmpeg 原生解密）。Media3 Mp4Extractor 不触发
 *   ClearKey，加密样本直喂解码器必黑屏；手写解密层已删。
 *   本函数若被误调用只落日记并按无密钥建源，不静默假装。
 * - 带密钥的 HLS/DASH：ClearKey DRM，license 经
 *   LocalMediaDrmCallback 本地供给（不再拼 data URI），
 *   kid 必须与流里 tenc 的 default_KID 一致（VariantGate 探针
 *   解析真实 KID 随变体传入，探不到才回落全零）。
 */
@OptIn(UnstableApi::class)
fun mediaSourceFor(
    context: Context,
    variant: UiVariant,
    title: String = "",
    episodeLabel: String = "",
    coverUrl: String = "",
    sourceId: String? = null,
): MediaSource {
    val headers = sanitizeHeaders(variant.headers)
    val userAgent = headers.entries.firstOrNull {
        it.key.equals("User-Agent", ignoreCase = true)
    }?.value
    val properties = headers.filterKeys {
        !it.equals("User-Agent", ignoreCase = true)
    }
    // 代理真生效（9.8）：手动/直连时走自写 HttpURLConnection 数据源
    // 按站源取代理；auto 跟随系统走 Media3 默认实现。
    val effective = ProxySettings.effective(sourceId)
    // 375 网飞猫卡顿黑屏根因：366 把 IP 证书 HLS 塞给
    // libmpv（cache-pause-wait=1，放2秒卡2秒；iOS 走
    // 系统/KS 内核流畅）。改回 ncat 线原配套口径：Exo +
    // 作用域受限证书放行（仅声明 tlsInsecure 或 IP 字面量
    // HTTPS 的连接，域名严格校验），缓冲/连接复用同其他源。
    val tlsInsecure = variant.tlsInsecure ||
        TlsCompat.isIpLiteralHttps(variant.url)
    val httpFactory: DataSource.Factory = if (tlsInsecure) {
        DataSource.Factory {
            ProxyHttpDataSource(
                properties, userAgent, sourceId, tlsInsecure = true,
                tlsHost = hostOf(variant.url),
            )
        }
    } else if (effective.mode == "auto") {
        DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            // HLS 播放列表/首分片主机卡住时早失败进重试/
            // 恢复链换源：旧版连接 15s+读 30s 无响应能把
            // 首帧拖到 24s 级才有动静。读超时是无数据
            // 间隔，分片正常下载不断续命，15s 足够宽容
            .setConnectTimeoutMs(8_000)
            .setReadTimeoutMs(15_000)
            .setDefaultRequestProperties(properties)
            .also { factory ->
                if (!userAgent.isNullOrBlank()) {
                    factory.setUserAgent(userAgent)
                }
            }
    } else {
        DataSource.Factory {
            ProxyHttpDataSource(properties, userAgent, sourceId)
        }
    }
    val baseDataSourceFactory: DataSource.Factory =
        DefaultDataSource.Factory(context, httpFactory)
    // 带已拉好列表文本（taiav 1.1.6）：拦截对变体 URL 本身
    // 的播放列表请求直接供给文本，播放器不再重拉列表
    // （重拉走代理加密 HLS 易卡片头/白等）；子列表/密钥/
    // 分片请求照常走网络带 headers，相对地址已在 Models
    // 补绝对、且供给时基准 URI 仍是原 URL 双保险
    val dataSourceFactory: DataSource.Factory =
        if (usablePlaylistText(variant.playlistText) &&
            variant.url.isNotBlank()
        ) {
            DataSource.Factory {
                PlaylistTextDataSource(
                    baseDataSourceFactory.createDataSource(),
                    variant.url,
                    variant.playlistText.toByteArray(Charsets.UTF_8),
                )
            }
        } else {
            baseDataSourceFactory
        }

    val builder = MediaItem.Builder().setUri(variant.url)
        // 显式 MIME 定提取器/源类型，与 VariantGate 探针容器
        // 结论一致：不设时 DefaultMediaSourceFactory 按 URL
        // 扩展名猜，无扩展名/伪装扩展名的直链（progressive
        // MP4 挂 .bin、HLS 挂 .mp4）会选错源类型直接报错
        .also { itemBuilder ->
            mimeTypeFor(variant)?.let { itemBuilder.setMimeType(it) }
        }
        .setMediaMetadata(
            MediaMetadata.Builder()
                .setTitle(title.ifBlank { null })
                .setArtist(episodeLabel.ifBlank { null })
                .setArtworkUri(coverUrl.ifBlank { null }?.let { android.net.Uri.parse(it) })
                .setIsBrowsable(false)
                .setIsPlayable(true)
                .build()
        )

    // 模块 4.0.0 契约：cencKey/decryptionKey 在 Models 层
    // 已归一为 32 位 hex；这里再兼容 0x 前缀/UUID 连字符/
    // base64（本地/下载等非模块路径可能带），非空但解不出
    // 16 字节必须落日记——旧逻辑静默当无密钥，加密流直通
    // 黑屏且日记无任何线索
    val keyBytes = keyBytesFor(variant.decryptionKeyHex)
    if (variant.decryptionKeyHex.isNotBlank() && keyBytes == null) {
        DiaryStore.add(
            "CENC密钥格式非法（长度 ${variant.decryptionKeyHex.trim().length}），" +
                "按无密钥播放，主机 ${hostOf(variant.url)}",
        )
    }
    logMediaSourceCreated(variant, keyBytes != null)
    var drmSessionManagerProvider: DrmSessionManagerProvider? = null
    if (keyBytes != null) {
        if (isHlsOrDash(variant)) {
            val license = clearKeyLicense(keyBytes, variant.decryptionKidHex)
            builder.setDrmConfiguration(
                MediaItem.DrmConfiguration.Builder(C.CLEARKEY_UUID)
                    // license 由 LocalMediaDrmCallback 本地供给，
                    // 此 URI 永不请求，仅满足 DrmConfiguration 形态
                    .setLicenseUri("https://127.0.0.1/clearkey-local")
                    .build()
            )
            val sessionManager = DefaultDrmSessionManager.Builder()
                .setUuidAndExoMediaDrmProvider(
                    C.CLEARKEY_UUID, FrameworkMediaDrm.DEFAULT_PROVIDER,
                )
                .setMultiSession(false)
                .build(LocalMediaDrmCallback(license))
            drmSessionManagerProvider = DrmSessionManagerProvider { mediaItem ->
                if (mediaItem.localConfiguration?.drmConfiguration == null) {
                    DrmSessionManager.DRM_UNSUPPORTED
                } else {
                    sessionManager
                }
            }
            DiaryStore.add(
                "CENC ClearKey注入（HLS/DASH）：KID" +
                    (if (variant.decryptionKidHex.isNotBlank()) "有" else "无（全零回落）") +
                    " 主机 ${hostOf(variant.url)}",
            )
        } else {
            // 正常路径到不了这里：带密钥 MP4 已在调用方
            // 分流 libmpv。走到这里 = 某条路径漏分流，
            // 落日记明示，按无密钥建源让恢复链接手，
            // 不许再有手写解密层兜底假装能播
            DiaryStore.add(
                "带密钥MP4未分流libmpv（${containerOf(variant)}）：" +
                    "主机 ${hostOf(variant.url)}，按无密钥建源",
            )
        }
    }
    val factory = DefaultMediaSourceFactory(context)
        .setDataSourceFactory(dataSourceFactory)
    drmSessionManagerProvider?.let { factory.setDrmSessionManagerProvider(it) }
    return factory.createMediaSource(builder.build())
}

/**
 * 请求头净化（模块 4.0.0 契约：credentials 展开的
 * Cookie/Origin/Referer/User-Agent + headers 字典）：
 * 丢空白键值与连接层自管头（Host/Content-Length/Range/
 * Accept-Encoding/Connection/Transfer-Encoding——模块
 * 若带 Range 会与 DataSpec 定位读打架、解密层错位）；
 * 大小写重复键后者胜（Cookie/cookie 双份只发一份）。
 * libmpv 路径共用同一净化口径（http-header-fields）。
 */
fun sanitizeHeaders(
    raw: Map<String, String>,
): Map<String, String> {
    val banned = setOf(
        "host", "content-length", "range", "accept-encoding",
        "connection", "transfer-encoding",
    )
    val result = LinkedHashMap<String, String>()
    for ((name, value) in raw) {
        val key = name.trim()
        if (key.isEmpty() || value.isBlank()) continue
        if (key.lowercase() in banned) continue
        result.keys.firstOrNull { it.equals(key, ignoreCase = true) }
            ?.let { result.remove(it) }
        result[key] = value
    }
    return result
}

/**
 * libmpv 路由谓词（与旧 CENC 解密层同一口径）：带密钥且
 * 不是 HLS/DASH（含容器未探明的 UNKNOWN/TS）走 libmpv；
 * HLS/DASH 带密钥走系统内核 ClearKey；无密钥走系统内核。
 * 密钥格式非法（解不出 16 字节）不进 mpv——mpv 拿到坏
 * 密钥只会报晦涩的 demux 错误，落日记走系统内核恢复链。
 */
fun usesMpvKernel(variant: UiVariant): Boolean =
    // 375 IP 证书 HLS 不再走 libmpv：Exo 数据源单连接
    // 放行证书（见 mediaSourceFor），与 iOS 系统内核同路；
    // libmpv 留带密钥 progressive MP4 + 全格式兜底：
    // mkv/avi/flv/wmv/rmvb/ts/m2ts/vob 等 Exo 弱支持
    // 容器直接走 libmpv（FFmpeg 全格式解封装）。
    (variant.decryptionKeyHex.isNotBlank() &&
        !isHlsOrDash(variant) &&
        mpvKeyHex(variant) != null) ||
        isExoticContainer(variant)

/** Exo 弱支持容器判定（全格式走 libmpv）。 */
fun isExoticContainer(variant: UiVariant): Boolean {
    val url = variant.url.substringBefore('?').lowercase()
    val label = (variant.label + " " + variant.lineName)
        .lowercase()
    return listOf(
        ".mkv", ".avi", ".flv", ".wmv", ".rmvb", ".rm",
        ".m2ts", ".mts", ".vob", ".iso", ".divx", ".f4v",
    ).any { url.endsWith(it) } ||
        listOf("mkv", "avi", "flv", "wmv", "rmvb")
            .any { it in label }
}

/** 变体密钥归一为 32 位小写 hex（mpv decryption_key 用）；
 * 非法返回 null。密钥只在内存流转，不落盘不进日志。 */
fun mpvKeyHex(variant: UiVariant): String? =
    keyBytesFor(variant.decryptionKeyHex)
        ?.joinToString("") { "%02x".format(it) }

/**
 * libmpv 代理透传：手动代理给 http-proxy 地址（scheme
 * 缺省补 http，mpv 不认无 scheme 写法）；直连给空串显式
 * 清空；auto 给 null 不设（mpv 不读 Android 系统代理，
 * 与 ExoPlayer auto 跟随系统的差异是已知边界）。
 */
fun mpvProxyFor(sourceId: String?): String? {
    val effective = ProxySettings.effective(sourceId)
    return when (effective.mode) {
        "manual" -> effective.url.takeIf { it.isNotBlank() }?.let {
            if (it.contains("://")) it else "http://$it"
        }
        "direct" -> ""
        else -> null
    }
}

/** 密钥/KID 字节解析：hex（可带 0x/连字符/空格）或
 * base64，严格 16 字节才认，其余 null。 */
private fun keyBytesFor(raw: String): ByteArray? {
    val text = raw.trim()
    if (text.isEmpty()) return null
    val hex = text.removePrefix("0x").removePrefix("0X")
        .replace("-", "").replace(" ", "")
    if (hex.length == 32 && hex.all {
            it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F'
        }
    ) {
        return ByteArray(16) { i ->
            hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
    }
    return runCatching {
        Base64.decode(text, Base64.DEFAULT)
    }.getOrNull()?.takeIf { it.size == 16 }
}

// 媒体源创建日记节流：同主机+容器+密钥有无 30 秒内只记
// 一行（feed 滑动/影子预开高频创建不刷爆日记 500 条上限）
private val mediaSourceLogAt = HashMap<String, Long>()

/**
 * 媒体源创建落日记（无 URL/密钥/请求头值）：feed 黑屏
 * 排查时确认变体真走到建源这一步、容器结论与密钥有无；
 * 无此行 = 卡在取址/门控，有此行无首帧 = 拉流/解码层。
 */
private fun logMediaSourceCreated(variant: UiVariant, hasKey: Boolean) {
    val host = hostOf(variant.url)
    val container = containerOf(variant)
    val logKey = "$host|$container|$hasKey"
    val now = System.currentTimeMillis()
    synchronized(mediaSourceLogAt) {
        if (now - (mediaSourceLogAt[logKey] ?: 0L) < 30_000) return
        if (mediaSourceLogAt.size > 128) mediaSourceLogAt.clear()
        mediaSourceLogAt[logKey] = now
    }
    DiaryStore.add(
        "媒体源创建：容器=$container 主机 $host " +
            (if (hasKey) "带密钥" else "无密钥") +
            (variant.decryptionScheme.takeIf { it.isNotBlank() }
                ?.let { " scheme=$it" } ?: "") +
            " 探针可达=${variant.probeReachable} 画质=${variant.quality}" +
            " 列表文本=${if (variant.playlistText.isNotBlank()) "有" else "无"}",
    )
}

/**
 * 内嵌清单可用性：须是真清单（有分片 EXTINF 或 master
 * 变体声明），只有 #EXTM3U 头的空壳/贴片残片不供给
 * 播放器，改走 URL 本身拉取。时长合格与否由上游
 * （截流验流）判定，这里不按时长拦短剧清单。
 */
private fun usablePlaylistText(text: String): Boolean =
    text.contains("#EXTM3U") &&
        (text.contains("#EXTINF:") ||
            text.contains("#EXT-X-STREAM-INF"))

/**
 * 变体容器判定：探针实测/模块声明容器优先（声明经
 * probeContainer 槽位传入，网飞猫 type:"hls" 无 .m3u8
 * 靠它设 APPLICATION_M3U8），未探到才按 URL 路径
 * 扩展名/档位段。返回
 * HLS/DASH/MP4/TS/UNKNOWN，与探针容器名同口径。
 */
private fun containerOf(variant: UiVariant): String {
    // 带可用列表文本即 HLS（URL 可能无 .m3u8 扩展名）
    if (usablePlaylistText(variant.playlistText)) return "HLS"
    when (val probed = variant.probeContainer.uppercase()) {
        "HLS", "DASH", "MP4", "TS" -> return probed
    }
    val path = variant.url.substringBefore('?').substringBefore('#')
        .lowercase()
    when {
        path.endsWith(".m3u8") || path.endsWith(".m3u") -> return "HLS"
        path.endsWith(".mpd") -> return "DASH"
        path.endsWith(".mp4") || path.endsWith(".m4v") ||
            path.endsWith(".mov") -> return "MP4"
        path.endsWith(".ts") -> return "TS"
    }
    // 368 日记#340 ai2048 容器不支持循环：代理线地址形如
    // /api/v1/m3u8/proxy?path=<编码后的 .m3u8 路径> 与
    // /m3u8/decode/by/path?path=...，路径无扩展名判 UNKNOWN、
    // 不设 MIME，Exo 按 progressive 嗅探 HLS 列表文本必报
    // ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED，全线路同形态
    // 逐条烧完再同题重试。路径含 /m3u8/ 段或 query 参数值
    // 解码后以媒体扩展名收尾（后跟 &/?/# 或串尾）即认容器，
    // 设对 MIME 走 HLS 源；探针结论仍优先于本兜底。
    // 带密钥变体不走本兜底：无扩展名 keyed MP4 若 query
    // 恰含 .m3u8 字样被误判 HLS，会绕开 libmpv 进
    // ClearKey 必挂；带密钥保持 UNKNOWN 走 mpv 口径不变，
    // 真 keyed HLS 靠探针/扩展名判定。
    if (variant.decryptionKeyHex.isNotBlank()) return "UNKNOWN"
    if ("/m3u8/" in path) return "HLS"
    // 路径段兜底：/hls/1920/…、/dash/… 等档位段形态
    // （网飞猫线 URL 路径带 1920/1280 档位段且无扩展名，
    // 集间形态不一，声明缺失时靠段名认容器）
    val segments = path.split('/')
    if ("hls" in segments || "m3u8" in segments) return "HLS"
    if ("dash" in segments || "mpd" in segments) return "DASH"
    val query = variant.url.substringAfter('?', "")
        .substringBefore('#')
    if (query.isNotBlank()) {
        val decoded = runCatching {
            java.net.URLDecoder.decode(query, "UTF-8")
        }.getOrDefault(query).lowercase()
        when {
            Regex("""\.m3u8($|[&?#])""").containsMatchIn(decoded) ->
                return "HLS"
            Regex("""\.mpd($|[&?#])""").containsMatchIn(decoded) ->
                return "DASH"
            Regex("""\.(mp4|m4v|mov)($|[&?#])""")
                .containsMatchIn(decoded) -> return "MP4"
        }
    }
    return "UNKNOWN"
}

/**
 * 带密钥变体是否 HLS/DASH（走 ClearKey）而非 MP4（走 libmpv）。
 * 两者都判不出时按 MP4 处理——mpv 解析失败会明确报错进
 * 恢复链，好过 ClearKey 对 progressive MP4 静默黑屏。
 */
private fun isHlsOrDash(variant: UiVariant): Boolean =
    containerOf(variant) in setOf("HLS", "DASH")

/**
 * MediaItem 显式 MIME：探针容器 -> MIME，提取器选择与探针
 * 结论一致、不受 URL 扩展名摆布。容器判不出返回 null 不设，
 * 交 Media3 按扩展名/嗅探兜底（乱设比不设更糟）。
 */
private fun mimeTypeFor(variant: UiVariant): String? =
    when (containerOf(variant)) {
        "MP4" -> MimeTypes.VIDEO_MP4
        "HLS" -> MimeTypes.APPLICATION_M3U8
        "DASH" -> MimeTypes.APPLICATION_MPD
        "TS" -> MimeTypes.VIDEO_MP2T
        else -> null
    }

private fun hostOf(url: String): String =
    runCatching { URL(url).host }.getOrNull()?.ifBlank { null } ?: "?"

/** 密钥 -> ClearKey JWK license 字节（LocalMediaDrmCallback 用）。 */
private fun clearKeyLicense(keyBytes: ByteArray, kidHex: String): ByteArray {
    val kidBytes = keyBytesFor(kidHex) ?: ByteArray(16)
    fun b64Url(bytes: ByteArray): String = Base64.encodeToString(
        bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
    )
    val jwk = "{\"keys\":[{\"kty\":\"oct\",\"k\":\"${b64Url(keyBytes)}\"," +
        "\"kid\":\"${b64Url(kidBytes)}\"}],\"type\":\"temporary\"}"
    return jwk.toByteArray(Charsets.UTF_8)
}

/**
 * 列表文本供给数据源：只拦截与变体 URL 完全一致的请求
 * （即播放列表本身），回模块已拉好的文本字节；其余请求
 * （子列表/密钥/分片）全透传 delegate（带 headers/代理）。
 * getUri 回原 URL，相对地址解析基准不变。文本只在内存，
 * 不落盘、不进日志。
 */
@OptIn(UnstableApi::class)
private class PlaylistTextDataSource(
    private val delegate: DataSource,
    private val playlistUrl: String,
    private val bytes: ByteArray,
) : BaseDataSource(false) {
    private var servingText = false
    private var position = 0L
    private var bytesRemaining = 0L
    private var opened = false

    override fun open(dataSpec: DataSpec): Long {
        close()
        if (dataSpec.uri.toString() != playlistUrl) {
            servingText = false
            // 透传：BaseDataSource.addTransferListener 是
            // final，无法把监听器同步挂到 delegate，透传
            // 流量不进带宽计量（接受）；本类不发
            // initializing/started，免与文本供给口径混杂
            val length = delegate.open(dataSpec)
            opened = true
            return length
        }
        transferInitializing(dataSpec)
        servingText = true
        position = dataSpec.position.coerceIn(0L, bytes.size.toLong())
        val available = bytes.size - position
        bytesRemaining = if (dataSpec.length == C.LENGTH_UNSET.toLong()) {
            available
        } else {
            minOf(dataSpec.length, available)
        }
        opened = true
        transferStarted(dataSpec)
        return bytesRemaining
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (!servingText) return delegate.read(buffer, offset, length)
        if (bytesRemaining <= 0L) return C.RESULT_END_OF_INPUT
        val toRead = minOf(length.toLong(), bytesRemaining).toInt()
        System.arraycopy(bytes, position.toInt(), buffer, offset, toRead)
        position += toRead
        bytesRemaining -= toRead
        bytesTransferred(toRead)
        return toRead
    }

    override fun getUri(): android.net.Uri? =
        if (servingText) android.net.Uri.parse(playlistUrl)
        else delegate.uri

    override fun getResponseHeaders(): Map<String, List<String>> =
        if (servingText) emptyMap() else delegate.responseHeaders

    override fun close() {
        if (!servingText) {
            runCatching { delegate.close() }
        } else if (opened) {
            transferEnded()
        }
        servingText = false
        opened = false
        bytesRemaining = 0L
    }
}

/**
 * 带代理的 HTTP 数据源（9.8）：Media3 默认实现不暴露 Proxy，
 * 手动/直连模式下用 HttpURLConnection + ProxySettings 按站源开连接，
 * 支持 Range（拖动/HLS 分片/CENC 解密层定位读）、默认请求头与
 * 手动重定向（含 http<->https 跨协议，HttpURLConnection 自动
 * 跟随不跨协议）。服务器忽略 Range 回 200 时跳过 position 字节，
 * 保证 Range 语义（否则解密层/拖动读到错位字节）。
 */
@OptIn(UnstableApi::class)
private class ProxyHttpDataSource(
    private val defaultProperties: Map<String, String>,
    private val userAgent: String?,
    private val sourceId: String?,
    /** 375 仅 IP 证书线单连接放行，逐跳重设含 302 跳另一 IP。 */
    private val tlsInsecure: Boolean = false,
    private val tlsHost: String = "",
) : BaseDataSource(false) {
    private var connection: HttpURLConnection? = null
    private var input: InputStream? = null
    private var uri: android.net.Uri? = null
    private var bytesRemaining: Long = 0L
    private var responseHeaders: Map<String, List<String>> = emptyMap()
    private var opened = false

    override fun open(dataSpec: DataSpec): Long {
        // 未 close 重开：先关旧连接免泄漏
        close()
        transferInitializing(dataSpec)
        var currentUrl = dataSpec.uri.toString()
        // 309 重定向 cookie 按上一跳主机判定（CDN A->B->B
        // 第二跳同主机应带 cookie，旧版比原始主机误剥）
        var previousHost: String? = null
        var redirects = 0
        while (true) {
            val conn = ProxySettings.openHttp(currentUrl, sourceId)
            // 逐跳收紧：IP 字面量跳、或声明线原主机才放行，
            // 302 跳到无关域名仍严格校验
            TlsCompat.applyIfNeeded(
                conn,
                tlsInsecure &&
                    (TlsCompat.isIpLiteralHttps(currentUrl) ||
                        (tlsHost.isNotEmpty() &&
                            hostOf(currentUrl).equals(
                                tlsHost, ignoreCase = true,
                            ))),
            )
            connection = conn
            // 同 auto 口径：卡住早失败换源，不拖首帧
            conn.connectTimeout = 8_000
            conn.readTimeout = 15_000
            // 手动跟随重定向（含跨协议）；自动跟随不跨 http/https
            conn.instanceFollowRedirects = false
            val currentHost =
                runCatching { URL(currentUrl).host }.getOrNull()
            val sameHost = previousHost == null ||
                currentHost == previousHost
            previousHost = currentHost
            defaultProperties.forEach { (k, v) ->
                // 跨主机重定向不带 Cookie/Authorization，防凭证外泄
                if (sameHost ||
                    (!k.equals("Cookie", true) &&
                        !k.equals("Authorization", true))
                ) {
                    conn.setRequestProperty(k, v)
                }
            }
            dataSpec.httpRequestHeaders.forEach { (k, v) ->
                // 同默认头口径：跨主机不带 Cookie/Authorization
                if (sameHost ||
                    (!k.equals("Cookie", true) &&
                        !k.equals("Authorization", true))
                ) {
                    conn.setRequestProperty(k, v)
                }
            }
            if (!userAgent.isNullOrBlank()) {
                conn.setRequestProperty("User-Agent", userAgent)
            }
            conn.setRequestProperty("Accept-Encoding", "identity")
            if (dataSpec.position > 0 || dataSpec.length != C.LENGTH_UNSET.toLong()) {
                val end = if (dataSpec.length != C.LENGTH_UNSET.toLong()) {
                    (dataSpec.position + dataSpec.length - 1).toString()
                } else {
                    ""
                }
                conn.setRequestProperty(
                    "Range", "bytes=${dataSpec.position}-$end",
                )
            }
            val code = conn.responseCode
            if (code in REDIRECT_CODES) {
                val location = conn.getHeaderField("Location")
                conn.disconnect()
                connection = null
                if (location.isNullOrBlank() || ++redirects > MAX_REDIRECTS) {
                    throw IOException("HTTP $code 重定向无法跟随")
                }
                currentUrl = URL(URL(currentUrl), location).toString()
                continue
            }
            if (code !in 200..299) {
                conn.disconnect()
                connection = null
                throw IOException("HTTP $code")
            }
            uri = android.net.Uri.parse(currentUrl)
            responseHeaders = conn.headerFields
                .filterKeys { it != null }
                .mapKeys { it.key!! }
            val stream = conn.inputStream
            input = stream
            var available = conn.contentLengthLong
            if (code == 200 && dataSpec.position > 0) {
                // 服务器忽略 Range：跳过 position 字节对齐语义
                skipFully(stream, dataSpec.position)
                if (available >= 0) {
                    available = maxOf(0L, available - dataSpec.position)
                }
            }
            // available=0 是真 EOF（Content-Length: 0 或跳过
            // 后恰好到尾），不能当未知长度多报
            bytesRemaining = when {
                dataSpec.length != C.LENGTH_UNSET.toLong() ->
                    if (available >= 0) {
                        minOf(dataSpec.length, available)
                    } else {
                        dataSpec.length
                    }
                available >= 0 -> available
                else -> C.LENGTH_UNSET.toLong()
            }
            opened = true
            transferStarted(dataSpec)
            return bytesRemaining
        }
    }

    private fun skipFully(stream: InputStream, count: Long) {
        var remaining = count
        val buffer = ByteArray(8192)
        while (remaining > 0) {
            val skipped = stream.skip(remaining)
            if (skipped > 0) {
                remaining -= skipped
                continue
            }
            val read = stream.read(
                buffer, 0, minOf(buffer.size.toLong(), remaining).toInt(),
            )
            if (read < 0) throw IOException("Range 跳过时 EOF")
            if (read == 0) throw IOException("Range 跳过时上游返回 0 字节")
            remaining -= read
        }
    }

    override fun read(
        buffer: ByteArray,
        offset: Int,
        length: Int,
    ): Int {
        if (length == 0) return 0
        val stream = input ?: return C.RESULT_END_OF_INPUT
        if (bytesRemaining == 0L) return C.RESULT_END_OF_INPUT
        val toRead = if (bytesRemaining == C.LENGTH_UNSET.toLong()) {
            length
        } else {
            minOf(length.toLong(), bytesRemaining).toInt()
        }
        val read = stream.read(buffer, offset, toRead)
        if (read == 0) {
            // length>0 返回 0 违反 DataSource 契约，Extractor
            // 会忙等；转 IOException 进恢复链
            throw IOException("代理数据源上游返回 0 字节")
        }
        if (read > 0) {
            if (bytesRemaining != C.LENGTH_UNSET.toLong()) {
                bytesRemaining -= read
            }
            bytesTransferred(read)
        }
        return read
    }

    override fun getUri(): android.net.Uri? = uri

    override fun getResponseHeaders(): Map<String, List<String>> =
        responseHeaders

    override fun close() {
        // 375 完整消费时只关流不 disconnect，让连接回
        // keep-alive 池复用（HLS 分片逐片握手是卡顿源）；
        // 未读完（seek/切线中断）才 disconnect 弃连接
        val fullyConsumed = bytesRemaining == 0L
        runCatching { input?.close() }
        input = null
        if (!fullyConsumed) connection?.disconnect()
        connection = null
        uri = null
        // open 失败/未 open/重复 close 不许重复 transferEnded
        if (opened) transferEnded()
        opened = false
    }

    private companion object {
        val REDIRECT_CODES = setOf(301, 302, 303, 307, 308)
        const val MAX_REDIRECTS = 5
    }
}
