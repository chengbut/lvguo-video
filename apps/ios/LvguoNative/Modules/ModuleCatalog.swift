import Foundation

/// 模块仓库（商店）数据层：软件不再内置模块包，模块
/// 清单与包都放本项目 GitHub 仓库 module-config/，
/// App 内置仓库索引链接，拉索引展示商店、一键下载
/// 安装/更新（安装走 ModuleStore.installFromURL 现有
/// 链，带清单 sha256 校验）。口径与安卓 ModuleCatalog
/// 对齐：索引格式 {modules:[{id,name,version,
/// description,adult,url,sha256,size}]}，url 指向仓
/// 库内模块 zip（raw 链接）；sha256 为 zip 本体的
/// hex，空串表示索引还没补校验值，此时靠包内
/// manifest 校验兜底（不拦安装）。
///
/// 线路：GitHub API 回源 + raw 两条路径 + 公共镜像
/// 全部并行，宽限内收齐后整份取最新（缓存旧线回得
/// 最快，首胜/短宽限都会把新版挡在外面，见 fetch）。

/// 商店索引里的一条模块。description/adult/sha256/
/// size 在索引里可缺失，解码时给默认值；name 缺失
/// 时回退 id（与安卓 parse 口径一致）。
struct CatalogModule: Identifiable, Decodable {
    var id: String
    var name: String
    var version: String
    var description: String
    var adult: Bool
    /// 模块 zip 下载地址（仓库 raw 链接）
    var url: String
    /// zip 本体 sha256 小写 hex；空 = 索引未提供校验值
    var sha256: String
    /// zip 字节数；0 = 索引未提供
    var size: Int

    /// 包大小展示文案（如 "270 KB"）；size 缺失/0
    /// 返回空串，UI 直接不展示这一段
    var sizeText: String {
        guard size > 0 else { return "" }
        if size < 1024 {
            return "\(size) B"
        }
        if size < 1024 * 1024 {
            let kb = Int((Double(size) / 1024).rounded())
            return "\(kb) KB"
        }
        let mb = Double(size) / (1024 * 1024)
        return String(format: "%.1f MB", mb)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, adult, url, sha256, size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try container.decodeIfPresent(String.self, forKey: .id) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedName = (try container.decodeIfPresent(
            String.self, forKey: .name
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        name = decodedName.isEmpty ? id : decodedName
        version = (try container.decodeIfPresent(
            String.self, forKey: .version
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        description = (try container.decodeIfPresent(
            String.self, forKey: .description
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        adult = try container.decodeIfPresent(Bool.self, forKey: .adult) ?? false
        url = (try container.decodeIfPresent(String.self, forKey: .url) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        sha256 = (try container.decodeIfPresent(
            String.self, forKey: .sha256
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        size = max(0, try container.decodeIfPresent(Int.self, forKey: .size) ?? 0)
    }
}

enum ModuleCatalog {
    /// 内置仓库索引链接（native-rewrite 分支 module-config）
    static let indexURL = "https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/modules.json"

    /// 本仓库 raw 前缀两种写法：分支名与 refs/heads。
    /// 内容同一份，但 raw 的 CDN（Fastly）按路径做
    /// 缓存键、查询串又会被归一化掉，?t= 时间戳挡不
    /// 住旧缓存 HIT（2026-12-20 实证：带时间戳加
    /// no-cache 仍读到旧清单）；两条路径是两个缓存
    /// 键，一条 HIT 旧版时另一条常是 MISS 回源
    private static let repoRawPrefix =
        "https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/"
    private static let repoRawRefsPrefix =
        "https://raw.githubusercontent.com/chengbut/lvguo-video/refs/heads/native-rewrite/"

    /// GitHub API 回源线：contents 接口直接读仓库当
    /// 前内容，不经分支 raw 的 CDN 缓存，是所有线路里
    /// 唯一权威的（其余全是各级缓存）。可达性有实证：
    /// 日记上报天天走 api.github.com（DiaryUploader，
    /// 同一 ProxySettings 通道）能发到主人仓库。短板
    /// 是未认证限流 60 次/小时/IP，走共享代理出口时
    /// 额度可能已被别人吃光（本机共享出口实测就
    /// 是 403 remaining=0）；所以它只作并行线路之一，
    /// 限流时快速失败、其余线路照常收，绝不单点依
    /// 赖。也不借用日记上报的 token 提额度——那把
    /// token 是给私有日记仓库的，不扩大用途。
    /// Enzonic 镜像只同步 Releases 的 IPA（manifest
    /// 只有 packages.ios 等安装包、30 分钟一轮），
    /// module-config 不在它同步范围、服务端源码也
    /// 不在本仓库，没有现成通道可挂清单，故不编 URL
    private static let indexAPIURL =
        "https://api.github.com/repos/chengbut/lvguo-video/contents/module-config/modules.json?ref=native-rewrite"

    /// 公共 GitHub 镜像前缀（与安卓检查更新同一份清单）
    private static let mirrorPrefixes = [
        "https://gh-proxy.com/",
        "https://ghfast.top/",
        "https://gh.noki.icu/",
        "https://ghproxy.vip/",
        "https://ghproxy.net/",
        "https://mirror.ghproxy.com/",
        "https://ghps.cc/",
        "https://gh.ddlc.top/",
    ]

    /// 索引响应上限：故障镜像大响应不许吃满内存
    private static let maxIndexBytes = 512 * 1024

    /// 一条清单线路。rank 只在两份清单版本完全打平
    /// 时作 tie-break（同版本重发换了 zip 的情况，
    /// 越靠回源的线路 sha256 越可信）
    private struct CatalogRoute {
        var name: String
        var url: String
        var isAPI = false
        var rank: Int
    }

    /// 索引全部候选线路：API 回源、raw 两条路径、8 个
    /// 镜像，全部并行。raw/镜像每轮带时间戳：对 raw
    /// CDN 多半没用（查询串被归一化），但部分镜像认
    /// 查询串作缓存键，带上不花钱。API 不带——它本
    /// 就不吃分支缓存，多余参数只可能惹出怪响应
    private static var indexRoutes: [CatalogRoute] {
        let bust = "?t=\(Int(Date().timeIntervalSince1970))"
        var routes = [
            CatalogRoute(
                name: "api", url: indexAPIURL,
                isAPI: true, rank: 0),
            CatalogRoute(
                name: "raw-refs",
                url: repoRawRefsPrefix
                    + "module-config/modules.json" + bust,
                rank: 1),
            CatalogRoute(
                name: "raw", url: indexURL + bust, rank: 2),
        ]
        for (index, prefix) in mirrorPrefixes.enumerated() {
            routes.append(CatalogRoute(
                name: URL(string: prefix)?.host ?? prefix,
                url: prefix + indexURL + bust,
                rank: 3 + index))
        }
        return routes
    }

    /// 模块包全部候选线路：镜像在前、原址兜底。安装
    /// 是逐条试的（不像拉索引能竞速，装包有副作用），
    /// 国内直连 raw 常要等满超时才换线，镜像先行才
    /// 快；镜像若回了旧缓存包，清单 sha256 校验会
    /// 拦下并自动换下一条，不会装错版。只给 GitHub
    /// 域名的地址加镜像前缀，外站地址原样一条（镜
    /// 像只代理 GitHub，给外站加前缀只会 404）
    static func packageURLs(for module: CatalogModule) -> [String] {
        let url = module.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isGitHubURL(url) else { return [url] }
        // 同清单口径带时间戳防缓存：镜像缓存的旧包
        // 虽会被 sha256 拦下，但会白试一圈才轮到新
        // 包，带参数直接回源拿当前版本
        let bust = url.contains("?") ? "" : "?t=\(Int(Date().timeIntervalSince1970))"
        var urls = mirrorPrefixes.map { $0 + url + bust }
        // 本仓库包补 refs/heads 直连作倒数第二兜底：
        // 清单新了但 zip 的分支路径还在 CDN 旧缓存里
        // 时，另一条路径常是 MISS；sha256 把关，多一
        // 条只会多一次机会、不会装错。API contents
        // 线不给包用：安装链是裸 GET、带不了 raw
        // Accept 头，拿回来是 base64 包装 JSON
        if url.hasPrefix(repoRawPrefix) {
            urls.append(
                repoRawRefsPrefix
                    + String(url.dropFirst(repoRawPrefix.count)) + bust)
        }
        urls.append(url + bust)
        return urls
    }

    private static func isGitHubURL(_ url: String) -> Bool {
        url.hasPrefix("https://raw.githubusercontent.com/")
            || url.hasPrefix("https://github.com/")
    }

    /// 一条线路解析出的清单。revision 是清单根可选的
    /// catalogRevision（现在 modules.json 还没这个
    /// 字段、恒为 nil）：发布侧哪天在 catalog_guard
    /// 里给它递增整数，取新就有了权威序号，回滚、
    /// 下架这类版本向量判不出的情况也判得出了
    private struct ParsedCatalog {
        var modules: [CatalogModule]
        var revision: Int?
    }

    /// 一条线路成功拿到的整份清单快照
    private struct RouteSnapshot {
        var route: CatalogRoute
        var elapsed: TimeInterval
        var modules: [CatalogModule]
        var revision: Int?
    }

    /// 一条线路的终局（成功快照或失败原因），日记与
    /// 取新都读它
    private struct RouteOutcome {
        var route: CatalogRoute
        var elapsed: TimeInterval
        var snapshot: RouteSnapshot?
        var failure: String?
        var wasCancelled = false
    }

    /// 拉取并解析商店索引：全部线路并行，收到的整份
    /// 清单里取最新的一份（判据见 isBetter），不再按
    /// id 拼接合并。
    ///
    /// 病根（2026-12-20 实测）：CDN 边缘不一致，raw
    /// 带时间戳加 no-cache 仍 HIT 旧版且回得最快，
    /// gh-proxy.com 有新版约 1.5 秒，ghproxy.net 有
    /// 新版但要 12 秒，其余镜像多半挂着。旧版首个
    /// 成功后只等 2.5 秒，慢的新版线被取消，主人手
    /// 动刷也刷不到官方源 1.1.10。
    ///
    /// 两种口径分开：
    /// - 手动（用户点了刷新/重试、人就在等）：首个
    ///   成功后宽限 16 秒。慢线 12 秒是本机测的，真
    ///   机网络只会更慢，16 秒留了余量；单线超时
    ///   20 秒封顶，不会无上限等。挂着的镜像不会自
    ///   己回来，所以手动刷新通常真会等满宽限——列
    ///   表还在、按钮显示刷新中，这比刷不到强。
    /// - 自动（面板打开）：宽限 4 秒。没有启动时刷
    ///   清单这回事（清单只有面板 .task 与手动按钮
    ///   两个入口），拖慢的上限就是面板里多转几秒，
    ///   且有旧列表时不遮列表。
    /// 两条口径共用一个提前收口：API 回源成功即停
    /// （它不吃缓存，再等镜像没有信息增量；已收到
    /// 的若有比 API 还新的仍按判据取，防 API 副本
    /// 延迟那几秒）。API 额度在时手动刷新也是秒回，
    /// 等满宽限只是 API 限流/不通时的兜底。
    /// 全部失败抛中文可展示错误
    static func fetch(manual: Bool = false) async throws -> [CatalogModule] {
        let routes = indexRoutes
        let grace: TimeInterval = manual ? 16 : 4
        let perLineTimeout: TimeInterval = manual ? 20 : 15
        let started = Date()
        return try await withThrowingTaskGroup(
            of: RouteOutcome?.self
        ) { group in
            for route in routes {
                group.addTask {
                    let lineStart = Date()
                    do {
                        let parsed = try await fetchFrom(
                            route, timeout: perLineTimeout)
                        let elapsed = Date()
                            .timeIntervalSince(lineStart)
                        return RouteOutcome(
                            route: route, elapsed: elapsed,
                            snapshot: RouteSnapshot(
                                route: route, elapsed: elapsed,
                                modules: parsed.modules,
                                revision: parsed.revision),
                            failure: nil)
                    } catch {
                        return RouteOutcome(
                            route: route,
                            elapsed: Date()
                                .timeIntervalSince(lineStart),
                            snapshot: nil,
                            failure: shortError(error),
                            wasCancelled: error is CancellationError
                                || (error as? URLError)?.code
                                    == .cancelled)
                    }
                }
            }
            var pending = routes.count
            var outcomes: [String: RouteOutcome] = [:]
            var snapshots: [RouteSnapshot] = []
            var lastFailure: String?
            var graceStarted = false
            var stopReason = "全部线路回来"
            // 子任务已包成 RouteOutcome 不抛错，这个
            // try 只是 ThrowingTaskGroup.next() 的签名
            // 要求；nil 是宽限计时任务的到期信号
            while pending > 0, let item = try await group.next() {
                guard let outcome = item else {
                    // 宽限到期：手里有清单就收口，还没
                    // 有就继续等（慢线可能是唯一活线）
                    if !snapshots.isEmpty {
                        stopReason = "宽限到期"
                        break
                    }
                    continue
                }
                pending -= 1
                outcomes[outcome.route.name] = outcome
                if let snapshot = outcome.snapshot {
                    snapshots.append(snapshot)
                    if outcome.route.isAPI {
                        stopReason = "API回源成功提前收"
                        break
                    }
                    if !graceStarted {
                        graceStarted = true
                        group.addTask {
                            try? await Task.sleep(
                                nanoseconds: UInt64(
                                    grace * 1_000_000_000))
                            return nil
                        }
                    }
                } else if !outcome.wasCancelled {
                    lastFailure = outcome.failure
                }
            }
            group.cancelAll()
            // 面板关闭触发的取消原样透传，UI 靠它区分
            // 「用户关了面板」和真失败；取消轮不记日记
            if Task.isCancelled {
                throw CancellationError()
            }
            let selected = snapshots.reduce(nil as RouteSnapshot?) {
                best, candidate in
                guard let best else { return candidate }
                return isBetter(candidate, than: best)
                    ? candidate : best
            }
            DiaryStore.shared.add(diaryLine(
                manual: manual,
                elapsed: Date().timeIntervalSince(started),
                routes: routes, outcomes: outcomes,
                selected: selected, stopReason: stopReason))
            if let selected {
                return selected.modules
            }
            throw ModuleValidationError(
                message: "模块商店加载失败：\(lastFailure ?? "网络错误")（可点重试）"
            )
        }
    }

    /// 整份取新的判据：清单快照来自一条线性提交历
    /// 史，正常情况下两份总有一份支配另一份，所以
    /// 顺序是——
    /// 1. catalogRevision（发布侧给了才有）：大者胜，
    ///    这是唯一能判回滚/下架的信号；
    /// 2. 版本向量支配：逐 id 比版本（缺条目算输这
    ///    一项），一方处处不输且至少一处赢，它就是
    ///    更晚的快照；
    /// 3. 不可比（回滚/下架前后，或镜像内容异常）：
    ///    只对两份都有的模块算版本总分、大者胜，再
    ///    比赢的项数与模块数。不能全表求和——一个已
    ///    下架模块的分远大于一次补丁升级，全表求和
    ///    会把「删了 旧多账号源 又升了官方源」判成旧的赢
    ///    （本地测试实证过）；
    /// 4. 完全打平：线路 rank 小者胜（API > raw-refs
    ///    > raw > 镜像），同版本重发时回源的 sha256
    ///    更可信。
    /// 不按 id 拼接：拼出来的清单从没在仓库里存在
    /// 过，回滚过的模块会被旧缓存里的高版本复活、
    /// 下架的模块会回来，描述与 sha256 的搭配也没
    /// 人验过；线性历史加版本单调时支配的那份本就
    /// 含全部最高版本，拼接并不多赚。
    /// 已知判不出的：没有 revision 时，纯回滚（版本
    /// 变低、无其他模块变化）会被旧缓存的高版本盖
    /// 住，API 线成功提前收口能挡掉大半（API 拿到
    /// 的就是回滚后现状，且已收到的旧缓存支配它时
    /// 仍会误选旧的——这是无序号清单的固有上限，
    /// 要根治得发布侧加 catalogRevision）
    private static func isBetter(
        _ a: RouteSnapshot, than b: RouteSnapshot
    ) -> Bool {
        let revisionA = a.revision ?? 0
        let revisionB = b.revision ?? 0
        if revisionA != revisionB {
            return revisionA > revisionB
        }
        let byIdA = Dictionary(
            uniqueKeysWithValues: a.modules.map { ($0.id, $0) })
        let byIdB = Dictionary(
            uniqueKeysWithValues: b.modules.map { ($0.id, $0) })
        var winsA = 0
        var winsB = 0
        for id in Set(byIdA.keys).union(byIdB.keys) {
            switch (byIdA[id], byIdB[id]) {
            case (.some, .none):
                winsA += 1
            case (.none, .some):
                winsB += 1
            case let (.some(left), .some(right)):
                if isNewer(left.version, than: right.version) {
                    winsA += 1
                } else if isNewer(right.version, than: left.version) {
                    winsB += 1
                }
            case (.none, .none):
                break
            }
        }
        if winsA > 0, winsB == 0 { return true }
        if winsB > 0, winsA == 0 { return false }
        if winsA != 0 || winsB != 0 {
            // 不可比：只对共有模块求版本总分（每模块
            // 版本编码成定长整数），下架/新增的条目不
            // 参与，免得一个条目的存亡盖过真实升级；
            // 总分也平再比赢的项数
            var scoreA: Int64 = 0
            var scoreB: Int64 = 0
            for (id, left) in byIdA {
                guard let right = byIdB[id] else { continue }
                scoreA += versionScore(left.version)
                scoreB += versionScore(right.version)
            }
            if scoreA != scoreB { return scoreA > scoreB }
            if winsA != winsB { return winsA > winsB }
        }
        if a.modules.count != b.modules.count {
            return a.modules.count > b.modules.count
        }
        return a.route.rank < b.route.rank
    }

    /// 版本编码成可求和的整数：前四段各夹到 0-999
    /// 后按千进制拼（4.0.23 → 4000023000），编码单
    /// 调、求和不串位到别的模块身上
    private static func versionScore(_ version: String) -> Int64 {
        let parts = versionParts(version)
        var score: Int64 = 0
        for index in 0..<4 {
            let part = index < parts.count
                ? min(max(parts[index], 0), 999) : 0
            score = score * 1000 + Int64(part)
        }
        return score
    }

    /// 清单指纹：id=版本|sha256|url 排序后 FNV-1a，
    /// 跨轮跨设备稳定（Swift hashValue 每进程加盐、
    /// 不能用）。同指纹就是同一份清单，日记里一眼
    /// 看出几条线还停在同一份旧缓存上
    private static func fingerprint(_ modules: [CatalogModule]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let text = modules
            .sorted { $0.id < $1.id }
            .map { "\($0.id)=\($0.version)|\($0.sha256)|\($0.url)" }
            .joined(separator: ";")
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let folded = UInt32(truncatingIfNeeded: hash >> 32)
            ^ UInt32(truncatingIfNeeded: hash)
        return String(format: "%08x", folded)
    }

    /// 一次刷新一行日记：选了哪条、选中清单的完整版
    /// 本表、每条线的成败/耗时/指纹，成功的旧线只
    /// 列与选中清单不同的模块（列全表会撑破日记单
    /// 行 2000 字上限，差异正是要看的）。下次刷不到
    /// 新版，看这一行就知道哪条线旧、旧在哪、慢线是
    /// 没回来还是回了旧的
    private static func diaryLine(
        manual: Bool, elapsed: TimeInterval,
        routes: [CatalogRoute],
        outcomes: [String: RouteOutcome],
        selected: RouteSnapshot?, stopReason: String
    ) -> String {
        func seconds(_ value: TimeInterval) -> String {
            String(format: "%.1fs", value)
        }
        var head = "模块清单刷新（\(manual ? "手动" : "自动")"
            + "，共\(seconds(elapsed))，\(stopReason)）"
        if let selected {
            let revision = selected.revision
                .map { " rev\($0)" } ?? ""
            head += "选 \(selected.route.name)"
                + " #\(fingerprint(selected.modules))\(revision)"
                + "："
                + selected.modules
                    .map { "\($0.id)\($0.version)" }
                    .joined(separator: " ")
        } else {
            head += "全部线路失败"
        }
        let selectedById = Dictionary(
            uniqueKeysWithValues: (selected?.modules ?? [])
                .map { ($0.id, $0) })
        var parts: [String] = []
        for route in routes {
            guard let outcome = outcomes[route.name] else {
                parts.append("\(route.name)…未回(取消)")
                continue
            }
            guard let snapshot = outcome.snapshot else {
                parts.append(
                    "\(route.name)✗\(seconds(outcome.elapsed))"
                        + " \(outcome.failure ?? "失败")")
                continue
            }
            var part = "\(route.name)✓\(seconds(snapshot.elapsed))"
                + " #\(fingerprint(snapshot.modules))"
                + "(\(snapshot.modules.count))"
            if route.name == selected?.route.name {
                part += "★选中"
            } else if selected != nil {
                let byId = Dictionary(
                    uniqueKeysWithValues: snapshot.modules
                        .map { ($0.id, $0) })
                var diffs: [String] = []
                for module in selected?.modules ?? [] {
                    if let theirs = byId[module.id] {
                        if theirs.version != module.version {
                            diffs.append(
                                "\(module.id)\(theirs.version)"
                                    + "≠\(module.version)")
                        } else if theirs.sha256 != module.sha256 {
                            diffs.append("\(module.id)同版异sha")
                        }
                    } else {
                        diffs.append("\(module.id)缺")
                    }
                }
                for module in snapshot.modules
                where selectedById[module.id] == nil {
                    diffs.append("+\(module.id)\(module.version)")
                }
                part += diffs.isEmpty
                    ? " 同选中"
                    : " " + diffs.joined(separator: ",")
            }
            parts.append(part)
        }
        return head + "；" + parts.joined(separator: " | ")
    }

    /// 线路失败的人话短因（日记与 UI 错误共用）
    private static func shortError(_ error: Error) -> String {
        if error is CancellationError { return "取消" }
        if let validation = error as? ModuleValidationError {
            return validation.message
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "超时"
            case .cancelled: return "取消"
            case .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed:
                return "连不上(\(urlError.code.rawValue))"
            case .notConnectedToInternet: return "无网络"
            case .networkConnectionLost: return "连接中断"
            case .secureConnectionFailed: return "TLS失败"
            default: return "网络(\(urlError.code.rawValue))"
            }
        }
        return error.localizedDescription
    }

    /// 单条线路拉索引：单线超时由口径给（手动 20 秒、
    /// 自动 15 秒）、响应限 512KB，超限作废该路；镜
    /// 像限流时可能 200 回错误页/错误 JSON，解析出
    /// 非空模块列表才认这一路
    private static func fetchFrom(
        _ route: CatalogRoute, timeout: TimeInterval
    ) async throws -> ParsedCatalog {
        guard let url = URL(string: route.url) else {
            throw ModuleValidationError(message: "商店索引地址无效")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        // 清单必须拿最新：本地与中间缓存一律绕过，
        // 配合线路的时间戳参数双保险（raw CDN 不认
        // 这两个，靠多线路取新兜，见 fetch）
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if route.isAPI {
            // raw 媒体类型让 contents 直接回文件本体；
            // 万一被忽略回了 base64 包装，parse 也认
            request.setValue(
                "application/vnd.github.raw+json",
                forHTTPHeaderField: "Accept")
            request.setValue(
                "2022-11-28",
                forHTTPHeaderField: "X-GitHub-Api-Version")
        } else {
            request.setValue(
                "application/json", forHTTPHeaderField: "Accept")
        }
        request.setValue("LvguoVideo iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        // 走代理设置（旧版自建 ephemeral 不读
        // ProxySettings，手动/直连对商店不生效）
        let configuration = ProxySettings.sessionConfiguration(
            ephemeral: true)
        configuration.requestCachePolicy =
            .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        // 整读替代逐字节 AsyncBytes：11 条线路并发
        // 逐字节 append 是纯 CPU 浪费；上限靠到货后
        // 长度校验
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse,
           http.statusCode != 200 {
            // API 未认证限流单说清：日记里看到它就知
            // 道这轮没有回源线、靠宽限等镜像
            if route.isAPI,
               http.statusCode == 403 || http.statusCode == 429,
               http.value(forHTTPHeaderField: "X-RateLimit-Remaining")
                   == "0" {
                throw ModuleValidationError(
                    message: "HTTP \(http.statusCode) API限流")
            }
            throw ModuleValidationError(
                message: "HTTP \(http.statusCode)"
            )
        }
        if data.count > maxIndexBytes {
            throw ModuleValidationError(
                message: "商店索引响应过大"
            )
        }
        let parsed = parse(data)
        if parsed.modules.isEmpty {
            throw ModuleValidationError(
                message: "商店索引没有返回有效数据"
            )
        }
        return parsed
    }

    /// 解析索引 JSON：根对象 {modules:[...]}（可带
    /// catalogRevision），也容忍根直接是数组、以及
    /// GitHub API 的 base64 包装 {content,encoding}
    /// （raw Accept 万一没生效时的兜底）。缺 id/url
    /// 的条目跳过（装不了不展示）；同 id 只留第一
    /// 条。解析不了返回空表（竞速里判负）
    private static func parse(
        _ data: Data, depth: Int = 0
    ) -> ParsedCatalog {
        struct Index: Decodable {
            var modules: [CatalogModule]
            var catalogRevision: Int?
        }
        struct PlainIndex: Decodable {
            var modules: [CatalogModule]
        }
        struct APIWrapper: Decodable {
            var content: String?
            var encoding: String?
        }
        func cleaned(_ decoded: [CatalogModule]) -> [CatalogModule] {
            var seen = Set<String>()
            return decoded.filter { module in
                !module.id.isEmpty && !module.url.isEmpty
                    && seen.insert(module.id).inserted
            }
        }
        let decoder = JSONDecoder()
        if let index = try? decoder.decode(Index.self, from: data) {
            return ParsedCatalog(
                modules: cleaned(index.modules),
                revision: index.catalogRevision)
        }
        // catalogRevision 写成字符串之类怪形状时整
        // 份别陪葬：退回不带序号的解析
        if let plain = try? decoder.decode(
            PlainIndex.self, from: data) {
            return ParsedCatalog(
                modules: cleaned(plain.modules), revision: nil)
        }
        if let array = try? decoder.decode(
            [CatalogModule].self, from: data) {
            return ParsedCatalog(
                modules: cleaned(array), revision: nil)
        }
        if depth == 0,
           let wrapper = try? decoder.decode(
               APIWrapper.self, from: data),
           wrapper.encoding == "base64",
           let content = wrapper.content,
           let decoded = Data(base64Encoded: String(
               content.filter { !$0.isWhitespace })) {
            return parse(decoded, depth: 1)
        }
        return ParsedCatalog(modules: [], revision: nil)
    }

    /// 版本比较：candidate 是否比 installed 新。按点
    /// 分数字段逐段比（2.1.5 / 1.0.11 / 4.0.1，段数
    /// 不等缺段补 0，非数字段按 0；容忍 v 前缀）
    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        let left = versionParts(candidate)
        let right = versionParts(installed)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static func versionParts(_ raw: String) -> [Int] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        if text.isEmpty { return [] }
        return text.split(separator: ".", omittingEmptySubsequences: false)
            .map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
    }
}
