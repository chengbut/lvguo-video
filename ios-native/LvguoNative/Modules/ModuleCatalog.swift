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
/// 线路口径与检查更新一致：直连 raw + 公共 GitHub
/// 镜像并行竞速、首个有效响应胜出；国内直连 raw 常
/// 超时，镜像是主路。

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

    /// 索引全部候选线路：直连在前，镜像随后（竞速用）。
    /// 每轮拉取带时间戳防缓存参数：raw CDN 自带
    /// max-age=300、镜像也各有缓存 TTL，不带参数时
    /// 仓库刚更新的清单会被旧缓存挡住（用户报「源
    /// 没更新」），参数让每条线路都回源拿最新
    private static var indexURLs: [String] {
        let bust = "?t=\(Int(Date().timeIntervalSince1970))"
        return [indexURL + bust]
            + mirrorPrefixes.map { $0 + indexURL + bust }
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
        return mirrorPrefixes.map { $0 + url + bust } + [url + bust]
    }

    private static func isGitHubURL(_ url: String) -> Bool {
        url.hasPrefix("https://raw.githubusercontent.com/")
            || url.hasPrefix("https://github.com/")
    }

    /// 拉取并解析商店索引：直连与镜像并行竞速。首个
    /// 成功不再直接胜出——镜像旧缓存往往回得最快，
    /// 首胜会把刚更新的版本挡在外面（「源没更新」）。
    /// 改为首个成功后宽限 2.5 秒继续收其余线路，
    /// 按 id 合并取版本最新的一条；宽限到或全部线
    /// 路都回来即返回。全部失败抛中文可展示错误
    static func fetch() async throws -> [CatalogModule] {
        let urls = indexURLs
        return try await withThrowingTaskGroup(
            of: Result<[CatalogModule], Error>?.self
        ) { group in
            for url in urls {
                group.addTask {
                    do {
                        return .success(try await fetchFrom(url))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var pending = urls.count
            var merged: [CatalogModule] = []
            var lastError: Error?
            // 子任务已用 Result 包住不抛错，这个 try
            // 只是 ThrowingTaskGroup.next() 的签名要求；
            // nil 是宽限计时任务的到期信号
            while pending > 0, let result = try await group.next() {
                guard let result else {
                    // 宽限到期：手里已有清单就用它，
                    // 其余慢线路取消
                    if !merged.isEmpty {
                        group.cancelAll()
                        return merged
                    }
                    continue
                }
                pending -= 1
                switch result {
                case .success(let modules):
                    if merged.isEmpty {
                        // 首个成功：起宽限计时收新版
                        group.addTask {
                            try? await Task.sleep(
                                nanoseconds: 2_500_000_000
                            )
                            return nil
                        }
                    }
                    merged = mergeNewest(merged, modules)
                    if pending == 0 {
                        group.cancelAll()
                        return merged
                    }
                case .failure(let error):
                    // 竞速取消的线路不算失败原因
                    if !(error is CancellationError) {
                        lastError = error
                    }
                }
            }
            if !merged.isEmpty {
                return merged
            }
            // 面板关闭触发的取消原样透传，UI 靠它区分
            // 「用户关了面板」和真失败，不留假错误
            if Task.isCancelled {
                throw CancellationError()
            }
            let detail = (lastError as? ModuleValidationError)?.message
                ?? lastError?.localizedDescription
                ?? "网络错误"
            throw ModuleValidationError(
                message: "模块商店加载失败：\(detail)（可点重试）"
            )
        }
    }

    /// 两份清单按 id 合并：同 id 取版本新的一条
    /// （镜像旧缓存不许盖掉直连新清单），顺序保持
    /// 先到清单在前、后到独有的条目追加在后
    private static func mergeNewest(
        _ base: [CatalogModule],
        _ incoming: [CatalogModule]
    ) -> [CatalogModule] {
        var result = base
        for module in incoming {
            if let index = result.firstIndex(
                where: { $0.id == module.id }
            ) {
                if isNewer(module.version,
                           than: result[index].version) {
                    result[index] = module
                }
            } else {
                result.append(module)
            }
        }
        return result
    }

    /// 单条线路拉索引：15 秒超时、流式限读 512KB，
    /// 超限作废该路；镜像限流时可能 200 回错误页/
    /// 错误 JSON，解析出非空模块列表才认这一路
    private static func fetchFrom(_ urlString: String) async throws -> [CatalogModule] {
        guard let url = URL(string: urlString) else {
            throw ModuleValidationError(message: "商店索引地址无效")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        // 清单必须拿最新：本地与中间缓存一律绕过，
        // 配合 indexURLs 的时间戳参数双保险
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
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
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        // 整读替代逐字节 AsyncBytes：9 条线路并发
        // 逐字节 append 是纯 CPU 浪费；上限靠
        // Content-Length 预检 + 到货后长度校验
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse,
           http.statusCode != 200 {
            throw ModuleValidationError(
                message: "HTTP \(http.statusCode)"
            )
        }
        if data.count > maxIndexBytes {
            throw ModuleValidationError(
                message: "商店索引响应过大"
            )
        }
        let modules = parse(data)
        if modules.isEmpty {
            throw ModuleValidationError(
                message: "商店索引没有返回有效数据"
            )
        }
        return modules
    }

    /// 解析索引 JSON：根对象 {modules:[...]}，也容忍
    /// 根直接是数组。缺 id/url 的条目跳过（装不了不
    /// 展示）；同 id 只留第一条。解析不了返回空表
    /// （竞速里判负）
    private static func parse(_ data: Data) -> [CatalogModule] {
        struct Index: Decodable {
            var modules: [CatalogModule]
        }
        let decoder = JSONDecoder()
        let decoded = (try? decoder.decode(Index.self, from: data))?.modules
            ?? (try? decoder.decode([CatalogModule].self, from: data))
            ?? []
        var seen = Set<String>()
        return decoded.filter { module in
            !module.id.isEmpty && !module.url.isEmpty
                && seen.insert(module.id).inserted
        }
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
