package com.lvguo.video.playback

/**
 * 440 网页播放平台适配器：以 moduleId 为键的 registry。
 * 爱优腾拆三源后一家一个独立 object 数据（根域/允许
 * origin/cookie 关键名/异家 cookie 名/广告与容器选择器/
 * 截流 profile/api 路径提示/默认路线/回退视口/embed
 * 反推公式），宿主各链只读适配器，不再三家并集猜平台。
 * 未知源 Generic 只认源 hints/manifest hosts（allowed
 * origins 为空=不放宽，调用方回落 hints/hosts 口径）。
 * 旧 triple 共存期按 accountId/platform 选本家适配器
 * （迁移期只读 shim，见 forModule）。
 */
data class WebPlatformAdapter(
    val moduleId: String,
    val platform: String,
    val displayName: String,
    val rootDomain: String,
    val allowedOrigins: List<String>,
    val cookieKeyNames: List<String>,
    val foreignCookieNames: Set<String>,
    val adSelectors: List<String>,
    val containerSelectors: List<String>,
    /** 截流 hook 扫描 profile：只装本家段。 */
    val streamProfile: String,
    val apiPathHints: List<String>,
    /** 默认路线 embed/lite/page。 */
    val defaultRoute: String,
    val fallbackViewportWidth: Int = 1280,
) {
    /** host 是否本家域（点边界，evilqq.com 不冒充）。 */
    fun ownsHost(host: String): Boolean {
        val h = host.trim().lowercase().trimEnd('.')
        if (h.isEmpty() || rootDomain.isEmpty()) return false
        return h == rootDomain || h.endsWith(".$rootDomain")
    }

    /** document-start origin 规则（只本家）。 */
    val documentStartOrigins: Set<String>
        get() = allowedOrigins.toSet()

    /**
     * 原页反推 embed/lite（单家公式，纯字符串零请求）；
     * 反推不出回 null 保持原样。返回 (url, route)。
     */
    fun deriveEmbed(pageUrl: String): Pair<String, String>? =
        when (platform) {
            "tencent" -> (Regex(
                "/cover/[A-Za-z0-9_-]+/([A-Za-z0-9_-]+)\\.html",
            ).find(pageUrl)?.groupValues?.get(1)
                ?: Regex(
                    "/x/page/([A-Za-z0-9_-]+)\\.html",
                ).find(pageUrl)?.groupValues?.get(1)
                ?: Regex("[?&]vid=([A-Za-z0-9_-]+)")
                    .find(pageUrl)?.groupValues?.get(1))
                ?.let {
                    "https://v.qq.com/txp/iframe/" +
                        "player.html?vid=" + it +
                        "&autoplay=true&show1080p=1" to "embed"
                }
            "youku" -> (Regex(
                "player\\.youku\\.com/embed/" +
                    "([A-Za-z0-9%=_-]+)",
            ).find(pageUrl)?.groupValues?.get(1)
                ?: Regex(
                    "v_show/id_([A-Za-z0-9%=_-]+?)" +
                        "(?:\\.html|\\?|#|$)",
                ).find(pageUrl)?.groupValues?.get(1))?.let {
                "https://player.youku.com/embed/" + it +
                    "?autoplay=true" to "embed"
            }
            "iqiyi" -> Regex(
                "iqiyi\\.com/(v_[A-Za-z0-9]+)\\.html",
            ).find(pageUrl)?.groupValues?.get(1)?.let {
                "https://m.iqiyi.com/" + it + ".html" to "lite"
            }
            else -> null
        }

    companion object {
        /** 通用广告选择器（三家+通用口径的通用段）。 */
        val GENERIC_AD_SELECTORS = listOf(
            "[class*=\"ad-container\"]",
            "[class*=\"preroll\"]",
            "[class*=\"player-ad\"]",
            "[class*=\"video-ad\"]",
        )

        /** 通用容器选择器（铺满段的通用部分）。 */
        val GENERIC_CONTAINER_SELECTORS = listOf(
            ".main-player-wrapper",
            ".main-player-container",
            ".container-player",
            "#player",
            "#playerBox",
            ".player-box",
            "iframe",
        )

        val TENCENT = WebPlatformAdapter(
            moduleId = "tencent",
            platform = "tencent",
            displayName = "腾讯视频",
            rootDomain = "qq.com",
            allowedOrigins = listOf("https://*.qq.com"),
            cookieKeyNames = listOf(
                "main_login", "vqq_vuserid", "vqq_openid",
                "vqq_access_token", "vqq_vusession",
            ),
            // 原样搬 429 白名单，不改名集
            foreignCookieNames = setOf(
                "P00001", "P00003", "authcookie",
                "cna", "P_sck", "P_gck", "P_pck_rm",
                "disrd",
            ),
            adSelectors = listOf("[class*=\"txp_ad\"]") +
                GENERIC_AD_SELECTORS,
            containerSelectors = listOf(
                ".txp_video_container", ".txp_video",
                ".txp_player",
            ) + GENERIC_CONTAINER_SELECTORS,
            streamProfile = "tencent",
            apiPathHints = listOf("getvinfo", "dash"),
            defaultRoute = "embed",
        )

        val IQIYI = WebPlatformAdapter(
            moduleId = "iqiyi",
            platform = "iqiyi",
            displayName = "爱奇艺",
            rootDomain = "iqiyi.com",
            allowedOrigins = listOf("https://*.iqiyi.com"),
            cookieKeyNames = listOf(
                "P00001", "P00003", "authcookie",
            ),
            foreignCookieNames = setOf(
                "main_login", "vqq_vuserid",
                "vqq_access_token", "vqq_vusession",
                "cna", "P_sck", "P_gck", "P_pck_rm",
                "disrd",
            ),
            adSelectors = listOf("[class*=\"iqp-ad\"]") +
                GENERIC_AD_SELECTORS,
            containerSelectors = listOf(
                ".iqp-player", ".iqp-player-video",
            ) + GENERIC_CONTAINER_SELECTORS,
            streamProfile = "iqiyi",
            apiPathHints = listOf("dash", "m3u8", "vod"),
            defaultRoute = "lite",
        )

        val YOUKU = WebPlatformAdapter(
            moduleId = "youku",
            platform = "youku",
            displayName = "优酷",
            rootDomain = "youku.com",
            allowedOrigins = listOf("https://*.youku.com"),
            cookieKeyNames = listOf(
                "P_sck", "disrd", "P_gck", "P_pck_rm",
            ),
            foreignCookieNames = setOf(
                "main_login", "vqq_vuserid",
                "vqq_access_token", "vqq_vusession",
                "P00001", "P00003", "authcookie",
            ),
            adSelectors = GENERIC_AD_SELECTORS,
            containerSelectors = listOf(
                "#flashbox", ".youku-player",
            ) + GENERIC_CONTAINER_SELECTORS,
            streamProfile = "youku",
            apiPathHints = listOf("ups", "m3u8_url", "playlist"),
            defaultRoute = "embed",
        )

        private val REGISTRY = mapOf(
            "tencent" to TENCENT,
            "iqiyi" to IQIYI,
            "youku" to YOUKU,
        )

        val PLATFORMS: Set<String> = REGISTRY.keys

        /** moduleId 直认（三新源）；未知回 Generic。 */
        fun forModule(moduleId: String): WebPlatformAdapter =
            REGISTRY[moduleId] ?: generic(moduleId)

        /**
         * 旧 triple 迁移期只读 shim：moduleId=triple 时
         * 按 accountId/platform（规范 id）选本家适配器；
         * 三新源 moduleId 直认且异平台 accountId 不串台
         * （回本家适配器，调用方记日记拒绝）。
         */
        fun forModule(
            moduleId: String,
            accountId: String,
        ): WebPlatformAdapter = when {
            moduleId in REGISTRY -> REGISTRY.getValue(moduleId)
            moduleId == "triple" ->
                REGISTRY[accountId] ?: generic(moduleId)
            else -> generic(moduleId)
        }

        /** 按 platform 规范 id 取（无则 Generic）。 */
        fun forPlatform(platform: String): WebPlatformAdapter =
            REGISTRY[platform] ?: generic(platform)

        /** 显示名/域名归一到 platform（迁移期 shim 用）。 */
        fun platformOf(vararg raw: String): String {
            for (value in raw) {
                val v = value.trim().lowercase()
                if (v.isEmpty()) continue
                when {
                    v in PLATFORMS -> return v
                    "腾讯" in value || TENCENT.ownsHost(v) ->
                        return "tencent"
                    "爱奇艺" in value || IQIYI.ownsHost(v) ->
                        return "iqiyi"
                    "优酷" in value || YOUKU.ownsHost(v) ->
                        return "youku"
                }
            }
            return ""
        }

        /** 未知源：只认源 hints/manifest hosts，不预置域。 */
        fun generic(moduleId: String): WebPlatformAdapter =
            WebPlatformAdapter(
                moduleId = moduleId,
                platform = "",
                displayName = moduleId,
                rootDomain = "",
                allowedOrigins = emptyList(),
                cookieKeyNames = emptyList(),
                foreignCookieNames = emptySet(),
                adSelectors = GENERIC_AD_SELECTORS,
                containerSelectors =
                    GENERIC_CONTAINER_SELECTORS,
                streamProfile = "generic",
                apiPathHints = listOf(
                    "playlist", "m3u8", "vod", "play",
                    "video", "stream",
                ),
                defaultRoute = "page",
            )
    }
}
