package com.lvguo.video.data

/**
 * 多季剧的标题解析：逐函数移植 iOS Views/SeriesSeason.swift（唯一参照）。
 * 模块把每一季当独立条目返回（《xxx 第一季》《xxx 第七季》各是一部剧），
 * 宿主按标题里的季标记把同系列各季认出来，在详情页里合成一个选季入口。
 * 只认明确标记（第X季 / 第X部 / Season N / S1·S2），不猜裸数字后缀，
 * 避免把不相干的剧误合并。纯函数、无 Android 依赖，可单测。
 */
object SeriesSeason {

    /** 解析结果：[base] 归一化系列名、[season] 季号（从 1 起）、[label] 原始写法标签。 */
    data class Parsed(val base: String, val season: Int, val label: String)

    /** 归一化分隔符表（同 iOS baseSeparators）。 */
    private val baseSeparators = setOf(
        ' ', '　', '·', '-', '—', '_', '：', ':', '、', '•', '/',
    )

    /**
     * 归一化：去全部空白与常见分隔符、转小写，比较系列名时用，
     * 避免「xxx·第七季」与「xxx 第七季」这类写法差异把同系列拆散。
     */
    fun normalizeBase(text: String): String =
        text.filter { it !in baseSeparators && !it.isWhitespace() }.lowercase()

    private val chineseDigits = mapOf(
        '一' to 1, '二' to 2, '三' to 3, '四' to 4, '五' to 5,
        '六' to 6, '七' to 7, '八' to 8, '九' to 9,
    )

    /** 中文数字 → Int（一…九十九）；解析不出返回 null（同 iOS）。 */
    fun chineseNumber(text: String): Int? {
        if (text == "十") return 10
        val ten = text.indexOf('十')
        if (ten >= 0) {
            val head = text.substring(0, ten)
            val tail = text.substring(ten + 1)
            val tens = if (head.isEmpty()) 1 else chineseDigits[head.first()] ?: return null
            val ones = if (tail.isEmpty()) 0 else chineseDigits[tail.first()] ?: return null
            return tens * 10 + ones
        }
        if (text.length == 1) return chineseDigits[text.first()]
        return null
    }

    /** 从标题解析季标记；没有明确标记返回 null。模式顺序同 iOS：中文 → Season N → S 标记。 */
    fun parse(title: String): Parsed? {
        parseChineseMarker(title)?.let { return it }
        seasonWordSpan(title)?.let { span ->
            val base = normalizeBase(title.removeRange(span.start, span.end))
            if (base.isNotEmpty()) return Parsed(base, span.season, "第 ${span.season} 季")
        }
        sMarkerSpan(title)?.let { span ->
            val base = normalizeBase(title.removeRange(span.start, span.end))
            if (base.isNotEmpty()) return Parsed(base, span.season, span.label)
        }
        return null
    }

    /**
     * 裸季标记取季号（选季约定）：remark 这类只有标记本身的文本
     * （「第1季」「S1」「Season 3」）没有系列名，parse 因 base 为空
     * 返回 null；这里只取季号。顺序同 iOS：中文 → S 标记 → Season N。
     */
    fun seasonNumber(text: String): Int? {
        chineseMarkerSpan(text)?.let { return it.season }
        sMarkerSpan(text)?.let { return it.season }
        return seasonWordSpan(text)?.season
    }

    /**
     * 无标记标题是否就是系列本身（即第一季）：归一化后的标题与
     * 系列名一致才认。第一季常只写剧名不标「第一季」，第二季起
     * 才标「第二季/S2」；只靠标题一致认亲，不猜裸数字。
     */
    fun isFirstSeasonTitle(title: String, base: String): Boolean {
        val normalized = normalizeBase(title)
        return normalized.isNotEmpty() && normalized == base
    }

    /** 无标记的第一季：剧名本身就是系列名，季号固定 1。 */
    fun firstSeason(base: String): Parsed = Parsed(base, 1, "第 1 季")

    /** 标记落点：[start, end) 为标记在标题中的区间。 */
    private data class Span(val start: Int, val end: Int, val season: Int, val label: String)

    private val seasonWordRegex = Regex("""(?i)season\s*(\d{1,3})""")

    /** Season N 标记的落点（parse / seasonNumber / searchQuery 共用，同 iOS）。 */
    private fun seasonWordSpan(title: String): Span? {
        val match = seasonWordRegex.find(title) ?: return null
        val season = match.groupValues[1].toIntOrNull() ?: return null
        if (season < 1) return null
        return Span(match.range.first, match.range.last + 1, season, "第 $season 季")
    }

    /** 全角数字转半角（第１季 / S１ 这类写法）：只转 ０-９，其余原样。 */
    private fun asciiDigits(text: String): String =
        text.map { c -> if (c in '０'..'９') '0' + (c - '０') else c }.joinToString("")

    /**
     * 中文季标记的落点：逐个候选「第」扫描，每个只看其后 6 字内的
     * 「季/部」（iOS steps<=5 的检查窗口），数字段先去空格再解析
     * （阿拉伯/中文数字都认），第一个解析成功的就是季标记。
     */
    private fun chineseMarkerSpan(title: String): Span? {
        var searchFrom = 0
        while (true) {
            val start = title.indexOf('第', searchFrom)
            if (start < 0) return null
            val afterStart = start + 1
            var cursor = afterStart
            var steps = 0
            var markerIndex = -1
            while (cursor < title.length && steps <= 5) {
                if (title[cursor] == '季' || title[cursor] == '部') {
                    markerIndex = cursor
                    break
                }
                cursor++
                steps++
            }
            if (markerIndex < 0) {
                searchFrom = afterStart
                continue
            }
            val numberText = asciiDigits(
                title.substring(afterStart, markerIndex).filter { !it.isWhitespace() }
            )
            val season = if (numberText.isNotEmpty() && numberText.all { it.isDigit() }) {
                numberText.toIntOrNull()
            } else {
                chineseNumber(numberText)
            }
            if (season != null && season >= 1) {
                return Span(
                    start, markerIndex + 1, season,
                    "第$numberText${title[markerIndex]}",
                )
            }
            searchFrom = afterStart
        }
    }

    private fun parseChineseMarker(title: String): Parsed? {
        val span = chineseMarkerSpan(title) ?: return null
        val base = normalizeBase(title.removeRange(span.start, span.end))
        if (base.isEmpty()) return null
        return Parsed(base, span.season, span.label)
    }

    /**
     * S 季标记的落点：逐个候选 S/s 扫描，S 后直接跟 1–2 位阿拉伯
     * 数字（S1、s2、S01 都认）。S 前一位须不是拉丁字母或数字
     * （「US1」不认）；数字须是完整一串，3 位以上不认（S123）；
     * 「S1E2」认作第 1 季且集号段一并吃掉，不留在系列名里。
     */
    private fun sMarkerSpan(title: String): Span? {
        var searchFrom = 0
        while (searchFrom < title.length) {
            var sIndex = -1
            for (i in searchFrom until title.length) {
                val c = title[i]
                if (c == 'S' || c == 's' || c == 'Ｓ' || c == 'ｓ') {
                    sIndex = i
                    break
                }
            }
            if (sIndex < 0) return null
            val afterS = sIndex + 1
            val beforeOk = if (sIndex == 0) {
                true
            } else {
                val prev = title[sIndex - 1]
                !(prev.code < 128 && prev.isLetter()) &&
                    !(prev.code < 128 && prev.isDigit())
            }
            var cursor = afterS
            val digits = StringBuilder()
            while (cursor < title.length) {
                val c = title[cursor]
                val isNumber = c.isDigit() && (c.code < 128 || c in '０'..'９')
                if (!isNumber) break
                digits.append(c)
                cursor++
            }
            val season = if (beforeOk && digits.length in 1..2) {
                asciiDigits(digits.toString()).toIntOrNull()
            } else {
                null
            }
            if (season != null && season >= 1) {
                var end = cursor
                if (end < title.length && (title[end] == 'E' || title[end] == 'e')) {
                    var episodeCursor = end + 1
                    var episodeDigits = 0
                    while (episodeCursor < title.length &&
                        title[episodeCursor].code < 128 &&
                        title[episodeCursor].isDigit()
                    ) {
                        episodeCursor++
                        episodeDigits++
                    }
                    if (episodeDigits > 0) end = episodeCursor
                }
                return Span(sIndex, end, season, "第 $season 季")
            }
            searchFrom = afterS
        }
        return null
    }

    /**
     * 系列头查询词：系列名里第一个强分隔符之前的部分
     * （如《全球死考：刚下刑场…》→「全球死考」）。同一系列各季
     * 副标题常完全不同，只靠系列全名互相搜不到，靠头兜底认亲；
     * 没有分隔符时返回 null（头即系列名本身，不必另查）。
     */
    fun headQuery(title: String): String? {
        val base = searchQuery(title) ?: return null
        return headPart(base)
    }

    private val headSeparators = setOf('：', ':', '·', '-', '—', '_', '、', '•', '/')

    /** 系列头：查询词里第一个强分隔符之前的部分（无标记标题兜底用）。 */
    fun headPart(query: String): String? {
        val cut = query.indexOfFirst { it in headSeparators }
        if (cut < 0) return null
        val head = query.substring(0, cut).trim()
        return head.ifEmpty { null }
    }

    /** 两个标题是否同系列头（归一化比较）：头太短（不足 2 字）不认，防误合。 */
    fun sameHead(lhs: String, rhs: String): Boolean {
        val a = headQuery(lhs) ?: return false
        val b = headQuery(rhs) ?: return false
        val normalizedA = normalizeBase(a)
        return normalizedA.length >= 2 && normalizedA == normalizeBase(b)
    }

    /**
     * 搜索查询词：归一化前的系列名（标题去掉标记后的原始文本，
     * 带空格更贴近模块搜索的模糊匹配）。单遍尝试三种标记
     * （与 parse 同序），某模式去标记后为空时继续试下一模式。
     */
    fun searchQuery(title: String): String? {
        fun trimmedBase(span: Span?): String? {
            if (span == null) return null
            val trimmed = title.removeRange(span.start, span.end).trim()
            return trimmed.ifEmpty { null }
        }
        trimmedBase(chineseMarkerSpan(title))?.let { return it }
        trimmedBase(seasonWordSpan(title))?.let { return it }
        return trimmedBase(sMarkerSpan(title))
    }
}
