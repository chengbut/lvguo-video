package com.lvguo.video.data

import java.net.HttpURLConnection
import java.net.URL
import java.security.cert.X509Certificate
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * 366 网飞猫配套：超清2/极速蓝光是 IP 直连 HTTPS
 * （https://<IP>:21302/.../1920/index.m3u8，302 跳另一
 * IP 端口），证书与 IP 不匹配，系统校验必拒、网页端
 * 黑屏即此因。容忍只开在两类连接上，绝不全局放开：
 * 1) 模块变体显式声明 tlsInsecure；
 * 2) 媒体地址本身是 IP 字面量 HTTPS（证书几乎不可能
 *    为 IP 签发，模块没声明也自动认，免源线改契约）。
 * 普通域名 HTTPS 照常严格校验。
 */
object TlsCompat {

    /** https 且主机是 IPv4/IPv6 字面量（非域名）。 */
    fun isIpLiteralHttps(url: String): Boolean {
        val parsed = try {
            URL(url.trim())
        } catch (e: Exception) {
            return false
        }
        if (!parsed.protocol.equals("https", true)) return false
        return isIpLiteral(parsed.host.orEmpty())
    }

    fun isIpLiteral(host: String): Boolean {
        val h = host.trim().removeSurrounding("[", "]")
        if (h.isEmpty()) return false
        if (h.contains(':')) {
            // IPv6 字面量：只含 hex/冒号/点（v4 映射尾）
            return h.all {
                it in '0'..'9' || it in 'a'..'f' ||
                    it in 'A'..'F' || it == ':' || it == '.'
            }
        }
        val parts = h.split('.')
        return parts.size == 4 && parts.all { part ->
            part.isNotEmpty() && part.length <= 3 &&
                part.all { it.isDigit() } &&
                (part.toIntOrNull() ?: -1) in 0..255
        }
    }

    private val trustAllFactory by lazy {
        val trustManager = object : X509TrustManager {
            override fun checkClientTrusted(
                chain: Array<out X509Certificate>?,
                authType: String?,
            ) = Unit

            override fun checkServerTrusted(
                chain: Array<out X509Certificate>?,
                authType: String?,
            ) = Unit

            override fun getAcceptedIssuers(): Array<X509Certificate> =
                emptyArray()
        }
        SSLContext.getInstance("TLS").apply {
            init(null, arrayOf<TrustManager>(trustManager), null)
        }.socketFactory
    }

    /**
     * [insecure] 为真且连接是 HTTPS 时，单连接放行证书
     * 校验（证书链+主机名）；其余连接原样不动。
     */
    fun applyIfNeeded(conn: HttpURLConnection, insecure: Boolean) {
        if (!insecure) return
        val https = conn as? HttpsURLConnection ?: return
        https.sslSocketFactory = trustAllFactory
        https.hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
    }
}
