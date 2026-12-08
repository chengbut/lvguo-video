import Foundation

/// 多季剧的标题解析（修复轮 30）：模块把每一季当独立
/// 条目返回（《xxx 第一季》《xxx 第七季》各是一部剧），
/// 宿主按标题里的季标记把同系列各季认出来，在详情页
/// 里合成一个选季入口。只认明确标记（第X季 / 第X部 /
/// Season N / S1·S2），不猜裸数字后缀，避免把不相干
/// 的剧误合并。
/// （2.3.5 补推：上一轮 CI job 排队 15 分钟未获 macos-26
/// runner 即被取消，未编译；本行仅为重触发 CI，无行为改动）
/// （2.3.5 再补推：run 47866516879 同样排队 15 分 01 秒未获
/// macos-26 runner 被取消，未编译；本行仅为重触发 CI，无行为改动）
struct SeriesSeason {
    /// 系列名（去掉季标记后的标题，比较用已归一化）
    let base: String
    /// 季号（从 1 起）
    let season: Int
    /// 展示标签（标题里的原始写法，如「第七季」「第2季」）
    let label: String

    /// 归一化分隔符表（静态一份：normalizeBase 在选季
    /// 扫描里逐候选调用，旧版每次重建 Set）
    private static let baseSeparators: Set<Character> = [
        " ", "　", "·", "-", "—", "_", "：", ":", "、", "•", "/",
    ]

    /// 归一化：去全部空白与常见分隔符、转小写，比较
    /// 系列名时用，避免「xxx·第七季」与「xxx 第七季」
    /// 这类写法差异把同系列拆散
    static func normalizeBase(_ text: String) -> String {
        text
            .filter { !baseSeparators.contains($0) && !$0.isWhitespace }
            .lowercased()
    }

    /// 中文数字表（静态一份，理由同 baseSeparators）
    private static let chineseDigits: [Character: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
        "六": 6, "七": 7, "八": 8, "九": 9,
    ]

    /// 中文数字 → Int（一…九十九）；解析不出返回 nil
    static func chineseNumber(_ text: String) -> Int? {
        let digits = chineseDigits
        if text == "十" { return 10 }
        if let ten = text.firstIndex(of: "十") {
            let head = text[text.startIndex..<ten]
            let tail = text[text.index(after: ten)...]
            let tens = head.isEmpty ? 1 : digits[head.first ?? " "]
            let ones = tail.isEmpty ? 0 : digits[tail.first ?? " "]
            guard let tens, let ones else { return nil }
            return tens * 10 + ones
        }
        if text.count == 1, let value = digits[text.first ?? " "] {
            return value
        }
        return nil
    }

    /// 从标题解析季标记；没有明确标记返回 nil
    static func parse(_ title: String) -> SeriesSeason? {
        // 模式一：第X季 / 第X部（X 中文数字或阿拉伯数字）
        if let parsed = parseChineseMarker(title) {
            return parsed
        }
        // 模式二：Season N（大小写不敏感，常在结尾）
        if let span = seasonWordSpan(title) {
            var base = title
            base.removeSubrange(span.range)
            let baseNormalized = normalizeBase(base)
            if !baseNormalized.isEmpty {
                return SeriesSeason(
                    base: baseNormalized, season: span.season,
                    label: "第 \(span.season) 季"
                )
            }
        }
        // 模式三：S1 / S2（修复轮 35）：模块数据大量用
        // S 季标记（如《修仙五百年》S1/S2），旧版只认
        // 中文标记与 Season N，系统性漏查
        if let span = sMarkerSpan(title) {
            var base = title
            base.removeSubrange(span.range)
            let baseNormalized = normalizeBase(base)
            if !baseNormalized.isEmpty {
                return SeriesSeason(
                    base: baseNormalized, season: span.season,
                    label: span.label
                )
            }
        }
        return nil
    }

    /// 裸季标记取季号（选季约定，2.3.5）：remark 这类
    /// 只有标记本身的文本（「第1季」「S1」「Season 3」）
    /// 没有系列名，parse 因 base 为空返回 nil；这里只
    /// 取季号，供 seasons() 的 remark/title 用。三种
    /// 写法都认，都没有返回 nil
    static func seasonNumber(from text: String) -> Int? {
        if let span = chineseMarkerSpan(text) { return span.season }
        if let span = sMarkerSpan(text) { return span.season }
        return seasonWordSpan(text)?.season
    }

    /// 无标记标题是否就是系列本身（即第一季，2.3.6）：
    /// 归一化后的标题与系列名一致才认。第一季常只写
    /// 剧名不标「第一季」，第二季起才标「第二季/S2」；
    /// 只靠标题一致认亲，不猜裸数字，避免误合不相干
    /// 的剧。系列名（base）本身已是归一化形式。
    static func isFirstSeasonTitle(_ title: String, base: String) -> Bool {
        let normalized = normalizeBase(title)
        return !normalized.isEmpty && normalized == base
    }

    /// 无标记的第一季（2.3.6）：剧名本身就是系列名，
    /// 季号固定 1。供选季查找在当前条目无标记时用。
    static func firstSeason(base: String) -> SeriesSeason {
        SeriesSeason(base: base, season: 1, label: "第 1 季")
    }

    /// Season N 标记的落点：parse / seasonNumber /
    /// searchQuery 三处共用（原三处各写一遍同一正则
    /// 与数字提取，改一处漏一处）
    private static func seasonWordSpan(
        _ title: String
    ) -> (range: Range<String.Index>, season: Int)? {
        guard let range = title.range(
            of: #"(?i)season\s*(\d{1,3})"#,
            options: .regularExpression
        ) else { return nil }
        let numberText = title[range].lowercased()
            .replacingOccurrences(of: "season", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let season = Int(numberText), season >= 1 else {
            return nil
        }
        return (range: range, season: season)
    }

    /// 全角数字转半角（第１季 / S１ 这类写法）：模块
    /// 标题偶有全角，旧版 Int 解析直接失败、选季整链
    /// 不启动；只转 ０-９，其余字符原样
    private static func asciiDigits(_ text: String) -> String {
        String(text.map { character -> Character in
            guard let value = character.unicodeScalars.first?.value,
                  character.unicodeScalars.count == 1,
                  (0xFF10...0xFF19).contains(value),
                  let scalar = UnicodeScalar(value - 0xFF10 + 0x30)
            else { return character }
            return Character(scalar)
        })
    }

    /// 中文季标记的落点（修复轮 34）：逐个候选「第」扫
    /// 描，每个只看其后 5 字内的「季/部」，数字段先去
    /// 空格再解析（阿拉伯/中文数字都认），第一个解析
    /// 成功的就是季标记。旧版只认第一个「第」且数字
    /// 段不去空格——《全球死考：刚下刑场你让我去考试
    /// 第七季》真机标题带空格/异位时直接判「无季标
    /// 记」，选季整链没启动（2.1.3 日记实锤）
    private static func chineseMarkerSpan(
        _ title: String
    ) -> (range: Range<String.Index>, season: Int, label: String)? {
        var searchFrom = title.startIndex
        while let start = title[searchFrom...].firstIndex(of: "第") {
            let afterStart = title.index(after: start)
            var cursor = afterStart
            var steps = 0
            var markerIndex: String.Index?
            while cursor < title.endIndex, steps <= 5 {
                if title[cursor] == "季" || title[cursor] == "部" {
                    markerIndex = cursor
                    break
                }
                cursor = title.index(after: cursor)
                steps += 1
            }
            guard let markerIndex else {
                searchFrom = afterStart
                continue
            }
            let rawNumber = String(title[afterStart..<markerIndex])
            let numberText = asciiDigits(
                rawNumber.filter { !$0.isWhitespace }
            )
            let season: Int?
            if !numberText.isEmpty,
               numberText.allSatisfy({ $0.isNumber }) {
                season = Int(numberText)
            } else {
                season = chineseNumber(numberText)
            }
            if let season, season >= 1 {
                return (
                    range: start..<title.index(after: markerIndex),
                    season: season,
                    label: "第\(numberText)\(title[markerIndex])"
                )
            }
            searchFrom = afterStart
        }
        return nil
    }

    private static func parseChineseMarker(_ title: String) -> SeriesSeason? {
        guard let span = chineseMarkerSpan(title) else { return nil }
        var base = title
        base.removeSubrange(span.range)
        let baseNormalized = normalizeBase(base)
        guard !baseNormalized.isEmpty else { return nil }
        return SeriesSeason(
            base: baseNormalized, season: span.season,
            label: span.label
        )
    }

    /// S 季标记的落点（修复轮 35）：逐个候选 S/s 扫描，
    /// S 后直接跟 1–2 位阿拉伯数字（S1、s2、S01 都认，
    /// S01 即第 1 季）。S 前一位须不是拉丁字母或数字
    /// （开头可；中文、空白、分隔符、标点、闭括号都
    /// 可）——S 前粘着拉丁字母成词的不认（如「US1」）；
    /// 数字须是完整的一串，3 位以上不认（如 S123）；
    /// 数字后须是结尾或非数字，「S1E2」认作第 1 季
    /// （E 是非数字，标记只取 S1 一段，E2 留在系列名里）
    private static func sMarkerSpan(
        _ title: String
    ) -> (range: Range<String.Index>, season: Int, label: String)? {
        var searchFrom = title.startIndex
        while searchFrom < title.endIndex {
            guard let sIndex = title[searchFrom...].firstIndex(where: {
                $0 == "S" || $0 == "s" || $0 == "Ｓ" || $0 == "ｓ"
            }) else { return nil }
            let afterS = title.index(after: sIndex)
            // S 前一位：开头可；拉丁字母/数字粘着不可
            let beforeOK: Bool
            if sIndex == title.startIndex {
                beforeOK = true
            } else {
                let prev = title[title.index(before: sIndex)]
                beforeOK = !(prev.isASCII && prev.isLetter)
                    && !(prev.isASCII && prev.isNumber)
            }
            // 读 S 后的数字串（半角/全角数字都认）
            var cursor = afterS
            var digits = ""
            while cursor < title.endIndex,
                  title[cursor].isNumber,
                  title[cursor].isASCII
                    || ("０"..."９").contains(title[cursor]) {
                digits.append(title[cursor])
                cursor = title.index(after: cursor)
            }
            if beforeOK, (1...2).contains(digits.count),
               let season = Int(asciiDigits(digits)), season >= 1 {
                // S1E2 的集号段一并吃掉：旧版把 E2 留在
                // 系列名里，《xxx S1E2》与《xxx S2》的
                // 系列名对不上、认亲失败；集号不是系列
                // 名的一部分
                var end = cursor
                if end < title.endIndex,
                   title[end] == "E" || title[end] == "e" {
                    var episodeCursor = title.index(after: end)
                    var episodeDigits = 0
                    while episodeCursor < title.endIndex,
                          title[episodeCursor].isASCII,
                          title[episodeCursor].isNumber {
                        episodeCursor = title.index(after: episodeCursor)
                        episodeDigits += 1
                    }
                    if episodeDigits > 0 {
                        end = episodeCursor
                    }
                }
                return (
                    range: sIndex..<end,
                    season: season,
                    label: "第 \(season) 季"
                )
            }
            searchFrom = afterS
        }
        return nil
    }

    /// 系列头查询词（修复轮 31）：系列名里第一个强分
    /// 隔符之前的部分（如《全球死考：刚下刑场…》→
    /// 「全球死考」）。同一系列各季副标题常完全不同，
    /// 只靠系列全名互相搜不到，靠头兜底认亲；没有分
    /// 隔符时返回 nil（头即系列名本身，不必另查）
    static func headQuery(for title: String) -> String? {
        guard let base = searchQuery(for: title) else { return nil }
        return headPart(of: base)
    }

    /// 强分隔符表（系列头切分用，静态一份）
    private static let headSeparators: Set<Character> = [
        "：", ":", "·", "-", "—", "_", "、", "•", "/",
    ]

    /// 系列头（2.3.6）：查询词里第一个强分隔符之前的
    /// 部分。无标记标题走 searchQuery 拿不到查询词，
    /// 用这版直接从查询词里切头，供选季查找兜底。
    static func headPart(of query: String) -> String? {
        guard let cut = query.firstIndex(
            where: { headSeparators.contains($0) }
        )
        else { return nil }
        let head = String(query[query.startIndex..<cut])
            .trimmingCharacters(in: .whitespaces)
        return head.isEmpty ? nil : head
    }

    /// 两个标题是否同系列头（归一化比较，修复轮 31）：
    /// 头太短（不足 2 字）不认，防误合
    static func sameHead(_ lhs: String, _ rhs: String) -> Bool {
        guard let a = headQuery(for: lhs), let b = headQuery(for: rhs)
        else { return false }
        let normalizedA = normalizeBase(a)
        return normalizedA.count >= 2
            && normalizedA == normalizeBase(b)
    }

    /// 搜索查询词：归一化前的系列名（用解析时的原始
    /// 切法取标题去掉标记后的文本，带空格更贴近模块
    /// 搜索的模糊匹配）
    static func searchQuery(for title: String) -> String? {
        // 单遍尝试三种标记（与 parse 同序）：旧版先
        // parse() 全扫一遍确认、再逐模式重扫，选季
        // 查找里逐候选调用时白付一倍扫描；某模式去
        // 标记后为空时继续试下一模式（旧版直接回
        // nil，标题只剩一种标记时查询词丢失）
        func trimmedBase(
            _ span: Range<String.Index>?
        ) -> String? {
            guard let span else { return nil }
            var base = title
            base.removeSubrange(span)
            let trimmed = base.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            return trimmed.isEmpty ? nil : trimmed
        }
        if let query = trimmedBase(chineseMarkerSpan(title)?.range) {
            return query
        }
        if let query = trimmedBase(seasonWordSpan(title)?.range) {
            return query
        }
        return trimmedBase(sMarkerSpan(title)?.range)
    }
}
