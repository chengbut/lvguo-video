package com.lvguo.video.data

/**
 * 527/10133 合并源分组（同步 iOS 新令）：用户只面对两个
 * 分组，源在后台全自动池化，不在首页/历史/收藏显源名。
 * 分组一「绿果视频」默认网飞猫+大师兄+动漫共和国；
 * 分组二「绿果短剧」默认绿果视频+西饭短剧。成员可在
 * 资源界面设置里改；旧单源历史/收藏按其源所属分组
 * 归队（同源同属两组时分组一优先），不丢条目。
 */
object SourceGroups {
    const val VIDEO = "video"
    const val SHORT = "short"

    val DEFAULT_VIDEO: List<String> =
        listOf("ncat", "dsxys", "omofun")
    val DEFAULT_SHORT: List<String> =
        listOf("lvguo", "xifan")

    /** 合并源统一分类（两组同一界面同一首页）。 */
    val UNIFIED_CATEGORIES: List<String> = listOf(
        "全部", "电影", "剧集", "综艺", "动漫",
        "短剧", "纪录片", "原盘",
    )

    fun nameOf(groupId: String): String =
        if (groupId == SHORT) "绿果短剧" else "绿果视频"

    fun normalizeGroup(groupId: String): String =
        if (groupId == SHORT) SHORT else VIDEO

    /** 源所属分组：分组一优先（旧单源条目归队口径）。 */
    fun groupOfSource(
        source: String,
        video: List<String>,
        short: List<String>,
    ): String? = when {
        source.isEmpty() -> null
        source in video -> VIDEO
        source in short -> SHORT
        else -> null
    }

    /**
     * 模块分类名+分组归统一分类：原盘/纪录片先判
     * （含「电影」字样易误判），短剧先于剧集，
     * 番剧归动漫先于剧集；未匹配回「全部」，
     * 只在全部里出现，不丢内容。
     */
    fun unifiedOf(name: String, group: String = ""): String {
        val text = (name + " " + group).lowercase()
        return when {
            listOf("原盘", "蓝光", "4k", "uhd", "remux")
                .any { it in text } -> "原盘"
            listOf("纪录", "documentary", "docu")
                .any { it in text } -> "纪录片"
            listOf("短剧", "微短", "竖屏", "short")
                .any { it in text } -> "短剧"
            listOf(
                "动漫", "动画", "番剧", "国漫", "日漫",
                "二次元", "anime", "cartoon",
            ).any { it in text } -> "动漫"
            listOf("综艺", "真人秀", "脱口秀", "选秀", "variety")
                .any { it in text } -> "综艺"
            listOf("电影", "影片", "院线", "movie", "film")
                .any { it in text } -> "电影"
            listOf("剧", "drama", "series", "tv")
                .any { it in text } -> "剧集"
            else -> "全部"
        }
    }

    /** 条目标题/标签兜底归类（分类表缺失时用）。 */
    fun unifiedOfItem(
        title: String, tags: List<String>,
        contentType: String = "",
    ): String = unifiedOf(
        (tags + contentType).joinToString(" "),
        title.takeIf {
            listOf("纪录", "原盘", "短剧").any { k -> k in it }
        } ?: "",
    )
}

/** 不同源不同优化/分类/界面：每源一份画像，
 *  合并池化时按画像调超时、分类兜底与界面形态。 */
data class SourceProfile(
    val id: String,
    /** 该源强项统一分类（分类表对不上时兜底）。 */
    val strongCategory: String,
    /** 单源请求超时（慢源给足、快源快失败换线）。 */
    val timeoutMs: Long,
    /** 首页形态：grid 网格 / feed 竖屏流。 */
    val homeMode: String,
    /** 每分类最多拉几类（防单源打爆）。 */
    val maxCategories: Int,
)

object SourceProfiles {
    private val profiles = mapOf(
        "ncat" to SourceProfile("ncat", "电影", 15_000, "grid", 2),
        "dsxys" to SourceProfile("dsxys", "剧集", 15_000, "grid", 2),
        "omofun" to SourceProfile("omofun", "动漫", 12_000, "grid", 2),
        // 红果限流：串行慢给足、只拉一类防风控
        "lvguo" to SourceProfile("lvguo", "短剧", 20_000, "feed", 1),
        "xifan" to SourceProfile("xifan", "短剧", 12_000, "feed", 2),
    )
    fun of(id: String): SourceProfile =
        profiles[id] ?: SourceProfile(id, "全部", 15_000, "grid", 2)
    /** 分组界面：短剧组竖屏流、视频组网格（TV 恒网格）。 */
    fun groupHomeMode(groupId: String): String =
        if (groupId == SourceGroups.SHORT) "feed" else "grid"
}
