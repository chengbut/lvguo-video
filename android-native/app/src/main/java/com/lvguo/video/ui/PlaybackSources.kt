package com.lvguo.video.ui

import android.content.Context
import android.util.Base64
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import com.lvguo.video.data.ProxySettings
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource

/**
 * variant -> MediaSource：模块 resolveMedia 给的 headers（Cookie/Referer/
 * Origin/User-Agent 等）经 DefaultHttpDataSourceFactory 的
 * setDefaultRequestProperties 注入，HLS 分片请求同样带上；
 * DefaultDataSource 包一层使 file:// / content:// 本地播放同样可用。
 * 推荐流与全屏播放页共用，避免两处注入方式不一致。
 *
 * CENC：variant 带 decryptionKeyHex 时以 ClearKey DRM 注入密钥
 * （JWK license data URI）。kid 必须与流里 tenc 的 default_KID
 * 一致——VariantGate 探针已从 MP4 头解析真实 KID 随变体传入；
 * 全零 kid 时 MediaDrm 按 KID 查不到密钥、解密直接失败黑屏，
 * 只有探不到 KID 时才回落全零。密钥/KID 只在内存流转，
 * 不落盘、不进日志。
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
    val dataSourceFactory = DefaultDataSource.Factory(context, httpFactory)

    val builder = MediaItem.Builder().setUri(variant.url)
        .setMediaMetadata(
            MediaMetadata.Builder()
                .setTitle(title.ifBlank { null })
                .setArtist(episodeLabel.ifBlank { null })
                .setArtworkUri(coverUrl.ifBlank { null }?.let { android.net.Uri.parse(it) })
                .setIsBrowsable(false)
                .setIsPlayable(true)
                .build()
        )
    val keyHex = variant.decryptionKeyHex.trim()
    if (keyHex.length == 32) {
        clearKeyLicenseUri(keyHex, variant.decryptionKidHex)?.let { licenseUri ->
            builder.setDrmConfiguration(
                MediaItem.DrmConfiguration.Builder(C.CLEARKEY_UUID)
                    .setLicenseUri(licenseUri)
                    .build()
            )
        }
    }
    return DefaultMediaSourceFactory(context)
        .setDataSourceFactory(dataSourceFactory)
        .createMediaSource(builder.build())
}

/** hex key -> ClearKey JWK license 的 data URI；解析失败返回 null。 */
private fun clearKeyLicenseUri(keyHex: String, kidHex: String = ""): String? {
    fun hexBytes(hex: String): ByteArray? {
        if (hex.length != 32) return null
        val bytes = ByteArray(16)
        for (i in 0 until 16) {
            val value = hex.substring(i * 2, i * 2 + 2).toIntOrNull(16)
                ?: return null
            bytes[i] = value.toByte()
        }
        return bytes
    }
    val keyBytes = hexBytes(keyHex) ?: return null
    val kidBytes = hexBytes(kidHex.trim()) ?: ByteArray(16)
    fun b64Url(bytes: ByteArray): String = Base64.encodeToString(
        bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
    )
    val jwk = "{\"keys\":[{\"kty\":\"oct\",\"k\":\"${b64Url(keyBytes)}\"," +
        "\"kid\":\"${b64Url(kidBytes)}\"}],\"type\":\"temporary\"}"
    val encoded = Base64.encodeToString(
        jwk.toByteArray(Charsets.UTF_8), Base64.NO_WRAP,
    )
    return "data:application/json;base64,$encoded"
}

/**
 * 带代理的 HTTP 数据源（9.8）：Media3 默认实现不暴露 Proxy，
 * 手动/直连模式下用 HttpURLConnection + ProxySettings 按站源开连接，
 * 支持 Range（拖动/HLS 分片）、默认请求头与重定向。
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
        uri = dataSpec.uri
        transferInitializing(dataSpec)
        val conn = ProxySettings.openHttp(
            dataSpec.uri.toString(), sourceId,
        )
        connection = conn
        conn.connectTimeout = 15_000
        conn.readTimeout = 30_000
        conn.instanceFollowRedirects = true
        defaultProperties.forEach { (k, v) -> conn.setRequestProperty(k, v) }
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
        if (code !in 200..299) {
            throw IOException("HTTP $code")
        }
        responseHeaders = conn.headerFields
            .filterKeys { it != null }
            .mapKeys { it.key!! }
        input = conn.inputStream
        bytesRemaining = when {
            dataSpec.length != C.LENGTH_UNSET.toLong() -> dataSpec.length
            conn.contentLengthLong > 0 -> conn.contentLengthLong
            else -> C.LENGTH_UNSET.toLong()
        }
        transferStarted(dataSpec)
        return bytesRemaining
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
}
