package com.lvguo.video.data

/**
 * 详情页纯文本逻辑：错误摘要/分类、续播定位与主按钮文案。
 * errorSummary / resumeChapterIndex / clockText 逐行移植 iOS
 * DramaDetailView.errorSummary、Stores.HistoryResume 与 clockText；
 * classifyHint 为清单 3.9 的错误分类文案映射（iOS 无此层，
 * 按门控/VIP/登录/网络等常见失败原因给一句人话提示，
 * 原文仍在错误卡展开全文里一字不删）。纯函数，可单测。
 */
object DetailText {

    /**
     * 摘要 = 首个失败原因：优先第一行；单行长文取第一个「；」
     * 之前的段落（模块错误链正是以「；」拼接各路径）；段落仍
     * 过长时截到 90 字（仅折叠态的显示截断，展开全文不受影响）。
     */
    fun errorSummary(text: String): String {
        var summary = text.split("\n").firstOrNull() ?: text
        if (summary.length > 90) {
            val cut = summary.indexOf('；')
            if (cut > 0) summary = summary.substring(0, cut)
        }
        if (summary.length > 90) {
            summary = summary.substring(0, 90) + "…"
        }
        return summary
    }

    /**
     * 错误分类提示（3.9）：按关键词识别门控/VIP/登录/地区版权/
     * 超时网络/无地址，给一句可行动的人话；识别不出返回 null，
     * 只显示摘要本身，不编造原因。匹配大小写不敏感。
     */
    fun classifyHint(text: String): String? {
        val lower = text.lowercase()
        fun has(vararg keys: String) = keys.any { lower.contains(it) }
        return when {
            has("vip", "会员", "付费", "购买", "试看", "解锁", "开通") ->
                "这一集可能需要 VIP/付费权限，当前源账号未开通时取不到播放地址"
            has("登录", "login", "未登录", "token", "cookie", "401", "403") ->
                // 379 实际入口：我的页账号卡「登录」胶囊，
                // 或资源页模块卡上的「登录」胶囊（无「模块账号」页）
                "可能需要先登录该站源账号（我的页账号卡或资源页模块卡点「登录」），或登录已过期"
            has("地区", "版权", "下架", "不可用", "region", "copyright") ->
                "该内容在当前地区/版权下可能不可用"
            has("超时", "timeout", "timed out") ->
                "站源响应超时，可稍后重试"
            has("网络", "连接", "network", "connect", "dns", "ssl", "证书") ->
                "网络连接失败，检查网络后重试"
            has("没有返回可播放地址", "未返回可播放地址", "没有返回集数", "无播放地址") ->
                "模块没有返回可播放地址，源可能还没更新或该集暂不可播"
            has("加密", "cenc", "drm") ->
                "该集为加密流，可能无法离线下载或需换线路播放"
            else -> null
        }
    }

    /**
     * 续播目标集下标（移植 iOS HistoryResume.chapterIndex）：
     * 按历史集号在最新选集里匹配（集号取 episodeLabel 的整数值，
     * 非数字标签如「番外」不参与匹配）；已看完则跳到下一集，
     * 没有下一集停在当前集；无历史从第一集开始；集列表为空返回 -1。
     */
    fun resumeChapterIndex(
        episodeLabels: List<String>,
        historyEpisodeNumber: Int?,
        finished: Boolean,
    ): Int {
        if (episodeLabels.isEmpty()) return -1
        val episodeNumber = historyEpisodeNumber ?: return 0
        var foundCurrent: Int? = null
        for ((index, rawLabel) in episodeLabels.withIndex()) {
            val number = rawLabel.trim().toIntOrNull() ?: continue
            if (number == episodeNumber) {
                if (!finished) return index
                foundCurrent = index
            } else if (number > episodeNumber && foundCurrent == null) {
                return index
            }
        }
        return foundCurrent ?: (episodeLabels.size - 1)
    }

    /**
     * 集数口径文案（CatTV 对齐）：完结只认源明确标记/remark，
     * 显「已完结 · 全 N 集」绝不挂「更新至/新集」；未完结优先
     * 源 remark 原文（更新至N集等），无 remark 才按已知集数
     * 推导「更新至 N 集」；集数未知返回空不编造。
     */
    fun episodeBadge(
        finished: Boolean,
        remark: String,
        totalEpisodes: Int,
    ): String = when {
        finished && totalEpisodes > 0 ->
            "已完结 · 全 $totalEpisodes 集"
        finished -> "已完结"
        // remark 只认集数口径文案，源拿 remark 放画质/
        // 演员等杂文时不挂上卡片冒充更新状态
        remark.isNotBlank() && listOf(
            "集", "完结", "更新", "连载", "期",
        ).any { remark.contains(it) } -> remark.trim()
        totalEpisodes > 0 -> "更新至 $totalEpisodes 集"
        else -> ""
    }

    /** 是否已看完（iOS StationHistoryEntry.finished / Flutter 同口径）。 */
    fun isFinished(positionMs: Long, durationMs: Long): Boolean =
        durationMs > 1000 && positionMs >= durationMs - 1000

    /**
     * 主播放钮文案（iOS mainPlayTitle + 进度）：无历史「播放 · 第 N 集」；
     * 已看完「重播 · 第 N 集」；续播「继续播放 · 第 N 集」并带进度
     * （时长已知带百分比，未知带已看时钟）。
     */
    fun mainPlayTitle(
        episodeLabel: String,
        hasHistory: Boolean,
        finished: Boolean,
        positionMs: Long,
        durationMs: Long,
    ): String {
        if (!hasHistory) return "播放 · 第 $episodeLabel 集"
        if (finished) return "重播 · 第 $episodeLabel 集"
        val base = "继续播放 · 第 $episodeLabel 集"
        if (positionMs <= 0) return base
        return if (durationMs > 0) {
            val percent = (positionMs * 100 / durationMs).coerceIn(0, 99)
            "$base（已看 $percent%）"
        } else {
            "$base（${clockText(positionMs / 1000.0)}）"
        }
    }

    /** 秒数 → m:ss / h:mm:ss（同 iOS clockText）。 */
    fun clockText(seconds: Double): String {
        val total = Math.round(seconds).toInt()
        val hours = total / 3600
        val minutes = (total % 3600) / 60
        val rest = total % 60
        fun two(part: Int) = part.toString().padStart(2, '0')
        return if (hours > 0) {
            "$hours:${two(minutes)}:${two(rest)}"
        } else {
            "${two(minutes)}:${two(rest)}"
        }
    }
}
