import Foundation

/// 模块返回的宽松 JSON 的取值助手：与 Go 核心 models.go 的处理方式对齐
/// （字段类型不固定，字符串/数字/对象都可能出现）。
enum JSON {
    static func dictString(_ value: Any?) -> String {
        switch value {
        case let text as String:
            return text
        case let number as NSNumber:
            return number.stringValue
        default:
            return ""
        }
    }

    static func dictInt(_ value: Any?) -> Int {
        switch value {
        case let number as NSNumber:
            return number.intValue
        case let text as String:
            return Int(text.trimmingCharacters(in: .whitespaces)) ?? 0
        default:
            return 0
        }
    }

    static func dictInt64(_ value: Any?) -> Int64 {
        switch value {
        case let number as NSNumber:
            return number.int64Value
        case let text as String:
            return Int64(text.trimmingCharacters(in: .whitespaces)) ?? 0
        default:
            return 0
        }
    }

    static func dictBool(_ value: Any?) -> Bool {
        (value as? Bool) ?? false
    }

    static func dictStringArray(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap { item in
            (item as? String) ?? (item as? NSNumber)?.stringValue
        }
    }

    /// 对应 Go 的 NativeText：字符串直接用；对象取 url/src/cover/image/pic；
    /// 数组取第一个能取到的文本。
    static func nativeText(_ value: Any?, depth: Int = 0) -> String {
        // 递归深度上限（批次 D）：模块返回的嵌套结构
        // 不受宿主控制，深嵌套不能把解析栈打爆
        guard depth < 8 else { return "" }
        switch value {
        case let text as String:
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case let dict as [String: Any]:
            for key in ["url", "src", "cover", "image", "pic"] {
                let text = nativeText(dict[key], depth: depth + 1)
                if !text.isEmpty {
                    return text
                }
            }
            return ""
        case let array as [Any]:
            for entry in array.prefix(64) {
                let text = nativeText(entry, depth: depth + 1)
                if !text.isEmpty {
                    return text
                }
            }
            return ""
        case let number as NSNumber:
            return number.stringValue
        default:
            return ""
        }
    }
}

struct CatalogCategory: Identifiable, Equatable {
    var id: String
    var name: String
    /// 模块自带推荐分类标记（红果 4.0.4 起 categories
    /// 首项「推荐流」带 recommendable/recommendId）：
    /// 宿主据此不再自加合成「推荐」，免首页两个推荐
    var recommendable: Bool = false

    static func parseList(_ value: Any?) -> [CatalogCategory] {
        if let array = value as? [Any] {
            // 分类条数上限（批次 D）：防模块回超大数组
            // 把首页解析与渲染拖垮，正常分类远不及此
            return array.prefix(512).compactMap { item in
                guard let dict = item as? [String: Any] else { return nil }
                return CatalogCategory(
                    id: JSON.dictString(dict["id"]),
                    name: JSON.dictString(dict["name"]),
                    recommendable: JSON.dictBool(dict["recommendable"])
                        || JSON.dictInt(dict["recommendable"]) != 0
                        || !JSON.dictString(dict["recommendId"]).isEmpty
                )
            }
        }
        // Go Categories 还接受 {items: [...], incomplete: bool} 形状
        if let dict = value as? [String: Any], let array = dict["items"] as? [Any] {
            return parseList(array)
        }
        return []
    }
}

/// 首页/搜索的一条剧目：字段对应 Go 的 Drama
struct DramaItem: Identifiable, Equatable {
    var id: String = ""        // "source:sourceId"
    var source: String = ""
    var sourceId: String = ""
    var title: String = ""
    var desc: String = ""
    var coverURL: String = ""
    var totalEpisodes: Int = 0

    private static let coverKeys = [
        "cover", "coverUrl", "cover_url", "image", "imageUrl", "image_url",
        "img", "pic", "picture", "poster", "thumb", "thumbnail",
    ]
    private static let episodeKeys = [
        "totalEpisode", "total_episode", "chapterCount", "chapter_count",
        "episodeCount", "episode_count", "total", "episodes",
    ]

    static func parse(_ dict: [String: Any], fallbackSource: String) -> DramaItem {
        var item = DramaItem()
        item.source = JSON.dictString(dict["source"]).isEmpty
            ? fallbackSource
            : JSON.dictString(dict["source"])
        item.sourceId = JSON.dictString(dict["sourceId"])
        item.id = JSON.dictString(dict["id"]).isEmpty
            ? "\(item.source):\(item.sourceId)"
            : JSON.dictString(dict["id"])
        let title = JSON.dictString(dict["title"])
        let name = JSON.dictString(dict["name"])
        item.title = !title.isEmpty ? title : (!name.isEmpty ? name : "短剧")
        let desc = JSON.dictString(dict["desc"])
        item.desc = !desc.isEmpty ? desc : JSON.dictString(dict["intro"])
        for key in coverKeys {
            let cover = JSON.nativeText(dict[key])
            if !cover.isEmpty {
                item.coverURL = cover
                break
            }
        }
        for key in episodeKeys {
            if dict[key] != nil {
                item.totalEpisodes = JSON.dictInt(dict[key])
                break
            }
        }
        return item
    }
}

/// 一集：字段对应 Go 的 Chapter。raw 保留原始 JSON 字典，
/// resolveMedia 时按 Go Task.chapter 的形状原样回传给模块。
struct ChapterItem: Identifiable {
    var id: String = ""
    var title: String = ""
    var episodeLabel: String = ""
    var referer: String = ""
    /// VIP/付费标识（只标识不绕过）：模块 raw 里带
    /// vip/lock/paid 等标记时为 "VIP" 或 "付费"，
    /// 无标记为空串，选集格子据此挂徽标
    var paidBadge: String = ""
    var raw: [String: Any] = [:]

    /// 宽松真值：Bool、非零数字、"1"/"true"/"yes"
    /// 都算标记成立（模块字段类型不固定）
    private static func flag(_ dict: [String: Any], _ keys: [String]) -> Bool {
        for key in keys {
            switch dict[key] {
            case let value as Bool where value:
                return true
            case let value as NSNumber where value.doubleValue != 0:
                return true
            case let value as String:
                let text = value.trimmingCharacters(in: .whitespaces).lowercased()
                if ["1", "true", "yes"].contains(text) { return true }
            default:
                continue
            }
        }
        return false
    }

    static func parse(_ dict: [String: Any], index: Int) -> ChapterItem {
        var item = ChapterItem()
        item.id = JSON.dictString(dict["id"])
        item.title = JSON.dictString(dict["title"])
        if flag(dict, ["vip", "isVip", "is_vip", "vipOnly", "vip_only"]) {
            item.paidBadge = "VIP"
        } else if flag(dict, [
            "lock", "locked", "isLocked", "is_locked",
            "paid", "isPaid", "is_paid", "needPay", "need_pay",
        ]) {
            item.paidBadge = "付费"
        }
        // videoUrl / pageUrl / mediaSize 已删（修复轮 32
        // 清理）：只写不读；模块原样回传走 raw 字典，不受影响
        item.referer = JSON.dictString(dict["referer"])
        item.episodeLabel = episodeString(dict["currentEpisode"], fallback: index + 1)
        if item.title.isEmpty {
            item.title = "第 \(item.episodeLabel) 集"
        }
        item.raw = dict
        return item
    }

    /// 对应 Go Chapter.EpisodeString：字符串原样、数字取整、都没有用序号兜底
    static func episodeString(_ value: Any?, fallback: Int) -> String {
        if let text = value as? String,
           !text.trimmingCharacters(in: .whitespaces).isEmpty {
            return text.trimmingCharacters(in: .whitespaces)
        }
        if let number = value as? NSNumber, number.doubleValue > 0 {
            return String(Int(number.doubleValue))
        }
        return String(fallback)
    }
}

struct DramaPage {
    var items: [DramaItem] = []
    var hasMore: Bool = false
    var warning: String = ""

    static func parse(_ value: Any?, fallbackSource: String) -> DramaPage {
        guard let dict = value as? [String: Any] else { return DramaPage() }
        var page = DramaPage()
        // 单页条数上限（批次 D）：一页正常几十条，
        // 超限截断保渲染与内存
        page.items = (dict["items"] as? [Any] ?? [])
            .prefix(1000).compactMap { entry in
            (entry as? [String: Any]).map {
                DramaItem.parse($0, fallbackSource: fallbackSource)
            }
        }
        page.hasMore = JSON.dictBool(dict["hasMore"])
        page.warning = JSON.dictString(dict["warning"])
        return page
    }
}

struct MediaCredentials {
    var cookie: String = ""
    var origin: String = ""
    var referer: String = ""
    var userAgent: String = ""

    static func parse(_ value: Any?) -> MediaCredentials? {
        guard let dict = value as? [String: Any] else { return nil }
        var credentials = MediaCredentials()
        credentials.cookie = JSON.dictString(dict["cookie"])
        credentials.origin = JSON.dictString(dict["origin"])
        credentials.referer = JSON.dictString(dict["referer"])
        credentials.userAgent = JSON.dictString(dict["userAgent"])
        // expiresMs 已删（修复轮 32 清理）：解码后从未
        // 用于任何过期判断，只写不读
        return credentials
    }
}

/// 播放计划里的一个画质变体：字段与 Go ProviderMedia 的
/// url/playlist/credentials/referer 一一对应，凭据头在解析时
/// 就地展开（变体缺凭据时回落到外层凭据，同 Go/Dart）。
struct MediaVariant {
    var quality: Int = 0
    var url: String = ""
    /// 同档备用线路地址（模块 variants[].backupUrls，
    /// lvguo 每档双 CDN）：主地址播放失败时播放层按
    /// 序切备用，不必重新问模块取流
    var backupUrls: [String] = []
    var playlistText: String = ""
    var headers: [String: String] = [:]
    var durationMs: Int64 = 0
    /// 计划自带的 CENC 解密密钥（对应 Go jsMedia 的
    /// cencKey 字段，老版经它解开 encv/enca 流），已
    /// 归一化成 FFmpeg decryption_key 用的 hex 串。
    /// 红线：只在内存里流转——绝不落盘、绝不进日记
    /// 与失败页，日记只记「有/无」。
    var decryptionKeyHex: String = ""

    var isPlayable: Bool { !url.isEmpty || !playlistText.isEmpty }
}

/// resolveMedia 的结果 → 播放计划（对应 Dart 侧 PlaybackPlan）。
/// 全部变体都保留：播放页的清晰度切换与恢复时的「备用线路」
/// 直接用变体重开，不必再问模块。
struct MediaPlan {
    var url: String = ""
    var headers: [String: String] = [:]
    var quality: Int = 0
    var qualities: [Int] = []
    /// 模块只回了内嵌播放列表文本、没有 URL 时非空（经本地代理播放）
    var playlistText: String = ""
    var durationMs: Int64 = 0
    /// 所选变体的备用线路地址（同 MediaVariant.backupUrls）
    var backupUrls: [String] = []
    /// 所选变体自带的 CENC 密钥（hex；红线同 MediaVariant）
    var decryptionKeyHex: String = ""
    var variants: [MediaVariant] = []

    var isPlayable: Bool { !url.isEmpty || !playlistText.isEmpty }

    /// 计划自带的 CENC 密钥 → hex 串（修复轮 10，对齐
    /// 老版链路：Go jsMedia.cencKey 是 []byte，JSON 形
    /// 态为 base64 串；Go 转 hex 后经 mpv 的
    /// demuxer-lavf-o decryption_key 传给 FFmpeg mov
    /// 解复用器）。只接受能严格解出的 16 字节：32 位
    /// hex 串、base64 串、字节数组；其余一律当无密钥。
    /// 返回值只在内存流转，绝不写日记/落盘。
    private static func cencKeyHex(from value: Any?) -> String {
        func hexString(_ bytes: [UInt8]) -> String? {
            bytes.count == 16
                ? bytes.map { String(format: "%02x", $0) }.joined()
                : nil
        }
        switch value {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count == 32, trimmed.allSatisfy({ $0.isHexDigit }) {
                var bytes: [UInt8] = []
                var index = trimmed.startIndex
                while index < trimmed.endIndex {
                    let next = trimmed.index(index, offsetBy: 2)
                    guard let byte = UInt8(trimmed[index..<next], radix: 16)
                    else { return "" }
                    bytes.append(byte)
                    index = next
                }
                if let result = hexString(bytes) { return result }
            }
            if let data = Data(base64Encoded: trimmed) {
                return hexString([UInt8](data)) ?? ""
            }
            return ""
        case let array as [Any]:
            guard array.count == 16 else { return "" }
            var bytes: [UInt8] = []
            for item in array {
                guard let number = item as? NSNumber else { return "" }
                bytes.append(UInt8(truncating: number))
            }
            return hexString(bytes) ?? ""
        default:
            return ""
        }
    }

    /// 一个媒体字典（外层或某个变体）→ 变体：凭据展开成请求头
    private static func variant(
        from dict: [String: Any], fallback: [String: Any]?
    ) -> MediaVariant {
        var source = dict
        if source["credentials"] == nil, let fallback {
            source["credentials"] = fallback["credentials"]
        }
        if JSON.dictString(source["referer"]).isEmpty, let fallback {
            source["referer"] = fallback["referer"]
        }
        if source["cencKey"] == nil, let fallback {
            source["cencKey"] = fallback["cencKey"]
        }
        if source["backupUrls"] == nil, let fallback {
            source["backupUrls"] = fallback["backupUrls"]
        }
        var variant = MediaVariant()
        variant.quality = JSON.dictInt(source["quality"])
        variant.url = JSON.dictString(source["url"])
        // 备用线路：只认 http/https、去空去重、上限
        // 8 条（防模块塞超大数组）；与主地址相同的丢弃
        var seenBackup = Set<String>()
        variant.backupUrls = JSON.dictStringArray(source["backupUrls"])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { candidate in
                guard candidate.hasPrefix("https://")
                    || candidate.hasPrefix("http://"),
                    candidate != variant.url
                else { return false }
                return seenBackup.insert(candidate).inserted
            }
            .prefix(8).map { $0 }
        variant.playlistText = JSON.dictString(source["playlist"])
        variant.durationMs = JSON.dictInt64(source["durationMs"])
        // 密钥随变体（老版 Go 同口径：nativePlan.Key 取
        // 所选那条线路自己的 CENCKey）；变体缺时已按
        // 上面的回落取外层，decryptionKey 是计划级
        // hex 形态的兜底字段名
        variant.decryptionKeyHex = cencKeyHex(from: source["cencKey"])
        if variant.decryptionKeyHex.isEmpty {
            variant.decryptionKeyHex = cencKeyHex(from: source["decryptionKey"])
        }
        var referer = JSON.dictString(source["referer"])
        if let credentials = MediaCredentials.parse(source["credentials"]) {
            if !credentials.cookie.isEmpty {
                variant.headers["Cookie"] = credentials.cookie
            }
            if !credentials.userAgent.isEmpty {
                variant.headers["User-Agent"] = credentials.userAgent
            }
            if !credentials.origin.isEmpty {
                variant.headers["Origin"] = credentials.origin
            }
            if !credentials.referer.isEmpty {
                referer = credentials.referer
            }
        }
        if !referer.isEmpty {
            variant.headers["Referer"] = referer
        }
        return variant
    }

    /// officialTiers 条目：防御性解析结果（只在 MediaPlan 内使用）
    private struct OfficialTierEntry {
        var quality: Int = 0
        var hasAddress = false
        var dict: [String: Any]?
    }

    /// 画质数字提取：数字直接取；字符串取 "1920x1080" 里 × 后
    /// 的高度，或 "1080P" 的前导数字；<100 视为无法识别
    /// （如 "4K" 只剩 4，不当画质用）。
    private static func tierQualityValue(_ value: Any?) -> Int {
        let number: Int
        if let n = value as? NSNumber {
            number = n.intValue
        } else if let text = value as? String {
            number = tierQualityFromText(text)
        } else {
            return 0
        }
        return number >= 100 ? number : 0
    }

    private static func tierQualityFromText(_ text: String) -> Int {
        let lower = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let xIndex = lower.firstIndex(of: "x") ?? lower.firstIndex(of: "×") {
            let after = String(lower[lower.index(after: xIndex)...])
            if let height = Int(String(after.prefix(while: { $0.isNumber }))) {
                return height
            }
        }
        return Int(String(lower.prefix(while: { $0.isNumber }))) ?? 0
    }

    /// officialTiers 条目解析（防御性）：顶层数组（字典或字符
    /// 串条目）、{items/tiers/list: [...]}、逗号分隔字符串
    /// 都接受；其余形状返回空数组（不并入、只记日记）。
    private static func officialTierEntries(from value: Any?) -> [OfficialTierEntry] {
        var raw: [Any] = []
        switch value {
        case let array as [Any]:
            raw = array
        case let dict as [String: Any]:
            for key in ["items", "tiers", "list"] {
                if let array = dict[key] as? [Any] { raw = array; break }
            }
        case let text as String:
            raw = text.split(separator: ",").map { String($0) }
        default:
            break
        }
        return raw.prefix(64).map { entry in
            if let dict = entry as? [String: Any] {
                var quality = 0
                for key in ["quality", "resolution", "qualityLabel", "label", "height", "definition"] {
                    quality = tierQualityValue(dict[key])
                    if quality > 0 { break }
                }
                var address = ""
                for key in ["url", "address", "src", "playUrl", "mediaUrl", "videoUrl"] {
                    address = JSON.dictString(dict[key])
                    if !address.isEmpty { break }
                }
                var playlist = ""
                if address.isEmpty {
                    for key in ["playlist", "playlistText", "m3u8"] {
                        playlist = JSON.dictString(dict[key])
                        if !playlist.isEmpty { break }
                    }
                }
                return OfficialTierEntry(
                    quality: quality,
                    hasAddress: !address.isEmpty || !playlist.isEmpty,
                    dict: dict
                )
            }
            if let text = entry as? String {
                return OfficialTierEntry(quality: tierQualityValue(text), hasAddress: false, dict: nil)
            }
            if let number = entry as? NSNumber {
                return OfficialTierEntry(quality: tierQualityValue(number), hasAddress: false, dict: nil)
            }
            return OfficialTierEntry()
        }
    }

    /// officialTiers 合并：只并入「画质可识别且带可播地址、
    /// 且 variants 里还没有同画质」的条目；其余条目只由
    /// 日记摘要记录，不并入。合并发生在选流之前，补上的
    /// 1080P 会按「画质最高且可播」被选为当前变体。
    private static func mergeOfficialTiers(into plan: inout MediaPlan, from media: [String: Any]) {
        let entries = officialTierEntries(from: media["officialTiers"])
        guard !entries.isEmpty else { return }
        var knownQualities = Set(plan.variants.map(\.quality))
        for entry in entries {
            guard entry.quality > 0, entry.hasAddress,
                  !knownQualities.contains(entry.quality),
                  var dict = entry.dict
            else { continue }
            // 地址/画质归一化到 variant(from:) 认的键
            if JSON.dictString(dict["url"]).isEmpty {
                for key in ["address", "src", "playUrl", "mediaUrl", "videoUrl"] {
                    let value = JSON.dictString(dict[key])
                    if !value.isEmpty { dict["url"] = value; break }
                }
            }
            if JSON.dictString(dict["playlist"]).isEmpty {
                for key in ["playlistText", "m3u8"] {
                    let value = JSON.dictString(dict[key])
                    if !value.isEmpty { dict["playlist"] = value; break }
                }
            }
            dict["quality"] = entry.quality
            // 时长回落到外层：官方档位条目常不带 durationMs，
            // 缺了它、被选为当前变体后计划总时长会变 0
            //（两处 requestFromPlan 都用它算 expectedDuration）
            if JSON.dictInt64(dict["durationMs"]) == 0 {
                dict["durationMs"] = JSON.dictInt64(media["durationMs"])
            }
            let variant = variant(from: dict, fallback: media)
            guard variant.isPlayable else { continue }
            plan.variants.append(variant)
            knownQualities.insert(entry.quality)
        }
    }

    /// officialTiers 紧凑摘要（只读不合并）：「官方档位×N
    /// [1080P·有地址, 720P·无地址] · 可补 [1080P]」；无
    /// officialTiers 字段或解析不出条目时返回 nil。
    /// 供 ModuleProvider 的计划字段审计记进日记，证明第 5 档
    /// 是不是从官方表补来的。
    static func officialTierSummary(from media: [String: Any]) -> String? {
        guard media["officialTiers"] != nil else { return nil }
        let entries = officialTierEntries(from: media["officialTiers"])
        guard !entries.isEmpty else { return nil }
        let parts = entries.map { entry in
            let label = entry.quality > 0 ? "\(entry.quality)P" : "?"
            return "\(label)·\(entry.hasAddress ? "有地址" : "无地址")"
        }
        let existing = Set((media["variants"] as? [[String: Any]] ?? [])
            .map { JSON.dictInt($0["quality"]) })
        let mergeable = entries
            .filter { $0.quality > 0 && $0.hasAddress && !existing.contains($0.quality) }
            .map { "\($0.quality)P" }
        var text = "官方档位×\(entries.count) [\(parts.joined(separator: ", "))]"
        if !mergeable.isEmpty {
            text += " · 可补 [\(mergeable.joined(separator: ", "))]"
        }
        return text
    }

    static func parse(_ media: [String: Any]) -> MediaPlan {
        var plan = MediaPlan()
        let rawVariants = media["variants"] as? [[String: Any]] ?? []
        // 变体条数上限（批次 D）：画质档位正常个位数，
        // 超限截断防解析与选流被超大数组拖慢
        plan.variants = rawVariants.prefix(64)
            .map { variant(from: $0, fallback: media) }
        // officialTiers 补档：模块对每集都给 5 档时，第 2、4 集
        // 的 variants 只有 4 条（最高 720P）；官方档位表里若有
        // 带地址的 1080P，在此补进 variants（防御性解析，
        // 形状未见过时不并入、只记日记）
        mergeOfficialTiers(into: &plan, from: media)
        plan.qualities = plan.variants.map(\.quality).sorted(by: >)
        // 选画质最高且可播的变体（对齐原逻辑：先看带 URL 的，
        // 其次带播放列表文本的）；变体都不可用时回落到外层字段
        let chosen = plan.variants
            .filter { !$0.url.isEmpty }
            .max(by: { $0.quality < $1.quality })
            ?? plan.variants
                .filter { !$0.playlistText.isEmpty }
                .max(by: { $0.quality < $1.quality })
        let outer = variant(from: media, fallback: nil)
        let effective = chosen ?? outer
        plan.url = effective.url
        plan.backupUrls = effective.backupUrls
        plan.playlistText = effective.playlistText
        // 选流丢列表文本兜底：finishMedia 把拉好的播放
        // 列表注入外层 playlist，所选变体没带 playlist
        // 时不能丢——丢了播放器只能自己重拉列表走代理
        //（taiav 密钥签名有时效、counts 有限，反复拉
        // 列表/密钥有害）。仅当变体 url 与外层相同
        //（同一条流）或外层无 url 时回落外层文本；
        // url 不同不回落，防拿错列表播错流
        if plan.playlistText.isEmpty, !outer.playlistText.isEmpty,
           outer.url.isEmpty || effective.url == outer.url {
            plan.playlistText = outer.playlistText
            // 同步补进 variants 里的所选条目：切画质/
            // 恢复按变体重开时同样别丢这份文本
            if let index = plan.variants.firstIndex(where: {
                $0.url == effective.url && $0.quality == effective.quality
                    && $0.playlistText.isEmpty
            }) {
                plan.variants[index].playlistText = outer.playlistText
            }
        }
        plan.quality = effective.quality
        plan.durationMs = effective.durationMs
        plan.headers = effective.headers
        plan.decryptionKeyHex = effective.decryptionKeyHex
        if plan.variants.isEmpty {
            plan.variants = [outer]
        }
        return plan
    }
}
