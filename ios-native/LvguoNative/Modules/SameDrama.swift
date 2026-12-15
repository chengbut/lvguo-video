import Foundation
import UIKit

/// 同剧匹配 v2（宿主层，agg6 打分表）：当前剧在其他已装
/// 模块里找同剧，供锁集静默顶上免费版。严匹配不放松：
/// ≥80 静默同集播放，55-79 详情页同剧行点选，<55 不展示。
/// 命中率靠多轮变体重搜 + 别名沉淀 + 结构校验，不靠降阈值。
struct SameDramaMatch: Identifiable {
    var moduleId: String
    var item: DramaItem
    var score: Int
    /// 集号偏移（目标集 = 当前集 + offset），别名沉淀带回
    var episodeOffset: Int = 0
    var id: String { moduleId + ":" + item.sourceId }
}

enum SameDramaMatcher {
    /// 顺序：红果→西饭→黄果→ai2048→taiav，其余已装模块随后
    private static let priority = ["lvguo", "xifan", "hgai", "ai2048", "taiav"]
    private static let budget: TimeInterval = 8
    private static let maxConcurrent = 3
    private static let maxRoundsPerSource = 4
    private static let aliasTTL: TimeInterval = 30 * 24 * 3600

    private static var aliasFile: URL {
        AppData.directory.appendingPathComponent("same-drama-alias.json")
    }

    // MARK: - 入口

    /// 并发搜其他已装模块（总预算 8 秒、并发≤3、单源≤4 轮）。
    /// 成人源跟随成人语境：当前源非成人时不搜成人模块。
    @MainActor
    static func findMatches(
        for drama: DramaItem,
        currentModuleId: String,
        store: ModuleStore
    ) async -> [SameDramaMatch] {
        let currentAdult = store.modules
            .first { $0.id == currentModuleId }?.manifest?.adult == true
        var candidates = store.modules.filter {
            $0.id != currentModuleId && $0.enabled && $0.isUsable
                && (($0.manifest?.adult == true) == currentAdult) // 18+ 只在 18+ 间换、非 18+ 只在非 18+ 间换，绝不串
        }
        candidates.sort {
            let a = priority.firstIndex(of: $0.id) ?? priority.count
            let b = priority.firstIndex(of: $1.id) ?? priority.count
            return a < b
        }
        guard !candidates.isEmpty, !drama.title.isEmpty else { return [] }
        let deadline = Date().addingTimeInterval(budget)

        // 别名库零请求直达（负别名直接排除该对）
        var matches: [SameDramaMatch] = []
        var toSearch: [InstalledModule] = []
        for module in candidates {
            if isNegative(drama: drama, moduleId: module.id) { continue }
            if let hit = aliasHit(drama: drama, moduleId: module.id) {
                matches.append(hit)
            } else {
                toSearch.append(module)
            }
        }
        if matches.contains(where: { $0.score >= 80 }) {
            return sorted(matches)
        }

        // 分批并发，每批≤3；任一批出现 ≥80 立即停（护源+无感）
        var index = 0
        while index < toSearch.count, Date() < deadline {
            let batch = Array(
                toSearch[index..<min(index + maxConcurrent, toSearch.count)]
            )
            index += batch.count
            let found = await withTaskGroup(of: SameDramaMatch?.self) { group in
                for module in batch {
                    guard let provider = store.provider(for: module.id)
                    else { continue }
                    group.addTask {
                        await searchOne(
                            provider: provider, moduleId: module.id,
                            drama: drama, deadline: deadline
                        )
                    }
                }
                var out: [SameDramaMatch] = []
                for await match in group {
                    if let match { out.append(match) }
                }
                return out
            }
            matches.append(contentsOf: found)
            if matches.contains(where: { $0.score >= 80 }) { break }
        }
        // ≥80 自动顶上即沉淀别名；55-79 等用户点选 confirmAlias
        for match in matches where match.score >= 80 {
            saveAlias(drama: drama, match: match)
        }
        return sorted(matches)
    }

    private static func sorted(_ matches: [SameDramaMatch]) -> [SameDramaMatch] {
        matches.filter { $0.score >= 55 }.sorted { $0.score > $1.score }
    }

    /// 用户在同剧行点选确认后沉淀别名（之后零请求直达）
    static func confirmAlias(drama: DramaItem, match: SameDramaMatch) {
        saveAlias(drama: drama, match: match)
    }

    /// 错配反馈：记负别名，该对永不自动顶上
    static func markNegative(drama: DramaItem, match: SameDramaMatch) {
        var dict = loadAliasDict()
        let key = aliasKey(drama: drama)
        var perModule = dict[key] as? [String: Any] ?? [:]
        perModule[match.moduleId] = [
            "negative": true,
            "sourceId": match.item.sourceId,
            "ts": Date().timeIntervalSince1970,
        ] as [String: Any]
        dict[key] = perModule
        AppData.writeJSON(dict, to: aliasFile)
    }

    // MARK: - 单源变体轮次召回

    private enum VariantKind {
        case original, normalized, seasonForm, split
        case synonym, core, actorGenre, introNames
    }

    private struct Variant {
        var word: String
        var kind: VariantKind
    }

    private struct Scored {
        var item: DramaItem
        var score: Int
        var viaSynonym: Bool
    }

    private static func searchOne(
        provider: ModuleProvider, moduleId: String,
        drama: DramaItem, deadline: Date
    ) async -> SameDramaMatch? {
        var pool: [String: Scored] = [:]
        var rounds = 0
        for variant in variants(of: drama) {
            if rounds >= maxRoundsPerSource { break }
            // 变体间扣减剩余预算：每轮只给到截止
            // 时刻为止的时间，8 秒总预算硬（不兜底
            // 续命，剩余≤0 立即停）
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            rounds += 1
            guard let page = try? await provider.search(
                page: 1, query: variant.word, timeout: remaining
            ) else { continue }
            for item in page.items where !item.sourceId.isEmpty {
                if isNegativePair(
                    drama: drama, moduleId: moduleId,
                    sourceId: item.sourceId
                ) { continue }
                // 变体只召回不加分：打分按原始归一化标题算
                let value = score(drama, item, viaSynonym: variant.kind == .synonym)
                guard value >= 0 else { continue }
                if let old = pool[item.sourceId], old.score >= value {
                    continue
                }
                pool[item.sourceId] = Scored(
                    item: item, score: value,
                    viaSynonym: variant.kind == .synonym
                )
            }
            if pool.values.contains(where: { $0.score >= 80 }) { break }
        }
        guard !pool.isEmpty else { return nil }

        // 粗排前 3 精算：补详情（集数/简介/演员）+ 封面 pHash
        var top = Array(pool.values.sorted { $0.score > $1.score }.prefix(3))
        for i in top.indices {
            if Date() >= deadline { break }
            if top[i].item.totalEpisodes <= 0
                || top[i].item.desc.isEmpty
                || top[i].item.actors.isEmpty {
                // 补详情同样扣剩余预算：与截止时刻
                // 竞速，超时放弃精算不突破 8 秒
                let remaining = deadline.timeIntervalSinceNow
                let sourceId = top[i].item.sourceId
                let detail = remaining > 0
                    ? await withTaskGroup(
                        of: (drama: DramaItem, chapters: [ChapterItem])?.self
                    ) { group in
                        group.addTask {
                            try? await provider.detail(
                                sourceId: sourceId
                            )
                        }
                        group.addTask {
                            try? await Task.sleep(
                                nanoseconds: UInt64(remaining * 1_000_000_000)
                            )
                            return nil
                        }
                        let first = await group.next() ?? nil
                        group.cancelAll()
                        return first
                    }
                    : nil
                if let detail {
                    var merged = detail.drama
                    if merged.totalEpisodes <= 0 {
                        merged.totalEpisodes = detail.chapters.count
                    }
                    if merged.coverURL.isEmpty {
                        merged.coverURL = top[i].item.coverURL
                    }
                    if merged.title.isEmpty {
                        merged.title = top[i].item.title
                    }
                    top[i].item = merged
                }
            }
            let cover = await coverHashScore(
                drama.coverURL, top[i].item.coverURL, deadline: deadline
            )
            top[i].score = score(
                drama, top[i].item,
                viaSynonym: top[i].viaSynonym, coverOverride: cover
            )
        }
        guard let best = top.max(by: { $0.score < $1.score }),
              best.score >= 55 else { return nil }
        return SameDramaMatch(
            moduleId: moduleId, item: best.item, score: best.score
        )
    }

    /// 变体顺序：原名→归一化→季号式→主副拆分→同义词→
    /// 核心词→演员+题材→简介人名。去重后单源最多打 4 轮，
    /// 前面变体重复/为空时后面的自然补位。
    private static func variants(of drama: DramaItem) -> [Variant] {
        let parsed = parseTitle(drama.title)
        var out: [Variant] = []
        var seen = Set<String>()
        func add(_ word: String, _ kind: VariantKind) {
            let w = word.trimmingCharacters(in: .whitespaces)
            guard w.count >= 2, !seen.contains(w) else { return }
            seen.insert(w)
            out.append(Variant(word: w, kind: kind))
        }
        add(drama.title, .original)
        add(parsed.base, .normalized)
        if parsed.season > 1 || !parsed.implicit {
            add("\(parsed.base)第\(parsed.season)季", .seasonForm)
        }
        for part in splitParts(drama.title) { add(part, .split) }
        for word in synonymVariants(parsed.base) { add(word, .synonym) }
        add(coreWords(parsed.base), .core)
        if let actor = drama.actors.first, !actor.isEmpty {
            let genre = genreWord(in: parsed.base)
            add(genre.isEmpty ? actor : "\(actor) \(genre)", .actorGenre)
        }
        for name in introNames(drama.desc).prefix(2) {
            add("\(name) \(coreWords(parsed.base))", .introNames)
        }
        return out
    }

    private static func splitParts(_ title: String) -> [String] {
        var parts: [String] = []
        for sep in ["：", ":", "，", ","] {
            if let idx = title.firstIndex(of: Character(sep)) {
                parts.append(String(title[..<idx]))
                parts.append(String(title[title.index(after: idx)...]))
            }
        }
        if let idx = title.range(of: "之") {
            parts.append(String(title[..<idx.lowerBound]))
        }
        return parts.map { parseTitle($0).base }
    }

    /// 敏感词同义词替换（改名替换型，agg6 词表，持续扩充）
    private static let synonyms: [(String, [String])] = [
        ("霸总", ["总裁", "大佬"]), ("总裁", ["大佬"]),
        ("重生", ["归来", "回到"]), ("逆袭", ["翻身", "崛起"]),
        ("穿越", ["来到"]), ("甜宠", ["偏爱"]),
        ("炫富", [""]), ("千金", ["小姐", "身世"]),
        ("财神", ["福星"]), ("反派", ["反向"]),
        ("富二代", ["公子", ""]), ("战神", ["将军", "兵王"]),
        ("赘婿", ["上门女婿"]), ("神医", ["圣手"]),
        ("龙王", ["龙主"]), ("兵王", ["特种兵"]),
        ("首富", ["富豪"]), ("杀疯了", [""]),
        ("后妈", ["继母"]),
    ]

    private static func synonymVariants(_ base: String) -> [String] {
        var out: [String] = []
        for (word, replacements) in synonyms where base.contains(word) {
            for replacement in replacements {
                let variant = base.replacingOccurrences(
                    of: word, with: replacement
                )
                if variant.count >= 2, !out.contains(variant) {
                    out.append(variant)
                }
                if out.count >= 3 { return out }
            }
        }
        return out
    }

    private static func coreWords(_ base: String) -> String {
        let stop = Set<Character>("的了是我在和与之也都就还又把被让给")
        let kept = base.filter { !stop.contains($0) }
        return String(kept.prefix(8))
    }

    private static func genreWord(in base: String) -> String {
        for word in ["逆袭", "重生", "总裁", "甜宠", "穿越", "战神",
                     "神医", "赘婿", "千金", "复仇", "闪婚", "萌宝"]
        where base.contains(word) {
            return word
        }
        return ""
    }

    // MARK: - 归一化与季号

    private struct ParsedTitle {
        var base: String
        var season: Int
        var implicit: Bool
    }

    private static let marketingWords = [
        "合集", "完整版", "全集", "高清", "蓝光", "独家首播",
        "全网热播", "热播", "爆款", "强推", "必看", "免费看",
        "一口气看完", "精选", "推荐", "真人版", "AI版", "动态漫",
    ]

    /// 归一化：全半角、繁→简、小写、去标点/营销词；
    /// 季号抽取不删除（基名去季号，season 单独记）。
    private static func parseTitle(_ title: String) -> ParsedTitle {
        var text = title
        if let half = text.applyingTransform(
            .fullwidthToHalfwidth, reverse: false
        ) { text = half }
        if let simplified = text.applyingTransform(
            StringTransform(rawValue: "Traditional-Simplified"),
            reverse: false
        ) { text = simplified }
        text = text.lowercased()

        var season = 1
        var implicit = true
        let cnDigits: [Character: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
        ]
        func seasonValue(_ raw: String) -> Int? {
            if let n = Int(raw) { return n }
            if raw.count == 1, let c = raw.first { return cnDigits[c] }
            if raw.hasPrefix("十"), raw.count == 2,
               let c = raw.last, let n = cnDigits[c] { return 10 + n }
            return nil
        }
        let patterns = [
            "第([0-9一二三四五六七八九十]+)[季部]",
            "season\\s*([0-9]+)",
            "[（(]([0-9]+)[）)]\\s*$",
            "\\s([0-9]+)\\s*$",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                      in: text,
                      range: NSRange(text.startIndex..., in: text)
                  ),
                  let whole = Range(match.range, in: text),
                  let group = Range(match.range(at: 1), in: text),
                  let value = seasonValue(String(text[group])),
                  value >= 1, value <= 20
            else { continue }
            season = value
            implicit = false
            text.removeSubrange(whole)
            break
        }
        // 尾部集数噪声
        for pattern in ["全[0-9]+集", "更新至[0-9]+集", "[0-9]+集全"] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                text = regex.stringByReplacingMatches(
                    in: text,
                    range: NSRange(text.startIndex..., in: text),
                    withTemplate: ""
                )
            }
        }
        for word in marketingWords {
            text = text.replacingOccurrences(of: word.lowercased(), with: "")
        }
        for word in ["短剧", "漫剧"] where text.hasSuffix(word) {
            text = String(text.dropLast(word.count))
        }
        let base = text.filter { $0.isLetter || $0.isNumber }
        return ParsedTitle(base: base, season: season, implicit: implicit)
    }

    private static func normalizeText(_ text: String) -> String {
        var value = text.lowercased()
        if let simplified = value.applyingTransform(
            StringTransform(rawValue: "Traditional-Simplified"),
            reverse: false
        ) { value = simplified }
        return value.filter { $0.isLetter || $0.isNumber }
    }

    // MARK: - 打分表 v2（满分 100）

    /// 标题 50 + 集数 20 + 封面 15 + 简介 10 + 演员 5。
    /// 季号不一致直接排除（返回 -1）；封顶规则见 agg6。
    /// coverOverride 为 pHash 精算分，nil 时用 URL 同图兜底。
    static func score(
        _ a: DramaItem, _ b: DramaItem,
        viaSynonym: Bool = false, coverOverride: Int? = nil
    ) -> Int {
        let pa = parseTitle(a.title), pb = parseTitle(b.title)
        // 季号硬规则：不一致排除（隐含 1 与显式 1 等价）
        if pa.season != pb.season { return -1 }

        let title = titleScore(pa.base, pb.base)
        let episode = episodeScore(a.totalEpisodes, b.totalEpisodes)
        let cover = coverOverride ?? coverURLScore(a.coverURL, b.coverURL)
        let intro = introScore(a.desc, b.desc)
        let (actor, actorCap) = actorScore(a.actors, b.actors)

        var titlePart = title
        var cap = 100
        // 变体确认通道：同义词召回 + 结构三项全中，
        // 标题按弱等价 30 计且解除标题封顶
        let synonymChannel = viaSynonym
            && episode == 20 && cover >= 11 && intro >= 7
        if synonymChannel { titlePart = max(titlePart, 30) }
        if titlePart < 25, !synonymChannel { cap = min(cap, 79) }
        if title < 12, !synonymChannel { cap = min(cap, 54) }
        if episode == 0 { cap = min(cap, 54) }
        if b.totalEpisodes <= 0 { cap = min(cap, 79) }
        if a.totalEpisodes > 0, b.totalEpisodes > a.totalEpisodes {
            cap = min(cap, 79)
        }
        if actorCap { cap = min(cap, 79) }
        let total = titlePart + episode + cover + intro + actor
        return min(total, cap)
    }

    private static func titleScore(_ a: String, _ b: String) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 50 }
        if (a.hasPrefix(b) || b.hasPrefix(a)),
           abs(a.count - b.count) <= 2 { return 42 }
        var dice = bigramDice(a, b)
        if a.count >= 5, editDistance(a, b) <= 1 {
            dice = max(dice, 0.85)
        }
        switch dice {
        case 0.85...: return 38
        case 0.7..<0.85: return 30
        case 0.55..<0.7: return 22
        case 0.4..<0.55: return 12
        default: return 0
        }
    }

    /// 集数容差分档（agg6 3.1）
    private static func episodeScore(_ n: Int, _ m: Int) -> Int {
        guard n > 0, m > 0 else { return 0 }
        if m == n { return 20 }
        if abs(m - n) <= 2 { return 16 }
        if m < n, Double(m) >= 0.85 * Double(n) { return 12 }
        if m > n, Double(m) <= 1.15 * Double(n) { return 10 }
        return 0
    }

    /// 简介 bigram Dice + 人名锚点（满 10）
    private static func introScore(_ a: String, _ b: String) -> Int {
        let na = normalizeText(a), nb = normalizeText(b)
        guard na.count >= 10, nb.count >= 10 else { return 0 }
        let dice = bigramDice(na, nb)
        var value: Int
        switch dice {
        case 0.5...: value = 10
        case 0.35..<0.5: value = 7
        case 0.2..<0.35: value = 4
        default: value = 0
        }
        let namesA = Set(introNames(a)), namesB = Set(introNames(b))
        value += namesA.intersection(namesB).count * 2
        return min(value, 10)
    }

    /// 简介抽人名：引号内、X总/X小姐/X夫人
    private static func introNames(_ text: String) -> [String] {
        var names: [String] = []
        let patterns = [
            "[「『“]([^」』”]{2,4})[」』”]",
            "([\\u4e00-\\u9fa5]{1,3})(?:总|小姐|夫人|先生)",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern)
            else { continue }
            let matches = regex.matches(
                in: text, range: NSRange(text.startIndex..., in: text)
            )
            for match in matches {
                if let range = Range(match.range(at: 1), in: text) {
                    let name = String(text[range])
                    if !names.contains(name) { names.append(name) }
                }
            }
        }
        return names
    }

    /// 演员（满 5）：主演命中 5、任意 2 人 4、1 人 2；
    /// 双边有数据零命中封顶 79（强否决信号）
    private static func actorScore(
        _ a: [String], _ b: [String]
    ) -> (Int, Bool) {
        guard !a.isEmpty, !b.isEmpty else { return (0, false) }
        let hits = Set(a).intersection(Set(b))
        if hits.isEmpty { return (0, true) }
        if hits.contains(a[0]) || (a.count > 1 && hits.contains(a[1])) {
            return (5, false)
        }
        return (hits.count >= 2 ? 4 : 2, false)
    }

    private static func bigramDice(_ a: String, _ b: String) -> Double {
        func bigrams(_ s: String) -> Set<String> {
            let chars = Array(s)
            guard chars.count >= 2 else { return [s] }
            return Set((0..<chars.count - 1).map {
                String(chars[$0...$0 + 1])
            })
        }
        let setA = bigrams(a), setB = bigrams(b)
        guard !setA.isEmpty, !setB.isEmpty else { return 0 }
        let overlap = Double(setA.intersection(setB).count)
        return 2 * overlap / Double(setA.count + setB.count)
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > 1 { return 2 }
        guard !x.isEmpty, !y.isEmpty else { return max(x.count, y.count) }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                cur[j] = min(
                    prev[j] + 1, cur[j - 1] + 1,
                    prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)
                )
            }
            prev = cur
        }
        return prev[y.count]
    }

    // MARK: - 封面校验（pHash 主、dHash 辅，满 15）

    private static func coverURLScore(_ a: String, _ b: String) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 15 }
        func stem(_ url: String) -> String {
            let last = url.split(separator: "?").first.map(String.init) ?? url
            let name = last.split(separator: "/").last.map(String.init) ?? ""
            return normalizeText(
                name.split(separator: ".").first.map(String.init) ?? name
            )
        }
        let sa = stem(a), sb = stem(b)
        if sa.count >= 8, sa == sb { return 15 }
        return 0
    }

    /// 拉封面算 pHash/dHash；拉取失败分 0 不封顶。
    /// 同 URL 直接满分不拉图。
    private static func coverHashScore(
        _ a: String, _ b: String, deadline: Date
    ) async -> Int {
        if !a.isEmpty, a == b { return 15 }
        guard let urlA = URL(string: a), let urlB = URL(string: b),
              Date() < deadline else {
            return coverURLScore(a, b)
        }
        async let imageA = fetchCover(urlA)
        async let imageB = fetchCover(urlB)
        guard let imgA = await imageA, let imgB = await imageB,
              let hashA = perceptualHash(imgA),
              let hashB = perceptualHash(imgB)
        else { return coverURLScore(a, b) }
        let distance = (hashA.p ^ hashB.p).nonzeroBitCount
        var value: Int
        switch distance {
        case ...6: value = 15
        case 7...10: value = 11
        case 11...14: value = 6
        default: value = 0
        }
        if (hashA.d ^ hashB.d).nonzeroBitCount <= 8 {
            value = min(value + 2, 15)
        }
        return max(value, coverURLScore(a, b))
    }

    private static func fetchCover(_ url: URL) async -> UIImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        guard let (data, response) = try? await URLSession.shared
            .data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200,
            data.count <= 2_000_000
        else { return nil }
        return UIImage(data: data)
    }

    /// pHash：32×32 灰度 DCT 低频 8×8；dHash：9×8 梯度
    private static func perceptualHash(
        _ image: UIImage
    ) -> (p: UInt64, d: UInt64)? {
        guard let gray32 = grayscale(image, width: 32, height: 32),
              let gray9 = grayscale(image, width: 9, height: 8)
        else { return nil }
        // 二维 DCT-II，只算低频 8×8
        var low = [Double](repeating: 0, count: 64)
        for v in 0..<8 {
            for u in 0..<8 {
                var sum = 0.0
                for y in 0..<32 {
                    let cy = cos((2 * Double(y) + 1) * Double(v) * .pi / 64)
                    for x in 0..<32 {
                        let cx = cos(
                            (2 * Double(x) + 1) * Double(u) * .pi / 64
                        )
                        sum += gray32[y * 32 + x] * cx * cy
                    }
                }
                low[v * 8 + u] = sum
            }
        }
        let sorted = low.dropFirst().sorted()
        let median = sorted[sorted.count / 2]
        var p: UInt64 = 0
        for i in 0..<64 where low[i] > median {
            p |= 1 << UInt64(i)
        }
        var d: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 where gray9[y * 9 + x] > gray9[y * 9 + x + 1] {
                d |= 1 << UInt64(y * 8 + x)
            }
        }
        return (p, d)
    }

    private static func grayscale(
        _ image: UIImage, width: Int, height: Int
    ) -> [Double]? {
        guard let cg = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let ctx = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels.map(Double.init)
    }

    // MARK: - 别名库（30 天，确认沉淀/负别名）

    private static func aliasKey(drama: DramaItem) -> String {
        let parsed = parseTitle(drama.title)
        return "\(parsed.base)|\(parsed.season)"
    }

    private static func loadAliasDict() -> [String: Any] {
        AppData.readJSONDictionary(aliasFile) ?? [:]
    }

    private static func aliasEntry(
        drama: DramaItem, moduleId: String
    ) -> [String: Any]? {
        guard let perModule = loadAliasDict()[aliasKey(drama: drama)]
            as? [String: Any],
            let entry = perModule[moduleId] as? [String: Any],
            let ts = (entry["ts"] as? NSNumber)?.doubleValue,
            Date().timeIntervalSince1970 - ts < aliasTTL
        else { return nil }
        return entry
    }

    private static func isNegative(drama: DramaItem, moduleId: String) -> Bool {
        aliasEntry(drama: drama, moduleId: moduleId)?["negative"]
            as? Bool == true
    }

    private static func isNegativePair(
        drama: DramaItem, moduleId: String, sourceId: String
    ) -> Bool {
        guard let entry = aliasEntry(drama: drama, moduleId: moduleId),
              entry["negative"] as? Bool == true else { return false }
        return entry["sourceId"] as? String == sourceId
    }

    private static func aliasHit(
        drama: DramaItem, moduleId: String
    ) -> SameDramaMatch? {
        guard let entry = aliasEntry(drama: drama, moduleId: moduleId),
              entry["negative"] as? Bool != true,
              let itemDict = entry["item"] as? [String: Any]
        else { return nil }
        let item = DramaItem.parse(itemDict, fallbackSource: moduleId)
        guard !item.sourceId.isEmpty,
              parseTitle(item.title).season
                == parseTitle(drama.title).season
        else { return nil }
        return SameDramaMatch(
            moduleId: moduleId, item: item, score: 90,
            episodeOffset: (entry["offset"] as? NSNumber)?.intValue ?? 0
        )
    }

    private static func saveAlias(drama: DramaItem, match: SameDramaMatch) {
        var dict = loadAliasDict()
        let now = Date().timeIntervalSince1970
        // 顺手清过期条目，防无限长
        var pruned: [String: Any] = [:]
        for (key, value) in dict {
            guard let perModule = value as? [String: Any] else { continue }
            let kept = perModule.filter {
                guard let entry = $0.value as? [String: Any],
                      let ts = (entry["ts"] as? NSNumber)?.doubleValue
                else { return false }
                return now - ts < aliasTTL
            }
            if !kept.isEmpty { pruned[key] = kept }
        }
        dict = pruned
        let key = aliasKey(drama: drama)
        var perModule = dict[key] as? [String: Any] ?? [:]
        // 负别名不被自动沉淀覆盖
        if (perModule[match.moduleId] as? [String: Any])?["negative"]
            as? Bool == true { return }
        perModule[match.moduleId] = [
            "ts": now,
            "offset": match.episodeOffset,
            "item": [
                "source": match.item.source,
                "sourceId": match.item.sourceId,
                "title": match.item.title,
                "desc": match.item.desc,
                "cover": match.item.coverURL,
                "totalEpisode": match.item.totalEpisodes,
                "actors": match.item.actors,
            ] as [String: Any],
        ] as [String: Any]
        dict[key] = perModule
        AppData.writeJSON(dict, to: aliasFile)
    }
}
