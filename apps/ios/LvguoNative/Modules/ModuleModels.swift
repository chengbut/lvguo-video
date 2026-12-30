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
    /// 横版图（build265 CatTV 对齐安卓 backdropURL）：
    /// 源给横版海报/剧照才有，横版大卡/Hero/详情头
    /// 优先用它，不拿竖版海报硬裁 16:9；没给为空，
    /// 回落 coverURL，不假造横图
    var backdropURL: String = ""
    var totalEpisodes: Int = 0
    var actors: [String] = []
    /// 演员照片（build270）：源给演员对象带头像
    /// 才有，名字→照片地址；没给为空，详情页
    /// 再向共用源同剧补，补不到只显名字不假造
    var actorPhotoURLs: [String: String] = [:]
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

    /// 横版呈现用图：有横版图用横版图，
    /// 没有才回落竖版封面（调用方按横版框裁切）
    var wideCoverURL: String {
        backdropURL.isEmpty ? coverURL : backdropURL
    }

    /// 短剧判定（build265）：只认源给的类型/标签，
    /// 不按标题猜。短剧封面多为竖版，横版大卡里
    /// 改 3:4 呈现少裁切（见 DramaCell），整类短剧
    /// 首页走竖卡网格（见 HomeView.shortDramaGrid）
    var isShortDrama: Bool {
        let marks = [typeName] + tags
        return marks.contains {
            $0.contains("短剧") || $0.contains("微短")
                || $0.lowercased().contains("mini drama")
                || $0.lowercased().contains("short drama")
        }
    }

    /// 横版图键（与安卓 BACKDROP_KEYS 同口径，
    /// 另补 wide/landscape 常见别名）
    private static let backdropKeys = [
        "backdrop", "backdropUrl", "backdrop_url", "coverHz",
        "horizontalCover", "horizThumb", "horiz_thumb_url",
        "new_pic_hz", "HzImgURL", "hzImgUrl", "landscape",
        "wideCover", "landscapeCover", "horizontalImage",
        "coverLandscape", "backdropImage",
    ]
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
        // 简介别名（build265）：desc/intro 之外认
        // description/synopsis/brief/plot/summary，
        // 源换字段名时 Hero/详情简介不整片消失
        for key in ["desc", "intro", "description",
                    "synopsis", "brief", "plot", "summary"] {
            item.desc = JSON.dictString(dict[key])
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            if !item.desc.isEmpty { break }
        }
        for key in coverKeys {
            let cover = JSON.nativeText(dict[key])
            if !cover.isEmpty {
                item.coverURL = cover
                break
            }
        }
        for key in backdropKeys {
            let backdrop = JSON.nativeText(dict[key])
            if !backdrop.isEmpty {
                item.backdropURL = backdrop
                break
            }
        }
        // 加密封面（216）：条目回退原图登记进
        // 注册表，CoverLoader 候选拉不到时回退
        // 一次；条目自带 coverCrypto 作 manifest
        // 未注册到时的兜底（同协议重复登记无害）
        if !item.coverURL.isEmpty {
            CoverCryptoRegistry.registerFallback(
                cover: item.coverURL,
                fallback: JSON.nativeText(
                    dict["coverFallback"]))
            if let proto = CoverCryptoProtocol.parse(
                dict["coverCrypto"]) {
                CoverCryptoRegistry.register(proto)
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
                for raw in list {
                    if let obj = raw as? [String: Any] {
                        let name = ["name", "title", "actorName"]
                            .map { JSON.dictString(obj[$0]) }
                            .first { !$0.isEmpty } ?? ""
                        guard !name.isEmpty else { continue }
                        item.actors.append(name)
                        let photo = ["avatar", "avatarUrl",
                                     "photo", "photoUrl",
                                     "image", "cover", "pic"]
                            .map { JSON.dictString(obj[$0]) }
                            .first { $0.hasPrefix("http") }
                            ?? ""
                        if !photo.isEmpty {
                            item.actorPhotoURLs[name] = photo
                        }
                    } else {
                        let name = JSON.dictString(raw)
                        if !name.isEmpty {
                            item.actors.append(name)
                        }
                    }
                }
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
        // 评分（build255 网飞猫 score）：源实际给
        // 才显、无不显不编；空白与零值形态
        // （0/0.0/0.00）都算没给，不拿假分占位
        for key in ["ratingText", "rating", "score",
                    "doubanScore", "douban_rating",
                    "rate", "grade", "ratingValue"] {
            let text = JSON.dictString(dict[key])
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            if !text.isEmpty,
               !(Double(text).map { $0 <= 0 } ?? false) {
                item.ratingText = text
                break
            }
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
    /// 231 加密/试看标记（源透传，只标识不绕过）：
    /// webTrialOnly=网页仅试看/无试看（腾讯 SVIP/
    /// 付费集，DRM 加密 70013069.4 类），点集先
    /// 提示再进官方页；playbackNotice 是源给的
    /// 提示文案，空则宿主按徽标兜底。普通 VIP 集
    /// 源只标风险不标此项，不拿提示吓退
    var webTrialOnly: Bool = false
    var playbackNotice: String = ""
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
        // 230 SVIP 与普通 VIP 分开（229 反馈）：
        // 源给 vipTier/svip/paidBadge 时优先认档位，
        // SVIP 集不再被压成 VIP 徽标误导 VIP 账号
        let tier = JSON.dictString(dict["vipTier"])
            .lowercased()
        let badge = JSON.dictString(dict["paidBadge"])
        if tier == "svip" || badge == "SVIP"
            || flag(dict, ["svip", "isSvip", "is_svip"]) {
            item.paidBadge = "SVIP"
        } else if tier == "pay" || badge == "付费" {
            item.paidBadge = "付费"
        } else if flag(dict, ["vip", "isVip", "is_vip", "vipOnly", "vip_only"]) {
            item.paidBadge = "VIP"
        } else if flag(dict, [
            "lock", "locked", "isLocked", "is_locked",
            "paid", "isPaid", "is_paid", "needPay", "need_pay",
        ]) {
            item.paidBadge = "付费"
        }
        // videoUrl / pageUrl / mediaSize 已删（修复轮 32
        // 清理）：只写不读；模块原样回传走 raw 字典，不受影响
        item.webTrialOnly = flag(dict, [
            "webTrialOnly", "drmTrial", "web_trial_only",
        ])
        item.playbackNotice = JSON.dictString(
            dict["playbackNotice"])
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
    /// 线路名（build252，网飞猫 ncat variant 的
    /// lineName「超清2/极速蓝光/IK」）：清晰度菜单
    /// 靠它区分同档多线；无名源（红果等）为空，
    /// 显示回落原画质档。只认变体自身
    /// lineName/label/name，同址缺名才回落外层
    /// lineName/label——外层 name 多是剧名，绝不
    /// 套到每条线路上（安卓 Models 同口径）
    var lineName: String = ""
    /// 线路 id（ncat variant 的 siteId，如 dujia1）：
    /// 恢复链重取址时经 task.failedSiteId 回传
    /// 模块做线路健康排行；无此字段的源为空
    var siteId: String = ""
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

    /// 显示画质归一标准档（build255，与
    /// PlaybackVariant.displayQuality 同口径）：
    /// 网飞猫 quality 以 q-v 编码线路优先级
    /// （1080/1079/1078 同为 1080 档），按档
    /// 选流/下载认归一档，不认编码值本身
    var displayQuality: Int {
        let tiers = [360, 480, 540, 720, 1080, 1440, 2160]
        return tiers.first { abs($0 - quality) <= 10 }
            ?? quality
    }
}

/// 固定设备指纹（爱优腾 1.1.6 deviceFingerprint）：
/// 每平台同一 deviceId 随绿果账号同步采纳，三端
/// 共用同一桌面 UA/语言/时区/1280 视口，只占一个
/// 网页终端名额。宿主只原样复用源给的指纹字段，
/// 绝不每端生成新指纹、绝不轮换/伪装终端；
/// 源没给时为 nil，宿主行为与此前一致
struct DeviceFingerprint: Equatable {
    var deviceId: String = ""
    var platform: String = ""
    /// 终端口径（源恒 "web"）：只认已知值，
    /// 未知值归空不猜、不伪装成别的终端
    var terminal: String = ""
    var userAgent: String = ""
    var language: String = ""
    var timezone: String = ""
    /// 视口宽（源恒 1280，钳 320–2560，0=不设）
    var viewportWidth: Int = 0
    /// 源声明指纹固定（fixed=true）：只记录
    /// 源口径，宿主据此不生成、不轮换身份
    var fixed: Bool = false

    var isEmpty: Bool {
        deviceId.isEmpty && userAgent.isEmpty
            && language.isEmpty && timezone.isEmpty
            && viewportWidth == 0
    }

    private static func text(
        _ value: Any?, limit: Int
    ) -> String {
        let text = JSON.dictString(value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= limit,
              !text.contains("\n"), !text.contains("<"),
              !text.contains(">")
        else { return "" }
        return text
    }

    /// 解析单个 deviceFingerprint 对象；空壳
    /// （无 deviceId/UA/语言/时区/视口）回 nil，
    /// 不让空对象遮蔽后面的完整别名
    static func parse(_ value: Any?) -> DeviceFingerprint? {
        guard let dict = value as? [String: Any],
              !dict.isEmpty else { return nil }
        var fp = DeviceFingerprint()
        for key in ["deviceId", "stableDeviceId",
                    "fingerprintId", "id"] {
            fp.deviceId = text(dict[key], limit: 128)
            if !fp.deviceId.isEmpty { break }
        }
        if fp.deviceId.contains(" ") { fp.deviceId = "" }
        fp.platform = text(dict["platform"], limit: 32)
        let terminal = text(dict["terminal"], limit: 16)
            .lowercased()
        let deviceType = text(dict["deviceType"], limit: 16)
            .lowercased()
        let known = ["web", "phone", "tablet", "pad", "tv"]
        fp.terminal = known.contains(terminal) ? terminal
            : (known.contains(deviceType) ? deviceType : "")
        fp.userAgent = text(dict["userAgent"], limit: 512)
        fp.language = text(dict["language"], limit: 64)
        fp.timezone = text(dict["timezone"], limit: 64)
        let width = JSON.dictInt(dict["viewportWidth"])
        if width > 0 {
            fp.viewportWidth = min(max(width, 320), 2560)
        }
        fp.fixed = JSON.dictBool(dict["fixed"])
        return fp.isEmpty ? nil : fp
    }

    /// 从候选字典序找指纹：各字典的
    /// deviceFingerprint 对象优先（webPlayback/
    /// playbackInfo/顶层/status 槽位同值），其次
    /// sessionWarm.deviceFingerprint；都没有时用
    /// 裸 deviceId/stableDeviceId+userAgent 合成
    /// 兜底（旧源只给 deviceId 时至少身份可复用）
    static func parse(
        dicts: [[String: Any]]
    ) -> DeviceFingerprint? {
        for source in dicts {
            if let fp = parse(source["deviceFingerprint"]) {
                return fp
            }
        }
        for source in dicts {
            if let warm = source["sessionWarm"]
                as? [String: Any],
               let fp = parse(warm["deviceFingerprint"]) {
                return fp
            }
        }
        var fp = DeviceFingerprint()
        for source in dicts where fp.deviceId.isEmpty
            || fp.userAgent.isEmpty {
            if fp.deviceId.isEmpty {
                for key in ["deviceId", "stableDeviceId"] {
                    fp.deviceId = text(source[key], limit: 128)
                    if !fp.deviceId.isEmpty { break }
                }
                if fp.deviceId.contains(" ") {
                    fp.deviceId = ""
                }
            }
            if fp.userAgent.isEmpty {
                fp.userAgent = text(
                    source["userAgent"], limit: 512)
            }
            if fp.platform.isEmpty {
                fp.platform = text(
                    source["platform"], limit: 32)
            }
        }
        return fp.isEmpty ? nil : fp
    }
}

/// 会员档位认到结果（爱优腾 1.1.6 先认 VIP）：
/// 源只认本地真信号缓存 24 小时，无真信号回
/// tier="unknown"/known=false，宿主不猜、不探活。
/// status 槽位/playbackInfo/webPlayback 的
/// vip/member 对象与平铺 isVip/vipTier/vipLabel
/// 同值多给，解析口径统一收在这里
struct MemberVipInfo: Equatable {
    /// 源是否认到档位（known=false 即 unknown，
    /// isVip 恒 false、label 恒空，绝不猜会员）
    var known: Bool = false
    var isVip: Bool = false
    /// svip/gold/vip/none/unknown
    var tier: String = "unknown"
    /// 档位文案（SVIP/白金会员、黄金会员、
    /// VIP会员、非会员、会员已过期）；unknown 时空
    var label: String = ""
    /// 会员到期毫秒（0=源没给）
    var expiresAt: Int64 = 0
    var expired: Bool = false
    var checkedAt: Int64 = 0
    var stale: Bool = false
    var source: String = ""

    /// 档位文案/别名归一（镜像源 vipTierOfText
    /// 口径）：认不出回 nil（不猜）；unknown/
    /// 会员档位未知是显式未知信号，单独标记
    private static func tierSignal(
        _ value: Any?
    ) -> (tier: String, label: String, isVip: Bool)? {
        let raw: String
        if let number = value as? NSNumber {
            // JSON 布尔与数字同为 NSNumber：布尔
            // objCType 为 "c"，数字只认 0/1，
            // 其余数字档位（如 2/3）不猜
            let isBool = String(
                cString: number.objCType) == "c"
            if isBool || number.doubleValue == 1 {
                return number.boolValue
                    ? (tier: "vip", label: "VIP会员",
                       isVip: true)
                    : (tier: "none", label: "非会员",
                       isVip: false)
            }
            if number.doubleValue == 0 {
                return (tier: "none", label: "非会员",
                        isVip: false)
            }
            return nil
        }
        guard let text = value as? String else {
            return nil
        }
        raw = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if raw.isEmpty || raw.count > 40 { return nil }
        let low = raw.lowercased()
        // 未知/过期先判：含「会员」字样也不能
        // 被下面的会员档位误吞
        if low == "unknown" || raw.contains("未知") {
            return (tier: "unknown", label: "", isVip: false)
        }
        if raw.contains("已过期") || low == "expired" {
            return (tier: "none", label: "会员已过期",
                    isVip: false)
        }
        if low.contains("svip") || raw.contains("超级会员")
            || raw.contains("超级影视")
            || raw.contains("白金") {
            return (tier: "svip", label: "SVIP/白金会员",
                    isVip: true)
        }
        if raw.contains("黄金") || low.contains("gold") {
            return (tier: "gold", label: "黄金会员",
                    isVip: true)
        }
        if low == "vip" || low == "true" || low == "1"
            || low == "yes" || raw == "会员"
            || raw.contains("普通会员")
            || raw.contains("影视会员")
            || low.contains("vip会员") {
            return (tier: "vip", label: "VIP会员",
                    isVip: true)
        }
        if low == "none" || low == "false" || low == "0"
            || low == "no" || low == "free"
            || raw == "普通用户" || raw == "非会员"
            || raw.contains("未开通") {
            return (tier: "none", label: "非会员",
                    isVip: false)
        }
        return nil
    }

    private static func epochMs(_ value: Any?) -> Int64 {
        let number = JSON.dictInt64(value)
        if number > 100_000_000_000 { return number }
        if number > 1_000_000_000 { return number * 1000 }
        return 0
    }

    /// 从容器字典解析：vip/member/membership
    /// 对象优先，平铺 isVip/isMember/vipStatus/
    /// vipTier/vipLabel 补空。容器完全没给会员
    /// 字段回 nil；给了但 unknown 回 known=false
    /// 的显式未知（与没给区分，防上层猜）
    static func parse(
        container: [String: Any]
    ) -> MemberVipInfo? {
        var nested: [[String: Any]] = []
        for key in ["vip", "member", "membership"] {
            if let dict = container[key]
                as? [String: Any] {
                nested.append(dict)
            }
        }
        let tierKeys = [
            "tier", "vipTier", "memberTier", "vipType",
            "memberType", "vipLevel", "memberLevel",
            "vipName", "memberName", "levelName",
            "vip_tier", "vip_type", "member_type",
            "vip_level", "vip_name", "member_name",
        ]
        let boolKeys = [
            "isVip", "isVIP", "isMember", "hasVip",
            "is_vip", "is_member", "has_vip",
            "vipStatus", "memberStatus",
            "vip_status", "member_status",
        ]
        let labelKeys = [
            "label", "vipLabel", "memberLabel",
        ]
        let expiryKeys = [
            "expiresAt", "vipExpiresAt", "memberExpiresAt",
            "vipExpireAt", "memberExpireAt", "vipEndTime",
            "memberEndTime", "expireTime", "endTime",
            "vip_expires_at", "vip_end_time",
            "member_end_time",
        ]
        var signal: (tier: String, label: String,
                     isVip: Bool)? = nil
        var labelRaw = ""
        var knownRaw: Bool? = nil
        var expiredRaw = false
        var expiresAt: Int64 = 0
        var checkedAt: Int64 = 0
        var staleRaw: Bool? = nil
        var sourceText = ""
        var sawMemberField = !nested.isEmpty
        // 对象内字段（vip/member 对象同值，取
        // 第一份认到的信号）
        for dict in nested {
            if signal == nil {
                for key in tierKeys {
                    signal = tierSignal(dict[key])
                    if signal != nil { break }
                }
            }
            if signal == nil {
                for key in boolKeys + ["vip", "member"] {
                    signal = tierSignal(dict[key])
                    if signal != nil { break }
                }
            }
            if labelRaw.isEmpty {
                for key in labelKeys {
                    let text = JSON.dictString(dict[key])
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                    if !text.isEmpty { labelRaw = text; break }
                }
            }
            if knownRaw == nil, let known = dict["known"]
                as? Bool {
                knownRaw = known
            }
            if JSON.dictBool(dict["expired"]) {
                expiredRaw = true
            }
            if expiresAt == 0 {
                for key in expiryKeys {
                    expiresAt = epochMs(dict[key])
                    if expiresAt > 0 { break }
                }
            }
            if checkedAt == 0 {
                checkedAt = epochMs(dict["checkedAt"])
            }
            if staleRaw == nil, let stale = dict["stale"]
                as? Bool {
                staleRaw = stale
            }
            if sourceText.isEmpty {
                sourceText = JSON.dictString(dict["source"])
            }
        }
        // 平铺字段补空（status 槽位 isVip/vipTier/
        // vipLabel、旧源 isVip/isMember/vip 布尔形）
        if signal == nil {
            for key in tierKeys where key != "tier"
                && key != "levelName" {
                if container[key] != nil {
                    sawMemberField = true
                }
                signal = tierSignal(container[key])
                if signal != nil { break }
            }
        }
        if signal == nil {
            for key in boolKeys + ["vip", "member"] {
                if container[key] != nil,
                   !(container[key] is [String: Any]) {
                    sawMemberField = true
                }
                signal = tierSignal(container[key])
                if signal != nil { break }
            }
        }
        if labelRaw.isEmpty {
            for key in ["vipLabel", "memberLabel"] {
                let text = JSON.dictString(container[key])
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    labelRaw = text
                    sawMemberField = true
                    break
                }
            }
        }
        if expiresAt == 0 {
            for key in expiryKeys where key != "expiresAt"
                && key != "expireTime" && key != "endTime" {
                expiresAt = epochMs(container[key])
                if expiresAt > 0 { break }
            }
        }
        // 只有档位文案（vipLabel="黄金会员"等）
        // 时按文案认档；「会员档位未知」认成
        // unknown 信号，下面统一不猜
        if signal == nil, !labelRaw.isEmpty {
            signal = tierSignal(labelRaw)
        }
        guard sawMemberField else { return nil }
        var info = MemberVipInfo()
        info.expiresAt = expiresAt
        info.checkedAt = checkedAt
        info.source = sourceText
        let nowMs = Int64(
            Date().timeIntervalSince1970 * 1000)
        info.expired = expiredRaw
            || (expiresAt > 0 && expiresAt <= nowMs)
        // 显式未知不猜：known=false 或档位 unknown
        // 时，哪怕平铺 isVip=false 也只算未知，
        // 绝不冒充非会员/会员
        guard let signal, signal.tier != "unknown",
              knownRaw != false
        else {
            info.known = false
            info.isVip = false
            info.tier = "unknown"
            info.label = ""
            info.stale = staleRaw ?? true
            return info
        }
        info.known = true
        info.tier = signal.tier
        info.isVip = signal.isVip && !info.expired
        if info.expired, signal.isVip {
            info.label = "会员已过期"
        } else if info.isVip {
            // 源文案优先（SVIP/黄金等），未知/过期
            // 文案不透传，回落档位标准文案
            let usable = !labelRaw.isEmpty
                && labelRaw.count <= 32
                && !labelRaw.contains("未知")
                && !labelRaw.contains("已过期")
                && labelRaw != "非会员"
            info.label = usable ? labelRaw : signal.label
        } else {
            info.label = signal.label
        }
        info.stale = staleRaw
            ?? (checkedAt > 0
                && nowMs - checkedAt > 86_400_000)
        return info
    }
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
    /// 平台 id：与账号槽位对不上时整段 hints
    /// 不认（防串平台选择器，见 effectiveHints）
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
    /// 出画面注入脚本（1.1.4 nativeHints.
    /// injectScript）：宿主在播放页执行，脚本
    /// 自带轮询强制 video 可见铺满/playsinline/
    /// 自动播并写诊断。清洗口径复用登录脚本
    /// （LoginQrHints.injectScriptText：限长并
    /// 整段拒绝网络/存储/cookie/动态执行），
    /// 任一命中整段不认回落声明式 hints
    var injectScript: String = ""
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
    /// sessionWarm 固定身份指纹（1.1.6）：
    /// 宿主注入 cookie 时复用同一身份，
    /// 只占一个网页终端名额不轮换
    var sessionWarmDeviceFingerprint:
        DeviceFingerprint? = nil
    /// hints 层指纹（sessionWarm 内同值兜底）
    var deviceFingerprint: DeviceFingerprint? = nil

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
            && injectScript.isEmpty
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
        // 版本语义未知不猜：认 version=1（1.0.3）
        // 与 version=2（1.1.6 新口径：injectScript/
        // 指纹），
        // 其余整份忽略回落旧行为。旧版只认 1，
        // 1.1.6 源 hints 被整份吞掉、藏边框与
        // 出画面脚本全失效
        let version = JSON.dictInt(dict["version"])
        guard version == 1 || version == 2
        else { return nil }
        var hints = WebNativeHints()
        func shortText(_ key: String) -> String {
            let text = JSON.dictString(dict[key])
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            return text.count <= 64 ? text : ""
        }
        hints.platform = shortText("platform")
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
        // 出画面脚本清洗复用登录脚本口径（限长+
        // 拒绝网络/存储/cookie/动态执行整段不认）
        hints.injectScript = LoginQrHints.injectScriptText(
            dict["injectScript"])
        hints.deviceFingerprint = DeviceFingerprint.parse(
            dict["deviceFingerprint"])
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
                // 固定身份随 sessionWarm 给：宿主
                // 注入 cookie 复用同一指纹，
                // 不每端生成新身份占新名额
                hints.sessionWarmDeviceFingerprint =
                    DeviceFingerprint.parse(
                        warm["deviceFingerprint"])
                if hints.deviceFingerprint == nil {
                    hints.deviceFingerprint =
                        hints.sessionWarmDeviceFingerprint
                }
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
    /// 源 hints 没被采纳的原因（通用兜底时才有，
    /// 只进日记）：日记 #558 爱奇艺写 version=2
    /// 整份被静默丢掉，主人三次登录页没二维码，
    /// 日记只看得见一排 0，分不清源没给还是宿主
    /// 拒了。只记门控结论与版本号这类标量，不记
    /// 选择器/脚本/账号内容
    var sourceRejection: String = ""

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
        parseResult(
            loginPage: dict,
            expectedPlatform: expectedPlatform).hints
    }

    /// parse 的带因版本：hints 为 nil 时 rejection
    /// 说明每份源 hints 栽在哪道门上（源压根没给
    /// 也明说），forLoginPage 塞进通用兜底带去
    /// 日记，别再静默回落
    private static func parseResult(
        loginPage dict: [String: Any],
        expectedPlatform: String = ""
    ) -> (hints: LoginQrHints?, rejection: String) {
        if (dict["autoOpenQr"] as? Bool) == false
            || (dict["qrFirst"] as? Bool) == false {
            return (nil, "顶层 autoOpenQr/qrFirst=false")
        }
        var rejections: [String] = []
        for key in ["qrHints", "loginQrHints"] {
            guard let hintsDict = dict[key]
                as? [String: Any], !hintsDict.isEmpty
            else { continue }
            // 自动点按是强动作：顶层或 hints
            // 须显式 autoOpenQr/qrFirst=true
            // 才认，缺失按关处理回落手动登录
            guard (dict["autoOpenQr"] as? Bool) == true
                    || (dict["qrFirst"] as? Bool) == true
                    || (hintsDict["autoOpenQr"]
                        as? Bool) == true
                    || (hintsDict["qrFirst"]
                        as? Bool) == true
            else {
                rejections.append(
                    key + "=没显式 autoOpenQr/qrFirst")
                continue
            }
            let one = parseOne(
                hintsDict,
                expectedPlatform: expectedPlatform)
            guard var parsed = one.hints else {
                rejections.append(key + "=" + one.rejection)
                continue
            }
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
            return (parsed, "")
        }
        return (nil, rejections.isEmpty
            ? "源没给 qrHints/loginQrHints"
            : rejections.joined(separator: "；"))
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
        gatedResult(
            loginPage: dict, manifest: manifest,
            loginURL: loginURL,
            expectedPlatform: expectedPlatform).hints
    }

    /// gated 的带因版本：三重门控哪道没过也记
    /// 原因（域名只记 host 本身，登录页 host 本
    /// 就在日记里；不记路径/查询串）
    private static func gatedResult(
        loginPage dict: [String: Any],
        manifest: ModuleManifest?,
        loginURL: URL,
        expectedPlatform: String = ""
    ) -> (hints: LoginQrHints?, rejection: String) {
        guard let manifest else {
            return (nil, "无 manifest")
        }
        guard manifest.hasQrLoginHints else {
            return (nil, "manifest 没声明 qrLoginHints 能力")
        }
        guard loginURL.scheme?.lowercased() == "https"
        else { return (nil, "登录页非 https") }
        guard let host = loginURL.host,
              manifest.allowsHost(host)
        else {
            return (nil, "登录页域名不在清单内("
                + (loginURL.host ?? "无 host") + ")")
        }
        return parseResult(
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
        let result = gatedResult(
            loginPage: dict, manifest: manifest,
            loginURL: loginURL,
            expectedPlatform: expectedPlatform)
        if let hints = result.hints { return hints }
        var fallback = generic(
            loginPage: dict,
            expectedPlatform: expectedPlatform)
        fallback.sourceRejection = result.rejection
        return fallback
    }

    private static func parseOne(
        _ dict: [String: Any],
        expectedPlatform: String
    ) -> (hints: LoginQrHints?, rejection: String) {
        // 认 version 1 和 2，与播放 hints 同口径
        // （日记 #558：爱奇艺/腾讯 qrHints 写 2，
        // 这里只认 1 就把选择器/注入脚本/视口/
        // 整组证据全丢了，主人三次登录页没二维
        // 码；2 的字段就是本函数已解析的这套，
        // 安卓解析压根不看 version）。再往上的
        // 版本语义未知仍不猜，但被拒要留话
        let version = JSON.dictInt(dict["version"])
        guard version == 1 || version == 2 else {
            return (nil, "version=\(version) 不支持(只认1/2)")
        }
        // 已登录守卫的 hints 侧信号：autoOpenQr/
        // qrFirst 显式 false = 不要自动调二维码
        if (dict["autoOpenQr"] as? Bool) == false
            || (dict["qrFirst"] as? Bool) == false {
            return (nil, "hints 内 autoOpenQr/qrFirst=false")
        }
        var hints = LoginQrHints()
        hints.version = version
        hints.platform = JSON.dictString(dict["platform"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !expectedPlatform.isEmpty,
           !hints.platform.isEmpty,
           hints.platform != expectedPlatform {
            // 平台名是源输入：只留短标识形，别把
            // 任意长串带进日记
            let got = String(hints.platform.prefix(24))
                .filter {
                    $0.isLetter || $0.isNumber
                        || $0 == "-" || $0 == "_"
                }
            return (nil, "平台不符(源写" + got
                + "，槽位" + expectedPlatform + ")")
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
                return (nil, "pollHint 要探活，整份拒绝")
            }
            let mode = JSON.dictString(poll["mode"])
                .lowercased()
            if !mode.isEmpty,
               mode != "observe-page-cookie" {
                return (nil, "pollHint.mode 不是只观察页面")
            }
            let interval = JSON.dictInt(poll["intervalMs"])
            if interval > 0 {
                hints.pollIntervalMs = min(
                    max(interval, 1000), 5000)
            }
        }
        return hints.isEmpty
            ? (nil, "内容是空壳(无选择器/文案/脚本)")
            : (hints, "")
    }
}

/// resolveMedia 的结果 → 播放计划（对应 Dart 侧 PlaybackPlan）。
/// 全部变体都保留：播放页的清晰度切换与恢复时的「备用线路」
/// 直接用变体重开，不必再问模块。
/// 多线路聚合一条线（源 playbackLines 契约）：
/// 源给有序自包含线路表，宿主按 priority 串行
/// 试、每线用自带 UA、playable=false 排除线
/// 绝不试（腾讯受限 embed 恒 400），switchOn
/// 命中（http>=400/noVideo/trialSegment/
/// shortSegment）切下一线，别并行探活防风控
struct WebPlaybackLine: Equatable {
    var id: String = ""
    var name: String = ""
    var route: String = ""
    var url: URL
    var priority: Int = 0
    var playable: Bool = true
    var fullSegmentExpected: Bool = false
    var smallSegmentRisk: Bool = false
    var onlyOnPrimaryFailure: Bool = false
    var userAgent: String = ""
    /// 本线声明视口宽（源每线 viewportWidth/
    /// viewport.width，钳 320–2560，0=没给）。
    /// 旧宿主只读每线 userAgent、视口整段丢掉，
    /// 爱奇艺 www 线声明的 1280 从没进过页面；
    /// 现在解析留下来，用不用、哪条线用由
    /// 播放层按平台门控（见 WebPlaybackTarget
    /// 的爱奇艺桌面线口径），其余平台不消费
    var viewportWidth: Int = 0
    /// 本线无画面超时（源每线 noVideoTimeoutMs，
    /// 228）：腾讯/爱奇艺/优酷非 embed 线恒声明
    /// 20000，宿主全仓以前没读、硬编码 8 秒且从
    /// 发起加载起算，桌面重页面从没被给够时间就
    /// 被切走。0=没声明，播放层回落 8000；声明
    /// 值钳 3000–30000，源写错一位也不至于刚载
    /// 就切或黑屏等到天亮
    var noVideoTimeoutMs: Int = 0
    var expectedDuration: Double = 0
    var switchOn: [String] = []
}

/// 外部播放目标：appUrl/deepLink 优先（官方 App），
/// webUrl/pageUrl/fallbackWebUrl/url 兜底（浏览器/网页）；
/// platform/qualityLabel 只展示，宿主不合成
struct ExternalPlayback: Equatable {
    var appURL: URL?
    var webURL: URL?
    var platform: String = ""
    var qualityLabel: String = ""
    var message: String = ""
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
    /// 会员档位认到结果（1.1.6 先认 VIP：
    /// webPlayback/playbackInfo/顶层 vip/member
    /// 对象）；unknown 时 known=false 不猜，
    /// 源没给会员字段为 nil
    var vip: MemberVipInfo? = nil
    /// 固定设备指纹（1.1.6 deviceFingerprint）：
    /// 宿主 WebView 复用同一 deviceId/UA/语言/
    /// 时区/视口，只占一个网页终端名额
    var deviceFingerprint: DeviceFingerprint? = nil
    /// 多线路聚合表（源 playbackLines/lines）：
    /// 已按 priority 排序、去重、限本平台域；
    /// playable=false 保留标记供日记，宿主不试
    var lines: [WebPlaybackLine] = []
    /// 源预期时长（expectedDurationSec/streamInfo，
    /// 1.0.3）：截流主流判定佐证，无真值 0 不编造
    var expectedDuration: Double = 0
    var minMainDuration: Double = 0
    /// 学红果本地播契约（211，三源 1.0.9）：
    /// resolve 下发 localStream，点集宿主调
    /// accountEntry 取流本地播，失败回网页线；
    /// 旧源无契约 nil，行为不变
    var localStream: LocalStreamContract? = nil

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
        // 官方播放信息（1.1.6 playbackInfo/
        // localPlayback/officialPlayback 三别名
        // 同值，webPlayback 内另给一份）：只作
        // 兜底补空，绝不覆盖 webPlayback 显式值。
        // localPlayback 在 playbackInfo 内是布尔
        // 标记，只认对象形
        var playbackDicts: [[String: Any]] = []
        let playbackSources: [[String: Any]] = [
            webNested, media,
        ].compactMap { $0 }
        for source in playbackSources {
            for key in ["playbackInfo", "localPlayback",
                        "officialPlayback"] {
                if let info = source[key]
                    as? [String: Any], !info.isEmpty {
                    playbackDicts.append(info)
                }
            }
        }
        let nested = webNested ?? extNested
            ?? playbackDicts.first
        func isExternalKind(_ value: Any?) -> Bool {
            let kind = JSON.dictString(value)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return kind == "external" || kind == "externalplayback"
                || kind == "web" || kind == "webplayback"
                || kind == "localstream"
        }
        let dict: [String: Any]
        if let nested {
            dict = nested
        } else if isExternalKind(media["playbackType"])
                    || isExternalKind(media["type"])
                    || JSON.dictBool(media["externalPlayback"])
                    || JSON.dictBool(media["webPlayback"])
                    || JSON.dictBool(media["localPlayback"])
                    || JSON.dictBool(media["officialPlayback"])
                    || media["localStream"]
                        as? [String: Any] != nil {
            dict = media
        } else {
            return nil
        }
        // 候选字典序：web 对象优先、external 对象
        // 补空、playbackInfo 三别名兜底、顶层
        // media 最后：两对象都给时 external 里的
        // 深链/app 不许被整包忽略，playbackInfo
        // 只补 web 没给的（url/fallback/cookie
        // 域名/nativeHints/vip/quality/UA/指纹）
        var dicts: [[String: Any]] = [dict]
        if let extNested, webNested != nil {
            dicts.append(extNested)
        }
        // nested 本身就是 playbackDicts 首份时
        // 不重复追加同一对象
        let playbackStart = nested != nil
            && webNested == nil && extNested == nil
            ? 1 : 0
        dicts.append(
            contentsOf: playbackDicts.dropFirst(
                playbackStart))
        // 顶层 media 在 dicts 中的位置（url 认
        // 字段时顶层只认明确网页字段，见 url()）：
        // nested 在时 media 追加在最后，nested
        // 不在时 dict 本身就是 media 在首位
        let topDictIndex: Int
        if nested != nil {
            dicts.append(media)
            topDictIndex = dicts.count - 1
        } else {
            topDictIndex = 0
        }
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
                 sources: [[String: Any]]? = nil,
                 topIndex: Int = -2) -> URL? {
            let pool = sources ?? dicts
            // 顶层 media 在 pool 中的位置：默认池
            // 用 topDictIndex，自定义池由调用方给
            // （-1=池内无顶层，如 playbackInfo 池）
            let effectiveTop = topIndex == -2
                ? (sources == nil ? topDictIndex : -1)
                : topIndex
            for (index, source) in pool.enumerated() {
                // 顶层兜底只认明确的网页字段：顶层 url
                // 可能是流地址/伪协议，不当网页打开；
                // 中间的 external/playbackInfo 对象
                // 不是顶层，照常认
                let isTop = index == effectiveTop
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
                ? [webNested!, media] : nil,
            topIndex: webNested != nil ? 1 : -2)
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
        // playbackInfo 主地址兜底：web 显式主
        // 地址在时绝不覆盖；web 缺主地址才取
        // playbackInfo 的 url/pageUrl。只有
        // external 对象+playbackInfo 时，官方
        // 播放信息是本地播主路线、external 给
        // 的是原页兜底，主地址改认 playbackInfo，
        // 原 external 地址降为 fallback
        if !playbackDicts.isEmpty,
           webNested == nil || ext.webURL == nil {
            let playbackURL = url(
                ["url", "pageUrl", "webUrl", "webURL",
                 "link"],
                sources: playbackDicts, topIndex: -1)
            if let playbackURL,
               ["http", "https"].contains(
                   playbackURL.scheme?.lowercased()
                       ?? ""),
               playbackURL != ext.webURL {
                if webNested == nil,
                   let demoted = ext.webURL,
                   ext.fallbackURL == nil {
                    ext.fallbackURL = demoted
                }
                ext.webURL = playbackURL
            }
            if ext.fallbackURL == nil {
                ext.fallbackURL = url(
                    ["fallbackUrl", "originalPageUrl",
                     "fallbackWebUrl"],
                    sources: playbackDicts, topIndex: -1)
            }
            if let fallback = ext.fallbackURL,
               !["http", "https"].contains(
                   fallback.scheme?.lowercased() ?? "")
                   || fallback == ext.webURL {
                ext.fallbackURL = nil
            }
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
        // 会员档位：web/playbackInfo/顶层 vip/member
        // 对象逐份认，第一份认到档位（known）即定；
        // 全是 unknown 只留显式未知不猜
        for source in dicts {
            guard let info = MemberVipInfo.parse(
                container: source) else { continue }
            if info.known {
                ext.vip = info
                break
            }
            if ext.vip == nil { ext.vip = info }
        }
        // 固定指纹：web/playbackInfo/顶层
        // deviceFingerprint 优先，nativeHints
        // sessionWarm 内同值兜底；UA 缺失时用
        // 指纹 UA 补（与登录页同一 UA 不分叉），
        // 已有显式 UA 不覆盖
        ext.deviceFingerprint = DeviceFingerprint.parse(
            dicts: dicts)
            ?? ext.nativeHints?.deviceFingerprint
        if ext.userAgent.isEmpty {
            ext.userAgent =
                ext.deviceFingerprint?.userAgent ?? ""
        }
        // 预期时长（源 1.0.3 expectedDurationSec/
        // streamInfo/mainStream）：逐份候选认第一
        // 个正值，封顶 6 小时防脏数据钉死判定。
        // 202 优酷无预期佐证：源字段名/单位漂移
        // 时旧版只认整数秒两键，浮点串/毫秒值/
        // durationSec 别名全漏，预期到不了宿主。
        // 现认浮点与数字串，>6 小时且 <=6 小时
        // 毫秒数按毫秒折秒，别名与源 core 口径
        // 对齐（duration/playDuration 等）
        func durationValue(_ dict: [String: Any],
                           _ keys: [String]) -> Double {
            for key in keys {
                var value = 0.0
                if let number = dict[key] as? NSNumber {
                    value = number.doubleValue
                } else if let text = dict[key] as? String {
                    value = Double(text.trimmingCharacters(
                        in: .whitespaces)) ?? 0
                }
                if key.hasSuffix("Ms") {
                    value /= 1000
                } else if value > 21600,
                          value <= 21_600_000 {
                    value /= 1000
                }
                if value > 0, value <= 21600 {
                    return value
                }
            }
            return 0
        }
        // 强键优先（202 核验）：通用 duration
        // 别名可能是分段值，先扫全部 dict 的
        // expected 强键，再退通用别名
        let strongExpectedKeys = [
            "expectedDurationSec", "expectedDuration",
            "expectedDurationMs",
        ]
        let expectedKeys = strongExpectedKeys + [
            "durationSec", "duration",
            "playDuration", "videoDuration",
            "lengthSec", "durationMs",
        ]
        for source in dicts
        where ext.expectedDuration == 0 {
            ext.expectedDuration = durationValue(
                source, strongExpectedKeys)
            if ext.expectedDuration == 0,
               let info = source["streamInfo"]
                   as? [String: Any] {
                ext.expectedDuration = durationValue(
                    info, strongExpectedKeys)
            }
        }
        for source in dicts {
            if ext.expectedDuration == 0 {
                ext.expectedDuration = durationValue(
                    source, expectedKeys)
            }
            if let info = source["streamInfo"]
                as? [String: Any] {
                if ext.expectedDuration == 0 {
                    ext.expectedDuration = durationValue(
                        info, expectedKeys)
                }
                if ext.minMainDuration == 0 {
                    ext.minMainDuration = durationValue(
                        info, ["minMainDurationSec",
                               "minMainDuration",
                               "acceptDurationSecAtLeast",
                               "minDurationSec"])
                }
            }
            if ext.minMainDuration == 0,
               let main = source["mainStream"]
                as? [String: Any] {
                ext.minMainDuration = durationValue(
                    main,
                    ["acceptDurationSecAtLeast",
                     "minDurationSec",
                     "minMainDurationSec"])
                if ext.expectedDuration == 0 {
                    ext.expectedDuration = durationValue(
                        main, expectedKeys)
                }
            }
            if ext.expectedDuration > 0,
               ext.minMainDuration > 0 { break }
        }
        // 多线路聚合表：playbackLines/lines/
        // playLines 任一别名，第一份非空认；逐线
        // 校验 http(s)+本平台域（accountId 已归一，
        // 异平台线剔除防 cookie 串台），priority
        // 排序（无 priority 按表序），去重封顶 6
        let lineDomains: [String] = {
            switch ext.accountId {
            case "tencent": return ["qq.com"]
            case "iqiyi": return ["iqiyi.com", "qiyi.com"]
            case "youku": return ["youku.com"]
            default: return []
            }
        }()
        for source in dicts where ext.lines.isEmpty {
            for key in ["playbackLines", "lines",
                        "playLines"] {
                guard let rawLines = source[key]
                    as? [[String: Any]],
                    !rawLines.isEmpty else { continue }
                var parsed: [WebPlaybackLine] = []
                var seenLineURLs = Set<String>()
                for (index, raw) in rawLines
                    .prefix(12).enumerated() {
                    let text = JSON.nativeText(
                        raw["url"] ?? raw["pageUrl"]
                            ?? raw["webUrl"])
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                    guard let lineURL = URL(string: text),
                          ["http", "https"].contains(
                            lineURL.scheme?
                                .lowercased() ?? ""),
                          let host = lineURL.host?
                            .lowercased(),
                          lineDomains.isEmpty
                            || lineDomains.contains(
                                where: {
                                    host == $0
                                        || host.hasSuffix(
                                            "." + $0)
                                }),
                          seenLineURLs.insert(
                            lineURL.absoluteString)
                            .inserted
                    else { continue }
                    var line = WebPlaybackLine(url: lineURL)
                    line.id = JSON.nativeText(raw["id"])
                    line.name = JSON.nativeText(raw["name"])
                    let lineRoute = JSON.nativeText(
                        raw["route"]).lowercased()
                    line.route = ["embed", "lite", "page"]
                        .contains(lineRoute) ? lineRoute : ""
                    let priority = JSON.dictInt(
                        raw["priority"])
                    line.priority = priority > 0
                        ? priority : index + 1
                    // playable 显式 false/excluded 真
                    // 才排除，缺失按可播（旧源无字段）
                    line.playable =
                        (raw["playable"] as? Bool) != false
                        && JSON.nativeText(raw["playable"])
                            .lowercased() != "false"
                        && !JSON.dictBool(raw["excluded"])
                        && JSON.nativeText(raw["excluded"])
                            .lowercased() != "true"
                    line.fullSegmentExpected = JSON.dictBool(
                        raw["fullSegmentExpected"])
                    line.smallSegmentRisk = JSON.dictBool(
                        raw["smallSegmentRisk"])
                    line.onlyOnPrimaryFailure =
                        JSON.dictBool(
                            raw["onlyOnPrimaryFailure"])
                    line.userAgent = JSON.nativeText(
                        raw["userAgent"])
                    // 每线视口：viewportWidth 直给
                    // 优先，viewport{width} 补空；
                    // 钳 320–2560 同指纹口径，源没
                    // 给留 0，宿主不替源编宽度
                    var lineViewport = JSON.dictInt(
                        raw["viewportWidth"])
                    if lineViewport <= 0,
                       let viewport = raw["viewport"]
                           as? [String: Any] {
                        lineViewport = JSON.dictInt(
                            viewport["width"])
                    }
                    if lineViewport > 0 {
                        line.viewportWidth = min(
                            max(lineViewport, 320), 2560)
                    }
                    // 每线无画面超时（228）：只认
                    // noVideoTimeoutMs 本名，不拿
                    // noPictureTimeoutMs（8000，画
                    // 面质量口径）冒充；没给留 0
                    let lineTimeout = JSON.dictInt(
                        raw["noVideoTimeoutMs"])
                    if lineTimeout > 0 {
                        line.noVideoTimeoutMs = min(
                            max(lineTimeout, 3000), 30000)
                    }
                    line.expectedDuration = durationValue(
                        raw, expectedKeys)
                    let switchRaw = JSON.dictStringArray(
                        raw["switchOn"])
                    line.switchOn = (switchRaw.isEmpty
                        ? [JSON.nativeText(raw["switchOn"])]
                        : switchRaw)
                        .map {
                            $0.trimmingCharacters(
                                in: .whitespaces)
                                .lowercased()
                        }
                        .filter { !$0.isEmpty }
                    parsed.append(line)
                }
                if !parsed.isEmpty {
                    ext.lines = Array(parsed.sorted {
                        $0.priority < $1.priority
                    }.prefix(6))
                    break
                }
            }
        }
        if ext.expectedDuration == 0 {
            ext.expectedDuration = ext.lines
                .filter { $0.playable }
                .map(\.expectedDuration)
                .first { $0 > 0 } ?? 0
        }
        // localStream 契约（211）：各层字典合并
        // 认，pageUrl 占位换原页/主线真地址
        let originalPage = firstText(
            ["originalPageUrl", "fallbackUrl",
             "fallbackWebUrl"])
        ext.localStream = LocalStreamContract.parse(
            dicts: dicts, accountId: ext.accountId,
            expectedDuration: ext.expectedDuration,
            pageURL: originalPage.isEmpty
                ? (ext.fallbackURL ?? ext.webURL)?
                    .absoluteString ?? ""
                : originalPage)
        // 纯 localStream 形状（无网页地址）也放行：
        // 本地取流失败由调用方提示，不整包丢弃
        guard ext.appURL != nil || ext.webURL != nil
            || ext.localStream?.enabled == true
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
    /// 所选变体的线路名/id（build252）：组装播放
    /// 请求时透传为当前线路，工具栏当前档与恢复
    /// 链失败反馈都认它
    var lineName: String = ""
    var siteId: String = ""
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
        // 线路名/id（build252）：只认变体自身
        // lineName/label/name（name 仅 variants[]
        // 条目认——fallback 非空才算条目；外层计划
        // 本体的 name 多是剧名，不套线路），同址
        // 变体缺名才回落外层 lineName/label；
        // siteId 同口径（异址不套外层 id，免得
        // 失败反馈把账记到别的线路头上）
        func lineText(_ value: Any?, limit: Int) -> String {
            let text = JSON.dictString(value)
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= limit,
                  !text.contains("\n"),
                  !text.contains("<"), !text.contains(">")
            else { return "" }
            return text
        }
        let sameAsOuter = !variant.url.isEmpty
            && fallback != nil
            && variant.url
                == JSON.dictString(fallback?["url"])
        let ownNameKeys = fallback == nil
            ? ["lineName", "label"]
            : ["lineName", "label", "name"]
        for key in ownNameKeys {
            variant.lineName = lineText(dict[key], limit: 32)
            if !variant.lineName.isEmpty { break }
        }
        if variant.lineName.isEmpty, sameAsOuter {
            for key in ["lineName", "label"] {
                variant.lineName = lineText(
                    fallback?[key], limit: 32)
                if !variant.lineName.isEmpty { break }
            }
        }
        variant.siteId = lineText(dict["siteId"], limit: 64)
        if variant.siteId.contains(" ") {
            variant.siteId = ""
        }
        if variant.siteId.isEmpty, sameAsOuter {
            variant.siteId = lineText(
                fallback?["siteId"], limit: 64)
            if variant.siteId.contains(" ") {
                variant.siteId = ""
            }
        }
        // 备用线路：只认 http/https、去空去重、上限
        // 16 条（防模块塞超大数组；聚合源 11 条
        // 线路靠 backupUrls 展开显示，旧上限 8
        // 会把第 10/11 线截掉露不全）；与主地址
        // 相同的丢弃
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
            .prefix(16).map { $0 }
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
        // 线路编码源（build255 网飞猫）：variants
        // 带 siteId 时顺序即源的线路优先级
        // （静态 rank+健康降权，极速蓝光第一、
        // 坏线降权后以源返回顺序为准），quality
        // 只是 q-v 优先级编码。宿主不按画质重排
        // 把超清2 等后线顶到前面，默认选源序首条
        // 可播线；无 siteId 的普通源维持最高画质
        // 优先（红果等行为不变）
        let lineCoded = playable.contains {
            !$0.siteId.isEmpty
        }
        let chosen = lineCoded
            ? playable.first : best(playable)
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
        // （去重、封顶 16，与变体 backupUrls 同
        // 口径，聚合 11 线全显示不截断）：主线路
        // 失败切同档备用，
        // 不降画质也不必重新问模块取流
        var seenBackup = Set<String>()
        var backups: [String] = []
        // 线路编码源（网飞猫）：其余线路按源序
        // 全挂备用（源已挂 backupUrls 时去重后
        // 同序），卡顿切线严格按 variants 顺序；
        // 普通源只并同档备用（原口径）
        let sameQualityUrls = lineCoded
            ? playable.filter { $0.url != effective.url }
                .map(\.url)
            : playable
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
            if backups.count >= 16 { break }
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
        plan.lineName = effective.lineName
        plan.siteId = effective.siteId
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
