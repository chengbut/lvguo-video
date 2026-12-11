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
import com.lvguo.video.playback.CencDecryptDataSourceFactory
import com.lvguo.video.playback.CencMp4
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
 * - 带密钥的 MP4（progressive）：Media3 Mp4Extractor 不触发
 *   ClearKey DRM，加密样本直喂解码器必黑屏——改走
 *   [CencDecryptDataSourceFactory] 等长解密变换，不注入 DRM。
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
    val headers = variant.headers.filterKeys { it.isNotBlank() }
    val userAgent = headers.entries.firstOrNull {
        it.key.equals("User-Agent", ignoreCase = true)
    }?.value
    val properties = headers.filterKeys {
        !it.equals("User-Agent", ignoreCase = true)
    }
    // 代理真生效（9.8）：手动/直连时走自写 HttpURLConnection 数据源
    // 按站源取代理；auto 跟随系统走 Media3 默认实现。
    val effective = ProxySettings.effective(sourceId)
    val httpFactory: DataSource.Factory = if (effective.mode == "auto") {
        DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(30_000)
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
    var dataSourceFactory: DataSource.Factory =
        DefaultDataSource.Factory(context, httpFactory)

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

    val keyBytes = CencMp4.hexToBytes(variant.decryptionKeyHex)
        ?.takeIf { it.size == 16 }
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
            // 与 ClearKey 行对称：解密层路由成功落日记，
            // 日记无此行 = 根本没进解密层（选流/密钥问题），
            // 有此行无「CENC解密层开启」= 卡在解析/取数
            DiaryStore.add(
                "CENC解密层路由（${containerOf(variant)}）：主机 ${hostOf(variant.url)}",
            )
            dataSourceFactory = CencDecryptDataSourceFactory(
                dataSourceFactory, keyBytes,
            )
        }
    }
    val factory = DefaultMediaSourceFactory(context)
        .setDataSourceFactory(dataSourceFactory)
    drmSessionManagerProvider?.let { factory.setDrmSessionManagerProvider(it) }
    return factory.createMediaSource(builder.build())
}

/**
 * 变体容器判定：VariantGate 探针结论优先（字节头/Content-Type
 * 实测），未探到才按 URL 路径扩展名。返回
 * HLS/DASH/MP4/TS/UNKNOWN，与探针容器名同口径。
 */
private fun containerOf(variant: UiVariant): String {
    when (val probed = variant.probeContainer.uppercase()) {
        "HLS", "DASH", "MP4", "TS" -> return probed
    }
    val path = variant.url.substringBefore('?').substringBefore('#')
        .lowercase()
    return when {
        path.endsWith(".m3u8") || path.endsWith(".m3u") -> "HLS"
        path.endsWith(".mpd") -> "DASH"
        path.endsWith(".mp4") || path.endsWith(".m4v") ||
            path.endsWith(".mov") -> "MP4"
        path.endsWith(".ts") -> "TS"
        else -> "UNKNOWN"
    }
}

/**
 * 带密钥变体是否 HLS/DASH（走 ClearKey）而非 MP4（走解密层）。
 * 两者都判不出时按 MP4 处理——解密层解析失败会明确报错进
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
    val kidBytes = CencMp4.hexToBytes(kidHex)
        ?.takeIf { it.size == 16 } ?: ByteArray(16)
    fun b64Url(bytes: ByteArray): String = Base64.encodeToString(
        bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
    )
    val jwk = "{\"keys\":[{\"kty\":\"oct\",\"k\":\"${b64Url(keyBytes)}\"," +
        "\"kid\":\"${b64Url(kidBytes)}\"}],\"type\":\"temporary\"}"
    return jwk.toByteArray(Charsets.UTF_8)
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
) : BaseDataSource(false) {
    private var connection: HttpURLConnection? = null
    private var input: InputStream? = null
    private var uri: android.net.Uri? = null
    private var bytesRemaining: Long = 0L
    private var responseHeaders: Map<String, List<String>> = emptyMap()

    override fun open(dataSpec: DataSpec): Long {
        transferInitializing(dataSpec)
        var currentUrl = dataSpec.uri.toString()
        val originalHost = runCatching { URL(currentUrl).host }.getOrNull()
        var redirects = 0
        while (true) {
            val conn = ProxySettings.openHttp(currentUrl, sourceId)
            connection = conn
            conn.connectTimeout = 15_000
            conn.readTimeout = 30_000
            // 手动跟随重定向（含跨协议）；自动跟随不跨 http/https
            conn.instanceFollowRedirects = false
            val sameHost = runCatching { URL(currentUrl).host }.getOrNull() ==
                originalHost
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
                conn.setRequestProperty(k, v)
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
                if (available > 0) available -= dataSpec.position
            }
            bytesRemaining = when {
                dataSpec.length != C.LENGTH_UNSET.toLong() ->
                    if (available > 0) {
                        minOf(dataSpec.length, available)
                    } else {
                        dataSpec.length
                    }
                available > 0 -> available
                else -> C.LENGTH_UNSET.toLong()
            }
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
        runCatching { input?.close() }
        input = null
        connection?.disconnect()
        connection = null
        uri = null
        transferEnded()
    }

    private companion object {
        val REDIRECT_CODES = setOf(301, 302, 303, 307, 308)
        const val MAX_REDIRECTS = 5
    }
}
