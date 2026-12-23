import Foundation

/// 模块账号资料（2.2.20）：accountEntry("status")
/// 的 data 里取回的展示用资料——已登录与否、账号
/// 名、头像地址。只进界面显示，不进日记、不落盘
struct ModuleAccountProfile {
    var loggedIn: Bool = false
    var name: String = ""
    var avatarURL: URL?
    /// 关注/粉丝数（我的页展示）：源 status 给了
    /// 才有值，hasFollowingCount/hasFollowerCount 区分「源没给」与
    /// 「给了 0」，没给不编造数字
    var followingCount: Int = 0
    var followerCount: Int = 0
    var hasFollowingCount: Bool = false
    var hasFollowerCount: Bool = false
    /// 多账号槽位状态（爱优腾）：status.accounts
    /// 与 manifest 声明合并后的结果
    var accounts: [ModuleAccountSlot] = []

    /// 顶部标题位用的名字：没给名字时回落通用标题
    var displayName: String { name.isEmpty ? "模块登录" : name }
}

/// 关注/粉丝列表游标（抖音 1.0.14 followingList/
/// followerList）：不是标量，源回 {offset, maxTime,
/// minTime} 对象，下一页原样交回；maxTime/minTime
/// 是毫秒时间戳（64 位 Int 装得下）
struct SocialListCursor: Equatable {
    var offset: Int = 0
    var maxTime: Int = 0
    var minTime: Int = 0

    static func parse(_ value: Any?) -> SocialListCursor {
        guard let dict = value as? [String: Any] else {
            return SocialListCursor()
        }
        return SocialListCursor(
            offset: JSON.dictInt(dict["offset"]),
            maxTime: JSON.dictInt(
                dict["maxTime"] ?? dict["max_time"]),
            minTime: JSON.dictInt(
                dict["minTime"] ?? dict["min_time"])
        )
    }

    var payload: [String: Any] {
        ["offset": offset, "maxTime": maxTime,
         "minTime": minTime]
    }
}

/// 关注/粉丝列表条目（源 relationUser）：头像/
/// 昵称/简介 + 作者标识（secUid/uid，点头像进
/// 作者页、取消关注都靠它）
struct SocialUserItem: Identifiable, Equatable {
    var id: String = ""
    var secUid: String = ""
    var uid: String = ""
    var nickname: String = ""
    var avatar: String = ""
    var bio: String = ""
    var douyinId: String = ""
    var following: Bool = false
    var followerCount: Int = 0

    static func parse(_ dict: [String: Any]) -> SocialUserItem? {
        var item = SocialUserItem()
        item.secUid = JSON.dictString(
            dict["authorSecUid"] ?? dict["secUid"]
                ?? dict["sec_uid"])
        item.uid = JSON.dictString(
            dict["authorUid"] ?? dict["uid"]
                ?? dict["userId"])
        item.id = JSON.dictString(dict["id"])
        if item.id.isEmpty { item.id = item.secUid }
        if item.id.isEmpty { item.id = item.uid }
        // 没标识的条目没法去重/进作者页/取消关注，
        // 直接丢，不摆点不动的行
        guard !item.id.isEmpty else { return nil }
        item.nickname = JSON.dictString(
            dict["nickname"] ?? dict["name"])
        item.avatar = JSON.nativeText(dict["avatar"])
        if item.avatar.isEmpty {
            item.avatar = JSON.nativeText(dict["avatarUrl"])
        }
        if item.avatar.isEmpty {
            item.avatar = JSON.nativeText(dict["authorAvatar"])
        }
        item.bio = JSON.dictString(
            dict["bio"] ?? dict["signature"])
        item.douyinId = JSON.dictString(dict["douyinId"])
        item.following = JSON.dictBool(dict["following"])
            || JSON.dictBool(dict["followingAuthor"])
            || JSON.dictBool(dict["isFollowingAuthor"])
        item.followerCount = JSON.dictInt(
            dict["followerCount"] ?? dict["follower_count"])
        return item
    }
}

/// 关注/粉丝一页（源 {ok, items, cursor, hasMore,
/// total}）：ok=false 时 message/needLogin 原样
/// 带回给界面呈现，宿主不合成文案
struct SocialListPage {
    var ok: Bool = false
    var needLogin: Bool = false
    var message: String = ""
    var items: [SocialUserItem] = []
    var cursor: SocialListCursor = SocialListCursor()
    var hasMore: Bool = false
    var total: Int = 0
}

/// 模块导出函数的类型化封装（对应 Go provider 的 App 侧入口）：
/// categories / catalogPage / search / detail / resolveMedia / account。
/// 每个方法都走运行时池的 call（JSON 约定），结果按 Go models 的宽容解析。
struct ModuleProvider {
    let pool: ModuleRuntimePool

    var manifest: ModuleManifest { pool.manifest }
    /// 214 refreshVip 同槽 5 秒去重时间表
    private static var lastRefreshVipAt:
        [String: Date] = [:]

    /// categories(force) → 分类数组或 {items, incomplete}（Go parseModuleCategories）
    /// timeout（修复轮 17）：首页冷启动路径传短超时，
    /// 其余调用方不传、走池的全局 60 秒守门
    func categories(
        force: Bool = false, timeout: TimeInterval? = nil
    ) async throws -> [CatalogCategory] {
        let result = try await pool.call(
            "categories", arguments: [force], timeout: timeout
        )
        return CatalogCategory.parseList(result)
            .filter { !$0.id.isEmpty }
            .map { category in
                CatalogCategory(
                    id: category.id,
                    name: category.name.isEmpty ? category.id : category.name
                )
            }
    }

    /// warmup() → 进首页后台预热（抖音 1.0.8：身份
    /// 注册 + 推荐首屏缓存刷新，首开 catalog 直接
    /// 命中）。只认声明：capabilities 含 warmup 才
    /// 调；抖音旧清单未声明但已导出函数，过渡期
    /// 对 douyin 保留一次尝试，失败由调用方按
    /// 模块+版本记账停试（ModuleStore），不再每
    /// 次进首页都打一个不存在的导出。返回是否成
    /// 功（未声明且非抖音返回 true=不适用，不记
    /// 失败账）；15 秒封顶，超时报废实例不拖首页
    @discardableResult
    func warmup() async -> Bool {
        guard manifest.capabilities.contains("warmup")
                || manifest.id == "douyin" else {
            return true
        }
        do {
            let raw = try await pool.call(
                "warmup", arguments: [], timeout: 15
            )
            if let dict = raw as? [String: Any],
               let ok = dict["ok"] as? Bool, !ok {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    /// seen 去空去重封顶（抖音 1.0.15 seen 上限同
    /// 口径 500）：刷新换批时把当前已见 id 交源去
    /// 重，封顶防池子深时参数无限膨胀
    private static func normalizedSeen(_ seen: [String]) -> [String] {
        var known = Set<String>()
        var result: [String] = []
        for id in seen where !id.isEmpty && known.insert(id).inserted {
            result.append(id)
            if result.count >= 500 { break }
        }
        return result
    }

    /// catalogPage(page, category[, options]) →
    /// {items, hasMore, warning}（Go moduleCatalogPage）
    /// timeout（修复轮 17）：同 categories，首页路径专用
    /// 刷新换批（抖音 1.0.15 契约）：仅用户手动刷新
    /// 首页首屏时调用方传 refresh=true + seen（当前
    /// 已见 id），源绕缓存换一批并按 seen 去重、保
    /// 官方顺序。首开/切分类/预拉/分页一律不传
    /// options（参数与旧版逐字一致）；refresh 误传到
    /// 分页（page>1）在此收口丢弃，分页不换批。不认
    /// options 的源多收一个实参，JS 忽略、无害
    func catalogPage(
        page: Int, category: String, refresh: Bool = false,
        seen: [String] = [], timeout: TimeInterval? = nil
    ) async throws -> DramaPage {
        var arguments: [Any] = [page, category]
        if refresh, page == 1 {
            arguments.append([
                "refresh": true,
                "seen": Self.normalizedSeen(seen),
            ] as [String: Any])
        }
        let result = try await pool.call(
            "catalogPage", arguments: arguments, timeout: timeout
        )
        return DramaPage.parse(result, fallbackSource: manifest.id)
    }

    /// search(page, query) → 同 catalogPage 的分页结构
    func search(
        page: Int, query: String, timeout: TimeInterval? = nil
    ) async throws -> DramaPage {
        let result = try await pool.call(
            "search", arguments: [page, query], timeout: timeout
        )
        return DramaPage.parse(result, fallbackSource: manifest.id)
    }

    /// 模块是否声明搜索联想能力（manifest capabilities
    /// 含 suggestions，与安卓 supportsSuggestions 同款）
    var supportsSuggestions: Bool {
        manifest.capabilities.contains("suggestions")
    }

    /// suggestions(query) → 建议词数组（对齐安卓/Go
    /// Suggester）：未声明能力或空查询返回空表不发请
    /// 求；声明了但没导出/调用失败抛错，调用方吞掉
    /// 按空表处理（联想失败不打扰输入）。返回认裸数
    /// 组与 {items:[...]} 两种形状，逐项转字符串、
    /// trim、去空去重、上限 32 条
    func suggestions(query: String) async throws -> [String] {
        let trimmed = query.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard supportsSuggestions, !trimmed.isEmpty else { return [] }
        let result = try await pool.call(
            "suggestions", arguments: [trimmed]
        )
        let array: [Any]
        if let list = result as? [Any] {
            array = list
        } else if let dict = result as? [String: Any],
                  let items = dict["items"] as? [Any] {
            array = items
        } else {
            return []
        }
        var seen = Set<String>()
        return array.prefix(128).compactMap { item in
            let text = JSON.dictString(item)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert(text).inserted
            else { return nil }
            return text
        }.prefix(32).map { $0 }
    }

    /// 模块是否声明榜单能力（manifest capabilities
    /// 含 rankings，与安卓 supportsRankings 同款）
    var supportsRankings: Bool {
        manifest.capabilities.contains("rankings")
    }

    /// 清单声明的榜单板：未声明 rankings 能力时为空
    /// （与安卓 rankingBoards 同口径，UI 据此不展示）
    var rankingBoards: [ModuleRanking] {
        supportsRankings ? manifest.rankings : []
    }

    /// rankingPage(boardId, page) → 榜单页（模块返回
    /// {items:[{rank, drama, metric}], page, hasMore,
    /// warning}，page 1 基；宿主归一成与 catalogPage
    /// 同形的 DramaPage，名次由条目顺序表达、metric
    /// 暂不展示）。未声明能力直接抛可展示错误（与
    /// suggestions 的静默空表不同，同安卓口径），调
    /// 用方先看 supportsRankings / rankingBoards
    func rankingPage(
        rankingId: String, page: Int
    ) async throws -> DramaPage {
        guard supportsRankings else {
            throw ModuleError.bridge("该模块未声明榜单能力")
        }
        let result = try await pool.call(
            "rankingPage", arguments: [rankingId, page]
        )
        guard let dict = result as? [String: Any] else {
            return DramaPage()
        }
        var dramaPage = DramaPage()
        // 单页上限与 DramaPage 同口径；无 drama 对象
        // 的行丢弃（安卓 RankingPage.parse 同款容错）
        dramaPage.items = (dict["items"] as? [Any] ?? [])
            .prefix(1000).compactMap { entry in
                guard let row = entry as? [String: Any],
                      let dramaDict = row["drama"] as? [String: Any]
                else { return nil }
                return DramaItem.parse(
                    dramaDict, fallbackSource: manifest.id
                )
            }
        dramaPage.hasMore = JSON.dictBool(dict["hasMore"])
        dramaPage.warning = JSON.dictString(dict["warning"])
        return dramaPage
    }

    /// 模块是否声明封面能力（manifest capabilities
    /// 含 cover，Go CoverResolver 门控）
    var supportsCover: Bool {
        manifest.capabilities.contains("cover")
    }

    /// coverAddress(drama, sourceId) → 封面地址字符串
    /// （Go CoverResolver 契约，安卓未实现）：未声明
    /// cover 能力返回 nil，调用方降级用条目内联封面
    /// 或 detail 的封面；声明了但没导出/调用失败抛
    /// 错。模块返回空串/非 http(s) 合法地址（垃圾
    /// 串、相对路径）同样按 nil 处理回退内联封面。
    /// drama 字典
    /// 字段对齐 Go LibraryDrama 的常用子集，模块按
    /// sourceId/cover/coverUrl 取用
    func coverAddress(drama: DramaItem) async throws -> String? {
        guard supportsCover else { return nil }
        let dramaDict: [String: Any] = [
            "id": drama.id,
            "source": drama.source,
            "sourceId": drama.sourceId,
            "title": drama.title,
            "description": drama.desc,
            "desc": drama.desc,
            "cover": drama.coverURL,
            "coverUrl": drama.coverURL,
            "episodes": drama.totalEpisodes,
            "totalEpisode": drama.totalEpisodes,
        ]
        let result = try await pool.call(
            "coverAddress", arguments: [dramaDict, drama.sourceId]
        )
        let address = JSON.nativeText(result)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return nil
        }
        return address
    }

    /// detail(sourceId) → {drama, chapters}（Go moduleDetail）
    func detail(sourceId: String) async throws -> (drama: DramaItem, chapters: [ChapterItem]) {
        let result = try await pool.call("detail", arguments: [sourceId])
        guard let object = result as? [String: Any] else {
            throw ModuleError.bridge("模块详情格式无效")
        }
        // detail 缺 drama 不合成空剧：报错呈现（内容归源）
        guard let dramaDict = object["drama"] as? [String: Any] else {
            throw ModuleError.bridge("模块详情缺少 drama")
        }
        let drama = DramaItem.parse(
            dramaDict,
            fallbackSource: manifest.id
        )
        // 章节条数上限（批次 D）：长剧集数远不及此，
        // 超限截断防详情页渲染与内存被超大数组拖垮
        let chapters = (object["chapters"] as? [Any] ?? [])
            .prefix(10000).enumerated().compactMap {
            index, raw -> ChapterItem? in
            guard let dict = raw as? [String: Any] else { return nil }
            return ChapterItem.parse(dict, index: index)
        }
        return (drama, chapters)
    }

    /// seasons(sourceId) → 季列表（选季约定，2.3.5）：
    /// 每项保留完整 drama 并补扁平字段 id/dramaId/
    /// sourceId/title/cover/remark/totalEpisode。返回
    /// nil = 模块未声明能力、调用失败或形状不对；
    /// 返回空数组 = 模块说无季（空数组本身不是错误，
    /// 调用方不显示选季行、不合成）。信封
    /// {ok,data}、data.items 或直接数组都认
    func fetchSeasons(sourceId: String) async -> [[String: Any]]? {
        guard manifest.capabilities.contains("seasons") else { return nil }
        let raw: Any?
        do {
            raw = try await pool.call("seasons", arguments: [sourceId])
        } catch {
            return nil
        }
        guard let raw else { return [] }
        var payload: Any = raw
        if let dict = raw as? [String: Any] {
            if let ok = dict["ok"] as? Bool, !ok { return nil }
            payload = dict["data"] ?? dict
        }
        if let dataDict = payload as? [String: Any],
           let items = dataDict["items"] as? [Any] {
            return items.prefix(256).compactMap { $0 as? [String: Any] }
        }
        if let list = payload as? [Any] {
            return list.prefix(256).compactMap { $0 as? [String: Any] }
        }
        return nil
    }

    /// 播放/弹幕共用的 task 结构（Go Task）：
    /// dramaId / dramaTitle / chapter / index / total
    static func mediaTask(
        drama: DramaItem, chapter: ChapterItem, index: Int, total: Int
    ) -> [String: Any] {
        [
            "dramaId": drama.id,
            "dramaTitle": drama.title,
            "chapter": chapter.raw,
            "index": index,
            "total": total,
            "outPath": "",
            "releaseStatus": ""
        ]
    }

    /// resolveMedia(task) → 播放计划（Go moduleResolveMedia + nativePlan）
    /// task 字段与 Go Task 一致：dramaId / dramaTitle / chapter / index / total。
    func resolveMedia(
        drama: DramaItem, chapter: ChapterItem, index: Int, total: Int
    ) async throws -> MediaPlan {
        let task = Self.mediaTask(
            drama: drama, chapter: chapter, index: index, total: total
        )
        let result = try await pool.call("resolveMedia", arguments: [task])
        guard let media = result as? [String: Any] else {
            throw ModuleError.bridge("模块播放结果格式无效")
        }
        return MediaPlan.parse(media)
    }

    /// account(command, payload) → 账号命令。timeout
    /// 给双通道的 account 通道短超时用（登录/取回
    /// 会话/权益刷新不许占满池 60 秒守门）；nil 走
    /// 池全局口径（历史同步等长命令不变）
    func account(
        command: String, payload: Any?,
        timeout: TimeInterval? = nil
    ) async throws -> Any? {
        try await pool.call(
            "account",
            arguments: [command, payload ?? NSNull()],
            timeout: timeout)
    }

    /// 明确的未导出错误判定（双通道降级门控）：
    /// invoker 对缺失导出抛固定文案，其余错误
    /// （超时/风控/模块内部失败）绝不降级第二通
    /// 道重打一遍——已登录不探活、失败不扇出
    static func isMissingExport(
        _ error: Error, function: String
    ) -> Bool {
        (error as? ModuleError)?.description
            == "模块未导出函数 \(function)"
    }

    /// 模块登录入口（修复轮 20 条目 8）：把清单 loginEntry
    /// 声明的命令经既有 account 通道交给模块自己的登录
    /// 流程，宿主只唤起、不参与。返回值由调用方按通用
    /// 约定解读：字典带 url → 模块自有登录页；带 message
    /// → 展示文案；其余 → 视为流程已唤起。宿主不提供凭
    /// 据输入、不收集不存储任何账号信息
    func login(
        accountId: String? = nil,
        importFirst: Bool = true
    ) async throws -> Any? {
        // 打开 loginPage 前先 import 采纳旧
        // deviceId（193 一端登录三端共用、每家
        // 一个设备位）：绝不先调源 loginPage
        // 生成新身份占位。服务端已有会话采纳
        // 成功即已登录，不再开登录页。内部取
        // cookie 域名声明的调用传 importFirst:
        // false 防与拉取互等
        if importFirst, manifest.hasSessionSync,
           await SessionSyncCoordinator.shared
               .importBeforeLogin(provider: self) {
            let slotId = accountId
                ?? manifest.singleAccountSlot?.id ?? ""
            if let profile = await accountProfile(
                force: false) {
                let loggedIn = slotId.isEmpty
                    ? profile.loggedIn
                    : profile.accounts.first {
                        $0.id == slotId
                    }?.loggedIn == true
                if loggedIn {
                    return ["alreadyLoggedIn": true,
                            "accountId": slotId,
                            "platform": slotId]
                }
            }
        }
        // 多账号：payload 带 accountId+platform 双键，
        // 源认哪个都行；单账号没传时补本家 id
        // （源契约可省略，带上与逐平台口径一致）
        let effectiveId = accountId
            ?? manifest.singleAccountSlot?.id
        let payload: [String: Any]? = effectiveId.map {
            ["accountId": $0, "platform": $0]
        }
        do {
            let raw = try await account(
                command: manifest.loginEntry, payload: payload,
                timeout: 20
            )
            return unwrapLoginResult(raw)
        } catch {
            // 只在明确未导出 account 时降级单入口
            // （修复轮 38）；超时/模块报错原样抛，
            // 不换通道把登录命令再打一遍
            guard Self.isMissingExport(
                error, function: "account"),
                  let raw = await accountEntry(
                    action: manifest.loginEntry,
                    payload: payload, timeout: 20)
            else { throw error }
            return unwrapLoginResult(raw)
        }
    }

    /// 解开模块账号通道的 {ok, data, error} 信封（修
    /// 复轮 39）：模块按它自己文档的约定返回信封，
    /// account 通道旧版没解这层，data 里的 url 到不
    /// 了结果处理、登录页弹不出来——两个通道统一在
    /// 这里解：ok=false → 错误文案当 message；其余
    /// → data 本体（无 data 键则原样）。不是信封的
    /// 返回原样通过。日记只记字段名与是否含 url，
    /// 不记任何值
    private func unwrapLoginResult(_ raw: Any?) -> Any? {
        var result = Self.unwrapAccountEnvelope(raw)
        // 登录 URL 验域名+只许 https（181）：
        // 旧版 http/任意域名照开，cookie 全量
        // 交回等于把会话交给任意站。manifest
        // hosts 非空时域名必须命中；cookieDomains
        // 同样过滤到声明域名内。两处调用方
        // （资源页/我的页）共用此门，不各写一份
        if var dict = result as? [String: Any],
           let urlText = dict["url"] as? String,
           !urlText.isEmpty {
            let url = URL(string: urlText)
            let host = url?.host?.lowercased() ?? ""
            let valid = url?.scheme?.lowercased()
                == "https" && !host.isEmpty
                && (manifest.hosts.isEmpty
                    || manifest.allowsHost(host))
            if valid {
                if let domains = dict["cookieDomains"]
                    as? [Any] {
                    dict["cookieDomains"] = domains
                        .compactMap { $0 as? String }
                        .filter {
                            let domain = $0.lowercased()
                                .trimmingCharacters(
                                    in: CharacterSet(
                                        charactersIn: "."))
                            return !domain.isEmpty
                                && (manifest.hosts.isEmpty
                                    || manifest.allowsHost(
                                        domain)
                                    || manifest.allowsHost(
                                        "x." + domain))
                        }
                }
                result = dict
            } else {
                DiaryStore.shared.add(
                    "模块登录页地址被拦：模块 \(manifest.id) 给的地址非 https 或域名不在清单声明内")
                result = ["message":
                    "模块给的登录页地址不安全（非 https 或域名未声明），已拦下，请更新该源后重试。"]
            }
        }
        if let dict = result as? [String: Any] {
            let keys = dict.keys.sorted().joined(separator: ", ")
            let hasURL = ((dict["url"] as? String) ?? "").isEmpty == false
            DiaryStore.shared.add(
                "模块登录返回：字段 [\(keys)]\(hasURL ? "，含登录页地址" : "")"
            )
        } else if result == nil {
            DiaryStore.shared.add("模块登录返回：空")
        } else {
            DiaryStore.shared.add("模块登录返回：非字典类型")
        }
        return result
    }

    /// {ok, data, error} 信封解包（模块文档约定的统
    /// 一返回形）：带 ok/data 键才按信封处理
    static func unwrapAccountEnvelope(_ raw: Any?) -> Any? {
        guard let dict = raw as? [String: Any] else { return raw }
        guard dict["ok"] != nil || dict["data"] != nil else { return raw }
        if let ok = dict["ok"] as? Bool, !ok {
            let message = (dict["reason"] as? String)
                ?? (dict["error"] as? String)
                ?? "模块账号入口返回失败"
            // 212：失败信封保留 reason/diag/
            // fallback，旧版只留 message 把源
            // 诊断分类全丢，日记只剩短码
            var failure: [String: Any] =
                ["message": message]
            for key in ["reason", "diag",
                        "fallback", "officialMsg"] {
                if let value = dict[key] {
                    failure[key] = value
                }
            }
            if let data = dict["data"]
                as? [String: Any] {
                for key in ["reason", "diag",
                            "fallback",
                            "officialMsg"]
                where failure[key] == nil {
                    if let value = data[key] {
                        failure[key] = value
                    }
                }
            }
            return failure
        }
        return dict["data"] ?? dict
    }

    /// refreshVip 结果一行日记（216）：旧版账号页
    /// 把返回值整段丢掉、点集前只记「已返回」，会
    /// 员查询到底是负缓存、官方拒了还是真查到，日
    /// 记里分不出来。腾讯 1.1.8 的 refreshVip 走
    /// vipStatusFor，顶层 vipQuery 带 attempted/
    /// result/cat/httpStatus，宿主这侧拿得到，不用
    /// 源再补回传。cat/result 只留短标识字符，源给
    /// 什么怪字符串也进不了日记正文
    static func vipQueryDiarySuffix(
        _ dict: [String: Any]?
    ) -> String {
        guard let dict else { return " 无返回" }
        guard let query = dict["vipQuery"]
            as? [String: Any] else {
            return " 已返回（源未带vipQuery）"
        }
        func slug(_ raw: Any?) -> String {
            let text = JSON.dictString(raw).filter {
                $0.isLetter || $0.isNumber
                    || "-_".contains($0)
            }
            return text.isEmpty
                ? "-" : String(text.prefix(48))
        }
        var line = " cat=" + slug(query["cat"])
        line += " result=" + slug(query["result"])
        line += " http=\(JSON.dictInt(query["httpStatus"]))"
        line += JSON.dictBool(query["attempted"])
            ? " 真发了查询" : " 未发查询"
        let retryMs = JSON.dictInt(query["retryAfterMs"])
        if retryMs > 0 {
            line += " 冷却还剩\(retryMs / 60000)分钟"
        }
        return line
    }

    /// 登录页关闭后取回会话（修复轮 39）：模块的会
    /// 话桥约定——登录页把会话存到模块自有后端，宿
    /// 主关页后调 pullSession，模块用自己的 deviceId
    /// 把会话换回本地。宿主不经手会话内容，只记结
    /// 果（登录与否、模块内历史条数）。模块没这条
    /// 命令时静默返回 nil
    /// payload 扩展（登录 cookie 全量导出轮）：宿主关
    /// 页时把登录 WebView 的全部 cookie 与对齐后的 UA
    /// 一并交给模块——cookies 为结构化数组（name/
    /// value/domain/path/secure/httpOnly/expiresMs），
    /// cookie 为与 importCookie 约定一致的
    /// "name=value; ..." 串，userAgent 为登录页实际
    /// 使用的 UA。旧模块忽略未知字段，行为不变；
    /// 日记只记条数，绝不记 cookie 值
    func pullSession(
        payload: [String: Any]? = nil
    ) async -> [String: Any]? {
        if let payload,
           let cookies = payload["cookies"] as? [[String: Any]] {
            DiaryStore.shared.add(
                "登录会话取回：向模块 \(manifest.id) 交付登录页 cookie \(cookies.count) 条"
            )
        }
        // 双通道只在明确未导出时降级：account 通道
        // 超时/报错说明命令已送达模块，再走
        // accountEntry 是把会话交付重打一遍
        var raw: Any?
        do {
            raw = try await account(
                command: "pullSession", payload: payload,
                timeout: 20
            )
        } catch {
            guard Self.isMissingExport(
                error, function: "account") else {
                DiaryStore.shared.add(
                    "登录会话取回失败：模块 \(manifest.id)（\(error)）")
                return nil
            }
            raw = await accountEntry(
                action: "pullSession", payload: payload,
                timeout: 20
            )
        }
        guard let unwrapped = Self.unwrapAccountEnvelope(raw),
              let dict = unwrapped as? [String: Any],
              dict["message"] == nil else { return nil }
        let loggedIn = (dict["loggedIn"] as? Bool) ?? false
        let count = (dict["historyCount"] as? Int) ?? 0
        // 爱优腾 1.0.7：交回 cookie 无整组证据
        // 时源回 pending=true、loggedIn 不置真，
        // 日记明说待证据，不冒充登录成功
        let pending = (dict["pending"] as? Bool) ?? false
        DiaryStore.shared.add(
            "登录会话取回：模块 \(manifest.id) \(loggedIn ? "已登录" : pending ? "待登录证据（cookie 未整组齐全）" : "未登录")（模块内历史 \(count) 条）"
        )
        // 会话刚变更：账号资料缓存失效，下次读
        // status 拿新登录态（调用方关页后 force）
        Self.invalidateAccountProfileCache(
            moduleId: manifest.id)
        // 会话同步（源契约）：pullSession 回
        // shouldExport 即导出加密推送，宿主不判断
        // 登录证据，源说推就推
        let syncHint = (dict["sessionSync"]
            as? [String: Any])
            ?? (dict["sessionSyncExport"]
                as? [String: Any])
        if JSON.dictBool(syncHint?["shouldExport"]) {
            SessionSyncCoordinator.shared
                .exportAndPush(provider: self)
        }
        return dict
    }

    /// 历史同步（修复轮 35）：把清单 historySyncEntry
    /// 声明的命令经 account 通道交给模块，模块按自己
    /// 的账号体系返回观看历史数组，宿主只合并、不解
    /// 读账号凭据。未声明命令时直接返回 nil
    func syncHistory(
        accountId: String = ""
    ) async throws -> Any? {
        guard manifest.hasHistorySyncEntry else { return nil }
        // 多账号源按平台同步：accountId/platform
        // 双写，源只回该平台历史
        let payload: [String: Any]? = accountId.isEmpty
            ? nil
            : ["accountId": accountId, "platform": accountId]
        return try await account(
            command: manifest.historySyncEntry, payload: payload)
    }

    /// 单入口账号通道（修复轮 37）：模块在其文档里定
    /// 的统一入口 accountEntry(action, payload)，返回
    /// {ok, data, error}。宿主只用它做两件不碰凭据的
    /// 事：查账号状态（status）、拉观看历史（history）。
    /// 登录本身（发码/验码）不在宿主侧发生。导出缺失
    /// 或调用失败一律返回 nil
    func accountEntry(
        action: String, payload: [String: Any]? = nil,
        timeout: TimeInterval? = nil
    ) async -> Any? {
        try? await accountEntryChecked(
            action: action, payload: payload,
            timeout: timeout)
    }

    /// accountEntry 抛错版：双通道降级要区分
    /// 「未导出」与「调用失败」，吞错版分不清
    func accountEntryChecked(
        action: String, payload: [String: Any]? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> Any? {
        try await pool.call(
            "accountEntry",
            arguments: [action, payload ?? [String: Any]()],
            timeout: timeout
        )
    }

    /// 历史同步（双通道版，修复轮 37）：优先清单声明
    /// 的 historySyncEntry 命令；没声明但能力含
    /// history 的，走单入口 accountEntry("history")，
    /// 解开 {ok, data:{items}}（或 data 直接是数组）
    /// 后把条目数组交给调用方走既有解析合并
    func syncHistoryFlexible(
        accountId: String = ""
    ) async throws -> Any? {
        let raw: Any?
        if manifest.hasHistorySyncEntry {
            raw = try await syncHistory(accountId: accountId)
        } else {
            // 门控与 HistorySyncRunner 同口径（181
            // 合并核验）：未声明 history 且 accountId
            // 不是声明槽位时不打 history 动作
            guard manifest.canSyncHistory(
                accountId: accountId) else {
                return nil
            }
            raw = try await accountEntryChecked(
                action: "history",
                payload: accountId.isEmpty
                    ? nil
                    : ["accountId": accountId,
                       "platform": accountId])
        }
        // 双通道统一解信封（日记 294 抖音口径）：抖音
        // 声明 historySyncEntry 走 account 通道，返回
        // {ok,data:{ok,items:[50]}}，旧版这条路不解
        // 信封，解析见不到 items 返回 0 条；红果裸数组
        // 原样通过。ok=false 是模块明确失败（未登录/
        // 未实现/404），把真实原因抛给调用方展示或
        // 回落本机，绝不吞成空数组冒充同步成功
        var node = raw
        for _ in 0..<3 {
            guard let dict = node as? [String: Any],
                  dict["ok"] != nil || dict["data"] != nil
            else { break }
            if let ok = dict["ok"] as? Bool, !ok {
                let message = JSON.dictString(dict["error"])
                throw ModuleValidationError(
                    message: message.isEmpty
                        ? "模块账号入口返回失败" : message
                )
            }
            guard let data = dict["data"] else { break }
            node = data
        }
        if let dict = node as? [String: Any] {
            if let items = dict["items"] { return items }
            if let items = dict["history"] { return items }
        }
        return node
    }

    /// 历史回推（2.2.22，双向同步的宿主侧）：把合并后
    /// 的本地全量经 accountEntry("pushHistory", {items})
    /// 推给模块；模块未实现/返回错误/未知能力时返回 nil，
    /// 不抛错。推送失败绝不能影响拉取结果（调用方只记
    /// 日记）。返回模块接受的条数（data.accepted），缺
    /// 该字段也按未实现处理。解包沿用 accountProfile
    /// 的方式（{ok,data} 信封或直接字典）
    /// 官方库源（193）：声明 librarySync 且无
    /// followSyncEntry 的源（三单源/triple）
    /// 账号动作是 history/favorites/follow
    /// 列表读 + setFavorite/setFollow/progress
    /// 单条写回，与抖音 followList 口径不同；
    /// 按能力判定不写死模块 id
    var usesOfficialLibrary: Bool {
        manifest.followSyncEntry.isEmpty
            && manifest.capabilities
                .contains("librarySync")
    }

    /// 官方库单条写回翻译（193）：源拒绝
    /// {items:[...]} 批量（只单个删/写），
    /// 宿主逐条发 progress（+收藏为真时
    /// setFavorite），源内防抖排队限速。
    /// progress payload 必须剥 favorite/follow
    /// 键——源以 favorite:false 判删除墓碑，
    /// 带上会把观看记录误墓碑。queued 也算
    /// 接受（源队列不丢）
    private func pushHistoryOfficialLibrary(
        items: [[String: Any]], accountId: String
    ) async -> Int? {
        var accepted = 0
        var anyAccepted = false
        for item in items {
            var payload = item
            payload.removeValue(forKey: "items")
            let favorite = JSON.dictBool(
                payload.removeValue(forKey: "favorite"))
            payload.removeValue(forKey: "follow")
            payload.removeValue(forKey: "followed")
            let slotId = accountId.isEmpty
                ? (manifest.singleAccountSlot?.id
                    ?? JSON.dictString(
                        payload["platform"]))
                : accountId
            if !slotId.isEmpty {
                payload["accountId"] = slotId
                payload["platform"] = slotId
            }
            // position 秒字段源认 position/
            // progressSec；episode 1 基照传
            if payload["progressSec"] == nil {
                payload["progressSec"] =
                    payload["positionSeconds"]
                    ?? payload["position"]
            }
            if payload["durationSec"] == nil {
                payload["durationSec"] =
                    payload["durationSeconds"]
                    ?? payload["duration"]
            }
            guard let raw = await accountEntry(
                action: "progress", payload: payload,
                timeout: 20),
                let data = Self.unwrapAccountEnvelope(raw)
                    as? [String: Any],
                data["message"] == nil else {
                continue
            }
            if JSON.dictBool(data["ok"])
                || JSON.dictBool(data["queued"]) {
                accepted += 1
                anyAccepted = true
            }
            if favorite {
                var favPayload = payload
                favPayload["favorite"] = true
                _ = await accountEntry(
                    action: "setFavorite",
                    payload: favPayload, timeout: 20)
            }
        }
        return anyAccepted ? accepted : nil
    }

    /// 官方收藏写回单条（取消收藏也走这里，
    /// 不混进 progress 误墓碑观看记录）
    func pushFavoriteOfficial(
        item: [String: Any], accountId: String = ""
    ) async {
        guard usesOfficialLibrary else { return }
        var payload = item
        payload.removeValue(forKey: "items")
        payload.removeValue(forKey: "follow")
        let slotId = accountId.isEmpty
            ? (manifest.singleAccountSlot?.id
                ?? JSON.dictString(payload["platform"]))
            : accountId
        if !slotId.isEmpty {
            payload["accountId"] = slotId
            payload["platform"] = slotId
        }
        _ = await accountEntry(
            action: "setFavorite", payload: payload,
            timeout: 20)
    }

    /// 官方历史单删（193）：本地删一条同步
    /// 删官方一条，绝不清空；非官方库源 no-op
    func deleteOfficialHistory(
        sourceId: String, accountId: String
    ) async {
        guard usesOfficialLibrary,
              !sourceId.isEmpty else { return }
        var payload: [String: Any] = [
            "sourceId": sourceId, "deleted": true]
        if !accountId.isEmpty {
            payload["accountId"] = accountId
            payload["platform"] = accountId
        }
        _ = await accountEntry(
            action: "deleteHistory", payload: payload,
            timeout: 20)
    }

    /// 官方收藏拉取（193）：声明 favorites
    /// 能力的源才调 accountEntry("favorites")，
    /// 不支持的源（腾讯/优酷）如实跳过不打
    func officialFavorites(
        accountId: String = ""
    ) async -> Any? {
        guard manifest.capabilities
            .contains("favorites") else { return nil }
        let slotId = accountId.isEmpty
            ? (manifest.singleAccountSlot?.id ?? "")
            : accountId
        let payload: [String: Any]? = slotId.isEmpty
            ? nil
            : ["accountId": slotId, "platform": slotId]
        guard let raw = await accountEntry(
            action: "favorites", payload: payload,
            timeout: 30),
            let data = Self.unwrapAccountEnvelope(raw)
                as? [String: Any],
            data["message"] == nil,
            JSON.dictBool(data["supported"]) else {
            return nil
        }
        return data
    }

    func pushHistory(items: [[String: Any]], accountId: String = "") async -> Int? {
        if usesOfficialLibrary {
            return await pushHistoryOfficialLibrary(
                items: items, accountId: accountId)
        }
        // 分批回推（日记 294/311：模块限速逐条写回，
        // 50 条一批仍超 45 秒守门、accountEntry 超时
        // 报废实例且整批进度全丢）：批大小降到 10
        // 起步并按实测耗时自适应——一批耗时超 20 秒
        // 下一批减半（下限 2），快于 5 秒回涨（上限
        // 10）；超时/抛错时把该批拆半重试而不是整
        // 段放弃，拆到 2 条仍失败才返回已接受数（全
        // 失败才 nil），调用方下次同步按增量重试
        var acceptedTotal = 0
        var anyAccepted = false
        var batchSize = 5
        var timeouts = 0
        // 总 deadline 55 秒：一轮回推不许无限续命
        // 占着 JS 池与账号通道，余下下次同步继续
        let pushDeadline = Date().addingTimeInterval(55)
        var queue: [[[String: Any]]] = []
        var index = 0
        while index < items.count {
            let batch = Array(
                items[index..<min(index + batchSize, items.count)])
            index += batch.count
            queue.append(batch)
        }
        while !queue.isEmpty {
            let remaining = pushDeadline.timeIntervalSinceNow
            if remaining < 2 {
                DiaryStore.shared.add(
                    "历史回推：本轮总时限到，停推（已接受 \(acceptedTotal) 条，余下下次同步继续）")
                return anyAccepted ? acceptedTotal : nil
            }
            var batch = queue.removeFirst()
            if batch.count > batchSize {
                // 自适应缩批后，排队中的大批先切下尾部
                // 重新排队，本批只推 batchSize 条
                let tail = Array(batch[batchSize...])
                batch = Array(batch[..<batchSize])
                queue.insert(tail, at: 0)
            }
            let raw: Any?
            let startedAt = Date()
            do {
                raw = try await pool.call(
                    "accountEntry",
                    arguments: ["pushHistory", {
                        var payload: [String: Any] = ["items": batch]
                        if !accountId.isEmpty {
                            payload["accountId"] = accountId
                            payload["platform"] = accountId
                        }
                        return payload
                    }()],
                    timeout: min(30, remaining)
                )
            } catch {
                if Task.isCancelled {
                    return anyAccepted ? acceptedTotal : nil
                }
                // 只有真超时才拆半：模块报错/未导出/
                // 风控拒绝拆半重打只会扇出，停推记
                // 日记，下次同步按增量重试
                let isTimeout = (error as? ModuleError)?
                    .description.contains("超时") == true
                guard isTimeout else {
                    DiaryStore.shared.add(
                        "历史回推失败停推：模块 \(manifest.id)（\(error)），已接受 \(acceptedTotal) 条")
                    return anyAccepted ? acceptedTotal : nil
                }
                timeouts += 1
                if timeouts >= 2 {
                    DiaryStore.shared.add(
                        "历史回推：连续超时止损，本次停推，下次同步继续")
                    return anyAccepted ? acceptedTotal : nil
                }
                if batch.count > 2 {
                    let half = batch.count / 2
                    DiaryStore.shared.add(
                        "历史回推：\(batch.count) 条一批超时，拆半重试")
                    batchSize = max(2, half)
                    queue.insert(Array(batch[half...]), at: 0)
                    queue.insert(Array(batch[..<half]), at: 0)
                    continue
                }
                return anyAccepted ? acceptedTotal : nil
            }
            let elapsed = Date().timeIntervalSince(startedAt)
            if elapsed > 20 {
                batchSize = max(2, batchSize / 2)
            } else if elapsed < 5, batchSize < 5 {
                batchSize = min(5, batchSize * 2)
            }
            guard let dict = raw as? [String: Any] else {
                DiaryStore.shared.add(
                    "历史回推停推：模块 \(manifest.id) 返回非字典，已接受 \(acceptedTotal) 条")
                return anyAccepted ? acceptedTotal : nil
            }
            if let ok = dict["ok"] as? Bool, !ok {
                DiaryStore.shared.add(
                    "历史回推停推：模块 \(manifest.id) 返回失败（\(JSON.dictString(dict["error"])))，已接受 \(acceptedTotal) 条")
                return anyAccepted ? acceptedTotal : nil
            }
            let data = (dict["data"] as? [String: Any]) ?? dict
            let acceptedRaw = data["accepted"] ?? data["pushed"]
                ?? data["acceptedCount"]
            guard acceptedRaw != nil, !(acceptedRaw is NSNull)
            else {
                DiaryStore.shared.add(
                    "历史回推停推：模块 \(manifest.id) 未回 accepted（未实现），已接受 \(acceptedTotal) 条")
                return anyAccepted ? acceptedTotal : nil
            }
            let accepted = JSON.dictInt(acceptedRaw)
            acceptedTotal += min(max(accepted, 0), batch.count)
            anyAccepted = true
            // accepted 小于批大小：源已在限速/部分
            // 拒绝，继续推只会把没接受的静默丢掉
            // 还报全推完——停推记日记，余下条目仍
            // 是本机更新态，下次同步增量自然重推
            if accepted < batch.count {
                let queued = queue.reduce(0) { $0 + $1.count }
                DiaryStore.shared.add(
                    "历史回推停推：本批 \(batch.count) 条只接受 \(accepted) 条，余下 \(batch.count - max(accepted, 0) + queued) 条下次同步继续")
                return acceptedTotal
            }
        }
        return anyAccepted ? acceptedTotal : nil
    }

    var supportsFollow: Bool { manifest.hasFollowCapability }

    /// 追剧列表（抖音 1.0.12）：accountEntry followList，
    /// force/manual 才拉云端，自动调用模块内节流。
    func followList(force: Bool, accountId: String = "") async
        -> (items: [FollowDramaItem], updateCount: Int)? {
        guard supportsFollow else { return nil }
        // 官方库源列表读动作是 "follow"（193）：
        // 宿主旧调 followList 源回未知动作，
        // 追剧恒空。抖音 followSyncEntry 不变
        let action = !manifest.followSyncEntry.isEmpty
            ? manifest.followSyncEntry
            : usesOfficialLibrary ? "follow" : "followList"
        let effectiveId = accountId.isEmpty
            ? (manifest.singleAccountSlot?.id ?? "")
            : accountId
        // 官方库追剧列表 60 秒缓存（防风控）：
        // 详情页 isFollowing 派生/角标/追剧页
        // 共用一轮，不连环打官方；force 绕过
        let cacheKey = manifest.id + "|" + effectiveId
        if usesOfficialLibrary, !force,
           let cached = Self.followListCache
               .get(cacheKey) {
            return cached
        }
        guard let raw = await accountEntry(
            action: action,
            payload: {
                var payload: [String: Any] = [
                    "limit": effectiveId.isEmpty ? 300 : 100,
                    "force": force, "manual": force]
                if !effectiveId.isEmpty {
                    payload["accountId"] = effectiveId
                    payload["platform"] = effectiveId
                }
                return payload
            }()
        ), let data = Self.unwrapAccountEnvelope(raw) as? [String: Any],
           data["message"] == nil else { return nil }
        // 官方库 supported:false（如实不支持）
        // 按失败回 nil，调用方保留旧列表/缓存
        if usesOfficialLibrary,
           data["supported"] != nil,
           !JSON.dictBool(data["supported"]) {
            return nil
        }
        let rows = (data["items"] as? [Any]) ?? (data["follows"] as? [Any]) ?? []
        let slotIds = manifest.accountSlots.map(\.id)
        let items = rows.prefix(200).compactMap {
            ($0 as? [String: Any]).flatMap(FollowDramaItem.parse)
        }.map { item in
            // 平台区分认 manifest 槽位声明（181），
            // 不靠宿主硬编码平台名前缀：sourceId
            // 带槽位前缀且条目没给 platform 时
            // 才派生；sourceId 前缀保留（详情/
            // 历史口径都是 platform:rawId）
            var item = item
            if item.platform.isEmpty {
                for slot in slotIds
                where item.sourceId.hasPrefix(slot + ":") {
                    item.platform = slot
                    break
                }
            }
            return item
        }
        let count = data["updateCount"] != nil
            ? JSON.dictInt(data["updateCount"])
            : items.filter(\.hasUpdate).count
        if usesOfficialLibrary {
            Self.followListCache.set(
                cacheKey, (items, count))
        }
        return (items, count)
    }

    /// 官方库追剧列表缓存（60 秒，见 followList）
    private final class FollowListCacheStore {
        static let shared = FollowListCacheStore()
        private let lock = NSLock()
        private var entries: [String: (
            at: Date,
            value: (items: [FollowDramaItem],
                    updateCount: Int)
        )] = [:]
        func get(
            _ key: String
        ) -> (items: [FollowDramaItem],
              updateCount: Int)? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[key],
                  Date().timeIntervalSince(entry.at)
                      < 60 else { return nil }
            return entry.value
        }
        func set(
            _ key: String,
            _ value: (items: [FollowDramaItem],
                      updateCount: Int)
        ) {
            lock.lock()
            defer { lock.unlock() }
            entries[key] = (Date(), value)
        }
        func invalidate(moduleId: String) {
            lock.lock()
            defer { lock.unlock() }
            entries = entries.filter {
                !$0.key.hasPrefix(moduleId + "|")
            }
        }
    }
    private static var followListCache:
        FollowListCacheStore { .shared }

    func isFollowing(sourceId: String, accountId: String = "") async -> FollowDramaItem?? {
        guard supportsFollow else { return nil }
        // 官方库源无 isFollowing 动作（193）：
        // 由追剧列表派生（60 秒缓存不连环打
        // 官方），列表拉不到回 nil 未知，
        // 不误报未追剧
        if usesOfficialLibrary {
            let slotId = accountId.isEmpty
                ? (manifest.singleAccountSlot?.id ?? "")
                : accountId
            guard let result = await followList(
                force: false, accountId: slotId)
            else { return nil }
            if let item = result.items.first(where: {
                $0.sourceId == sourceId
                    || $0.sourceId.hasSuffix(
                        ":" + sourceId)
                    || sourceId.hasSuffix(
                        ":" + $0.sourceId)
            }) {
                return .some(item)
            }
            return .some(nil)
        }
        guard let raw = await accountEntry(
            action: "isFollowing", payload: {
                var payload: [String: Any] = ["sourceId": sourceId]
                if !accountId.isEmpty {
                    payload["accountId"] = accountId
                    payload["platform"] = accountId
                }
                return payload
            }()
        ), let data = Self.unwrapAccountEnvelope(raw) as? [String: Any],
           data["message"] == nil else { return nil }
        guard JSON.dictBool(data["followed"]),
              let dict = data["item"] as? [String: Any] else {
            return .some(nil)
        }
        return .some(FollowDramaItem.parse(dict))
    }

    /// 追剧/取消：本机先落盘，云端失败 pending 不报错。
    @discardableResult
    func setFollow(
        drama: DramaItem, followed: Bool, episode: Int = 0
    ) async -> Bool? {
        guard supportsFollow else { return nil }
        var payload: [String: Any] = [
            "sourceId": drama.sourceId, "seriesId": drama.sourceId,
            "title": drama.title, "name": drama.title,
            "cover": drama.coverURL, "coverUrl": drama.coverURL,
            "totalEpisodes": drama.totalEpisodes,
            "latestEpisode": drama.totalEpisodes,
            "follow": followed, "followed": followed,
        ]
        if episode > 0 { payload["episode"] = episode }
        let slotId = !drama.platform.isEmpty
            ? drama.platform
            : (manifest.singleAccountSlot?.id ?? "")
        if !slotId.isEmpty {
            payload["accountId"] = slotId
            payload["platform"] = slotId
        }
        // 官方库源（193）：写回动作 setFollow，
        // 绝不调 "follow"——那是列表读，宿主读
        // followed=false 会误入取消发墓碑，
        // 点追剧反取消。取消带 follow:false
        // 单条墓碑。回包 queued/ok 认成功，
        // supported:false 认失败不假报
        if usesOfficialLibrary {
            let rawId = drama.sourceId.hasPrefix(
                slotId + ":")
                ? String(drama.sourceId.dropFirst(
                    slotId.count + 1))
                : drama.sourceId
            if !rawId.isEmpty { payload["rawId"] = rawId }
            guard let raw = await accountEntry(
                action: "setFollow", payload: payload,
                timeout: 20),
                let data = Self.unwrapAccountEnvelope(raw)
                    as? [String: Any],
                data["message"] == nil else {
                return nil
            }
            if data["supported"] != nil,
               !JSON.dictBool(data["supported"]),
               !JSON.dictBool(data["queued"]) {
                return nil
            }
            Self.followListCache.invalidate(
                moduleId: manifest.id)
            if let followedValue = data["followed"]
                as? Bool {
                return followedValue
            }
            if let followValue = data["follow"]
                as? Bool {
                return followValue
            }
            return JSON.dictBool(data["ok"])
                || JSON.dictBool(data["queued"])
                ? followed : nil
        }
        guard let raw = await accountEntry(
            action: followed ? "follow" : "unfollow", payload: payload
        ), let data = Self.unwrapAccountEnvelope(raw) as? [String: Any],
           data["message"] == nil else { return nil }
        return JSON.dictBool(data["followed"])
    }

    func followSeen(sourceId: String, accountId: String = "") async {
        guard supportsFollow else { return }
        // 官方库源无 followSeen 动作（193）：
        // 本地角标清零即可，不打未知动作
        if usesOfficialLibrary { return }
        _ = await accountEntry(
            action: "followSeen", payload: {
                var payload: [String: Any] = ["sourceId": sourceId]
                if !accountId.isEmpty {
                    payload["accountId"] = accountId
                    payload["platform"] = accountId
                }
                return payload
            }()
        )
    }

    // MARK: - 短视频模式（抖音 1.0.13）

    var supportsShortVideo: Bool { manifest.hasShortVideoMode }

    /// 短视频动作统一通道：accountEntry 解信封后回
    /// data 字典（含 ok/needLogin/message 等模块
    /// 自述字段，宿主只呈现不合成）；未声明/失败回 nil
    func shortAction(
        _ action: String, payload: [String: Any]
    ) async -> [String: Any]? {
        guard supportsShortVideo,
              manifest.shortVideoActions.isEmpty
                || manifest.shortVideoActions.contains(action),
              let raw = await accountEntry(
                action: action, payload: payload
              ),
              let data = Self.unwrapAccountEnvelope(raw)
                as? [String: Any] else { return nil }
        return data
    }

    /// 评论一页（抖音 1.0.15 shortComments /
    /// prefetchShortComments 回包）：ok/needVerify/
    /// needLogin/cached/retryAfterMs 全透传模块自述，
    /// 宿主据此呈现，不合成、不自动重试
    struct ShortCommentPage {
        var items: [ShortCommentItem] = []
        var cursor: Int = 0
        var hasMore: Bool = false
        var total: Int = 0
        var message: String = ""
        var ok: Bool = true
        var needVerify: Bool = false
        var needLogin: Bool = false
        var cached: Bool = false
        var retryAfterMs: Int = 0
    }

    /// 发表评论结果（1.0.15 shortCommentPost）：
    /// 成功回正式评论 item 直接上屏，不再整表重拉；
    /// needVerify/needLogin 只提示，绝不自动重发
    /// （防重复发表）；throttled 是源 3 秒同文案
    /// 去重回的上次结果，上屏但不重复计数
    struct ShortCommentPostResult {
        var ok: Bool = false
        var item: ShortCommentItem?
        var needVerify: Bool = false
        var needLogin: Bool = false
        var throttled: Bool = false
        var message: String = ""
        var retryAfterMs: Int = 0
    }

    /// 评论预取宿主缓存：当前条稳定后后台预取首屏
    /// 入这里，打开评论零等待命中（源内另有 60 秒
    /// 缓存，宿主新鲜窗取 50 秒不越源新鲜期）。
    /// 全局单飞 + 同条去重 + 失败 30 秒退避 +
    /// verify 冷却期内零预取，绝不与播放/取流抢
    /// JS 池、绝不扇出打官方。进程内静态，锁保护
    private final class ShortCommentPrefetchStore {
        static let shared = ShortCommentPrefetchStore()
        private let lock = NSLock()
        private var pages: [String: (page: ShortCommentPage,
                                     at: Date)] = [:]
        private var inFlight: Set<String> = []
        private var lastAttempt: [String: Date] = [:]
        private var verifyUntil: Date?

        enum Begin {
            case hit(ShortCommentPage)
            case wait
            case skip
            case go
        }

        func begin(_ key: String) -> Begin {
            lock.lock()
            defer { lock.unlock() }
            let now = Date()
            if let entry = pages[key],
               now.timeIntervalSince(entry.at) < 50 {
                return .hit(entry.page)
            }
            if let verifyUntil, verifyUntil > now {
                return .skip
            }
            if !inFlight.isEmpty {
                // 已有预取在飞（同条去重/异条单飞）：
                // 调用方短等后重判，不并发第二请求
                return .wait
            }
            if let last = lastAttempt[key],
               now.timeIntervalSince(last) < 30 {
                return .skip
            }
            inFlight.insert(key)
            lastAttempt[key] = now
            return .go
        }

        func finish(_ key: String, page: ShortCommentPage?) {
            lock.lock()
            defer { lock.unlock() }
            inFlight.remove(key)
            if let page {
                if page.needVerify {
                    noteVerifyLocked(page.retryAfterMs)
                } else if page.ok {
                    storeLocked(key, page)
                }
            }
        }

        func peek(_ key: String, maxAge: TimeInterval)
            -> ShortCommentPage? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = pages[key],
                  Date().timeIntervalSince(entry.at) < maxAge
            else { return nil }
            var page = entry.page
            page.cached = true
            return page
        }

        func isInFlight(_ key: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return inFlight.contains(key)
        }

        func store(_ key: String, _ page: ShortCommentPage) {
            lock.lock()
            defer { lock.unlock() }
            storeLocked(key, page)
        }

        func noteVerify(_ retryAfterMs: Int) {
            lock.lock()
            defer { lock.unlock() }
            noteVerifyLocked(retryAfterMs)
        }

        func invalidate(_ key: String) {
            lock.lock()
            defer { lock.unlock() }
            pages[key] = nil
            lastAttempt[key] = nil
        }

        /// verify 冷却剩余秒（>0 即冷却中）：直拉
        /// 入口据此回 stale/提示，绝不打官方
        func verifyRemaining() -> TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            guard let verifyUntil else { return 0 }
            return max(0, verifyUntil.timeIntervalSinceNow)
        }

        // 直拉单飞：同 key+cursor+replyId 并发只
        // 发一请求，后到者等同一结果
        private var directTasks:
            [String: Task<ShortCommentPage?, Never>] = [:]

        func directTask(
            _ key: String
        ) -> Task<ShortCommentPage?, Never>? {
            lock.lock()
            defer { lock.unlock() }
            return directTasks[key]
        }

        func registerDirect(
            _ key: String,
            _ task: Task<ShortCommentPage?, Never>
        ) {
            lock.lock()
            defer { lock.unlock() }
            directTasks[key] = task
        }

        func finishDirect(_ key: String) {
            lock.lock()
            defer { lock.unlock() }
            directTasks[key] = nil
        }

        // 发表在途守卫：同条同文案连点只发一次
        private var postInFlight: Set<String> = []

        func beginPost(_ key: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return postInFlight.insert(key).inserted
        }

        func endPost(_ key: String) {
            lock.lock()
            defer { lock.unlock() }
            postInFlight.remove(key)
        }

        /// 源更新/卸载失效：按模块前缀清预取缓存
        /// 与直拉单飞（取消在途），不留旧源评论
        func invalidateModule(_ moduleId: String) {
            lock.lock()
            defer { lock.unlock() }
            let prefix = moduleId + "|"
            pages = pages.filter {
                !$0.key.hasPrefix(prefix)
            }
            lastAttempt = lastAttempt.filter {
                !$0.key.hasPrefix(prefix)
            }
            inFlight = inFlight.filter {
                !$0.hasPrefix(prefix)
            }
            for (key, task) in directTasks
            where key.hasPrefix(prefix) {
                task.cancel()
                directTasks[key] = nil
            }
            postInFlight = postInFlight.filter {
                !$0.hasPrefix(prefix)
            }
        }

        /// 发表成功后把正式 item 并入缓存首屏：重开
        /// 评论零等待仍看得到新评论；回复只涨总数
        func notePosted(
            _ key: String, item: ShortCommentItem,
            isReply: Bool, countDelta: Bool
        ) {
            lock.lock()
            defer { lock.unlock() }
            guard var entry = pages[key] else { return }
            if !isReply,
               !entry.page.items.contains(
                where: { $0.id == item.id }) {
                entry.page.items.insert(item, at: 0)
            }
            if countDelta, entry.page.total > 0 {
                entry.page.total += 1
            }
            entry.at = Date()
            pages[key] = entry
        }

        private func storeLocked(
            _ key: String, _ page: ShortCommentPage
        ) {
            pages[key] = (page, Date())
            if pages.count > 24,
               let oldest = pages.min(
                by: { $0.value.at < $1.value.at })?.key {
                pages[oldest] = nil
            }
        }

        private func noteVerifyLocked(_ retryAfterMs: Int) {
            // 源冷却 5 分钟；retryAfterMs 缺失/异常
            // 时按源口径封顶兜底，不无限期停预取
            let seconds = retryAfterMs > 0
                ? min(Double(retryAfterMs) / 1000, 300) : 300
            let until = Date().addingTimeInterval(seconds)
            if verifyUntil == nil || until > verifyUntil! {
                verifyUntil = until
            }
        }
    }

    private func shortCommentCacheKey(
        _ item: DramaItem
    ) -> String {
        let id = item.awemeId.isEmpty
            ? item.sourceId : item.awemeId
        return manifest.id + "|" + id
    }

    private static func parseShortCommentPage(
        _ data: [String: Any]
    ) -> ShortCommentPage {
        let rows = (data["items"] as? [Any])
            ?? (data["comments"] as? [Any]) ?? []
        var page = ShortCommentPage()
        page.items = rows.prefix(100).compactMap {
            ($0 as? [String: Any]).flatMap(ShortCommentItem.parse)
        }
        page.cursor = JSON.dictInt(data["cursor"])
        page.hasMore = JSON.dictBool(data["hasMore"])
        page.total = JSON.dictInt(data["total"])
        page.message = JSON.dictString(data["message"])
        // ok 缺失按成功（旧模块只回 items 的兼容）
        page.ok = data["ok"] == nil
            || JSON.dictBool(data["ok"])
        page.needVerify = JSON.dictBool(data["needVerify"])
        page.needLogin = JSON.dictBool(data["needLogin"])
        page.cached = JSON.dictBool(data["cached"])
        page.retryAfterMs = JSON.dictInt(data["retryAfterMs"])
        return page
    }

    /// 后台预取首屏评论（1.0.15 prefetchShortComments
    /// {awemeId,count}）：只由当前条稳定后调用；
    /// 节流去重在 store 里，旧模块未声明该动作时
    /// shortAction 门控直接回 nil 静默跳过。回评论
    /// 总数供右侧栏回填，拿不到回 nil
    @discardableResult
    func prefetchShortComments(item: DramaItem) async -> Int? {
        guard supportsShortVideo,
              !item.awemeId.isEmpty || !item.sourceId.isEmpty
        else { return nil }
        let store = ShortCommentPrefetchStore.shared
        let key = shortCommentCacheKey(item)
        // 单飞等待封顶 3 秒：上一条预取未完时等它
        // 落地再判，滑走取消即收手，不排队打官方
        let deadline = Date().addingTimeInterval(3)
        while true {
            switch store.begin(key) {
            case .hit(let page):
                return page.total
            case .skip:
                return nil
            case .wait:
                if Task.isCancelled || Date() >= deadline {
                    return nil
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { return nil }
            case .go:
                let data = await shortAction(
                    "prefetchShortComments", payload: [
                        "awemeId": item.awemeId,
                        "sourceId": item.sourceId, "count": 20,
                    ])
                guard let data else {
                    store.finish(key, page: nil)
                    return nil
                }
                let page = Self.parseShortCommentPage(data)
                store.finish(key, page: page)
                return page.ok ? page.total : nil
            }
        }
    }

    /// 打开评论零等待命中：预取首屏新鲜期内直接
    /// 上屏，不发请求、不转圈
    func prefetchedShortComments(item: DramaItem)
        -> ShortCommentPage? {
        ShortCommentPrefetchStore.shared.peek(
            shortCommentCacheKey(item), maxAge: 50)
    }

    /// 预取在飞时打开评论：短等它落地后命中缓存，
    /// 不与预取并发打第二请求；封顶 2 秒后照常直拉
    func waitForShortCommentPrefetch(item: DramaItem) async {
        let store = ShortCommentPrefetchStore.shared
        let key = shortCommentCacheKey(item)
        let deadline = Date().addingTimeInterval(2)
        while store.isInFlight(key), Date() < deadline {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
        }
    }

    func followAuthor(
        secUid: String, uid: String, follow: Bool
    ) async -> [String: Any]? {
        await shortAction("followAuthor", payload: [
            "authorSecUid": secUid, "authorUid": uid,
            "follow": follow,
        ])
    }

    /// 评论分页：replyId 非空拉楼中楼。needVerify
    /// 时记冷却（停后台预取）、有宿主 stale 首屏
    /// 先上 stale 并带模块文案，不扇出不自动重试；
    /// 首屏成功顺手入宿主缓存，重开零等待
    /// 源更新/卸载时清该模块评论预取缓存
    /// （ModuleStore 调用）
    static func invalidateShortCommentCache(
        moduleId: String
    ) {
        ShortCommentPrefetchStore.shared
            .invalidateModule(moduleId)
    }

    func shortComments(
        item: DramaItem, cursor: Int, replyId: String = ""
    ) async -> ShortCommentPage? {
        let store = ShortCommentPrefetchStore.shared
        // verify 冷却内直拉也拦：回 stale 首屏或
        // 提示页，不打官方、不扇出（预取早已拦，
        // 直拉旧版绕过冷却照打）
        let cooling = store.verifyRemaining()
        if cooling > 0 {
            let retryMs = Int(cooling * 1000)
            if replyId.isEmpty, cursor == 0,
               var stale = store.peek(
                shortCommentCacheKey(item), maxAge: 600) {
                stale.needVerify = true
                stale.ok = false
                stale.hasMore = false
                stale.message =
                    "抖音要求验证，评论暂停加载，请稍后再试"
                stale.retryAfterMs = retryMs
                return stale
            }
            var page = ShortCommentPage()
            page.ok = false
            page.needVerify = true
            page.hasMore = false
            page.message =
                "抖音要求验证，评论暂停加载，请稍后再试"
            page.retryAfterMs = retryMs
            return page
        }
        // 同 key+cursor+replyId 单飞
        let directKey = shortCommentCacheKey(item)
            + "|\(cursor)|" + replyId
        if let task = store.directTask(directKey) {
            return await task.value
        }
        let provider = self
        let task = Task<ShortCommentPage?, Never> {
            await provider.fetchShortComments(
                item: item, cursor: cursor,
                replyId: replyId)
        }
        store.registerDirect(directKey, task)
        let page = await task.value
        store.finishDirect(directKey)
        return page
    }

    private func fetchShortComments(
        item: DramaItem, cursor: Int, replyId: String
    ) async -> ShortCommentPage? {
        var payload: [String: Any] = [
            "awemeId": item.awemeId, "sourceId": item.sourceId,
            "cursor": cursor, "count": 20,
        ]
        if !replyId.isEmpty { payload["replyId"] = replyId }
        guard let data = await shortAction(
            "shortComments", payload: payload
        ) else { return nil }
        let page = Self.parseShortCommentPage(data)
        let store = ShortCommentPrefetchStore.shared
        let key = shortCommentCacheKey(item)
        if page.needVerify {
            store.noteVerify(page.retryAfterMs)
            if replyId.isEmpty, cursor == 0, page.items.isEmpty,
               var stale = store.peek(key, maxAge: 600) {
                stale.needVerify = true
                stale.ok = false
                stale.hasMore = false
                stale.message = page.message.isEmpty
                    ? "抖音要求验证，评论暂停加载，请稍后再试"
                    : page.message
                stale.retryAfterMs = page.retryAfterMs
                return stale
            }
            return page
        }
        if page.ok, replyId.isEmpty, cursor == 0 {
            store.store(key, page)
        }
        return page
    }

    /// 发表/回复评论：短视频流按契约带
    /// enterFrom=recommend；成功回正式 item 上屏，
    /// needVerify 只回标记给界面提示，绝不自动重发
    func shortCommentPost(
        item: DramaItem, text: String, replyId: String = "",
        replyToId: String = ""
    ) async -> ShortCommentPostResult? {
        // 在途守卫防连点重复发表：同条同文案在途
        // 时直接回 throttled 提示，不发第二请求
        let postStore = ShortCommentPrefetchStore.shared
        let postKey = shortCommentCacheKey(item)
            + "|" + replyId + "|" + text
        guard postStore.beginPost(postKey) else {
            var busy = ShortCommentPostResult()
            busy.throttled = true
            busy.message = "评论正在发表，请稍候"
            return busy
        }
        defer { postStore.endPost(postKey) }
        var payload: [String: Any] = [
            "awemeId": item.awemeId, "sourceId": item.sourceId,
            "text": text, "enterFrom": "recommend",
        ]
        if !replyId.isEmpty { payload["replyId"] = replyId }
        if !replyToId.isEmpty {
            payload["replyToId"] = replyToId
        }
        guard let data = await shortAction(
            "shortCommentPost", payload: payload
        ) else { return nil }
        var result = ShortCommentPostResult()
        result.ok = JSON.dictBool(data["ok"])
        result.needVerify = JSON.dictBool(data["needVerify"])
        result.needLogin = JSON.dictBool(data["needLogin"])
        result.throttled = JSON.dictBool(data["throttled"])
        result.message = JSON.dictString(data["message"])
        result.retryAfterMs = JSON.dictInt(data["retryAfterMs"])
        if let dict = (data["item"] as? [String: Any])
            ?? (data["comment"] as? [String: Any]) {
            result.item = ShortCommentItem.parse(dict)
        }
        let store = ShortCommentPrefetchStore.shared
        let key = shortCommentCacheKey(item)
        if result.needVerify {
            store.noteVerify(result.retryAfterMs)
        } else if result.ok {
            if let posted = result.item {
                store.notePosted(
                    key, item: posted,
                    isReply: !replyId.isEmpty,
                    countDelta: !result.throttled)
            } else {
                // 成功但源没回 item：源已清其缓存，
                // 宿主缓存一并失效，界面回落重拉首屏
                store.invalidate(key)
            }
        }
        return result
    }

    /// 作者个人页：cursor 非 "0" 翻作品页
    func authorProfile(
        secUid: String, uid: String = "",
        cursor: String = "0"
    ) async -> AuthorProfileData? {
        guard let data = await shortAction(
            "authorProfile", payload: [
                "authorSecUid": secUid, "authorUid": uid,
                "authorId": secUid,
                "cursor": Int(cursor) ?? 0, "count": 18,
            ]
        ) else { return nil }
        return AuthorProfileData.parse(
            data, fallbackSource: manifest.id)
    }

    // MARK: - 我的页关注/粉丝列表（抖音 1.0.14）

    /// 关注列表一页：followingList({cursor, count})
    func followingList(
        cursor: SocialListCursor, count: Int = 20
    ) async -> SocialListPage? {
        await relationList(
            action: "followingList", cursor: cursor, count: count)
    }

    /// 粉丝列表一页：followerList({cursor, count})
    func followerList(
        cursor: SocialListCursor, count: Int = 20
    ) async -> SocialListPage? {
        await relationList(
            action: "followerList", cursor: cursor, count: count)
    }

    /// 关系列表共用通道：不走 shortAction 的
    /// shortVideoActions 名单门控——旧版模块清单
    /// actions 里没 followingList/followerList/
    /// unfollowAuthor 时会被宿主误拦、根本调不到
    /// 源（myProfile 同坑先例）；直调 accountEntry，
    /// 未知动作源回 ok=false/message 无害。仍守
    /// supportsShortVideo：没短视频账号体系的源
    /// 不发这类请求
    private func relationList(
        action: String, cursor: SocialListCursor, count: Int
    ) async -> SocialListPage? {
        guard supportsShortVideo,
              let raw = await accountEntry(
                action: action,
                payload: ["cursor": cursor.payload,
                          "count": count]
              ),
              let data = Self.unwrapAccountEnvelope(raw)
                as? [String: Any] else { return nil }
        var page = SocialListPage()
        // 信封层 ok=false 时 unwrap 只剩 {message}，
        // 内层 ok 缺失按失败处理、文案照呈现
        page.ok = data["ok"] != nil
            && JSON.dictBool(data["ok"])
        page.needLogin = JSON.dictBool(data["needLogin"])
        page.message = JSON.dictString(data["message"])
        let rows = (data["items"] as? [Any])
            ?? (data["users"] as? [Any]) ?? []
        page.items = rows.prefix(100).compactMap {
            ($0 as? [String: Any]).flatMap(SocialUserItem.parse)
        }
        page.cursor = SocialListCursor.parse(
            data["cursor"] ?? data["nextCursor"])
        page.hasMore = JSON.dictBool(data["hasMore"])
        page.total = JSON.dictInt(data["total"])
        return page
    }

    /// 取消关注作者：unfollowAuthor({authorSecUid,
    /// authorUid})，回 {ok, followingAuthor}；通道
    /// 口径同 relationList（绕名单门控）
    func unfollowAuthor(
        secUid: String, uid: String
    ) async -> [String: Any]? {
        guard supportsShortVideo,
              let raw = await accountEntry(
                action: "unfollowAuthor",
                payload: ["authorSecUid": secUid,
                          "authorUid": uid]
              ),
              let data = Self.unwrapAccountEnvelope(raw)
                as? [String: Any] else { return nil }
        return data
    }

    /// 账号状态摘要（修复轮 37）：经单入口查 status，
    /// 只回「已登录（账号名）/ 未登录」一句给界面展示；
    /// 查不到返回 nil。账号名只进界面提示，不进日记
    func accountStatusSummary() async -> String? {
        // 不 force 探活（181 防封）：走缓存+单飞，
        // 已登录 6 小时内不重打 status；登录/
        // 退出/pullSession 已显式失效缓存，
        // 状态变化后这里自然拿到新值
        guard let profile = await accountProfile(force: false)
        else { return nil }
        guard profile.loggedIn else { return "未登录" }
        return profile.name.isEmpty
            ? "已登录" : "已登录（\(profile.name)）"
    }

    /// 模块账号资料（2.2.20）：经单入口查 status，
    /// 取回（已登录、账号名、头像地址）给「我的」页
    /// 顶部展示；沿用 accountStatusSummary 的解包方
    /// 式（{ok,data} 信封或直接字典），只认 `avatar`
    /// 字段。名字和头像地址绝不进日记，只记已登录与
    /// 否与有无头像两个布尔；查不到返回 nil
    /// accountProfile 缓存+单飞（provider 层）：
    /// TTL 5 分钟内非 force 调用直接回缓存，不
    /// 反复打 status（已登录不探活）；并发调用
    /// 合并成一轮。force 绕过缓存（登录关页/
    /// 退出/手动刷新传），且不加入 force 请求
    /// 之前就已在途的旧轮次——那轮可能还是登
    /// 录前状态。键带模块版本，源更新自然失效；
    /// 安装/卸载/停用/退出/pullSession 另行显式
    /// 失效（invalidateAccountProfileCache）
    private final class AccountProfileCacheStore {
        static let shared = AccountProfileCacheStore()
        private let lock = NSLock()
        private var entries:
            [String: (profile: ModuleAccountProfile,
                      at: Date)] = [:]
        private var inFlight: [String: (
            id: UUID, startedAt: Date,
            task: Task<ModuleAccountProfile?, Never>?
        )] = [:]
        private var generations: [String: Int] = [:]

        enum Claim {
            case hit(ModuleAccountProfile)
            case join(
                Task<ModuleAccountProfile?, Never>, Date)
            case owner(UUID, Int)
            case wait
        }

        func claim(
            _ key: String, force: Bool, bypassHit: Bool
        ) -> Claim {
            lock.lock()
            defer { lock.unlock() }
            if !force, !bypassHit,
               let entry = entries[key] {
                // 已登录不探活（171 长久登录）：已
                // 登录资料缓存 6 小时，不反复打源
                // status（源 status 可能向平台探活，
                // 探多了触发风控/挤掉登录）；未登录
                // 仍 5 分钟，登录后尽快刷出。登录/
                // 退出/pullSession 显式失效不受影响
                // 分平台 TTL（180）：任一槽未确认/
                // 未登录/失效，整份只缓存 5 分钟，
                // 不被已登录平台锁 6 小时
                let allSlotsFresh = entry.profile.accounts
                    .allSatisfy { $0.known && $0.loggedIn }
                let ttl: TimeInterval =
                    entry.profile.loggedIn
                    && (entry.profile.accounts.isEmpty
                        || allSlotsFresh) ? 21_600 : 300
                if Date().timeIntervalSince(entry.at) < ttl {
                    return .hit(entry.profile)
                }
            }
            if let flight = inFlight[key] {
                if let task = flight.task {
                    return .join(task, flight.startedAt)
                }
                return .wait
            }
            let id = UUID()
            inFlight[key] = (id, Date(), nil)
            return .owner(id, generations[key] ?? 0)
        }

        func register(
            _ key: String, _ id: UUID,
            _ task: Task<ModuleAccountProfile?, Never>
        ) {
            lock.lock()
            defer { lock.unlock() }
            if inFlight[key]?.id == id {
                inFlight[key]?.task = task
            }
        }

        func finish(
            _ key: String, _ id: UUID, generation: Int,
            profile: ModuleAccountProfile?
        ) {
            lock.lock()
            defer { lock.unlock() }
            if inFlight[key]?.id == id {
                inFlight[key] = nil
            }
            // 失效发生在途期间：旧结果不回填缓存
            if let profile,
               (generations[key] ?? 0) == generation {
                entries[key] = (profile, Date())
            }
        }

        func invalidate(moduleId: String) {
            lock.lock()
            defer { lock.unlock() }
            let prefix = moduleId + "|"
            entries = entries.filter {
                !$0.key.hasPrefix(prefix)
            }
            for key in inFlight.keys
            where key.hasPrefix(prefix) {
                generations[key] =
                    (generations[key] ?? 0) + 1
            }
        }
    }

    static func invalidateAccountProfileCache(
        moduleId: String
    ) {
        AccountProfileCacheStore.shared.invalidate(
            moduleId: moduleId)
    }

    /// 槽位快照持久化（180 头像昵称落盘）：
    /// 只存展示字段，不存 cookie/sessionHint；
    /// 确认未登录/失效即清，冷启动先回填
    static func slotSnapshot(
        moduleId: String, slotId: String
    ) -> ModuleAccountSlot? {
        let key = "accountSlots." + moduleId + "." + slotId
        guard let dict = UserDefaults.standard
            .dictionary(forKey: key) else { return nil }
        // TTL（181 合并核验）：快照只作冷启动展示
        // 回填，超过 14 天不再冒充已登录展示，
        // 清掉等 status 实查；无时间戳的旧快照
        // 同样过期处理
        let updatedAt = (dict["updatedAt"] as? NSNumber)?
            .doubleValue ?? 0
        guard updatedAt > 0,
              Date().timeIntervalSince1970 - updatedAt
                  < 14 * 86400 else {
            UserDefaults.standard.removeObject(forKey: key)
            return nil
        }
        var slot = ModuleAccountSlot()
        slot.id = slotId
        slot.name = JSON.dictString(dict["name"])
        slot.accountName = JSON.dictString(dict["accountName"])
        slot.loggedIn = JSON.dictBool(dict["loggedIn"])
        slot.vip = slot.loggedIn
            && JSON.dictBool(dict["vip"])
        slot.vipLabel = slot.vip
            ? JSON.dictString(dict["vipLabel"]) : ""
        // 档位三字段随快照存（旧快照无此三键：
        // vip=true 推导 known/vip，其余 unknown，
        // 不把旧快照的非会员误报成已知非会员）
        let tier = JSON.dictString(dict["vipTier"])
        slot.vipTier = ["svip", "gold", "vip", "none"]
            .contains(tier) ? tier
            : slot.vip ? "vip" : "unknown"
        slot.vipKnown = slot.loggedIn
            && (JSON.dictBool(dict["vipKnown"])
                || slot.vip)
        if !slot.vipKnown {
            slot.vipTier = "unknown"
        }
        slot.vipExpiresAt = slot.vipKnown
            ? JSON.dictInt64(dict["vipExpiresAt"]) : 0
        let avatar = JSON.dictString(dict["avatar"])
        if let url = URL(string: avatar),
           url.scheme == "https" || url.scheme == "http" {
            slot.avatarURL = url
        }
        return slot
    }

    static func saveSlotSnapshot(
        moduleId: String, slot: ModuleAccountSlot
    ) {
        let key = "accountSlots." + moduleId + "." + slot.id
        guard slot.known, slot.loggedIn else {
            if slot.known {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return
        }
        UserDefaults.standard.set([
            "name": slot.name,
            "accountName": slot.accountName,
            "avatar": slot.avatarURL?.absoluteString ?? "",
            "loggedIn": true,
            "vip": slot.vip,
            "vipLabel": slot.vip ? slot.vipLabel : "",
            "vipTier": slot.vipKnown
                ? slot.vipTier : "unknown",
            "vipKnown": slot.vipKnown,
            "vipExpiresAt": slot.vipKnown
                ? slot.vipExpiresAt : Int64(0),
            "updatedAt": Date().timeIntervalSince1970,
        ], forKey: key)
    }

    static func clearSlotSnapshot(
        moduleId: String, slotId: String
    ) {
        UserDefaults.standard.removeObject(
            forKey: "accountSlots." + moduleId + "." + slotId)
    }

    /// VIP/会员信号解析（triple 1.1.6 契约）：
    /// 走 MemberVipInfo 统一口径（vip/member
    /// 对象优先、平铺别名补空，unknown/非会员/
    /// 过期绝不误判 VIP）。known=false 即
    /// unknown，调用方据此不覆盖已知 VIP/快照；
    /// tier=none/过期是已知非会员，调用方据此
    /// 清旧 VIP。无会员字段回 nil 同样不覆盖。
    /// 宿主不猜档位、不探活，只搬运源真信号；
    /// SessionSync 记录快照共用同一入口
    static func vipSignal(
        from dict: [String: Any]
    ) -> MemberVipInfo? {
        MemberVipInfo.parse(container: dict)
    }

    func accountProfile(
        force: Bool = false,
        accountPageIntent: Bool = false
    ) async -> ModuleAccountProfile? {
        let store = AccountProfileCacheStore.shared
        let key = manifest.id + "|" + manifest.version
        let requestedAt = Date()
        var bypassHit = false
        while true {
            switch store.claim(
                key, force: force, bypassHit: bypassHit) {
            case .hit(let profile):
                return profile
            case .wait:
                try? await Task.sleep(
                    nanoseconds: 50_000_000)
                if Task.isCancelled { return nil }
            case .join(let task, let startedAt):
                let result = await task.value
                if !force || startedAt >= requestedAt {
                    return result
                }
                // 加入的是 force 前的旧轮次：绕过它
                // 刚回填的缓存再真刷一轮
                bypassHit = true
            case .owner(let id, let generation):
                let provider = self
                let task = Task<
                    ModuleAccountProfile?, Never> {
                    await provider.accountProfileUncached(
                        accountPageIntent: accountPageIntent)
                }
                store.register(key, id, task)
                let result = await task.value
                store.finish(
                    key, id, generation: generation,
                    profile: result)
                return result
            }
        }
    }

    private func accountProfileUncached(
        accountPageIntent: Bool = false
    ) async -> ModuleAccountProfile? {
        // 213 腾讯1.1.6：进账号页带intent，源才串行自愈查VIP；无intent零请求
        let statusPayload: [String: Any]? =
            accountPageIntent && manifest.hasVipSelfHealQuery
            ? ["intent": "accountPage"] : nil
        guard let raw = await accountEntry(
            action: "status", payload: statusPayload,
            timeout: 10) else {
            return nil
        }
        guard let dict = raw as? [String: Any] else { return nil }
        if let ok = dict["ok"] as? Bool, !ok { return nil }
        let data = (dict["data"] as? [String: Any]) ?? dict
        var profile = ModuleAccountProfile()
        profile.loggedIn = (data["loggedIn"] as? Bool) ?? false
        profile.name = JSON.dictString(data["name"])
        if profile.name.isEmpty {
            profile.name = JSON.dictString(data["nickname"])
        }
        if profile.name.isEmpty {
            profile.name = JSON.dictString(
                data["displayName"])
        }
        // 多账号合并：status.accounts 给登录态，
        // manifest 槽位补齐未登录的平台行；任一
        // 账号已登录即整体已登录（顶部卡不误报）
        let statusSlots = ModuleAccountSlot.parseList(
            data["accounts"] ?? data["platforms"])
        if !statusSlots.isEmpty || !manifest.accountSlots.isEmpty {
            // status 原始槽位字典（VIP 对象纠正用）：
            // parseList 只认布尔 vip+非空 vipLabel，
            // triple 的 vip/member 对象与「未知/非
            // 会员」标签会被误判，这里按契约重判
            var statusRawById: [String: [String: Any]] = [:]
            for entry in (data["accounts"]
                ?? data["platforms"]) as? [Any] ?? [] {
                guard let rawSlot = entry
                    as? [String: Any] else { continue }
                for key in ["accountId", "platform",
                            "id", "key"] {
                    let slotId = JSON.dictString(rawSlot[key])
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                    if !slotId.isEmpty {
                        statusRawById[slotId] = rawSlot
                        break
                    }
                }
            }
            // manifest 顺序输出（180）：行序稳定；
            // status 缺槽=未确认，保留持久化快照
            // 的已登录/头像/昵称但 known=false，
            // 不误显未登录+登录按钮；status 给了
            // 槽但头像昵称空，保留快照旧值
            func completed(
                _ input: ModuleAccountSlot,
                base: ModuleAccountSlot?
            ) -> ModuleAccountSlot {
                var slot = input
                let snap = Self.slotSnapshot(
                    moduleId: manifest.id, slotId: slot.id)
                if slot.cookieDomains.isEmpty {
                    slot.cookieDomains =
                        base?.cookieDomains ?? []
                }
                guard slot.known else {
                    if let snap {
                        slot.loggedIn = snap.loggedIn
                        if slot.name.isEmpty {
                            slot.name = snap.name
                        }
                        if slot.accountName.isEmpty {
                            slot.accountName =
                                snap.accountName
                        }
                        if slot.avatarURL == nil {
                            slot.avatarURL = snap.avatarURL
                        }
                        slot.vip = snap.vip
                        slot.vipLabel = snap.vipLabel
                        slot.vipTier = snap.vipTier
                        slot.vipKnown = snap.vipKnown
                        slot.vipExpiresAt =
                            snap.vipExpiresAt
                    }
                    return slot
                }
                if slot.accountName.isEmpty {
                    slot.accountName =
                        snap?.accountName ?? ""
                }
                if slot.avatarURL == nil {
                    slot.avatarURL = snap?.avatarURL
                }
                // VIP 纠正：known 信号（会员/非会员/
                // 过期）为准；unknown/无字段不覆盖
                // 快照已知 VIP，也绝不把「未知/非会
                // 员」标签当 VIP 显示
                let signal = statusRawById[slot.id]
                    .flatMap { Self.vipSignal(from: $0) }
                if let signal, signal.known {
                    slot.vip = slot.loggedIn
                        && signal.isVip
                    slot.vipLabel = slot.vip
                        ? signal.label : ""
                    slot.vipKnown = slot.loggedIn
                    slot.vipTier = slot.vipKnown
                        ? signal.tier : "unknown"
                    slot.vipExpiresAt = slot.vipKnown
                        ? signal.expiresAt : 0
                } else if slot.loggedIn, let snap,
                          snap.vipKnown {
                    // unknown 不覆盖已知（含已知非
                    // 会员）：档位整组保留快照
                    slot.vip = snap.vip
                    slot.vipLabel = snap.vipLabel
                    slot.vipTier = snap.vipTier
                    slot.vipKnown = true
                    slot.vipExpiresAt = snap.vipExpiresAt
                } else if signal != nil
                    || slot.vipLabel.contains("未知")
                    || slot.vipLabel.contains("非会员")
                    || slot.vipLabel.contains("已过期")
                    || !slot.loggedIn {
                    slot.vip = false
                    slot.vipLabel = ""
                    slot.vipTier = "unknown"
                    slot.vipKnown = false
                    slot.vipExpiresAt = 0
                }
                return slot
            }
            var merged: [ModuleAccountSlot] = []
            let order = manifest.accountSlots.isEmpty
                ? statusSlots : manifest.accountSlots
            for base in order {
                let slot = statusSlots.first {
                    $0.id == base.id
                } ?? base
                merged.append(completed(slot, base: base))
            }
            for slot in statusSlots
            where !merged.contains(where: { $0.id == slot.id }) {
                merged.append(completed(slot, base: nil))
            }
            // 单账号顶层合并（193）：status 顶层
            // loggedIn/nickname/avatar/VIP 与
            // accounts[1] 合并进单槽——accounts
            // 缺失时顶层即槽位实回（known 置真），
            // accounts 在时顶层只补空不覆盖；
            // VIP 顶层 vip/member/vipStatus 认档，
            // accountId 对不上本家不认，unknown
            // 不猜不覆盖快照已知档
            if manifest.hasSingleAccount,
               merged.count == 1 {
                var slot = merged[0]
                if !slot.known,
                   let topLoggedIn = data["loggedIn"]
                       as? Bool {
                    slot.known = true
                    slot.loggedIn = topLoggedIn
                        && !slot.sessionExpired
                        && !slot.sessionStale
                    slot.needsRelogin = slot.needsRelogin
                        || JSON.dictBool(
                            data["needsRelogin"])
                        || JSON.dictBool(
                            data["sessionExpired"])
                    slot.sessionExpired = slot
                        .sessionExpired
                        || JSON.dictBool(
                            data["sessionExpired"])
                    if slot.sessionExpired {
                        slot.loggedIn = false
                    }
                }
                if slot.accountName.isEmpty {
                    for key in ["nickname", "name",
                                "displayName",
                                "accountName"] {
                        let text = JSON.dictString(
                            data[key]).trimmingCharacters(
                                in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            slot.accountName = text
                            break
                        }
                    }
                }
                if slot.avatarURL == nil {
                    for key in ["avatar", "avatarUrl",
                                "avatar_url", "headImg",
                                "headimgurl", "headUrl"] {
                        let text = JSON.dictString(
                            data[key])
                        if let url = URL(string: text),
                           url.scheme == "https"
                            || url.scheme == "http" {
                            slot.avatarURL = url
                            break
                        }
                    }
                }
                let topAccountId = [
                    JSON.dictString(data["accountId"]),
                    JSON.dictString(data["platform"]),
                ].first { !$0.isEmpty } ?? ""
                if slot.loggedIn, !slot.vipKnown,
                   topAccountId.isEmpty
                    || topAccountId == slot.id,
                   let signal = Self.vipSignal(
                       from: data), signal.known {
                    slot.vip = signal.isVip
                    slot.vipLabel = signal.isVip
                        ? signal.label : ""
                    slot.vipTier = signal.tier
                    slot.vipKnown = true
                    slot.vipExpiresAt = signal.expiresAt
                }
                if !slot.loggedIn {
                    slot.vip = false
                    slot.vipLabel = ""
                    slot.vipTier = "unknown"
                    slot.vipKnown = false
                    slot.vipExpiresAt = 0
                }
                merged[0] = slot
            }
            // 先认 VIP（triple 1.1.6）：status 刷新
            // 后对已登录槽位串行调 vipStatus，只读
            // 源本地缓存、不探活、不扇出；known 才
            // 合并进槽位（随后落快照），unknown/
            // 失败静默保留 status/快照已知值。未
            // 声明 vipStatus 能力的源不乱调
            if manifest.hasVipStatus {
                for index in merged.indices
                where merged[index].known
                    && merged[index].loggedIn {
                    let slotId = merged[index].id
                    if accountPageIntent,
                       manifest.hasVipSelfHealQuery,
                       !merged[index].vipKnown {
                        // 214 日记先记触发再调用（旧版
                        // 调用后才记，顺序误读）；5 秒
                        // 内同槽重复触发只跑一次，防
                        // 进页双刷新同秒打两次（535）
                        let refreshKey = manifest.id
                            + "|" + slotId
                        let now = Date()
                        let last = Self
                            .lastRefreshVipAt[refreshKey]
                        if last == nil
                            || now.timeIntervalSince(
                                last!) >= 5 {
                            Self.lastRefreshVipAt[
                                refreshKey] = now
                            DiaryStore.shared.add(
                                "账号页refreshVip：模块 \(manifest.id) 槽位 \(slotId)（源串行自愈查VIP，先于vipStatus）")
                            let refreshRaw = await accountEntry(
                                action: "refreshVip",
                                payload: [
                                    "accountId": slotId,
                                    "platform": slotId,
                                    "intent":
                                        "accountPage"],
                                timeout: 15)
                            DiaryStore.shared.add(
                                "账号页refreshVip结果：模块 "
                                    + manifest.id
                                    + " 槽位 " + slotId
                                    + Self.vipQueryDiarySuffix(
                                        Self.unwrapAccountEnvelope(
                                            refreshRaw)
                                            as? [String: Any]))
                        }
                    }
                    var vipPayload: [String: Any] = [
                        "accountId": slotId,
                        "platform": slotId]
                    if accountPageIntent {
                        vipPayload["intent"] = "accountPage"
                    }
                    guard let rawVip = await accountEntry(
                        action: "vipStatus",
                        payload: vipPayload,
                        timeout: 5),
                        let vipDict = Self
                            .unwrapAccountEnvelope(rawVip)
                            as? [String: Any],
                        vipDict["message"] == nil
                    else { continue }
                    func matches(
                        _ entry: [String: Any]
                    ) -> Bool {
                        for key in ["accountId",
                                    "platform", "id"] {
                            let value = JSON.dictString(
                                entry[key])
                            if !value.isEmpty {
                                return value == slotId
                            }
                        }
                        return false
                    }
                    var candidate: [String: Any]?
                    if let results = vipDict["results"]
                        as? [[String: Any]],
                       let match = results.first(
                           where: matches) {
                        candidate = match
                    } else if matches(vipDict)
                        || (JSON.dictString(
                                vipDict["accountId"])
                                .isEmpty
                            && JSON.dictString(
                                vipDict["platform"])
                                .isEmpty) {
                        candidate = vipDict
                    }
                    var applied = false
                    // vipStatus 顶层 tier/label 映射到
                    // 平铺别名再解析，黄金/SVIP 档位
                    // 不被 isVip 布尔降成普通 VIP；
                    // known=false 是显式 unknown 不合并
                    var candidateSignal: MemberVipInfo?
                    if var candidate,
                       (candidate["known"] as? Bool)
                           != false {
                        if candidate["vipTier"] == nil,
                           candidate["tier"] != nil {
                            candidate["vipTier"] =
                                candidate["tier"]
                        }
                        if candidate["vipLabel"] == nil,
                           candidate["label"] != nil {
                            candidate["vipLabel"] =
                                candidate["label"]
                        }
                        candidateSignal = Self.vipSignal(
                            from: candidate)
                    }
                    if let signal = candidateSignal,
                       signal.known {
                        merged[index].vip = signal.isVip
                        merged[index].vipLabel =
                            signal.isVip ? signal.label : ""
                        merged[index].vipTier = signal.tier
                        merged[index].vipKnown = true
                        merged[index].vipExpiresAt =
                            signal.expiresAt
                        applied = true
                    }
                    // vipStatus 附带 accounts：头像/
                    // 昵称缺失时补齐，VIP 信号同口径
                    // 兜底（candidate unknown 时）
                    if let accounts = vipDict["accounts"]
                        as? [[String: Any]],
                       let match = accounts.first(
                           where: matches) {
                        if merged[index].accountName
                            .isEmpty {
                            for key in ["accountName",
                                        "nickname",
                                        "nickName",
                                        "userName"] {
                                let name = JSON.dictString(
                                    match[key])
                                    .trimmingCharacters(
                                        in:
                                        .whitespacesAndNewlines)
                                if !name.isEmpty {
                                    merged[index]
                                        .accountName = name
                                    break
                                }
                            }
                        }
                        if merged[index].avatarURL == nil {
                            for key in ["avatar",
                                        "avatarUrl",
                                        "avatar_url",
                                        "headImg",
                                        "headUrl"] {
                                let text = JSON.dictString(
                                    match[key])
                                if let url = URL(
                                    string: text),
                                   url.scheme == "https"
                                    || url.scheme
                                        == "http" {
                                    merged[index]
                                        .avatarURL = url
                                    break
                                }
                            }
                        }
                        if !applied,
                           let signal = Self.vipSignal(
                               from: match),
                           signal.known {
                            merged[index].vip =
                                signal.isVip
                            merged[index].vipLabel =
                                signal.isVip
                                ? signal.label : ""
                            merged[index].vipTier =
                                signal.tier
                            merged[index].vipKnown = true
                            merged[index].vipExpiresAt =
                                signal.expiresAt
                        }
                    }
                }
            }
            // 快照在 VIP 合并后统一落盘：known 非
            // 会员清旧 VIP、unknown 保留的已知 VIP
            // 与头像昵称一起存，不被中间态覆盖
            for slot in merged where slot.known {
                Self.saveSlotSnapshot(
                    moduleId: manifest.id, slot: slot)
            }
            profile.accounts = merged
            if merged.contains(where: \.loggedIn) {
                profile.loggedIn = true
            }
            if profile.name.isEmpty {
                profile.name = merged.first(
                    where: { $0.loggedIn
                        && !$0.accountName.isEmpty })?
                    .accountName ?? ""
            }
        }
        // 头像字段别名兜底（2.2.22）：标准字段是 avatar；
        // 模块没给 avatar 时按顺序另认 avatarUrl、
        // avatar_url、headImg、headimgurl，取第一个非
        // 空字符串。加载逻辑不变（仍是 AsyncImage 直拉，
        // 仍要求 http/https 直链）。日记只记用了哪个
        // 字段名，不记头像地址（名字和头像地址绝不进
        // 日记的规矩不变）
        let avatarFields = [
            "avatar", "avatarUrl", "avatar_url", "headImg", "headimgurl",
        ]
        var avatarField = ""
        var avatarText = ""
        for field in avatarFields {
            let text = JSON.dictString(data[field])
            if !text.isEmpty {
                avatarField = field
                avatarText = text
                break
            }
        }
        if let url = URL(string: avatarText),
           let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            profile.avatarURL = url
        }
        // 多账号顶层头像缺失（爱优腾 status 顶层
        // avatar 恒空、头像在槽位）：用首个已登录
        // 槽位头像补顶部卡，不编造
        if profile.avatarURL == nil,
           let slotAvatar = profile.accounts.first(
               where: { $0.loggedIn
                   && $0.avatarURL != nil })?.avatarURL {
            profile.avatarURL = slotAvatar
            avatarField = "accounts.avatar"
        }
        // 关注/粉丝数：status 顶层或嵌套
        // profile/raw/user 里多别名兜底（抖音源
        // profileOf 的 raw 带 following_count /
        // follower_count）；followCount 是追剧数
        // 不是关注人数，绝不认
        let socialDicts: [[String: Any]] = [
            data,
            (data["profile"] as? [String: Any]) ?? [:],
            (data["raw"] as? [String: Any]) ?? [:],
            (data["user"] as? [String: Any]) ?? [:],
        ]
        func socialCount(_ keys: [String]) -> Int? {
            // 见真值（>0）即回；null/0 占位不遮蔽
            // 嵌套里的真值，全是 0 才回 0
            var sawZero = false
            for dict in socialDicts {
                for key in keys {
                    guard let raw = dict[key],
                          !(raw is NSNull) else { continue }
                    let value = JSON.dictInt(raw)
                    if value > 0 { return value }
                    sawZero = true
                }
            }
            return sawZero ? 0 : nil
        }
        if let following = socialCount(
            ["followingCount", "following_count"]) {
            profile.followingCount = following
            profile.hasFollowingCount = true
        }
        if let follower = socialCount(
            ["followerCount", "follower_count",
             "fansCount", "fans_count"]) {
            profile.followerCount = follower
            profile.hasFollowerCount = true
        }
        // status 的关注/粉丝是旧资料快照：资料没刷
        // 过时源回 0 占位，宿主照显就是假 0（真机
        // 截图），上一版改成拿不到就藏，用户反馈数
        // 字还是不显示。根因三处：① myProfile 传空
        // payload，源 accountProfile 见旧资料直接回
        // 快照不刷新，拿回的还是 0；② 走 shortAction
        // 被 manifest.shortVideoActions 名单门控，装
        // 的是旧版模块（名单没 myProfile）时直接被
        // 宿主拦下、根本没调到源；③ 两数皆 0 才补
        // 拉，一边真值一边 0 占位时永远不补。现改：
        // 任一数缺失/为 0 就直调 accountEntry
        // myProfile（绕名单门控，未知动作源回 ok=
        // false 无害），payload 带 force 让源刷新过
        // 期资料（源内 6 小时新鲜缓存仍生效，不频
        // 繁打 profile/self 防互踢）；force 后仍双 0
        // 再带 manual 真刷新一次，宿主侧 10 分钟节
        // 流。myProfile ok 才认数（含真 0），拿不到
        // 才撤下展示，不摆假 0
        var socialNote = ""
        if profile.loggedIn, supportsShortVideo,
           !profile.hasFollowingCount
            || !profile.hasFollowerCount
            || profile.followingCount == 0
            || profile.followerCount == 0 {
            func fetchMine(
                _ payload: [String: Any]
            ) async -> [String: Any]? {
                guard let raw = await accountEntry(
                    action: "myProfile", payload: payload,
                    timeout: 20
                ), let mine = Self.unwrapAccountEnvelope(raw)
                    as? [String: Any],
                   JSON.dictBool(mine["ok"]) else {
                    return nil
                }
                return mine
            }
            func mineCounts(
                _ mine: [String: Any]
            ) -> (following: Int, follower: Int) {
                let dicts: [[String: Any]] = [
                    mine,
                    (mine["profile"] as? [String: Any]) ?? [:],
                    (mine["raw"] as? [String: Any]) ?? [:],
                    (mine["user"] as? [String: Any]) ?? [:],
                ]
                func pick(_ keys: [String]) -> Int {
                    var best = 0
                    for dict in dicts {
                        for key in keys {
                            best = max(
                                best, JSON.dictInt(dict[key]))
                        }
                    }
                    return best
                }
                return (
                    pick(["followingCount", "following_count"]),
                    pick(["followerCount", "follower_count",
                          "fansCount", "fans_count",
                          "mplatform_followers_count"])
                )
            }
            // force 与 manual 共用一条 10 分钟节流
            // 键：一轮 myProfile（force 快照，仍双 0
            // 时同轮 manual 真拉）只打一次，10 分钟
            // 内不再打官方；真 0/失败也记账（轮次开
            // 始即落账，不因结果清账）。节流窗内复用
            // 上轮已确认计数；没有已确认计数时藏起
            // 未确认的 0，不摆假 0
            let defaults = UserDefaults.standard
            let throttleKey =
                "myProfileManualAt.\(manifest.id)"
            let countsKey =
                "myProfileCounts.\(manifest.id)"
            let now = Date().timeIntervalSince1970
            func hideUnconfirmedZeros() {
                if profile.followingCount == 0 {
                    profile.hasFollowingCount = false
                }
                if profile.followerCount == 0 {
                    profile.hasFollowerCount = false
                }
            }
            // 旧版把 manual 回的双 0 当真 0 存了
            // 节流缓存（源 manual 拉取失败会回旧
            // 快照 0、ok 仍 true，真机显假 0/0）：
            // 存的双 0 不认，绕过节流立刻重拉一轮
            let savedCounts = defaults.array(
                forKey: countsKey) as? [Int]
            let savedIsStaleZero = savedCounts?.count == 3
                && savedCounts?[0] == 0
                && savedCounts?[1] == 0
            if now - defaults.double(
                forKey: throttleKey) <= 600,
               !savedIsStaleZero {
                if let saved = savedCounts,
                   saved.count == 3,
                   now - Double(saved[2]) <= 600 {
                    profile.followingCount = saved[0]
                    profile.followerCount = saved[1]
                    profile.hasFollowingCount = true
                    profile.hasFollowerCount = true
                    socialNote = "，关注/粉丝用节流窗内上次结果"
                } else {
                    hideUnconfirmedZeros()
                    socialNote = "，关注/粉丝节流中未确认"
                }
            } else {
                defaults.set(now, forKey: throttleKey)
                var mine = await fetchMine(
                    ["force": true])
                var counts = mine.map(mineCounts)
                    ?? (following: 0, follower: 0)
                var manualConfirmed = false
                if mine != nil, counts.following == 0,
                   counts.follower == 0 {
                    // force 仍双 0：源新鲜缓存里就是
                    // 0 快照，同轮 manual 绕缓存真拉
                    // 一次确认是不是真 0
                    if let manual = await fetchMine(
                        ["force": true,
                         "manual": true]) {
                        mine = manual
                        counts = mineCounts(manual)
                        manualConfirmed = true
                    }
                }
                if let mine {
                    if manualConfirmed {
                        // manual 真拉结果为准直接覆盖
                        // （含真 0），不用 max 拿旧快
                        // 照顶掉真值
                        profile.followingCount =
                            counts.following
                        profile.followerCount =
                            counts.follower
                        profile.hasFollowingCount = true
                        profile.hasFollowerCount = true
                        socialNote = "，关注/粉丝已真拉确认"
                    } else if counts.following == 0,
                              counts.follower == 0 {
                        // force 双 0 且 manual 没拉成：
                        // 0 未确认，藏数字不摆假 0；
                        // status 已给的真值照常显示
                        hideUnconfirmedZeros()
                        socialNote = "，关注/粉丝未确认"
                    } else {
                        // force 快照仍 max：防源回 0 快
                        // 照覆盖 status 真值；单边 0
                        // 未确认则藏单边
                        profile.followingCount = max(
                            profile.followingCount,
                            counts.following)
                        profile.followerCount = max(
                            profile.followerCount,
                            counts.follower)
                        profile.hasFollowingCount =
                            profile.followingCount > 0
                        profile.hasFollowerCount =
                            profile.followerCount > 0
                        socialNote = "，关注/粉丝已取"
                    }
                    if counts.following > 0
                        || counts.follower > 0 {
                        defaults.set(
                            [profile.followingCount,
                             profile.followerCount,
                             Int(now)],
                            forKey: countsKey)
                    }
                    if profile.name.isEmpty {
                        profile.name = JSON.dictString(
                            mine["name"]
                                ?? mine["nickname"])
                    }
                    if profile.avatarURL == nil {
                        let text = JSON.nativeText(
                            mine["avatar"]
                                ?? mine["authorAvatar"])
                        if let url = URL(string: text),
                           url.scheme?.lowercased()
                            == "https"
                            || url.scheme?.lowercased()
                                == "http" {
                            profile.avatarURL = url
                            avatarField =
                                "myProfile.avatar"
                        }
                    }
                } else {
                    hideUnconfirmedZeros()
                    socialNote = "，关注/粉丝未取到"
                }
                // 列表总数兜底（真机 0/0 根因）：
                // 源 myProfile 在 manual 真拉失败时
                // 回旧资料快照（计数 0、ok 仍 true），
                // 宿主无从分辨真假 0。任一计数仍为
                // 0 就用关注/粉丝列表的 total 兜底
                // （count=1 最小请求，同轮节流内只
                // 打这一次）：total 大于本页条数或
                // 无下一页才认，防源没给 total 时拿
                // 本页条数冒充总数。列表也确认 0
                // 才摆真 0，拉不到藏数字不摆假 0
                if profile.followingCount == 0
                    || profile.followerCount == 0 {
                    var usedListTotal = false
                    var followingConfirmed =
                        profile.followingCount > 0
                    var followerConfirmed =
                        profile.followerCount > 0
                    if profile.followingCount == 0,
                       let page = await followingList(
                           cursor: SocialListCursor(),
                           count: 1),
                       page.ok,
                       page.total > page.items.count
                           || !page.hasMore {
                        profile.followingCount = page.total
                        profile.hasFollowingCount = true
                        followingConfirmed = true
                        usedListTotal = true
                    }
                    if profile.followerCount == 0,
                       let page = await followerList(
                           cursor: SocialListCursor(),
                           count: 1),
                       page.ok,
                       page.total > page.items.count
                           || !page.hasMore {
                        profile.followerCount = page.total
                        profile.hasFollowerCount = true
                        followerConfirmed = true
                        usedListTotal = true
                    }
                    // 单边没确认的 0 藏掉，不摆假 0
                    if !followingConfirmed {
                        profile.hasFollowingCount = false
                    }
                    if !followerConfirmed {
                        profile.hasFollowerCount = false
                    }
                    if usedListTotal {
                        socialNote += "，关注/粉丝列表总数兜底"
                        if profile.hasFollowingCount,
                           profile.hasFollowerCount {
                            defaults.set(
                                [profile.followingCount,
                                 profile.followerCount,
                                 Int(now)],
                                forKey: countsKey)
                        }
                    } else {
                        hideUnconfirmedZeros()
                    }
                }
            }
        }
        let loginStateText = profile.loggedIn
            ? "已登录" : "未登录"
        let profileAvatarText = profile.avatarURL == nil
            ? "否" : "是"
        let avatarFieldText = avatarField.isEmpty
            ? "" : "（字段：\(avatarField)）"
        var profileDiary =
            "账号资料读取：模块 \(manifest.id)（\(loginStateText)，"
        profileDiary +=
            "有头像：\(profileAvatarText)\(avatarFieldText)\(socialNote)）"
        DiaryStore.shared.add(profileDiary)
        return profile
    }

    /// 模块是否有账号体系（退出登录入口门控）：口径
    /// 在 manifest.supportsAccount 单一定义，这里
    /// 只转发，「我的」页登录区读同一口径
    var supportsAccount: Bool { manifest.supportsAccount }

    /// 退出登录（对齐安卓）：经单入口
    /// accountEntry("logout", {}) 只清模块会话（不走
    /// account 双通道降级），信封 ok=false 抛模块给
    /// 的错误文案；随后 status 复查，以 loggedIn 为
    /// 准返回是否真退出（返回值本身丢弃）。没导出
    /// accountEntry 时 pool.call 抛错，调用方提示失
    /// 败、不假报成功。无账号体系直接抛可展示错误
    func logout(accountId: String? = nil) async throws -> Bool {
        guard supportsAccount else {
            throw ModuleError.bridge("该模块不支持退出登录")
        }
        let payload: [String: Any] = accountId.map {
            ["accountId": $0, "platform": $0]
        } ?? [:]
        let raw = try await pool.call(
            "accountEntry",
            arguments: ["logout", payload]
        )
        if let dict = raw as? [String: Any],
           let ok = dict["ok"] as? Bool, !ok {
            let message = JSON.dictString(dict["error"])
            throw ModuleError.bridge(
                message.isEmpty ? "退出登录失败" : message
            )
        }
        // 会话同步（源契约）：logout 回 shouldExport
        // 即导出墓碑加密 PUT（绝不 DELETE 真删，
        // 防旧端复活已退出会话）
        if let dict = raw as? [String: Any] {
            let data = (dict["data"] as? [String: Any])
                ?? dict
            let syncHint = (data["sessionSync"]
                as? [String: Any])
                ?? (data["sessionSyncExport"]
                    as? [String: Any])
            if JSON.dictBool(syncHint?["shouldExport"]) {
                SessionSyncCoordinator.shared
                    .exportAndPush(provider: self)
            }
        }
        // status 复查：退出后缓存失效 + force 重
        // 查，查不到按未确认处理（false），调用
        // 方刷新账号状态展示，不假报已退出
        Self.invalidateAccountProfileCache(
            moduleId: manifest.id)
        guard let profile = await accountProfile(
            force: true) else {
            return false
        }
        // 多账号只退一个：该槽位不再已登录即成功，
        // 其他平台账号不受影响
        if let accountId,
           let slot = profile.accounts.first(
               where: { $0.id == accountId }) {
            let loggedOut = !slot.loggedIn
            if loggedOut {
                // 退出清网页 cookie 只删本平台域名
                // （槽位/manifest/缓存声明并集，含父
                // 域 cookie），另两家不连带；清失败
                // 由 SessionSync 记待重试，不挡墓碑
                // 推送（返回值仍以源退出为准）
                Self.clearSlotSnapshot(
                    moduleId: manifest.id,
                    slotId: accountId)
                var domains = slot.cookieDomains
                domains += manifest.accountSlots.first(
                    where: { $0.id == accountId })?
                    .cookieDomains ?? []
                // 缓存域名须落在本槽位域根内才认，
                // 防旧缓存串到另平台误删其 cookie；
                // 槽位没声明时缓存是唯一来源照认
                let roots = Set(domains.compactMap {
                    domain -> String? in
                    let labels = domain.lowercased()
                        .trimmingCharacters(
                            in: CharacterSet(
                                charactersIn: "."))
                        .split(separator: ".")
                    guard labels.count >= 2 else {
                        return nil
                    }
                    return labels.suffix(2)
                        .joined(separator: ".")
                })
                domains += SessionSyncCoordinator.shared
                    .cachedCookieDomains(
                        moduleId: manifest.id,
                        slotId: accountId)
                    .filter { cached in
                        let domain = cached.lowercased()
                            .trimmingCharacters(
                                in: CharacterSet(
                                    charactersIn: "."))
                        return roots.isEmpty
                            || roots.contains {
                                domain == $0
                                    || domain.hasSuffix(
                                        "." + $0)
                            }
                    }
                _ = await SessionSyncCoordinator.shared
                    .clearPlatformCookies(
                        moduleId: manifest.id,
                        slotId: accountId,
                        domains: domains)
            }
            return loggedOut
        }
        return !profile.loggedIn
    }

    /// 模块是否声明弹幕能力（manifest capabilities 含 danmaku，
    /// 与 Go module_capabilities 的 DanmakuProvider 判定一致）
    var supportsDanmaku: Bool {
        manifest.capabilities.contains("danmaku")
    }

    /// danmakuIds(task) → {series, video}（Go jsProvider.DanmakuIDs：
    /// quickCall 语义，任何失败都按「无弹幕」返回 nil，不打断播放）
    func danmakuIDs(
        task: [String: Any]
    ) async -> (series: String, video: String)? {
        guard supportsDanmaku else { return nil }
        guard let result = try? await pool.call(
            "danmakuIds", arguments: [task]
        ), let dict = result as? [String: Any] else { return nil }
        let series = JSON.dictString(dict["series"])
        let video = JSON.dictString(dict["video"])
        guard !series.isEmpty, !video.isEmpty else { return nil }
        return (series, video)
    }

    /// danmaku(series, video, startMS, durationMS) → DanmakuPage
    /// （Go jsProvider.Danmaku：{episodeId, items[{id,text,timeMs}],
    /// startMs, nextMs, total}）
    func danmaku(
        series: String, video: String, startMS: Int64, durationMS: Int64
    ) async throws -> DanmakuPage {
        let result = try await pool.call(
            "danmaku", arguments: [series, video, startMS, durationMS]
        )
        guard let dict = result as? [String: Any] else {
            throw ModuleError.bridge("模块弹幕格式无效")
        }
        var page = DanmakuPage()
        // 单页弹幕条数与单条长度上限（批次 D）：
        // 控制器另有整集总量上限，这里先截单页
        page.items = (dict["items"] as? [Any] ?? [])
            .prefix(20000).compactMap { raw in
            guard let entry = raw as? [String: Any] else { return nil }
            let text = String(
                JSON.dictString(entry["text"]).prefix(500)
            )
            guard !text.isEmpty else { return nil }
            var item = DanmakuItem(
                id: JSON.dictString(entry["id"]),
                text: text,
                timeMS: JSON.dictInt64(entry["timeMs"])
            )
            if item.id.isEmpty {
                item.id = "\(item.timeMS)-\(text)"
            }
            return item
        }
        page.nextMS = JSON.dictInt64(dict["nextMs"])
        page.total = JSON.dictInt64(dict["total"])
        return page
    }
}
