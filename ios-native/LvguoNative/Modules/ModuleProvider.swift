import Foundation

/// 模块账号资料（2.2.20）：accountEntry("status")
/// 的 data 里取回的展示用资料——已登录与否、账号
/// 名、头像地址。只进界面显示，不进日记、不落盘
struct ModuleAccountProfile {
    var loggedIn: Bool = false
    var name: String = ""
    var avatarURL: URL?

    /// 顶部标题位用的名字：没给名字时回落通用标题
    var displayName: String { name.isEmpty ? "模块登录" : name }
}

/// 模块导出函数的类型化封装（对应 Go provider 的 App 侧入口）：
/// categories / catalogPage / search / detail / resolveMedia / account。
/// 每个方法都走运行时池的 call（JSON 约定），结果按 Go models 的宽容解析。
struct ModuleProvider {
    let pool: ModuleRuntimePool

    var manifest: ModuleManifest { pool.manifest }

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

    /// catalogPage(page, category) → {items, hasMore, warning}（Go moduleCatalogPage）
    /// timeout（修复轮 17）：同 categories，首页路径专用
    func catalogPage(
        page: Int, category: String, timeout: TimeInterval? = nil
    ) async throws -> DramaPage {
        let result = try await pool.call(
            "catalogPage", arguments: [page, category], timeout: timeout
        )
        return DramaPage.parse(result, fallbackSource: manifest.id)
    }

    /// search(page, query) → 同 catalogPage 的分页结构
    func search(page: Int, query: String) async throws -> DramaPage {
        let result = try await pool.call("search", arguments: [page, query])
        return DramaPage.parse(result, fallbackSource: manifest.id)
    }

    /// detail(sourceId) → {drama, chapters}（Go moduleDetail）
    func detail(sourceId: String) async throws -> (drama: DramaItem, chapters: [ChapterItem]) {
        let result = try await pool.call("detail", arguments: [sourceId])
        guard let object = result as? [String: Any] else {
            throw ModuleError.bridge("模块详情格式无效")
        }
        let drama = DramaItem.parse(
            object["drama"] as? [String: Any] ?? [:],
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
    /// nil = 模块未声明能力、调用失败或形状不对（调
    /// 用方回退标题搜索）；返回空数组 = 模块说无季
    /// （调用方同样回退，空数组本身不是错误）。信封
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
        Self.logPlanFieldAudit(media)
        return MediaPlan.parse(media)
    }

    /// 计划字段审计（修复轮 9）：只把字段名清单记进
    /// 日记——外层键、变体键（全部变体取并集）、凭据
    /// 键（外层与变体级 credentials 取并集）——任何
    /// 字段的**值**都不读、不记。目的：看清模块在
    /// 计划里实际给了哪些字段，尤其是是否自带解密
    /// 相关字段；疑似字段只报名字存在，本轮不接线、
    /// 不使用，等定夺。
    private static func logPlanFieldAudit(_ media: [String: Any]) {
        let outerKeys = media.keys.sorted()
        var variantKeys = Set<String>()
        var credentialKeys = Set<String>()
        if let credentials = media["credentials"] as? [String: Any] {
            credentialKeys.formUnion(credentials.keys)
        }
        var variantCount = 0
        if let variants = media["variants"] as? [[String: Any]] {
            variantCount = variants.count
            for variant in variants {
                variantKeys.formUnion(variant.keys)
                if let credentials = variant["credentials"] as? [String: Any] {
                    credentialKeys.formUnion(credentials.keys)
                }
            }
        }
        var line = "计划字段审计：外层 [\(outerKeys.joined(separator: ", "))]"
        line += variantCount > 0
            ? " · 变体×\(variantCount) [\(variantKeys.sorted().joined(separator: ", "))]"
            : " · 变体 [无]"
        line += credentialKeys.isEmpty
            ? " · 凭据 [无]"
            : " · 凭据 [\(credentialKeys.sorted().joined(separator: ", "))]"
        DiaryStore.shared.add(line)
        // 已知密钥字段（修复轮 10 已按老版口径接线）：
        // cencKey / decryptionKey 是计划自带密钥的正
        // 规字段，单独记一行——仍然只记名，值只由
        // MediaPlan 解析在内存里使用
        let knownKeyFields = ["cencKey", "decryptionKey"]
        let presentKnown = knownKeyFields.filter {
            outerKeys.contains($0) || variantKeys.contains($0)
                || credentialKeys.contains($0)
        }
        if !presentKnown.isEmpty {
            DiaryStore.shared.add(
                "计划字段审计：含计划自带密钥字段 [\(presentKnown.joined(separator: ", "))]（值不记录，随所选变体使用）"
            )
        }
        // 官方档位表（2.3.0 清晰度补档）：宿主此前从不读
        // officialTiers；第 2、4 集 variants 只有 4 条时，
        // 官方表里带地址的 1080P 已由 MediaPlan.parse 补进
        // variants。此处只记摘要与计数（不记地址值），供下份
        // 日记证明第 5 档是不是从官方表补来的
        if let summary = MediaPlan.officialTierSummary(from: media) {
            var line = "计划字段审计：\(summary)"
            var counts: [String] = []
            for key in ["officialTierCount", "officialAddressCount", "officialVariantCount"] {
                if media[key] != nil {
                    counts.append("\(key)=\(JSON.dictInt(media[key]))")
                }
            }
            if !counts.isEmpty {
                line += " · " + counts.joined(separator: " · ")
            }
            DiaryStore.shared.add(line)
        }
        // 其余疑似解密相关字段名：子串匹配（key/kid/drm/
        // pssh/license/decrypt/cenc/widevine/fairplay），
        // 命中只说明「有这个名字」，不取其值
        let needles = [
            "key", "kid", "drm", "pssh", "license", "licence",
            "decrypt", "cenc", "widevine", "fairplay"
        ]
        let allNames = outerKeys + variantKeys.sorted() + credentialKeys.sorted()
        let suspects = Array(Set(allNames.filter { name in
            !knownKeyFields.contains(name)
                && needles.contains { name.lowercased().contains($0) }
        })).sorted()
        if !suspects.isEmpty {
            DiaryStore.shared.add(
                "计划字段审计：发现疑似解密相关字段名 [\(suspects.joined(separator: ", "))]（只记名不取值，本轮不使用）"
            )
        }
    }

    /// account(command, payload) → 账号命令（资源页暂未用到，保留接口）
    func account(command: String, payload: Any?) async throws -> Any? {
        try await pool.call("account", arguments: [command, payload ?? NSNull()])
    }

    /// 模块登录入口（修复轮 20 条目 8）：把清单 loginEntry
    /// 声明的命令经既有 account 通道交给模块自己的登录
    /// 流程，宿主只唤起、不参与。返回值由调用方按通用
    /// 约定解读：字典带 url → 模块自有登录页；带 message
    /// → 展示文案；其余 → 视为流程已唤起。宿主不提供凭
    /// 据输入、不收集不存储任何账号信息
    func login() async throws -> Any? {
        do {
            let raw = try await account(
                command: manifest.loginEntry, payload: nil
            )
            return unwrapLoginResult(raw)
        } catch {
            // 单入口模块没有 account 导出（修复轮 38）：
            // 改走 accountEntry(命令名)
            guard let raw = await accountEntry(action: manifest.loginEntry)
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
        let result = Self.unwrapAccountEnvelope(raw)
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
            let message = (dict["error"] as? String)
                ?? "模块账号入口返回失败"
            return ["message": message]
        }
        return dict["data"] ?? dict
    }

    /// 登录页关闭后取回会话（修复轮 39）：模块的会
    /// 话桥约定——登录页把会话存到模块自有后端，宿
    /// 主关页后调 pullSession，模块用自己的 deviceId
    /// 把会话换回本地。宿主不经手会话内容，只记结
    /// 果（登录与否、模块内历史条数）。模块没这条
    /// 命令时静默返回 nil
    func pullSession() async -> [String: Any]? {
        var raw: Any? = try? await account(
            command: "pullSession", payload: nil
        )
        if raw == nil {
            raw = await accountEntry(action: "pullSession")
        }
        guard let unwrapped = Self.unwrapAccountEnvelope(raw),
              let dict = unwrapped as? [String: Any],
              dict["message"] == nil else { return nil }
        let loggedIn = (dict["loggedIn"] as? Bool) ?? false
        let count = (dict["historyCount"] as? Int) ?? 0
        DiaryStore.shared.add(
            "登录会话取回：模块 \(manifest.id) \(loggedIn ? "已登录" : "未登录")（模块内历史 \(count) 条）"
        )
        return dict
    }

    /// 历史同步（修复轮 35）：把清单 historySyncEntry
    /// 声明的命令经 account 通道交给模块，模块按自己
    /// 的账号体系返回观看历史数组，宿主只合并、不解
    /// 读账号凭据。未声明命令时直接返回 nil
    func syncHistory() async throws -> Any? {
        guard manifest.hasHistorySyncEntry else { return nil }
        return try await account(command: manifest.historySyncEntry, payload: nil)
    }

    /// 单入口账号通道（修复轮 37）：模块在其文档里定
    /// 的统一入口 accountEntry(action, payload)，返回
    /// {ok, data, error}。宿主只用它做两件不碰凭据的
    /// 事：查账号状态（status）、拉观看历史（history）。
    /// 登录本身（发码/验码）不在宿主侧发生。导出缺失
    /// 或调用失败一律返回 nil
    func accountEntry(action: String) async -> Any? {
        do {
            return try await pool.call(
                "accountEntry",
                arguments: [action, [String: Any]()]
            )
        } catch {
            return nil
        }
    }

    /// 历史同步（双通道版，修复轮 37）：优先清单声明
    /// 的 historySyncEntry 命令；没声明但能力含
    /// history 的，走单入口 accountEntry("history")，
    /// 解开 {ok, data:{items}}（或 data 直接是数组）
    /// 后把条目数组交给调用方走既有解析合并
    func syncHistoryFlexible() async throws -> Any? {
        if manifest.hasHistorySyncEntry {
            return try await syncHistory()
        }
        guard manifest.capabilities.contains("history") else {
            return nil
        }
        guard let raw = await accountEntry(action: "history") else {
            return nil
        }
        guard let dict = raw as? [String: Any] else { return raw }
        if let ok = dict["ok"] as? Bool, !ok { return nil }
        let data = dict["data"] ?? dict
        if let dataDict = data as? [String: Any],
           let items = dataDict["items"] {
            return items
        }
        return data
    }

    /// 历史回推（2.2.22，双向同步的宿主侧）：把合并后
    /// 的本地全量经 accountEntry("pushHistory", {items})
    /// 推给模块；模块未实现/返回错误/未知能力时返回 nil，
    /// 不抛错。推送失败绝不能影响拉取结果（调用方只记
    /// 日记）。返回模块接受的条数（data.accepted），缺
    /// 该字段也按未实现处理。解包沿用 accountProfile
    /// 的方式（{ok,data} 信封或直接字典）
    func pushHistory(items: [[String: Any]]) async -> Int? {
        let raw: Any?
        do {
            raw = try await pool.call(
                "accountEntry",
                arguments: ["pushHistory", ["items": items]]
            )
        } catch {
            return nil
        }
        guard let dict = raw as? [String: Any] else { return nil }
        if let ok = dict["ok"] as? Bool, !ok { return nil }
        let data = (dict["data"] as? [String: Any]) ?? dict
        guard data["accepted"] != nil,
              !(data["accepted"] is NSNull)
        else { return nil }
        return Int(JSON.dictInt(data["accepted"]))
    }

    /// 账号状态摘要（修复轮 37）：经单入口查 status，
    /// 只回「已登录（账号名）/ 未登录」一句给界面展示；
    /// 查不到返回 nil。账号名只进界面提示，不进日记
    func accountStatusSummary() async -> String? {
        guard let raw = await accountEntry(action: "status") else {
            return nil
        }
        guard let dict = raw as? [String: Any] else { return nil }
        if let ok = dict["ok"] as? Bool, !ok { return nil }
        let data = (dict["data"] as? [String: Any]) ?? dict
        let loggedIn = (data["loggedIn"] as? Bool) ?? false
        guard loggedIn else { return "未登录" }
        let name = (data["name"] as? String) ?? ""
        return name.isEmpty ? "已登录" : "已登录（\(name)）"
    }

    /// 模块账号资料（2.2.20）：经单入口查 status，
    /// 取回（已登录、账号名、头像地址）给「我的」页
    /// 顶部展示；沿用 accountStatusSummary 的解包方
    /// 式（{ok,data} 信封或直接字典），只认 `avatar`
    /// 字段。名字和头像地址绝不进日记，只记已登录与
    /// 否与有无头像两个布尔；查不到返回 nil
    func accountProfile() async -> ModuleAccountProfile? {
        guard let raw = await accountEntry(action: "status") else {
            return nil
        }
        guard let dict = raw as? [String: Any] else { return nil }
        if let ok = dict["ok"] as? Bool, !ok { return nil }
        let data = (dict["data"] as? [String: Any]) ?? dict
        var profile = ModuleAccountProfile()
        profile.loggedIn = (data["loggedIn"] as? Bool) ?? false
        profile.name = JSON.dictString(data["name"])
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
        DiaryStore.shared.add(
            "账号资料读取：模块 \(manifest.id)（\(profile.loggedIn ? "已登录" : "未登录")，有头像：\(profile.avatarURL == nil ? "否" : "是")\(avatarField.isEmpty ? "" : "（字段：\(avatarField)）")）"
        )
        return profile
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
