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
            for key in ["url", "src", "cover", "image", "pic",
                        "url_list", "urlList"] {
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

    static func parseList(_ value: Any?) -> [CatalogCategory] {
        if let array = value as? [Any] {
            // 分类条数上限（批次 D）：防模块回超大数组
            // 把首页解析与渲染拖垮，正常分类远不及此
            return array.prefix(512).compactMap { item in
                guard let dict = item as? [String: Any] else { return nil }
                return CatalogCategory(
                    id: JSON.dictString(dict["id"]),
                    name: JSON.dictString(dict["name"])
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
    /// 多账号平台（180 爱优腾 tencent/iqiyi/youku）
    var platform: String = ""
    var title: String = ""
    var desc: String = ""
    var coverURL: String = ""
    var totalEpisodes: Int = 0
    var actors: [String] = []
    /// 参考布局元信息（161）：源给才呈现，宿主不合成。
    /// 年份/类型/时长/评分/标签胶囊与资料卡共用
    var year: String = ""
    var typeName: String = ""
    var durationText: String = ""
    var ratingText: String = ""
    var tags: [String] = []
    /// 列表条目内嵌的当前集（抖音 1.0.8 chapter /
    /// previewChapter，带瘦身播放梯子 video.bit_rate）：
    /// 原始 JSON 保留，推荐流首播直接 resolveMedia，
    /// 不再逐条先拉 detail。随首页缓存落盘，首播
    /// 判定带 60 分钟新鲜门（签名 URL 过期回详情）
    var previewChapterData: Data? = nil
    /// 短视频模式字段（抖音 1.0.13 feed 条目，源提供
    /// 宿主只呈现）：作者/文案/计数/状态。普通源不带
    /// 时全空/零，短视频右侧栏与底部信息据此呈现
    var author: String = ""
    var authorAvatar: String = ""
    var authorSecUid: String = ""
    var authorUid: String = ""
    var caption: String = ""
    var awemeId: String = ""
    var likeCount: Int = 0
    var commentCount: Int = 0
    var collectCount: Int = 0
    var shareCount: Int = 0
    var liked: Bool = false
    var collected: Bool = false
    var followingAuthor: Bool = false
    var musicTitle: String = ""
    var musicAuthor: String = ""
    var shareURL: String = ""

    /// 内嵌当前集解析（无内嵌/形状不对返回 nil）
    var previewChapter: ChapterItem? {
        guard let previewChapterData,
              let dict = (try? JSONSerialization.jsonObject(
                  with: previewChapterData
              )) as? [String: Any] else { return nil }
        let episode = JSON.dictInt(
            dict["currentEpisode"] ?? dict["episode"]
        )
        return ChapterItem.parse(
            dict, index: max(0, episode - 1)
        )
    }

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
        item.platform = JSON.dictString(dict["platform"])
        if item.platform.isEmpty {
            item.platform = JSON.dictString(dict["accountId"])
        }
        if item.platform.isEmpty {
            // 平台认该源槽位声明（181），不硬编码
            for slot in ModuleManifest.accountSlotIds(
                moduleId: item.source)
            where item.sourceId.hasPrefix(slot + ":") {
                item.platform = slot
                break
            }
        }
        if !item.platform.isEmpty,
           !item.sourceId.isEmpty,
           !item.sourceId.hasPrefix(item.platform + ":") {
            item.sourceId = item.platform + ":" + item.sourceId
        }
        item.id = JSON.dictString(dict["id"]).isEmpty
            ? "\(item.source):\(item.sourceId)"
            : JSON.dictString(dict["id"])
        let title = JSON.dictString(dict["title"])
        let name = JSON.dictString(dict["name"])
        // 无标题不合成：模块没给就空着呈现（内容归源）
        item.title = !title.isEmpty ? title : name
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
        for key in ["actors", "actor", "cast", "starring"] {
            if let list = dict[key] as? [Any] {
                item.actors = list.map { JSON.dictString($0) }
                    .filter { !$0.isEmpty }
            } else {
                let text = JSON.dictString(dict[key])
                if !text.isEmpty {
                    item.actors = text
                        .split(whereSeparator: { ",，/、 ".contains($0) })
                        .map(String.init).filter { !$0.isEmpty }
                }
            }
            if !item.actors.isEmpty { break }
        }
        for key in ["year", "releaseYear", "publishYear"] {
            item.year = JSON.dictString(dict[key])
            if !item.year.isEmpty { break }
        }
        for key in ["typeName", "type", "categoryName",
                    "genre", "kind"] {
            item.typeName = JSON.dictString(dict[key])
            if !item.typeName.isEmpty { break }
        }
        for key in ["durationText", "duration", "runtime",
                    "length"] {
            item.durationText = JSON.dictString(dict[key])
            if !item.durationText.isEmpty { break }
        }
        for key in ["ratingText", "rating", "score",
                    "doubanScore"] {
            item.ratingText = JSON.dictString(dict[key])
            if !item.ratingText.isEmpty,
               item.ratingText != "0",
               item.ratingText != "0.0" { break }
            item.ratingText = ""
        }
        for key in ["tags", "tagList", "labels"] {
            if let list = dict[key] as? [Any] {
                item.tags = list.map { JSON.dictString($0) }
                    .filter { !$0.isEmpty }
            } else {
                let text = JSON.dictString(dict[key])
                if !text.isEmpty {
                    item.tags = text
                        .split(whereSeparator: {
                            ",，/、| ".contains($0)
                        })
                        .map(String.init)
                        .filter { !$0.isEmpty }
                }
            }
            if !item.tags.isEmpty { break }
        }
        item.author = JSON.dictString(dict["author"])
        if item.author.isEmpty {
            item.author = JSON.dictString(dict["authorName"])
        }
        if item.author.isEmpty {
            item.author = JSON.dictString(dict["nickname"])
        }
        // 头像别名双写兜底（抖音 1.0.14 authorAvatar/
        // avatar/authorAvatarUrl 同值，旧版源只给其一）
        for key in ["authorAvatar", "avatar",
                    "authorAvatarUrl", "avatarUrl"] {
            item.authorAvatar = JSON.nativeText(dict[key])
            if !item.authorAvatar.isEmpty { break }
        }
        item.authorSecUid = JSON.dictString(dict["authorSecUid"])
        if item.authorSecUid.isEmpty {
            item.authorSecUid = JSON.dictString(dict["secUid"])
        }
        if item.authorSecUid.isEmpty {
            // authorId 可能是 secUid（非纯数字）或 uid
            let authorId = JSON.dictString(dict["authorId"])
            if !authorId.isEmpty,
               !authorId.allSatisfy(\.isNumber) {
                item.authorSecUid = authorId
            }
        }
        item.authorUid = JSON.dictString(dict["authorUid"])
        if item.authorUid.isEmpty {
            item.authorUid = JSON.dictString(dict["uid"])
        }
        item.caption = JSON.dictString(dict["caption"])
        item.awemeId = JSON.dictString(dict["awemeId"])
        if item.awemeId.isEmpty {
            item.awemeId = JSON.dictString(dict["videoId"])
        }
        item.likeCount = JSON.dictInt(
            dict["likeCount"] ?? dict["diggCount"])
        item.commentCount = JSON.dictInt(
            dict["commentCount"] ?? dict["comment_count"])
        if item.commentCount == 0,
           let stats = dict["statistics"] as? [String: Any] {
            item.commentCount = JSON.dictInt(
                stats["comment_count"] ?? stats["commentCount"])
        }
        item.collectCount = JSON.dictInt(dict["collectCount"])
        item.shareCount = JSON.dictInt(dict["shareCount"])
        item.liked = JSON.dictBool(dict["liked"])
            || JSON.dictBool(dict["isLiked"])
        item.collected = JSON.dictBool(dict["collected"])
            || JSON.dictBool(dict["isCollected"])
        item.followingAuthor = JSON.dictBool(dict["followingAuthor"])
            || JSON.dictBool(dict["isFollowingAuthor"])
        item.musicTitle = JSON.dictString(dict["musicTitle"])
        item.musicAuthor = JSON.dictString(dict["musicAuthor"])
        item.shareURL = JSON.dictString(dict["shareUrl"])
        // 内嵌当前集（chapter/previewChapter/firstChapter
        // 任一）：必须带可播梯子（video.bit_rate /
        // video.play_addr）或直链 videoUrl 才保留，
        // 否则首播直用只会白试一轮；体积封顶防模块
        // 把整剧详情塞进列表条目拖垮内存
        for key in ["chapter", "previewChapter", "firstChapter"] {
            guard let chapter = dict[key] as? [String: Any]
            else { continue }
            let video = chapter["video"] as? [String: Any]
            let hasLadder = (video?["bit_rate"] as? [Any])?
                .isEmpty == false
                || video?["play_addr"] is [String: Any]
            let hasDirect = JSON.dictString(chapter["videoUrl"])
                .hasPrefix("http")
            guard hasLadder || hasDirect,
                  let data = try? JSONSerialization.data(
                      withJSONObject: chapter
                  ), data.count <= 256 << 10 else { continue }
            item.previewChapterData = data
            break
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
    /// 季号（raw season/seasonNumber/seasonIndex，
    /// 0=源没给）：多季选集集号每季从 1 重排，
    /// 续播只按集号会错季，须带季号匹配
    var season: Int = 0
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
        item.season = ["season", "seasonNumber", "seasonIndex", "season_number"]
            .lazy.map { JSON.dictInt(dict[$0]) }.first { $0 > 0 } ?? 0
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
    var bitrate: Int64 = 0
    var width: Int = 0
    var height: Int = 0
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

/// 网页播放原生化提示（爱优腾 1.0.3 webNativeHints）：
/// 源按平台给选择器，宿主在内嵌官方页注入 CSS/JS
/// （藏导航/推荐/评论/下载横幅、自动播放、最高清、
/// 全屏，只剩视频画面）+ preloadUrls 预连接 +
/// sessionWarm 只注入已有 cookie 不探活。选择器是
/// 模块给的不可信输入：解析时限条数/长度并剔除能
/// 破坏 CSS 规则的字符，注入时整包 JSON 编码传参、
/// 绝不拼进 JS 字符串；选不到元素逐个容错不报错。
/// 旧源不给 hints 时为 nil，宿主行为与此前一致
struct WebNativeHints: Equatable {
    var version: Int = 0
    var platform: String = ""
    /// 无边框路线（1.0.4）：embed=官方无边框播放器
    /// （勿藏元素，只自动播放/最高清/全屏）、
    /// lite=边框少的 lite 页（照常藏边框）、
    /// page=原官方播放页；未知值归空按旧行为
    var route: String = ""
    var borderless: Bool = false
    var hideSelectors: [String] = []
    var playSelectors: [String] = []
    var qualitySelectors: [String] = []
    var qualityItemSelectors: [String] = []
    /// 最高档在前，宿主按序找第一个可选文案点击
    var qualityLabels: [String] = []
    var fullscreenSelectors: [String] = []
    var playerSelectors: [String] = []
    var videoSelectors: [String] = []
    var closeSelectors: [String] = []
    /// 铺满 CSS（爱优腾 1.0.6 nativeHints.fillCss）：
    /// 源给整段样式表（播放器容器 fixed 铺满 +
    /// video 100% contain），宿主 document-start
    /// 以 style 元素注入，防视频缩角落大面积黑屏。
    /// 模块不可信输入：解析时限长并剔除能跳出
    /// 样式表/外链加载的构造（见 cssText）
    var fillCss: String = ""
    var autoPlay: Bool = false
    var fullscreen: Bool = false
    var hideChrome: Bool = false
    var lockScroll: Bool = false
    /// 预连接 origin（仅 https）：只做 DNS/TLS 预热，
    /// 不带 cookie、不打业务接口
    var preloadUrls: [String] = []
    /// sessionWarm：只注入已有 cookie 保会话，
    /// probe/backgroundProbe 任一为真即整段不认
    /// （保护账号第一，宿主绝不后台探活）
    var sessionWarmEnabled: Bool = false
    var sessionWarmAccountId: String = ""
    var sessionWarmCookieDomains: [String] = []

    var isEmpty: Bool {
        hideSelectors.isEmpty && playSelectors.isEmpty
            && qualitySelectors.isEmpty
            && qualityLabels.isEmpty
            && fullscreenSelectors.isEmpty
            && playerSelectors.isEmpty
            && videoSelectors.isEmpty
            && closeSelectors.isEmpty
            && preloadUrls.isEmpty
            && fillCss.isEmpty
    }

    /// 源给 CSS 整段清洗（fillCss/loginCss 共用）：
    /// 限 4000 字；含尖括号（跳出 style 元素）、
    /// url(/@import/expression(/javascript:
    /// （外链/脚本构造）整段不认回空，宿主回落
    /// 旧行为；注入侧用 textContent 赋值，
    /// 不走 innerHTML，双保险
    static func cssText(_ value: Any?) -> String {
        let text = JSON.dictString(value)
            .trimmingCharacters(
                in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard !text.isEmpty, text.count <= 4000,
              !text.contains("<"),
              !lower.contains("url("),
              !lower.contains("@import"),
              !lower.contains("expression("),
              !lower.contains("javascript:")
        else { return "" }
        return text
    }

    private static func selectors(
        _ value: Any?, limit: Int = 32
    ) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in JSON.dictStringArray(value).prefix(limit) {
            let text = raw.trimmingCharacters(
                in: .whitespacesAndNewlines)
            // 剔除能跳出 CSS 规则/脚本的字符；属性
            // 选择器的引号括号照常保留
            let lower = text.lowercased()
            guard !text.isEmpty, text.count <= 200,
                  !text.contains("{"),
                  !text.contains("}"),
                  !text.contains("<"),
                  !text.contains(";"),
                  !text.contains("\\"),
                  !text.contains("@"),
                  !text.contains("\n"),
                  !lower.contains(":has("),
                  !lower.contains("url("),
                  !lower.contains("/*"),
                  seen.insert(text).inserted
            else { continue }
            out.append(text)
        }
        return out
    }

    private static func labels(_ value: Any?) -> [String] {
        JSON.dictStringArray(value).prefix(16).compactMap {
            let text = $0.trimmingCharacters(
                in: .whitespacesAndNewlines)
            return text.isEmpty || text.count > 32
                ? nil : text
        }
    }

    private static func httpsUrls(_ value: Any?) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in JSON.dictStringArray(value).prefix(16) {
            let text = raw.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard let url = URL(string: text),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty,
                  seen.insert(host.lowercased()).inserted
            else { continue }
            out.append(text)
            if out.count >= 8 { break }
        }
        return out
    }

    private static func domains(_ value: Any?) -> [String] {
        JSON.dictStringArray(value).prefix(32).compactMap {
            let text = $0.trimmingCharacters(
                in: .whitespacesAndNewlines)
                .lowercased()
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            return text.isEmpty || text.contains(" ")
                || text.contains("/") ? nil : text
        }
    }

    /// 从候选字典序里找 nativeHints（webPlayback
    /// 对象内优先、顶层别名兜底）；preloadUrls/
    /// sessionWarm 在 hints 内与 webPlayback/顶层
    /// 各给一份，取第一份非空补齐
    static func parse(
        dicts: [[String: Any]]
    ) -> WebNativeHints? {
        // 逐份候选试解析：web 内空壳 hints 不遮蔽
        // 顶层完整别名，第一份解析出非空才认
        for source in dicts {
            guard let dict = source["nativeHints"]
                as? [String: Any], !dict.isEmpty,
                let parsed = parseOne(
                    dict: dict, dicts: dicts)
            else { continue }
            return parsed
        }
        return nil
    }

    private static func parseOne(
        dict: [String: Any],
        dicts: [[String: Any]]
    ) -> WebNativeHints? {
        // 版本语义未知不猜：只认 version=1，
        // 其余整份忽略回落旧行为
        guard JSON.dictInt(dict["version"]) == 1
        else { return nil }
        var hints = WebNativeHints()
        hints.version = 1
        hints.platform = JSON.dictString(dict["platform"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let route = JSON.dictString(dict["route"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        hints.route = ["embed", "lite", "page"]
            .contains(route) ? route : ""
        hints.borderless = JSON.dictBool(dict["borderless"])
            || hints.route == "embed"
        hints.hideSelectors = selectors(
            dict["hideSelectors"], limit: 64)
        hints.playSelectors = selectors(dict["playSelectors"])
        hints.qualitySelectors =
            selectors(dict["qualitySelectors"])
        hints.qualityItemSelectors =
            selectors(dict["qualityItemSelectors"])
        hints.qualityLabels = labels(dict["qualityLabels"])
        hints.fullscreenSelectors =
            selectors(dict["fullscreenSelectors"])
        hints.playerSelectors =
            selectors(dict["playerSelectors"])
        hints.videoSelectors =
            selectors(dict["videoSelectors"])
        if hints.videoSelectors.isEmpty {
            hints.videoSelectors =
                selectors([dict["videoSelector"] ?? "video"])
        }
        hints.closeSelectors =
            selectors(dict["closeSelectors"])
        hints.fillCss = cssText(dict["fillCss"])
        // 布尔缺失按开处理（源给了 hints 即要原生化），
        // 显式 false 才关
        func flag(_ key: String) -> Bool {
            (dict[key] as? Bool) ?? true
        }
        hints.autoPlay = flag("autoPlay")
        hints.fullscreen = flag("fullscreen")
        hints.hideChrome = flag("hideChrome")
        hints.lockScroll = flag("lockScroll")
        hints.preloadUrls = httpsUrls(dict["preloadUrls"])
        if hints.preloadUrls.isEmpty {
            hints.preloadUrls =
                httpsUrls(dict["preconnectOrigins"])
        }
        var warm = dict["sessionWarm"] as? [String: Any]
        for source in dicts where hints.preloadUrls.isEmpty
            || warm == nil {
            if hints.preloadUrls.isEmpty {
                hints.preloadUrls =
                    httpsUrls(source["preloadUrls"])
                if hints.preloadUrls.isEmpty {
                    hints.preloadUrls = httpsUrls(
                        source["preconnectOrigins"])
                }
            }
            if warm == nil {
                warm = source["sessionWarm"]
                    as? [String: Any]
            }
        }
        if let warm,
           JSON.dictBool(warm["enabled"]),
           !JSON.dictBool(warm["probe"]),
           !JSON.dictBool(warm["backgroundProbe"]) {
            let mode = JSON.dictString(warm["mode"])
                .lowercased()
            if mode.isEmpty
                || mode == "inject-cookie-only" {
                hints.sessionWarmEnabled = true
                hints.sessionWarmAccountId =
                    JSON.dictString(warm["accountId"])
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                hints.sessionWarmCookieDomains =
                    domains(warm["cookieDomains"])
            }
        }
        return hints.isEmpty ? nil : hints
    }
}

/// 登录二维码提示（爱优腾 1.0.5 qrLoginHints）：
/// loginPage.qrHints（loginQrHints 同内容别名）
/// 给登录入口/扫码切换/二维码/刷新选择器 +
/// 成功/失效文案与成功 cookie 候选名，宿主登录
/// 页注入 JS 自动点入口→切扫码→二维码放大居中。
/// 选择器是模块给的不可信输入：限条数/长度并
/// 剔除能破坏脚本的字符，注入时整包 JSON 编码
/// 传参绝不拼 JS 字符串。pollHint 只要探活
/// （probe/backgroundProbe 任一为真）整份不认——
/// 只观察页面 DOM/cookie 判成功，保护账号第一。
/// 已登录守卫在调用方（skipLoginPage 不开页），
/// hints 内 autoOpenQr=false 同样整份不认
struct LoginQrHints: Equatable {
    var version: Int = 0
    var platform: String = ""
    var platformName: String = ""
    /// 用哪个 App 扫（展示文案，如「微信 / QQ」）
    var scanApp: String = ""
    var enlargeQr: Bool = false
    var loginTriggerSelectors: [String] = []
    /// 入口选择器全 miss 时按文案找可点元素兜底
    /// （爱优腾 1.0.8 爱奇艺 loginTriggerTexts：
    /// 顶栏「立即登录/登录」，此前宿主没透传，
    /// 选择器对不上时弹窗永远打不开、二维码不出）
    var loginTriggerTexts: [String] = []
    var loginMethodSelectors: [String] = []
    /// 选择器全 miss 时按文案找可点元素兜底
    var loginMethodTexts: [String] = []
    var qrSelectors: [String] = []
    /// 二维码图/iframe 专用选择器（1.0.6 起源
    /// 已给，此前宿主没解析）：qrSelectors 全
    /// miss 时兜底（腾讯 ptlogin iframe、爱奇艺
    /// _qrImage_ 图）
    var qrImgSelectors: [String] = []
    var qrIframeSelectors: [String] = []
    /// 桌面视口宽（qrHints.viewport.width，钳
    /// 800–1600，0=不设）：桌面站按此宽布局，
    /// 顶栏登录按钮/扫码 tab 才存在；二维码
    /// 调出后放大逻辑切回设备宽钉卡片
    var viewportWidth: Int = 0
    /// 等登录入口出现的最长毫秒（1.0.9
    /// qrHints.waitForTriggerMs，钳 10–60 秒）：
    /// SPA 慢渲染时旧版点 6 次就停、入口还没
    /// 出来二维码永远调不出
    var waitForTriggerMs: Int = 10000
    var refreshSelectors: [String] = []
    var expiredTexts: [String] = []
    var successTexts: [String] = []
    /// 成功 cookie 候选名：只认「新出现/变化」，
    /// 且须与成功文案或二维码消失综合判，
    /// 不凭单个 cookie 存在判登录（匿名态也可能有）
    var successCookieNames: [String] = []
    /// 登录成功关键 cookie 整组证据（爱优腾
    /// 1.0.7 successHints.requiredCookieGroups）：
    /// 任一整组 cookie 全部在位且值为真实令牌
    /// 才算登录证据；单个关键 cookie、设备/
    /// 统计 cookie（优酷 cookie2/__ysuid 等）
    /// 出现不算成功、不关页。源声明了整组
    /// 要求时，自动关页判定必须有整组证据，
    /// 成功文案/二维码消失只作互证不单独成立
    var requiredCookieGroups: [[String]] = []
    /// 源是否声明了 requiredCookieGroups（声明
    /// 了但解析不出有效组时同样按严口径：
    /// cookie 证据永不成立，只剩手动关页，
    /// 不回落旧宽松判定防假阳性）
    var requiredCookieGroupsDeclared: Bool = false
    /// 登录弹窗放大 CSS（爱优腾 1.0.6
    /// qrHints.loginCss）：腾讯桌面登录弹窗
    /// 整页缩小，源给样式表把弹窗居中放大、
    /// iframe 定尺寸；宿主注入 style 元素。
    /// 清洗口径同 fillCss（WebNativeHints.cssText）
    var loginCss: String = ""
    /// 源声明注入脚本（爱优腾 1.1.2
    /// qrHints.injectScript，顶层同名别名）：
    /// 宿主只在登录页、且过 gated 三重门控
    /// （能力+域名+平台）+ autoOpenQr 显式
    /// 声明时执行，主框架、域名白名单内、
    /// 每页一次。脚本是模块输入不可信：
    /// 限长并整段拒绝网络/存储/cookie 读取/
    /// 动态执行/密码相关代码（见
    /// injectScriptText），任一命中整段不认
    /// 回落宿主声明式点按。执行时宿主停自
    /// 点入口/扫码/协议（防双点 toggle 切
    /// 回），只做遮罩/钉卡/放大/观察/诊断
    var injectScript: String = ""
    /// 协议自动勾选（1.1.2 autoAgree +
    /// agreeSelectors/agreeTexts）：只勾未勾
    /// 的协议框、绝不点协议链接，用户手动
    /// 操作后停。injectScript 在时由脚本做
    var autoAgree: Bool = false
    var agreeSelectors: [String] = []
    var agreeTexts: [String] = []
    /// 出码中只等待文案（1.1.2
    /// loadingTexts）：与 expiredTexts 重叠
    /// 时优先等待、绝不点刷新
    var loadingTexts: [String] = []
    /// 观察间隔（pollHint.intervalMs，钳 1000–5000）
    var pollIntervalMs: Int = 1500
    /// 是否自动调二维码（源显式 autoOpenQr/qrFirst
    /// 才 true；通用兜底 hints 为 false，只做
    /// 只显示登录界面+默认同意+方式选择，
    /// 不替用户选扫码）
    var autoOpenQr: Bool = false
    /// 宿主通用兜底（非 qrHints 源）：无源选择器，
    /// 只认通用登录文案，不写平台专属逻辑
    var isGeneric: Bool = false

    var isEmpty: Bool {
        !isGeneric && qrSelectors.isEmpty
            && loginTriggerSelectors.isEmpty
            && loginTriggerTexts.isEmpty
            && loginMethodSelectors.isEmpty
            && loginMethodTexts.isEmpty
            && loginCss.isEmpty
            && injectScript.isEmpty
    }

    /// injectScript 安全清洗：限 32KB，拒绝
    /// 能外传数据/读凭据/动态执行的代码。
    /// 源 1.1.2 三家脚本只观察/点击 DOM、
    /// 读 location.href 写诊断，均放行；
    /// location 跳转赋值、网络请求、存储、
    /// cookie、密码字段一律整段不认
    static func injectScriptText(
        _ value: Any?
    ) -> String {
        let text = JSON.dictString(value)
            .trimmingCharacters(
                in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 32768
        else { return "" }
        let lower = text.lowercased()
        let banned = [
            "fetch(", "xmlhttprequest", "websocket",
            "sendbeacon", "eventsource", "eval(",
            "new function", "import(", "document.cookie",
            "localstorage", "sessionstorage",
            "indexeddb", "window.open", "password",
            "webkit.messagehandlers", "<script",
            "location.assign", "location.replace",
            "location.href=", "location.href =",
            "document.write", "formdata",
        ]
        if banned.contains(where: lower.contains) {
            return ""
        }
        return text
    }

    private static func selectors(
        _ value: Any?, limit: Int = 16
    ) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in JSON.dictStringArray(value).prefix(limit) {
            let text = raw.trimmingCharacters(
                in: .whitespacesAndNewlines)
            let lower = text.lowercased()
            guard !text.isEmpty, text.count <= 200,
                  !text.contains("{"),
                  !text.contains("}"),
                  !text.contains("<"),
                  !text.contains(";"),
                  !text.contains("\\"),
                  !text.contains("@"),
                  !text.contains("\n"),
                  !lower.contains(":has("),
                  !lower.contains("url("),
                  !lower.contains("/*"),
                  seen.insert(text).inserted
            else { continue }
            out.append(text)
        }
        return out
    }

    private static func texts(
        _ value: Any?, limit: Int = 16
    ) -> [String] {
        var seen = Set<String>()
        return JSON.dictStringArray(value).prefix(limit)
            .compactMap {
                let text = $0.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                guard !text.isEmpty, text.count <= 32,
                      seen.insert(text).inserted
                else { return nil }
                return text
            }
    }

    /// 从 loginPage 返回解析：qrHints 优先、
    /// loginQrHints 别名兜底，逐份试解析（空壳
    /// 不遮蔽完整别名）。expectedPlatform 非空时
    /// hints 平台对不上整份不认（防串平台选择器）；
    /// 顶层 autoOpenQr/qrFirst 显式 false 也不认
    static func parse(
        loginPage dict: [String: Any],
        expectedPlatform: String = ""
    ) -> LoginQrHints? {
        if (dict["autoOpenQr"] as? Bool) == false
            || (dict["qrFirst"] as? Bool) == false {
            return nil
        }
        for key in ["qrHints", "loginQrHints"] {
            guard let hintsDict = dict[key]
                as? [String: Any], !hintsDict.isEmpty,
                // 自动点按是强动作：顶层或 hints
                // 须显式 autoOpenQr/qrFirst=true
                // 才认，缺失按关处理回落手动登录
                (dict["autoOpenQr"] as? Bool) == true
                    || (dict["qrFirst"] as? Bool) == true
                    || (hintsDict["autoOpenQr"]
                        as? Bool) == true
                    || (hintsDict["qrFirst"]
                        as? Bool) == true,
                var parsed = parseOne(
                    hintsDict,
                    expectedPlatform: expectedPlatform)
            else { continue }
            // 1.1.2 顶层别名兜底：injectScript/
            // loginCss/viewport 顶层与 hints 内
            // 同值，hints 内缺失才取顶层
            if parsed.injectScript.isEmpty {
                parsed.injectScript = injectScriptText(
                    dict["injectScript"])
            }
            if parsed.loginCss.isEmpty {
                parsed.loginCss = WebNativeHints.cssText(
                    dict["loginCss"])
            }
            parsed.autoOpenQr = true
            // 顶层 autoAgree/agree* 兜底（默认同意
            // 三处漏之一：源只在顶层声明时旧版
            // 读不到，hints 内缺失才取顶层）
            if dict["autoAgree"] != nil,
               hintsDict["autoAgree"] == nil {
                parsed.autoAgree =
                    (dict["autoAgree"] as? Bool) ?? true
            }
            if parsed.agreeSelectors.isEmpty {
                parsed.agreeSelectors = selectors(
                    dict["agreeSelectors"])
            }
            if parsed.agreeTexts.isEmpty {
                parsed.agreeTexts = texts(
                    dict["agreeTexts"])
            }
            if parsed.viewportWidth == 0,
               let viewport = dict["viewport"]
                as? [String: Any] {
                let width = JSON.dictInt(
                    viewport["width"])
                if width > 0 {
                    parsed.viewportWidth = min(
                        max(width, 800), 1600)
                }
            }
            return parsed
        }
        return nil
    }

    /// 三重门控解析（调用方统一口径）：manifest
    /// 声明 qrLoginHints 能力 + 登录页域名在
    /// manifest.hosts 内 + hints 平台与账号槽位
    /// 对得上，才认 hints 注入；任一不过回 nil
    /// 走旧登录页（手动点扫码/短信照常）
    static func gated(
        loginPage dict: [String: Any],
        manifest: ModuleManifest?,
        loginURL: URL,
        expectedPlatform: String = ""
    ) -> LoginQrHints? {
        guard let manifest, manifest.hasQrLoginHints,
              loginURL.scheme?.lowercased() == "https",
              let host = loginURL.host,
              manifest.allowsHost(host)
        else { return nil }
        return parse(
            loginPage: dict,
            expectedPlatform: expectedPlatform)
    }

    /// 通用登录兜底（181）：所有登录页都只显示
    /// 登录界面——非 qrHints 源旧版裸开整页
    /// （首页/广告全露、无默认同意、无方式
    /// 选择）。源没给选择器时宿主只用通用文案
    /// 定位登录卡/入口/同意框，不自动选扫码
    /// （autoOpenQr=false），方式由原生栏选。
    /// 源显式 autoAgree=false 仍尊重；顶层/
    /// hints 内 agree 选择器照常透传
    static func generic(
        loginPage dict: [String: Any],
        expectedPlatform: String = ""
    ) -> LoginQrHints {
        var hints = LoginQrHints()
        hints.isGeneric = true
        hints.enlargeQr = true
        hints.platform = expectedPlatform
        hints.loginTriggerTexts = ["立即登录", "登录"]
        let inner = (dict["qrHints"] as? [String: Any])
            ?? (dict["loginQrHints"] as? [String: Any])
            ?? [:]
        func boolValue(_ key: String) -> Bool? {
            (inner[key] as? Bool) ?? (dict[key] as? Bool)
        }
        hints.autoAgree = boolValue("autoAgree") ?? true
        hints.agreeSelectors = selectors(
            inner["agreeSelectors"] ?? dict["agreeSelectors"])
        hints.agreeTexts = texts(
            inner["agreeTexts"] ?? dict["agreeTexts"])
        if let success = (inner["successHints"]
            as? [String: Any])
            ?? (dict["successHints"] as? [String: Any]) {
            hints.successTexts = texts(success["texts"])
        }
        if hints.successTexts.isEmpty {
            hints.successTexts = [
                "登录成功", "扫码成功", "已登录",
            ]
        }
        return hints
    }

    /// 登录页 hints 统一入口：qrHints 门控通过
    /// 用源的，否则通用兜底——调用方不再出现
    /// nil 裸开网页
    static func forLoginPage(
        loginPage dict: [String: Any],
        manifest: ModuleManifest?,
        loginURL: URL,
        expectedPlatform: String = ""
    ) -> LoginQrHints {
        gated(
            loginPage: dict, manifest: manifest,
            loginURL: loginURL,
            expectedPlatform: expectedPlatform)
            ?? generic(
                loginPage: dict,
                expectedPlatform: expectedPlatform)
    }

    private static func parseOne(
        _ dict: [String: Any],
        expectedPlatform: String
    ) -> LoginQrHints? {
        // 版本语义未知不猜：只认 version=1
        guard JSON.dictInt(dict["version"]) == 1
        else { return nil }
        // 已登录守卫的 hints 侧信号：autoOpenQr/
        // qrFirst 显式 false = 不要自动调二维码
        if (dict["autoOpenQr"] as? Bool) == false
            || (dict["qrFirst"] as? Bool) == false {
            return nil
        }
        var hints = LoginQrHints()
        hints.version = 1
        hints.platform = JSON.dictString(dict["platform"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !expectedPlatform.isEmpty,
           !hints.platform.isEmpty,
           hints.platform != expectedPlatform {
            return nil
        }
        hints.platformName = JSON.dictString(
            dict["platformName"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        hints.scanApp = JSON.dictString(dict["scanApp"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if hints.scanApp.count > 40 {
            hints.scanApp = String(hints.scanApp.prefix(40))
        }
        // enlargeQr 缺失按开（源给了 hints 即要
        // 二维码放大居中），显式 false 才关
        hints.enlargeQr = (dict["enlargeQr"] as? Bool) ?? true
        hints.loginTriggerSelectors = selectors(
            dict["loginTriggerSelectors"])
        hints.loginTriggerTexts = texts(
            dict["loginTriggerTexts"])
        hints.loginMethodSelectors = selectors(
            dict["loginMethodSelectors"])
        hints.loginMethodTexts = texts(
            dict["loginMethodTexts"])
        hints.qrSelectors = selectors(dict["qrSelectors"])
        hints.qrImgSelectors = selectors(
            dict["qrImgSelectors"])
        hints.qrIframeSelectors = selectors(
            dict["qrIframeSelectors"])
        if let viewport = dict["viewport"]
            as? [String: Any] {
            let width = JSON.dictInt(viewport["width"])
            if width > 0 {
                hints.viewportWidth = min(
                    max(width, 800), 1600)
            }
        }
        let waitMs = JSON.dictInt(
            dict["waitForTriggerMs"])
        if waitMs > 0 {
            hints.waitForTriggerMs = min(
                max(waitMs, 10000), 60000)
        }
        hints.refreshSelectors = selectors(
            dict["refreshSelectors"])
        hints.expiredTexts = texts(dict["expiredTexts"])
        hints.loadingTexts = texts(dict["loadingTexts"])
        // autoAgree 缺失按旧口径默认勾，显式
        // false 才不勾（1.1.2 三家均 true）
        hints.autoAgree = (dict["autoAgree"] as? Bool)
            ?? true
        hints.agreeSelectors = selectors(
            dict["agreeSelectors"])
        hints.agreeTexts = texts(dict["agreeTexts"])
        hints.injectScript = injectScriptText(
            dict["injectScript"])
        hints.loginCss = WebNativeHints.cssText(
            dict["loginCss"])
        if let success = dict["successHints"]
            as? [String: Any] {
            hints.successTexts = texts(success["texts"])
            func cookieName(_ raw: String) -> String? {
                let name = raw.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.count <= 64,
                      name.allSatisfy({
                          $0.isLetter || $0.isNumber
                              || $0 == "_" || $0 == "-"
                              || $0 == "."
                      })
                else { return nil }
                return name
            }
            hints.successCookieNames = texts(
                success["cookieNames"], limit: 16)
                .compactMap(cookieName)
            // 整组证据：[[cookie名,...],...]，
            // 限 8 组、每组 1–8 个合法名去重；
            // 组内有非法名整组丢弃（残组冒充
            // 整组会把判定放宽，宁可不认）
            if let rawGroups = success[
                "requiredCookieGroups"] as? [Any],
               !rawGroups.isEmpty {
                hints.requiredCookieGroupsDeclared = true
                var seenGroups = Set<[String]>()
                for rawGroup in rawGroups.prefix(8) {
                    guard let names = rawGroup
                        as? [Any], !names.isEmpty,
                        names.count <= 8
                    else { continue }
                    var group: [String] = []
                    var valid = true
                    for raw in names {
                        guard let name = cookieName(
                            JSON.dictString(raw))
                        else { valid = false; break }
                        if !group.contains(name) {
                            group.append(name)
                        }
                    }
                    if valid, !group.isEmpty,
                       seenGroups.insert(group).inserted {
                        hints.requiredCookieGroups
                            .append(group)
                    }
                }
            }
        }
        if let poll = dict["pollHint"] as? [String: Any] {
            // 探活口径整份拒绝：宿主只观察 DOM/
            // cookie，绝不后台轮询平台接口校验
            // 登录态（保护账号第一）
            if JSON.dictBool(poll["probe"])
                || JSON.dictBool(poll["backgroundProbe"]) {
                return nil
            }
            let mode = JSON.dictString(poll["mode"])
                .lowercased()
            if !mode.isEmpty,
               mode != "observe-page-cookie" {
                return nil
            }
            let interval = JSON.dictInt(poll["intervalMs"])
            if interval > 0 {
                hints.pollIntervalMs = min(
                    max(interval, 1000), 5000)
            }
        }
        return hints.isEmpty ? nil : hints
    }
}

/// resolveMedia 的结果 → 播放计划（对应 Dart 侧 PlaybackPlan）。
/// 全部变体都保留：播放页的清晰度切换与恢复时的「备用线路」
/// 直接用变体重开，不必再问模块。
/// 外部播放目标：appUrl/deepLink 优先（官方 App），
/// webUrl/pageUrl/fallbackWebUrl/url 兜底（浏览器/网页）；
/// platform/qualityLabel 只展示，宿主不合成
struct ExternalPlayback: Equatable {
    var appURL: URL?
    var webURL: URL?
    var platform: String = ""
    var qualityLabel: String = ""
    var message: String = ""
    /// 源显式声明内嵌网页播放（webPlayback 对象/
    /// type="web"）；未声明但给了 webURL 的外部源
    /// 宿主同样内嵌（无感优先，深链只作兜底按钮）
    var embedded: Bool = false
    /// 多账号平台 id（爱优腾 webPlayback.accountId）：
    /// 网页内重登后关页 pullSession 回传靠它，缺了
    /// 源会抛「缺少有效 accountId」、登录存不进去
    var accountId: String = ""
    /// 该平台 cookie 域名（爱优腾 cookieDomains）：
    /// 回传会话时只交本平台 cookie，不把三家混交
    var cookieDomains: [String] = []
    /// 会话已失效/需重登（爱优腾 1.0.2 被动标记）：
    /// 页内提示 + 关页回传新会话，不后台探活
    var needsRelogin: Bool = false
    /// 官方页 UA（源 webPlayback.userAgent）：与登
    /// 录页同一 UA，cookie 指纹不分叉；源没给时宿
    /// 主用默认 UA
    var userAgent: String = ""
    /// 原生化提示（爱优腾 1.0.3 nativeHints）：
    /// 内嵌页藏边框/自动播放/最高清/全屏，旧源 nil
    var nativeHints: WebNativeHints? = nil
    /// 无边框路线（1.0.4 borderlessPlayback）：
    /// webURL 是主路线地址（embed/lite/page），
    /// fallbackURL 是原官方播放页，主路线加载
    /// 失败/被拦（导航失败/HTTP>=400）宿主回退
    /// 打开它，再不行官方 App 兜底不变
    var route: String = ""
    var borderless: Bool = false
    var fallbackURL: URL? = nil

    static func parse(_ media: [String: Any]) -> ExternalPlayback? {
        // 爱优腾源形状：顶层 type/playbackType="external"
        // + pageUrl/fallbackWebUrl，externalPlayback 对象
        // 内另给一份 webUrl/platform 等。对象在时以对象
        // 为主、顶层同名字段补空（对象内 appUrl 为空串
        // 是常态，不能因空串遮蔽顶层真值）；对象不在
        // 时认顶层 type 标记（含 externalPlayback:true
        // 布尔标记形）。对齐安卓 ExternalPlayback.parse
        let webNested = media["webPlayback"] as? [String: Any]
        let extNested = media["externalPlayback"] as? [String: Any]
        let nested = webNested ?? extNested
        func isExternalKind(_ value: Any?) -> Bool {
            let kind = JSON.dictString(value)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return kind == "external" || kind == "externalplayback"
                || kind == "web" || kind == "webplayback"
        }
        let dict: [String: Any]
        if let nested {
            dict = nested
        } else if isExternalKind(media["playbackType"])
                    || isExternalKind(media["type"])
                    || JSON.dictBool(media["externalPlayback"])
                    || JSON.dictBool(media["webPlayback"]) {
            dict = media
        } else {
            return nil
        }
        // 候选字典序：externalPlayback 对象 → 顶层 media
        // （对象即 media 时只查一遍）
        // web 对象优先、external 对象补空、顶层兜底：
        // 两对象都给时 external 里的深链/app 不许被
        // 整包忽略
        var dicts: [[String: Any]] = [dict]
        if let extNested, webNested != nil {
            dicts.append(extNested)
        }
        if nested != nil { dicts.append(media) }
        func firstText(_ keys: [String]) -> String {
            for source in dicts {
                for key in keys {
                    let text = JSON.nativeText(source[key])
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                    if !text.isEmpty { return text }
                }
            }
            return ""
        }
        func url(_ keys: [String],
                 topKeys: [String]? = nil,
                 sources: [[String: Any]]? = nil) -> URL? {
            let pool = sources ?? dicts
            for (index, source) in pool.enumerated() {
                // 顶层兜底只认明确的网页字段：顶层 url
                // 可能是流地址/伪协议，不当网页打开；
                // 中间的 external 对象不是顶层，照常认
                let isTop = nested != nil
                    && index == pool.count - 1
                let useKeys = isTop ? (topKeys ?? keys) : keys
                for key in useKeys {
                    let text = JSON.nativeText(source[key])
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                    if let u = URL(string: text), u.scheme != nil {
                        return u
                    }
                }
            }
            return nil
        }
        var ext = ExternalPlayback()
        ext.appURL = url(["appUrl", "appURL", "deepLink",
                          "deeplink", "schemeUrl", "openUrl",
                          "iosScheme"])
        if ext.appURL == nil {
            // app 子对象（爱优腾 app:{iosScheme,...}）
            for source in dicts {
                guard let app = source["app"] as? [String: Any]
                else { continue }
                for key in ["deepLink", "appUrl", "appURL",
                            "iosScheme", "schemeUrl", "url"] {
                    let text = JSON.nativeText(app[key])
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                    if let u = URL(string: text), u.scheme != nil {
                        ext.appURL = u
                        break
                    }
                }
                if ext.appURL != nil { break }
            }
        }
        // 主路线地址与原页回退分开认：1.0.4 主 url
        // 在 url/pageUrl/webUrl（embed/lite），原页
        // 在 fallbackUrl/originalPageUrl/fallbackWebUrl，
        // 回退键绝不当主地址（web 对象里只有回退键
        // 时旧顺序会先命中回退、把无边框路线吞掉）。
        // 顶层 url 可能是流地址仍不认；只有回退键
        // 的旧形状最后拿回退当主地址照常打开
        // web 对象在时主地址只认 web+顶层：external
        // 对象给的是原页兜底，web 缺主 url 时不能
        // 让它先于顶层主 url 命中、吞掉无边框路线
        ext.webURL = url(
            ["webUrl", "webURL", "pageUrl", "url", "link"],
            topKeys: ["webUrl", "webURL", "pageUrl"],
            sources: webNested != nil
                ? [webNested!, media] : nil)
        ext.fallbackURL = url(
            ["fallbackUrl", "originalPageUrl",
             "fallbackWebUrl"],
            topKeys: ["fallbackUrl", "originalPageUrl",
                      "fallbackWebUrl"])
        if let fallback = ext.fallbackURL,
           !["http", "https"].contains(
               fallback.scheme?.lowercased() ?? "")
               || fallback == ext.webURL {
            ext.fallbackURL = nil
        }
        if ext.webURL == nil {
            ext.webURL = ext.fallbackURL
            ext.fallbackURL = nil
        }
        ext.platform = firstText(
            ["platformName", "platform", "accountId"])
        ext.qualityLabel = firstText(
            ["qualityLabel", "qualityText"])
        ext.message = firstText(["message", "hint"])
        ext.accountId = firstText(["accountId", "platform"])
        if ext.accountId.isEmpty,
           let hints = dict["hints"] as? [String: Any] {
            ext.accountId = JSON.dictString(
                hints["platform"] ?? hints["accountId"])
        }
        // accountId 归一（185）：源给中文展示名/
        // 别名时映射回槽位 id，截流门控精确匹配
        // 不再静默不装 hook
        if !["tencent", "iqiyi", "youku"]
            .contains(ext.accountId) {
            let raw = (ext.accountId + " " + ext.platform)
                .lowercased()
            if raw.contains("tencent") || raw.contains("腾讯")
                || raw.contains("qq") {
                ext.accountId = "tencent"
            } else if raw.contains("iqiyi")
                || raw.contains("qiyi")
                || raw.contains("爱奇艺") {
                ext.accountId = "iqiyi"
            } else if raw.contains("youku")
                || raw.contains("优酷") {
                ext.accountId = "youku"
            }
        }
        ext.userAgent = firstText(["userAgent"])
        // cookieDomains 在 webPlayback 对象与顶层各
        // 给一份，取第一份非空；域名归一小写去点
        for source in dicts {
            let domains = JSON.dictStringArray(
                source["cookieDomains"])
                .map {
                    $0.trimmingCharacters(
                        in: .whitespacesAndNewlines)
                        .lowercased()
                        .trimmingCharacters(
                            in: CharacterSet(charactersIn: "."))
                }
                .filter { !$0.isEmpty }
            if !domains.isEmpty {
                ext.cookieDomains = domains
                break
            }
        }
        ext.needsRelogin = dicts.contains {
            JSON.dictBool($0["needsRelogin"])
                || JSON.dictBool($0["sessionExpired"])
                || JSON.dictBool($0["sessionStale"])
        }
        ext.embedded = media["webPlayback"] != nil
            || isExternalKind(media["playbackType"])
                && JSON.dictString(media["playbackType"])
                    .lowercased().contains("web")
            || isExternalKind(media["type"])
                && JSON.dictString(media["type"])
                    .lowercased().contains("web")
        ext.nativeHints = WebNativeHints.parse(dicts: dicts)
        let route = firstText(["route"]).lowercased()
        ext.route = ["embed", "lite", "page"]
            .contains(route) ? route
            : (ext.nativeHints?.route ?? "")
        ext.borderless = dicts.contains {
            JSON.dictBool($0["borderless"])
        } || ext.route == "embed"
            || (ext.nativeHints?.borderless ?? false)
        // 路线与回退对不上不硬凑：page 路线主地址
        // 本就是原页，回退与主地址相同已在上面剔除；
        // embed/lite 没给回退就只播主路线、失败摆
        // 错误页重试，不猜原页地址
        guard ext.appURL != nil || ext.webURL != nil
        else { return nil }
        return ext
    }
}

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
    /// 锁集信息（DOUYIN_LOCKED）：有值即该集被锁，
    /// 播放路径零弹窗、只简短提示，不装载本计划
    var lockedInfo: LockedEpisodeInfo? = nil
    /// 外部播放（爱优腾官方 App 路线）：源不给流，
    /// 给官方 App 深链 + 网页兜底，宿主跳转打开，
    /// 画质/会员权益由官方 App 决定
    var external: ExternalPlayback? = nil

    var isPlayable: Bool {
        external != nil || !url.isEmpty || !playlistText.isEmpty
    }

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
        variant.bitrate = max(JSON.dictInt64(source["bitrate"]), JSON.dictInt64(source["bitRate"]))
        variant.width = JSON.dictInt(source["width"])
        variant.height = JSON.dictInt(source["height"])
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

    /// 计划字典 → 锁集信息（线1 LockedEpisodeInfo
    /// 同形）：认 locked 真值或 DOUYIN_LOCKED 代码，
    /// unlock 子字典与顶层字段都认；非锁集为 nil
    private static func lockedInfo(
        from media: [String: Any]
    ) -> LockedEpisodeInfo? {
        let unlock = media["unlock"] as? [String: Any] ?? [:]
        let flagged = JSON.dictBool(media["locked"])
            || JSON.dictBool(unlock["locked"])
            || JSON.dictString(media["code"]) == "DOUYIN_LOCKED"
            || JSON.dictString(media["errorCode"]) == "DOUYIN_LOCKED"
        guard flagged else { return nil }
        var info = LockedEpisodeInfo()
        info.unlockType = JSON.dictString(unlock["type"])
        info.unlockBtnText = JSON.dictString(unlock["btnText"])
        info.officialPageUrl = JSON.dictString(media["officialPageUrl"])
        if info.officialPageUrl.isEmpty {
            info.officialPageUrl = JSON.dictString(
                unlock["officialPageUrl"]
            )
        }
        info.title = JSON.dictString(media["title"])
        info.episode = JSON.dictString(media["episode"])
        info.total = JSON.dictString(media["total"])
        info.cover = JSON.dictString(media["cover"])
        info.intro = JSON.dictString(media["intro"])
        return info
    }

    static func parse(_ media: [String: Any]) -> MediaPlan {
        var plan = MediaPlan()
        plan.lockedInfo = Self.lockedInfo(from: media)
        let rawVariants = media["variants"] as? [[String: Any]] ?? []
        // 变体条数上限（批次 D）：画质档位正常个位数，
        // 超限截断防解析与选流被超大数组拖慢
        plan.variants = rawVariants.prefix(64)
            .map { variant(from: $0, fallback: media) }
        // 选流只在可播变体（url 或 playlistText）
        // 内先比画质：旧版先挑带 URL 的最高档，
        // 高档只有 playlistText 时被低档 URL 顶掉
        // 降画质。最高画质优先不降：档位→分辨率
        // →码率择优，同档同参才优先带 URL 的
        func best(_ list: [MediaVariant]) -> MediaVariant? {
            list.max {
                ($0.quality, $0.width * $0.height,
                 $0.bitrate, $0.url.isEmpty ? 0 : 1)
                    < ($1.quality, $1.width * $1.height,
                       $1.bitrate, $1.url.isEmpty ? 0 : 1)
            }
        }
        let playable = plan.variants.filter(\.isPlayable)
        let chosen = best(playable)
        let outer = variant(from: media, fallback: nil)
        let effective = chosen ?? outer
        // qualities 只留可播唯一正档：不可播/0 档/
        // 重复档不进清晰度菜单（点了播不了）
        let qualitySource = playable.isEmpty
            && outer.isPlayable ? [outer] : playable
        plan.qualities = Array(Set(
            qualitySource.map(\.quality).filter { $0 > 0 }
        )).sorted(by: >)
        plan.url = effective.url
        // 同档其他可播变体的 url 并入备用线路
        // （去重、封顶 8）：主线路失败切同档备用，
        // 不降画质也不必重新问模块取流
        var seenBackup = Set<String>()
        var backups: [String] = []
        let sameQualityUrls = playable
            .filter { $0.quality == effective.quality }
            .map(\.url)
        for candidate in effective.backupUrls + sameQualityUrls {
            let text = candidate.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard text.hasPrefix("https://")
                    || text.hasPrefix("http://"),
                  text != effective.url,
                  seenBackup.insert(text).inserted
            else { continue }
            backups.append(text)
            if backups.count >= 8 { break }
        }
        plan.backupUrls = backups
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
        plan.external = ExternalPlayback.parse(media)
        if plan.external != nil {
            // 外部播放优先：同包的 url 是网页地址，
            // 绝不当流地址喂播放器
            plan.url = ""
            plan.playlistText = ""
            plan.backupUrls = []
            plan.variants = []
            plan.qualities = []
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

/// 短视频评论条目（抖音 1.0.13 shortComments）
struct ShortCommentItem: Identifiable, Equatable {
    var id: String = ""
    var text: String = ""
    var nickname: String = ""
    var authorSecUid: String = ""
    var authorUid: String = ""
    var avatar: String = ""
    var likeCount: Int = 0
    /// 评论是否已赞（1.0.15 liked/userDigged）：
    /// 只呈现红心状态，宿主不提供评论点赞动作
    var liked: Bool = false
    var replyCount: Int = 0
    var ipLabel: String = ""
    var timeText: String = ""
    var replyToName: String = ""

    static func parse(_ dict: [String: Any]) -> ShortCommentItem? {
        var item = ShortCommentItem()
        item.id = JSON.dictString(dict["id"])
        if item.id.isEmpty {
            item.id = JSON.dictString(dict["commentId"])
        }
        item.text = JSON.dictString(dict["text"])
        guard !item.id.isEmpty || !item.text.isEmpty else { return nil }
        if item.id.isEmpty { item.id = item.text }
        item.nickname = JSON.dictString(dict["nickname"])
        if item.nickname.isEmpty {
            item.nickname = JSON.dictString(dict["author"])
        }
        item.authorSecUid = JSON.dictString(dict["authorSecUid"])
        item.authorUid = JSON.dictString(dict["authorUid"])
        item.avatar = JSON.nativeText(dict["avatar"])
        if item.avatar.isEmpty {
            item.avatar = JSON.nativeText(dict["authorAvatar"])
        }
        item.likeCount = JSON.dictInt(
            dict["likeCount"] ?? dict["diggCount"]
                ?? dict["digg"])
        item.liked = JSON.dictBool(dict["liked"])
            || JSON.dictBool(dict["userDigged"])
            || JSON.dictBool(dict["isLiked"])
        item.replyCount = JSON.dictInt(dict["replyCount"])
        item.ipLabel = JSON.dictString(
            dict["ipLabel"] ?? dict["ip"])
        item.timeText = JSON.dictString(
            dict["timeText"] ?? dict["time"])
        item.replyToName = JSON.dictString(dict["replyToName"])
        return item
    }
}

/// 作者个人页（抖音 1.0.13 authorProfile）：封面/
/// 头像/获赞/关注/粉丝/简介/抖音号 + 作品网格
struct AuthorProfileData {
    var nickname: String = ""
    var avatar: String = ""
    var cover: String = ""
    var bio: String = ""
    var douyinId: String = ""
    var likeCount: Int = 0
    var followingCount: Int = 0
    var followerCount: Int = 0
    var workCount: Int = 0
    var followingAuthor: Bool = false
    var authorSecUid: String = ""
    var authorUid: String = ""
    var works: [DramaItem] = []
    var cursor: String = "0"
    var hasMore: Bool = false

    static func parse(
        _ dict: [String: Any], fallbackSource: String
    ) -> AuthorProfileData {
        var data = AuthorProfileData()
        data.nickname = JSON.dictString(dict["nickname"])
        if data.nickname.isEmpty {
            data.nickname = JSON.dictString(dict["name"])
        }
        data.avatar = JSON.nativeText(dict["avatar"])
        if data.avatar.isEmpty {
            data.avatar = JSON.nativeText(dict["authorAvatar"])
        }
        data.cover = JSON.nativeText(dict["cover"])
        if data.cover.isEmpty {
            data.cover = JSON.nativeText(dict["coverUrl"])
        }
        data.bio = JSON.dictString(dict["bio"])
        if data.bio.isEmpty {
            data.bio = JSON.dictString(dict["signature"])
        }
        data.douyinId = JSON.dictString(dict["douyinId"])
        data.likeCount = JSON.dictInt(
            dict["likeCount"] ?? dict["totalFavorited"]
                ?? dict["total_favorited"])
        data.followingCount = JSON.dictInt(
            dict["followingCount"] ?? dict["following_count"])
        data.followerCount = JSON.dictInt(
            dict["followerCount"] ?? dict["follower_count"]
                ?? dict["fansCount"] ?? dict["fans_count"])
        data.workCount = JSON.dictInt(
            dict["workCount"] ?? dict["aweme_count"]
                ?? dict["awemeCount"])
        data.followingAuthor =
            JSON.dictBool(dict["followingAuthor"])
            || JSON.dictBool(dict["isFollowingAuthor"])
        data.authorSecUid = JSON.dictString(dict["authorSecUid"])
        if data.authorSecUid.isEmpty {
            data.authorSecUid = JSON.dictString(dict["secUid"])
        }
        data.authorUid = JSON.dictString(dict["authorUid"])
        if data.authorUid.isEmpty {
            data.authorUid = JSON.dictString(dict["uid"])
        }
        let rows = (dict["works"] as? [Any])
            ?? (dict["items"] as? [Any])
            ?? (dict["aweme_list"] as? [Any]) ?? []
        data.works = rows.prefix(200).compactMap { entry in
            (entry as? [String: Any]).map {
                DramaItem.parse($0, fallbackSource: fallbackSource)
            }
        }
        data.cursor = JSON.dictString(dict["cursor"])
        if data.cursor.isEmpty { data.cursor = "0" }
        data.hasMore = JSON.dictBool(dict["hasMore"])
        return data
    }
}
