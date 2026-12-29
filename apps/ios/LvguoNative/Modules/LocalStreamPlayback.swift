import Foundation

/// 学红果本地播契约（211，三源 1.0.9 起）：
/// resolveMedia 零请求只下发 localStream 契约，
/// 用户点定集后宿主调 accountEntry("localStream")
/// 由源认 VIP 取官方整集流；成功宿主本地播放器
/// 播，失败/试看/DRM 一律回网页线（优酷同样
/// 先本地、网页备选，源契约 enabled 决定是否
/// 尝试，宿主不写死平台）。不伪造签名、不截流
/// 猜流；日记只记平台/时长/画质/失败原因，
/// 流地址与 cookie 永不进日记
struct LocalStreamContract: Equatable {
    var enabled: Bool = false
    var webOnly: Bool = false
    var accountId: String = ""
    var vid: String = ""
    var rawId: String = ""
    var episode: Int = 0
    var expectedDuration: Double = 0
    var requiresVip: Bool = false
    var pageURL: String = ""

    /// 从 resolve 返回的各层字典认契约：顶层
    /// localStream 是全量（含 payload），web 层
    /// 是瘦身版（enabled/webOnly/action）；逐份
    /// 合并，payload 字段优先。无 localStream
    /// 对象且无 local-stream-first 标记回 nil，
    /// 旧源行为不变
    static func parse(
        dicts: [[String: Any]],
        accountId: String,
        expectedDuration: Double,
        pageURL: String
    ) -> LocalStreamContract? {
        var contract = LocalStreamContract()
        var found = false
        for source in dicts {
            if let raw = source["localStream"]
                as? [String: Any] {
                found = true
                if boolValue(raw["enabled"]) {
                    contract.enabled = true
                }
                if boolValue(raw["webOnly"]) {
                    contract.webOnly = true
                }
                if let payload = raw["payload"]
                    as? [String: Any] {
                    merge(payload, into: &contract)
                }
                merge(raw, into: &contract)
            }
            if let local = source["localPlayback"]
                as? [String: Any] {
                let mode = JSON.dictString(local["mode"])
                if mode == "local-stream-first" {
                    found = true
                    contract.enabled = true
                } else if mode == "web-only" {
                    found = true
                    contract.webOnly = true
                }
                merge(local, into: &contract)
            }
            // 顶层散字段补空（vid/requiresVip 在
            // resolve 顶层与 web 层各一份）
            if contract.vid.isEmpty {
                contract.vid = JSON.dictString(
                    source["vid"])
            }
            if !contract.requiresVip {
                contract.requiresVip = boolValue(
                    source["requiresVip"])
            }
        }
        guard found else { return nil }
        if contract.accountId.isEmpty {
            contract.accountId = accountId
        }
        if contract.expectedDuration <= 0 {
            contract.expectedDuration = expectedDuration
        }
        // payload.pageUrl 是占位符
        // "<resolve.originalPageUrl>"，换真原页
        if contract.pageURL.isEmpty
            || contract.pageURL.hasPrefix("<") {
            contract.pageURL = pageURL
        }
        return contract
    }

    private static func merge(
        _ dict: [String: Any],
        into contract: inout LocalStreamContract
    ) {
        let accountId = JSON.dictString(
            dict["accountId"] ?? dict["platform"])
        if contract.accountId.isEmpty,
           !accountId.isEmpty {
            contract.accountId = accountId
        }
        let vid = JSON.dictString(dict["vid"])
        if contract.vid.isEmpty, !vid.isEmpty {
            contract.vid = vid
        }
        let rawId = JSON.dictString(dict["rawId"])
        if contract.rawId.isEmpty, !rawId.isEmpty {
            contract.rawId = rawId
        }
        let episode = JSON.dictInt(dict["episode"])
        if contract.episode <= 0, episode > 0 {
            contract.episode = episode
        }
        let expected = durationSeconds(dict)
        if contract.expectedDuration <= 0,
           expected > 0 {
            contract.expectedDuration = expected
        }
        if boolValue(dict["requiresVip"]) {
            contract.requiresVip = true
        }
        let page = JSON.dictString(
            dict["pageUrl"] ?? dict["originalPageUrl"])
        if contract.pageURL.isEmpty,
           !page.isEmpty, !page.hasPrefix("<") {
            contract.pageURL = page
        }
    }

    static func durationSeconds(
        _ dict: [String: Any]
    ) -> Double {
        for key in ["durationSec", "expectedDurationSec",
                    "duration", "expectedDuration"] {
            var value = 0.0
            if let number = dict[key] as? NSNumber {
                value = number.doubleValue
            } else if let text = dict[key] as? String {
                value = Double(text.trimmingCharacters(
                    in: .whitespaces)) ?? 0
            }
            if value > 21600, value <= 21_600_000 {
                value /= 1000
            }
            if value > 0, value <= 21600 {
                return value
            }
        }
        return 0
    }

    /// 宽松真值：Bool/非零数字/"true"/"1" 都认，
    /// 源字段类型漂移不静默变 webOnly
    static func boolValue(_ value: Any?) -> Bool {
        switch value {
        case let flag as Bool:
            return flag
        case let number as NSNumber:
            return number.doubleValue != 0
        case let text as String:
            let cleaned = text.trimmingCharacters(
                in: .whitespaces).lowercased()
            return ["true", "1", "yes"]
                .contains(cleaned)
        default:
            return false
        }
    }
}

/// 一条流的传输形态（腾讯源 1.1.10 起逐条标
/// scheme/cleartext/requiresCleartextProxy/
/// hostKind）：全是可选字段，旧源没标就按地址
/// 本身推，推法与源同口径。宿主据它排线
/// （https 排同档首条）并把形态记进日记，
/// 不据它改协议——http 就是 http，明文拉取
/// 靠 Info.plist 的 ATS 例外，不伪造 https
struct LocalStreamTransport: Equatable {
    var scheme: String = ""
    var cleartext: Bool = false
    var requiresCleartextProxy: Bool = false
    var hostKind: String = "domain"

    static func parse(
        _ stream: [String: Any], url: URL
    ) -> LocalStreamTransport {
        var transport = LocalStreamTransport()
        let declared = JSON.dictString(stream["scheme"])
            .lowercased()
        transport.scheme = ["http", "https"]
            .contains(declared)
            ? declared
            : (url.scheme?.lowercased() ?? "")
        // 布尔字段要分清「没标」和「标了假」：
        // boolValue 对两者都回假，旧源的 http 流
        // 会被误记成非明文
        transport.cleartext = stream["cleartext"] != nil
            ? LocalStreamContract.boolValue(
                stream["cleartext"])
            : transport.scheme == "http"
        transport.requiresCleartextProxy =
            stream["requiresCleartextProxy"] != nil
            ? LocalStreamContract.boolValue(
                stream["requiresCleartextProxy"])
            : transport.cleartext
        let kind = JSON.dictString(stream["hostKind"])
            .lowercased()
        transport.hostKind = ["ip", "domain"]
            .contains(kind)
            ? kind
            : (isIPLiteral(url.host ?? "")
               ? "ip" : "domain")
        return transport
    }

    private static func isIPLiteral(
        _ host: String
    ) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy {
            !$0.isEmpty && $0.allSatisfy(\.isNumber)
        }
    }

    /// 日记形态串，如 http/ip、https/domain；
    /// 只记协议与主机种类，地址本身不进日记
    var diaryText: String {
        (scheme.isEmpty ? "?" : scheme) + "/" + hostKind
    }
}

/// 同档 CDN 备份的归组：源一次给的流里同画质
/// 多条是同档备份（腾讯 4 条全 1080P 共用同一
/// 个 fn/fvkey），不是清晰度阶梯。旧版把它们
/// 全塞成并列变体、backupUrls 恒空，首条死了
/// 引擎没线可切；现在同画质归成一个变体，首
/// 条当主线、其余按序当备用线路，引擎恢复链
/// 自己逐条切（见 backupSwitchRequest）
struct LocalStreamLineGroup {
    var quality: Int = 0
    var lines: [(url: URL, transport: LocalStreamTransport)] = []

    var primary: (url: URL, transport: LocalStreamTransport)? {
        lines.first
    }
    var backups: [URL] {
        lines.dropFirst().map(\.url)
    }

    /// 按画质归组（保画质首次出现的次序），组内
    /// https 排前面、其余保源给的次序（稳定排，
    /// 源已排过一次，这里兜旧源），同址去重
    static func group(
        _ parsed: [(quality: Int, url: URL,
                    transport: LocalStreamTransport)]
    ) -> [LocalStreamLineGroup] {
        var groups: [LocalStreamLineGroup] = []
        var seen = Set<String>()
        for item in parsed {
            guard seen.insert(item.url.absoluteString)
                .inserted else { continue }
            if let index = groups.firstIndex(where: {
                $0.quality == item.quality
            }) {
                groups[index].lines.append(
                    (item.url, item.transport))
            } else {
                groups.append(LocalStreamLineGroup(
                    quality: item.quality,
                    lines: [(item.url, item.transport)]))
            }
        }
        for index in groups.indices {
            groups[index].lines = groups[index].lines
                .enumerated()
                .sorted { a, b in
                    let aClear = a.element.transport
                        .cleartext ? 1 : 0
                    let bClear = b.element.transport
                        .cleartext ? 1 : 0
                    return aClear != bClear
                        ? aClear < bClear
                        : a.offset < b.offset
                }
                .map(\.element)
        }
        return groups
    }
}

/// 本地流失败回网页的记账（源契约 fallback:"web"、
/// onFailure「只重取一次，再失败回网页线」一直写
/// 着，宿主旧版没接：刷新时无条件再调 localStream，
/// 源缓存期内拿回同一批死地址原样重播，永远到不
/// 了网页线）。按集记取流次数与见过的全部线路
/// 地址：同集最多取两次（首次 + 失败后重取一
/// 次），重取拿回的全是见过的地址就直接判回网
/// 页，不重播死线。切集自动清账
struct LocalStreamFallbackTracker {
    private(set) var episodeIndex = -1
    private(set) var fetches = 0
    private var seenURLs: Set<String> = []

    /// 本集是否还许再取一次本地流
    func canFetch(index: Int) -> Bool {
        index != episodeIndex || fetches < 2
    }

    /// 本集是否已有本地流在播/播过（刷新阈值用）
    func isActive(index: Int) -> Bool {
        index == episodeIndex && fetches > 0
    }

    /// 全部线路地址：主线 + 各变体的主线与备用
    static func lineURLs(
        of request: PlaybackRequest
    ) -> Set<String> {
        var urls = Set<String>()
        if let url = request.url {
            urls.insert(url.absoluteString)
        }
        for url in request.backupUrls {
            urls.insert(url.absoluteString)
        }
        for variant in request.variants {
            if let url = variant.url {
                urls.insert(url.absoluteString)
            }
            for url in variant.backupUrls {
                urls.insert(url.absoluteString)
            }
        }
        return urls
    }

    /// 详情页点集先取的流不在会话的取址路径上，
    /// 建会话时把那次取流补进账，失败后只剩一次
    /// 重取额度
    mutating func seed(
        _ request: PlaybackRequest, index: Int
    ) {
        episodeIndex = index
        fetches = 1
        seenURLs = Self.lineURLs(of: request)
    }

    /// 收下一次取流结果：能播回 nil 并记账；重取
    /// 拿回的全是已失败的地址（源缓存原样回）时
    /// 回回网页的原因，调用方别把请求交给引擎
    mutating func accept(
        _ request: PlaybackRequest, index: Int
    ) -> String? {
        if index != episodeIndex {
            episodeIndex = index
            fetches = 0
            seenURLs = []
        }
        let urls = Self.lineURLs(of: request)
        if fetches > 0, !urls.isEmpty,
           urls.isSubset(of: seenURLs) {
            return "重取仍是同一批已失败地址"
        }
        fetches += 1
        seenURLs.formUnion(urls)
        return nil
    }
}

enum LocalStreamPlayback {
    /// 点集后尝试本地取流：契约未启用/webOnly
    /// 直接回 nil 走网页（零请求）；启用才调
    /// 一次 accountEntry，失败不重试（防风控，
    /// 源内串行限速+缓存），回 nil 由调用方
    /// 呈现网页线。成功组装本地播放请求
    static func attempt(
        provider: ModuleProvider,
        ext: ExternalPlayback,
        drama: DramaItem,
        chapter: ChapterItem,
        index: Int,
        title: String,
        start: Double
    ) async -> PlaybackRequest? {
        guard let contract = ext.localStream,
              contract.enabled, !contract.webOnly
        else { return nil }
        // ext.accountId 已归一三平台，优先用它，
        // 契约里中文名不让 cookie 作用域错位
        let knownPlatforms = ["tencent", "iqiyi",
                              "youku"]
        let accountId = knownPlatforms
            .contains(ext.accountId)
            ? ext.accountId
            : (contract.accountId.isEmpty
               ? ext.accountId : contract.accountId)
        var vid = contract.vid
        if vid.isEmpty {
            vid = JSON.dictString(
                chapter.raw["vid"]
                    ?? chapter.raw["videoId"])
        }
        var rawId = contract.rawId
        if rawId.isEmpty {
            rawId = JSON.dictString(
                chapter.raw["rawId"])
        }
        if rawId.isEmpty {
            // drama.sourceId 形如 platform:rawId
            let sourceId = drama.sourceId
            if let colon = sourceId.firstIndex(
                of: ":") {
                rawId = String(sourceId[
                    sourceId.index(after: colon)...])
            } else {
                rawId = sourceId
            }
        }
        let episode = contract.episode > 0
            ? contract.episode
            : (HistoryResume.episodeNumber(
                fromLabel: chapter.episodeLabel)
                ?? index + 1)
        let expected = contract.expectedDuration > 0
            ? contract.expectedDuration
            : ext.expectedDuration
        let pageURL = contract.pageURL.isEmpty
            ? (ext.fallbackURL ?? ext.webURL)?
                .absoluteString ?? ""
            : contract.pageURL
        let payload: [String: Any] = [
            "accountId": accountId,
            "platform": accountId,
            "vid": vid,
            "rawId": rawId,
            "episode": episode,
            "expectedDurationSec": Int(expected),
            "requiresVip": contract.requiresVip,
            "pageUrl": pageURL,
        ]
        // 214 触发顺序：点集取流前先串行
        // refreshVip 自愈认 VIP，再 localStream；
        // 旧版只进账号页才 refreshVip，用户先
        // 点集必然 ckVip=absent 无流（日记535）。
        // 源内负缓存/限速防风控，宿主只调一次
        // 不重试；回 harvestOnly 说明还需进
        // 账号页开个人中心补回收，日记留痕
        if provider.manifest.hasVipSelfHealQuery {
            DiaryStore.shared.add(
                "localStream前refreshVip 平台="
                    + accountId + "（点集串行自愈先于取流）")
            let vipRaw = await provider.accountEntry(
                action: "refreshVip",
                payload: ["accountId": accountId,
                          "platform": accountId,
                          "intent": "accountPage"],
                timeout: 15)
            let vipDict = ModuleProvider
                .unwrapAccountEnvelope(vipRaw)
                as? [String: Any]
            let harvestOnly = vipDict.map {
                JSON.dictBool($0["harvestOnly"])
            } ?? false
            DiaryStore.shared.add(
                "localStream前refreshVip结果 平台="
                    + accountId
                    + ModuleProvider
                        .vipQueryDiarySuffix(vipDict)
                    + (harvestOnly
                       ? " 需账号页补回收harvestOnly"
                       : ""))
        }
        DiaryStore.shared.add(
            "localStream取流 平台=" + accountId
                + " 第\(episode)集"
                + " 预期=\(Int(expected))秒"
                + (contract.requiresVip
                   ? " 会员集" : ""))
        // 214 超时：25 秒含排队曾误杀取流并
        // 报废实例（日记535 19:42），池内已给
        // localStream 优先排队，这里放宽到 40
        // 秒且超时单独分类进日记，不再笼统
        // 「无返回」分不清卡死/排队/官方慢
        let raw: Any?
        do {
            raw = try await provider
                .accountEntryChecked(
                    action: "localStream",
                    payload: payload, timeout: 40)
        } catch {
            DiaryStore.shared.add(
                "localStream失败回网页 平台="
                    + accountId
                    + " 原因=accountEntry超时或失败40秒")
            return nil
        }
        // 212 诊断留痕：源 diag.diaryLine（官方
        // 响应状态/错误码/关键字段有无）必须进
        // 日记，旧版只记 reason 短码、分类被
        // unwrap 丢掉，日记分不清没认 VIP/签名
        // 被拒/解析漏流。成功失败都记，脱敏限长
        if let line = diagDiaryLine(raw) {
            DiaryStore.shared.add(
                "localStream诊断 平台=" + accountId
                    + " " + line)
        }
        guard let data = ModuleProvider
            .unwrapAccountEnvelope(raw)
            as? [String: Any] else {
            DiaryStore.shared.add(
                "localStream失败回网页 平台="
                    + accountId + " 原因=无返回")
            return nil
        }
        guard LocalStreamContract.boolValue(
            data["ok"]) else {
            let reason = safeReason(
                JSON.dictString(
                    data["reason"]
                        ?? data["message"]
                        ?? data["error"]))
            DiaryStore.shared.add(
                "localStream失败回网页 平台="
                    + accountId + " 原因=" + reason)
            return nil
        }
        return await request(
            from: data, provider: provider, ext: ext,
            accountId: accountId, expected: expected,
            requiresVip: contract.requiresVip,
            title: title, start: start)
    }

    /// 成功响应 → 本地播放请求：宿主再验一遍
    /// 试看守卫（源已验，防源漂移把试看段交
    /// 本地播），headers 只认白名单且剥换行，
    /// cookie 按 cookieDomains 作用域从模块库
    /// 注入（源不回传 cookie 值）
    private static func request(
        from data: [String: Any],
        provider: ModuleProvider,
        ext: ExternalPlayback,
        accountId: String,
        expected: Double,
        requiresVip: Bool,
        title: String,
        start: Double
    ) async -> PlaybackRequest? {
        if LocalStreamContract.boolValue(
            data["trial"]) {
            DiaryStore.shared.add(
                "localStream试看拒绝回网页 平台="
                    + accountId)
            return nil
        }
        var streams: [[String: Any]] = []
        if let list = data["streams"]
            as? [[String: Any]] {
            streams = list
        }
        if streams.isEmpty,
           let single = data["stream"]
            as? [String: Any] {
            streams = [single]
        }
        if streams.isEmpty,
           !JSON.dictString(data["url"]).isEmpty {
            streams = [data]
        }
        let headers = sanitizedHeaders(
            data["headers"] as? [String: Any])
        var parsedLines: [(quality: Int, url: URL,
                           transport: LocalStreamTransport)] = []
        var bestDuration = LocalStreamContract
            .durationSeconds(data)
        for stream in streams.prefix(8) {
            let text = JSON.dictString(
                stream["url"] ?? stream["playUrl"])
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            guard let url = URL(string: text),
                  ["http", "https"].contains(
                    url.scheme?.lowercased() ?? "")
            else { continue }
            let duration = LocalStreamContract
                .durationSeconds(stream)
            if duration > bestDuration {
                bestDuration = duration
            }
            let height = JSON.dictInt(
                stream["height"])
            let quality = height > 0
                ? height
                : qualityHeight(
                    JSON.dictString(
                        stream["quality"]))
            parsedLines.append((
                quality: quality, url: url,
                transport: LocalStreamTransport.parse(
                    stream, url: url)))
        }
        // 同档备份归成一个变体的备用线路（旧版
        // backupUrls 恒空、首条死了没线可切）；
        // 组内 https 排前，协议一个字不改
        let groups = LocalStreamLineGroup
            .group(parsedLines)
        var variants: [PlaybackVariant] = []
        var transportByURL: [String: LocalStreamTransport] = [:]
        for group in groups {
            guard let primary = group.primary
            else { continue }
            for line in group.lines {
                transportByURL[line.url.absoluteString]
                    = line.transport
            }
            variants.append(PlaybackVariant(
                quality: group.quality,
                url: primary.url,
                backupUrls: group.backups,
                playlistText: nil,
                headers: headers,
                decryptionKeyHex: ""))
        }
        guard let best = variants.max(by: {
            $0.quality < $1.quality
        }), let bestURL = best.url else {
            DiaryStore.shared.add(
                "localStream无可播流回网页 平台="
                    + accountId)
            return nil
        }
        // 试看守卫（与源同口径）：<=420 秒且
        // 会员集/预期长片、或短于预期 85% 拒绝；
        // 短集预期内全段不误杀
        let duration = bestDuration
        let shortOfExpected = expected > 0
            && duration > 0
            && duration < expected * 0.85
        let trialLength = duration > 0
            && duration <= 420
            && (requiresVip || expected > 420)
            && !shortOfExpected
            && !(expected > 0
                 && duration >= expected * 0.85)
        if shortOfExpected || trialLength {
            DiaryStore.shared.add(
                "localStream试看段拒绝回网页 平台="
                    + accountId
                    + " 时长=\(Int(duration))秒"
                    + " 预期=\(Int(expected))秒")
            return nil
        }
        let declaredDomains = JSON.dictStringArray(
            data["cookieDomains"])
        let cookieDomains = declaredDomains.isEmpty
            ? ext.cookieDomains : declaredDomains
        // cookie 逐 variant 按自身域名算，切画质
        // 到异域 CDN 不把会话头带过去
        var finalVariants: [PlaybackVariant] = []
        var finalHeaders = headers
        for variant in variants {
            var copy = variant
            var variantHeaders = headers
            if let variantURL = variant.url {
                let cookie = await WebStreamCapture
                    .cookieHeader(
                        moduleId: provider.manifest.id,
                        url: variantURL,
                        accountId: accountId,
                        cookieDomains: cookieDomains)
                if !cookie.isEmpty {
                    variantHeaders["Cookie"] = cookie
                }
            }
            copy.headers = variantHeaders
            if variant.url == bestURL {
                finalHeaders = variantHeaders
            }
            finalVariants.append(copy)
        }
        // 选线协议形态进日记（源 1.1.10 契约，
        // 旧源按地址推）：一眼看出官方发的是
        // 明文 IP 还是 https 域名，不用再靠
        // -1022 反推。只记形态与条数，不记地址
        let chosen = transportByURL[
            bestURL.absoluteString]
        let lineCount = finalVariants.reduce(0) {
            $0 + 1 + $1.backupUrls.count
        }
        DiaryStore.shared.add(
            "localStream成功本地播 平台=" + accountId
                + " 时长=\(Int(duration))秒"
                + " 画质=\(best.quality)"
                + " 线路=\(lineCount)条"
                + "（主线" + (chosen?.diaryText ?? "?")
                + " 同档备用\(best.backupUrls.count)条"
                + (chosen?.requiresCleartextProxy == true
                   ? " 明文走资源代理" : "")
                + "）"
                + (LocalStreamContract.boolValue(
                   data["fromCache"])
                   ? " 缓存" : ""))
        var request = PlaybackRequest(
            url: bestURL, backupUrls: best.backupUrls,
            playlistText: nil, headers: finalHeaders,
            title: title, startPosition: start,
            variants: finalVariants,
            quality: best.quality,
            sourceId: provider.manifest.id,
            platformId: accountId,
            expectedDuration: duration > 0
                ? duration : expected,
            decryptionKeyHex: "")
        // 本地流标记：引擎的确定性错误快切线只
        // 对本地流生效，红果等原生源的 403 掷骰
        // 子等待节奏不受影响
        request.isLocalStreamAttempt = true
        // 源声明软件内核（腾讯 1.1.20 起 kernel=software/
        // preferSoftwareKernel/forceSoftwareDecode，老板定）：
        // 系统内核接腾讯 http/IP mp4 涓流转圈黑屏，声明在场
        // 直接软解起播，不等失败恢复链
        let kernelDeclared =
            JSON.dictString(data["kernel"]) == "software"
            || JSON.dictString(data["playerKernel"]) == "software"
            || LocalStreamContract.boolValue(
                data["preferSoftwareKernel"])
            || LocalStreamContract.boolValue(
                data["forceSoftwareDecode"])
            || streams.contains {
                JSON.dictString($0["kernel"]) == "software"
                    || LocalStreamContract.boolValue(
                        $0["preferSoftwareKernel"])
                    || LocalStreamContract.boolValue(
                        $0["forceSoftwareDecode"])
            }
        if kernelDeclared {
            request.forceSoftwareDecode = true
            DiaryStore.shared.add(
                "localStream源声明软件内核，软解起播 平台="
                    + accountId)
        }
        let prepared = request.applyingHost403Preference(
            logContext: "localStream起播")
        // 涓流记忆把关（227 腾讯）：同平台同形
        // 态一小时内涓流过，点集直接回网页，不
        // 再装进播放器白等 4 秒加恢复链。形态按
        // 最终选线算（403 偏好换过线就认换后的
        // 形态）；手动重试令牌在场才放行再试本
        // 地。回 nil 由调用方呈现网页线，进度原
        // 样带过去
        if LocalStreamTrickleMemory.isBlocked(
            platform: accountId, url: prepared.url) {
            if LocalStreamTrickleMemory
                .consumeManualRetry(platform: accountId) {
                DiaryStore.shared.add(
                    "localStream涓流记忆在场，手动重试"
                        + "放行再试本地 平台=" + accountId
                        + " 形态="
                        + LocalStreamTrickleMemory
                            .shapeKey(
                                platform: accountId,
                                url: prepared.url))
            } else {
                DiaryStore.shared.add(
                    "localStream同形态涓流记忆内，点集"
                        + "直接回网页 平台=" + accountId
                        + " 形态="
                        + LocalStreamTrickleMemory
                            .shapeKey(
                                platform: accountId,
                                url: prepared.url)
                        + "（一小时内定速坐实，手动重试"
                        + "才再试本地）")
                return nil
            }
        }
        return prepared
    }

    private static func sanitizedHeaders(
        _ raw: [String: Any]?
    ) -> [String: String] {
        guard let raw else { return [:] }
        let allowed: Set<String> = [
            "user-agent", "referer",
            "accept-language", "origin",
        ]
        var headers: [String: String] = [:]
        for (key, value) in raw {
            guard allowed.contains(key.lowercased()),
                  let text = value as? String
            else { continue }
            let cleaned = text
                .replacingOccurrences(
                    of: "\r", with: "")
                .replacingOccurrences(
                    of: "\n", with: "")
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty,
                  cleaned.count <= 1024
            else { continue }
            headers[key] = cleaned
        }
        return headers
    }

    private static func qualityHeight(
        _ label: String
    ) -> Int {
        let text = label.uppercased()
        for height in [2160, 1440, 1080, 720,
                       480, 360] {
            if text.contains("\(height)") {
                return height
            }
        }
        if text.contains("4K") { return 2160 }
        if text.contains("蓝光")
            || text.contains("超清") {
            return 720
        }
        return 0
    }

    /// 从源返回各层认 diag.diaryLine：顶层
    /// diag、data.diag、data.data.diag 都认
    /// （信封形状漂移不丢诊断）；无 diaryLine
    /// 时按白名单标量字段拼一行，分类照样
    /// 进日记。只记标量，地址/长串脱敏
    private static func diagDiaryLine(
        _ raw: Any?
    ) -> String? {
        var dicts: [[String: Any]] = []
        if let dict = raw as? [String: Any] {
            dicts.append(dict)
            if let data = dict["data"]
                as? [String: Any] {
                dicts.append(data)
                if let inner = data["data"]
                    as? [String: Any] {
                    dicts.append(inner)
                }
            }
        }
        for dict in dicts {
            guard let diag = dict["diag"]
                as? [String: Any] else { continue }
            let line = JSON.dictString(
                diag["diaryLine"])
            if !line.isEmpty {
                return sanitizedDiag(line)
            }
            let keys = ["status", "httpStatus",
                        "ret", "code", "errCode",
                        "reason", "charge", "exem",
                        "hasVkey", "vkeyPresent",
                        "vipKnown", "isVip",
                        "trial", "durationSec",
                        "streamCount", "msg",
                        "officialMsg"]
            var parts: [String] = []
            for key in keys {
                guard let value = diag[key]
                else { continue }
                if let number = value as? NSNumber {
                    parts.append(
                        key + "=\(number)")
                } else if let flag = value as? Bool {
                    parts.append(
                        key + "=\(flag)")
                } else if let text = value
                    as? String, !text.isEmpty {
                    parts.append(key + "=" + text)
                }
            }
            if !parts.isEmpty {
                return sanitizedDiag(
                    parts.joined(separator: " "))
            }
        }
        return nil
    }

    /// 诊断行脱敏：剥 URL 与长令牌串、压空白
    /// 限长，账号凭据/cookie/token 不进日记
    private static func sanitizedDiag(
        _ text: String
    ) -> String {
        var cleaned = text
        if let regex = try? NSRegularExpression(
            pattern: "https?://\\S+") {
            cleaned = regex.stringByReplacingMatches(
                in: cleaned,
                range: NSRange(
                    cleaned.startIndex...,
                    in: cleaned),
                withTemplate: "[url]")
        }
        if let regex = try? NSRegularExpression(
            pattern: "[A-Za-z0-9_\\-]{40,}") {
            cleaned = regex.stringByReplacingMatches(
                in: cleaned,
                range: NSRange(
                    cleaned.startIndex...,
                    in: cleaned),
                withTemplate: "[long]")
        }
        cleaned = cleaned
            .replacingOccurrences(
                of: "\n", with: " ")
            .replacingOccurrences(
                of: "\r", with: " ")
            .trimmingCharacters(
                in: .whitespacesAndNewlines)
        return String(cleaned.prefix(320))
    }

    private static func safeReason(
        _ text: String
    ) -> String {
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(
                in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return "未知" }
        // 原因只记短码，防源把地址/会话塞进日记
        return String(cleaned.prefix(80))
    }
}
