package com.lvguo.video.ui

import android.content.Context
import android.util.Base64
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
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
 * （JWK license data URI，kid 用全零——模块只给 key 不给 kid，
 * 部分流的 tenc kid 非零时系统可能拒，播放页会明确提示加密流）。
 * 密钥只在内存流转，不落盘、不进日志。
 */
@OptIn(UnstableApi::class)
fun mediaSourceFor(
    context: Context,
    variant: UiVariant,
    title: String = "",
    episodeLabel: String = "",
    coverUrl: String = "",
): MediaSource {
    val headers = variant.headers.filterKeys { it.isNotBlank() }
    val userAgent = headers.entries.firstOrNull {
        it.key.equals("User-Agent", ignoreCase = true)
    }?.value
    val properties = headers.filterKeys {
        !it.equals("User-Agent", ignoreCase = true)
    }
    val httpFactory = DefaultHttpDataSource.Factory()
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(15_000)
        .setReadTimeoutMs(30_000)
        .setDefaultRequestProperties(properties)
    if (!userAgent.isNullOrBlank()) httpFactory.setUserAgent(userAgent)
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
        clearKeyLicenseUri(keyHex)?.let { licenseUri ->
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
private fun clearKeyLicenseUri(keyHex: String): String? {
    val keyBytes = ByteArray(16)
    for (i in 0 until 16) {
        val value = keyHex.substring(i * 2, i * 2 + 2).toIntOrNull(16)
            ?: return null
        keyBytes[i] = value.toByte()
    }
    fun b64Url(bytes: ByteArray): String = Base64.encodeToString(
        bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
    )
    val jwk = "{\"keys\":[{\"kty\":\"oct\",\"k\":\"${b64Url(keyBytes)}\"," +
        "\"kid\":\"${b64Url(ByteArray(16))}\"}],\"type\":\"temporary\"}"
    val encoded = Base64.encodeToString(
        jwk.toByteArray(Charsets.UTF_8), Base64.NO_WRAP,
    )
    return "data:application/json;base64,$encoded"
}
