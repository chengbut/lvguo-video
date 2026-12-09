package com.lvguo.video.ui

import android.content.Context
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource

/**
 * variant -> MediaSource：模块 resolveMedia 给的 headers（Cookie/Referer/
 * Origin/User-Agent 等）经 DefaultHttpDataSourceFactory 的
 * setDefaultRequestProperties 注入，HLS 分片请求同样带上。
 * 推荐流与全屏播放页共用，避免两处注入方式不一致。
 */
@OptIn(UnstableApi::class)
fun mediaSourceFor(context: Context, variant: UiVariant): MediaSource {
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
    return DefaultMediaSourceFactory(context)
        .setDataSourceFactory(httpFactory)
        .createMediaSource(MediaItem.fromUri(variant.url))
}
