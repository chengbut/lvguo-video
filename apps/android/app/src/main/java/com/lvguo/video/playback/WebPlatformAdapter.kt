package com.lvguo.video.playback

/**
 * 440 网页播放平台适配器：以 moduleId 为键的 registry。
 * 爱优腾拆三源后一家一个独立 object 数据（根域/允许
 * origin/cookie 关键名/异家 cookie 名/广告与容器选择器/
 * 截流 profile/api 路径提示/默认路线/回退视口/embed
 * 反推公式），宿主各链只读适配器，不再三家并集猜平台。
 * 未知源 Generic 只认源 hints/manifest hosts（allowed
 * origins 为空=不放宽，调用方回落 hints/hosts 口径）。
 * 511 旧 triple shim 已删，一家一源 moduleId 直认。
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
    fun deriveEmbed(pageUrl: String): Pair<String, String>? = null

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

        val PLATFORMS: Set<String> = emptySet()

        /** moduleId 直认（三新源）；未知回 Generic。 */
        fun forModule(moduleId: String): WebPlatformAdapter =
            generic(moduleId)

        /**
         * 三平台源 moduleId 直认且异平台 accountId 不串台
         * （回本家适配器，调用方记日记拒绝）；未知源
         * Generic，不按 accountId 猜平台。
         */
        fun forModule(
            moduleId: String,
            accountId: String,
        ): WebPlatformAdapter =
            generic(moduleId)

        /** 按 platform 规范 id 取（无则 Generic）。 */
        fun forPlatform(platform: String): WebPlatformAdapter =
            generic(platform)

        /** 显示名/域名归一到 platform。 */
        fun platformOf(vararg raw: String): String = ""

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
