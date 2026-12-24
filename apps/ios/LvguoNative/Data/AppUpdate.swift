import CryptoKit
import Foundation

/// 应用内增量更新：SideStore 签名限制下能做到的真增量——
/// 只下载差分包（变更文件 zip），sha256 校验后与本机已装
/// 的 .app 合并重组为完整未签名 IPA，再交 SideStore 签名
/// 覆盖安装（数据保留）。差分缺失/校验失败/合并失败一律
/// 回落全量 IPA 直链（镜像优先）。
///
/// 差分包约定（发布侧生成，挂在 altstore 源 version 条目）：
/// "delta": {"fromBuild":"93","url":"https://github.com/.../
/// lvguo-2.6.2-ios-delta-93-100.zip","sha256":"<zip hex>",
/// "size":12345}
/// zip 内：delta.json {fromBuild,toBuild,files:[{path,
/// sha256}],deleted:[path]} + 变更文件本体，path 为
/// Payload/<App>.app/... 相对路径。
struct AppUpdateInfo {
    var version: String
    var build: String
    var downloadURL: String
    var size: Int
    var deltaFromBuild: String?
    var deltaURL: String?
    var deltaSHA256: String?
    var deltaSize: Int
    /// Enzonic 镜像全量直链与校验值：清单 size 与源
    /// 条目 size 对得上才挂（稳定名可能还没同步到
    /// 这一版，对不上宁可不挂，绝不下错位包）
    var mirrorURL: String?
    var mirrorSHA256: String?
    /// 内测包（按绿果账号下发，签名直链短时有效，
    /// 下载前须刷新；提示须带内测标识）
    var isBeta: Bool = false
    /// 切回 stable 后的回滚正式版（降级，须明示；
    /// 自动检查永不把普通低版本当回滚提示）
    var isRollback: Bool = false

    var hasDelta: Bool {
        deltaURL != nil && !(deltaSHA256 ?? "").isEmpty
    }
}

enum AppUpdate {
    static let sourceURL = "https://raw.githubusercontent.com/"
        + "chengbut/lvguo-video/native-rewrite/altstore-source.json"

    /// Enzonic 自建镜像（2026-12-20 主人拍板切
    /// 主线）：服务端每 30 分钟从 GitHub Releases
    /// 同步最新包到稳定文件名。清单里 iOS 只有
    /// 2.7.0 这种版本号、没有构建号（218/219 都叫
    /// 2.7.0），判新版仍得认 SideStore 源的
    /// buildVersion；镜像管全量包下载，size 对得
    /// 上才挂直链，下载完再验 sha256。
    private static let enzonicBase =
        "https://frosty-canyon-node.enzonic.dev"
    private static let enzonicIOSFile = "lvguo-ios-latest.ipa"

    private static let mirrorPrefixes = [
        "https://gh-proxy.com/", "https://ghfast.top/",
        "https://gh.noki.icu/", "https://ghproxy.vip/",
        "https://ghproxy.net/", "https://mirror.ghproxy.com/",
        "https://ghps.cc/", "https://gh.ddlc.top/",
    ]

    static var currentVersion: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? ""
    }

    static var currentBuild: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? ""
    }

    private static func candidates(_ url: String) -> [String] {
        guard url.hasPrefix("https://github.com/")
            || url.hasPrefix("https://raw.githubusercontent.com/")
        else { return [url] }
        return mirrorPrefixes.map { $0 + url } + [url]
    }

    /// 拉 altstore 源最新条目：镜像竞速但不首胜——
    /// 镜像旧缓存回得最快，首胜会把新版挡在外面；
    /// 首个成功后宽限 2.5 秒收其余线路取 build
    /// 最大者（与模块商店同口径）。每轮带时间戳
    /// 防缓存 + no-cache 头
    static func check() async throws -> AppUpdateInfo {
        // 内测通道优先查（仅登录后带 token；未登录/
        // 非内测/接口失败一律 fail-open 回正式链，
        // 内测接口挂了不能挡正式更新）
        let beta = await checkBetaChannel()
        if case .beta(let betaInfo) = beta {
            // 正式源若已有更高 build（内测号被正式
            // 反超但服务端 stable 元数据还没跟上），
            // 以正式为准，不把内测用户卡在旧包
            if let stable = try? await checkSource(),
               (Int(stable.build) ?? 0)
                   > (Int(betaInfo.build) ?? 0) {
                return await attachMirror(stable)
            }
            return betaInfo
        }
        let info = try await checkSource()
        let attached = await attachMirror(info)
        // 已切回 stable 且本机装的是内测包：正式源
        // 低 build 即回滚包，明示降级提示装回；
        // 普通正式用户低版本永不走这条
        if case .notEntitled = beta,
           betaInstalledBuild == currentBuild,
           !currentBuild.isEmpty,
           (Int(attached.build) ?? 0)
               < (Int(currentBuild) ?? 0) {
            var rollback = attached
            rollback.isRollback = true
            return rollback
        }
        return attached
    }

    /// 本机曾装过的内测 build（下载校验通过时记）；
    /// 切回 stable 后靠它判定回滚，装回正式即清
    private static var betaInstalledBuild: String {
        get {
            UserDefaults.standard.string(
                forKey: "lvguo.betaInstalledBuild") ?? ""
        }
        set {
            UserDefaults.standard.set(
                newValue, forKey: "lvguo.betaInstalledBuild")
        }
    }

    private enum BetaChannel {
        case beta(AppUpdateInfo)
        /// 已登录且服务端明确非内测（切回 stable）
        case notEntitled
        /// 未登录/失败/无内测新包：走正式链
        case unknown
    }

    /// 查内测清单：仅 channel=beta 且 betaEntitled
    /// 且内测 build 高于当前才回包；非内测响应里
    /// 本就不含内测信息，这里再 fail-closed 复核
    /// 直链主机=账号端点、https、size/sha256 齐全
    private static func checkBetaChannel() async -> BetaChannel {
        let store = OwnAccountStore.shared
        guard await store.isLoggedIn else { return .unknown }
        guard let dict = try? await store.betaUpdateManifest(
                platform: "ios") else { return .unknown }
        let entitled = dict["betaEntitled"] as? Bool ?? false
        guard entitled else { return .notEntitled }
        guard dict["channel"] as? String == "beta",
              let pkg = dict["package"] as? [String: Any],
              let build = pkg["build"] as? Int,
              build > (Int(currentBuild) ?? 0),
              let version = pkg["version"] as? String,
              !version.isEmpty,
              let size = pkg["size"] as? Int, size > 0,
              let sha = (pkg["sha256"] as? String)?.lowercased(),
              sha.count == 64,
              sha.allSatisfy({ $0.isHexDigit }),
              let rawURL = pkg["downloadUrl"] as? String,
              !rawURL.isEmpty
        else { return .unknown }
        let base = await store.updateEndpointBase
        let resolved = rawURL.hasPrefix("https://")
            ? rawURL
            : base.trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
                + (rawURL.hasPrefix("/") ? rawURL : "/" + rawURL)
        guard let url = URL(string: resolved),
              url.scheme == "https",
              url.host == URL(string: base)?.host
        else { return .unknown }
        return .beta(AppUpdateInfo(
            version: version, build: String(build),
            downloadURL: resolved, size: size,
            deltaFromBuild: nil, deltaURL: nil,
            deltaSHA256: nil, deltaSize: 0,
            mirrorURL: nil, mirrorSHA256: sha,
            isBeta: true, isRollback: false))
    }

    /// 唤醒镜像（免费机空闲会睡）+ 读清单：iOS 包
    /// size 与源条目一致才把镜像直链和 sha256 挂上。
    /// 镜像睡不醒/读不到/还没同步到这一版都原样
    /// 返回，下载自然走原线路，不挡检查结果
    private static func attachMirror(
        _ info: AppUpdateInfo
    ) async -> AppUpdateInfo {
        guard info.size > 0 else { return info }
        await wakeMirror()
        let bust = Int(Date().timeIntervalSince1970)
        guard let target = URL(
            string: "\(enzonicBase)/manifest?t=\(bust)")
        else { return info }
        var request = URLRequest(url: target)
        request.timeoutInterval = 6
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(
            "no-cache", forHTTPHeaderField: "Cache-Control")
        let session = ProxySettings.makeSession(ephemeral: true)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(
                for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 64 * 1024,
              let root = try? JSONSerialization.jsonObject(
                with: data) as? [String: Any],
              let pkg = (root["packages"] as? [String: Any])?["ios"]
                as? [String: Any],
              pkg["file"] as? String == enzonicIOSFile,
              pkg["size"] as? Int == info.size,
              let sha = (pkg["sha256"] as? String)?.lowercased(),
              sha.count == 64,
              sha.allSatisfy({ $0.isHexDigit })
        else { return info }
        var updated = info
        // ?v=<sha 前 12 位> 破 CDN 缓存：稳定名带
        // 4 小时缓存，实测清单新了文件还能 HIT 到
        // 旧包；内容指纹让每版都是新缓存键
        updated.mirrorURL = "\(enzonicBase)/files/"
            + "\(enzonicIOSFile)?v=\(sha.prefix(12))"
        updated.mirrorSHA256 = sha
        return updated
    }

    private static func wakeMirror() async {
        guard let target = URL(string: "\(enzonicBase)/health")
        else { return }
        var request = URLRequest(url: target)
        request.timeoutInterval = 8
        let session = ProxySettings.makeSession(ephemeral: true)
        defer { session.invalidateAndCancel() }
        _ = try? await session.data(for: request)
    }

    private static func checkSource() async throws -> AppUpdateInfo {
        let bust = "?t=\(Int(Date().timeIntervalSince1970))"
        let urls = [sourceURL + bust]
            + mirrorPrefixes.map { $0 + sourceURL + bust }
        return try await withThrowingTaskGroup(
            of: Result<AppUpdateInfo, Error>?.self
        ) { group in
            for url in urls {
                group.addTask {
                    do { return .success(try await fetchInfo(url)) }
                    catch { return .failure(error) }
                }
            }
            var pending = urls.count
            var best: AppUpdateInfo?
            var lastError: Error?
            while pending > 0, let result = try await group.next() {
                guard let result else {
                    if let best {
                        group.cancelAll()
                        return best
                    }
                    continue
                }
                pending -= 1
                switch result {
                case .success(let info):
                    if best == nil {
                        group.addTask {
                            try? await Task.sleep(
                                nanoseconds: 2_500_000_000)
                            return nil
                        }
                    }
                    if let current = best {
                        let newBuild = Int(info.build) ?? 0
                        let oldBuild = Int(current.build) ?? 0
                        if newBuild > oldBuild
                            || (newBuild == oldBuild
                                && info.version.compare(
                                    current.version,
                                    options: .numeric)
                                    == .orderedDescending) {
                            best = info
                        }
                    } else {
                        best = info
                    }
                    if pending == 0, let best {
                        group.cancelAll()
                        return best
                    }
                case .failure(let error):
                    if !(error is CancellationError) {
                        lastError = error
                    }
                }
            }
            if let best { return best }
            if Task.isCancelled { throw CancellationError() }
            throw lastError ?? UpdateError.message("检查更新失败")
        }
    }

    private static func fetchInfo(_ url: String) async throws
        -> AppUpdateInfo {
        guard let target = URL(string: url) else {
            throw UpdateError.message("更新源地址无效")
        }
        var request = URLRequest(url: target)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        // 走代理设置（旧版 shared 会话绕过手动/直连）
        let session = ProxySettings.makeSession(ephemeral: true)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 512 * 1024,
              let root = try JSONSerialization.jsonObject(
                with: data) as? [String: Any],
              let apps = root["apps"] as? [[String: Any]],
              let versions = apps.first?["versions"]
                as? [[String: Any]],
              let latest = versions.first,
              let version = latest["version"] as? String,
              let download = latest["downloadURL"] as? String
        else { throw UpdateError.message("更新源响应无效") }
        let delta = latest["delta"] as? [String: Any]
        return AppUpdateInfo(
            version: version,
            build: latest["buildVersion"] as? String ?? "",
            downloadURL: download,
            size: latest["size"] as? Int ?? 0,
            deltaFromBuild: delta?["fromBuild"] as? String,
            deltaURL: delta?["url"] as? String,
            deltaSHA256: (delta?["sha256"] as? String)?
                .lowercased(),
            deltaSize: delta?["size"] as? Int ?? 0,
            mirrorURL: nil, mirrorSHA256: nil)
    }

    static func isNewer(_ info: AppUpdateInfo) -> Bool {
        let new = Int(info.build) ?? 0
        let current = Int(currentBuild) ?? 0
        if new != current { return new > current }
        return info.version.compare(
            currentVersion, options: .numeric) == .orderedDescending
    }

    /// 全量直链（Enzonic 镜像优先），应用内下载
    /// 全线失败后开浏览器兜底用
    static func fullDownloadURL(_ info: AppUpdateInfo) -> URL? {
        if let mirror = info.mirrorURL,
           let url = URL(string: mirror) {
            return url
        }
        return candidates(info.downloadURL).first.flatMap(URL.init)
    }

    /// 全量包应用内下载：Enzonic 镜像单线主线（总
    /// 带宽约 17Mbps、多线程无增益），失败/超时/
    /// 校验不过逐条切原 gh-proxy 与 GitHub 直连。
    /// 每条线下完都验 size，有清单 sha256 时连哈希
    /// 一起验（同一份文件，哪条线下都该对上）；旧版
    /// 直接把直链甩给浏览器，下错下坏都不知道。
    /// 成功返回 .ipa 临时文件，调用方弹分享交
    /// SideStore 覆盖安装
    static func downloadFullIPA(
        _ info: AppUpdateInfo,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        var info = info
        var authHeaders: [String: String] = [:]
        if info.isBeta {
            // 签名直链短时有效（10 分钟）且绑定账号：
            // 下载前刷新清单拿新链，下载带账号 token；
            // 内测包绝不走 gh-proxy/镜像等公开线路
            guard case .beta(let fresh) = await checkBetaChannel(),
                  fresh.build == info.build else {
                throw UpdateError.message(
                    "内测包链接已失效，请重新检查更新")
            }
            info = fresh
            let token = OwnSyncKeychain.readToken()
            guard !token.isEmpty else {
                throw UpdateError.message(
                    "登录已过期，请重新登录后再下载内测包")
            }
            authHeaders["Authorization"] = "Bearer \(token)"
        }
        var routes: [(label: String, url: String)] = []
        if info.isBeta {
            routes.append(("内测直链", info.downloadURL))
        } else if let mirror = info.mirrorURL {
            await wakeMirror()
            routes.append(("镜像", mirror))
        }
        if !info.isBeta {
            routes += candidates(info.downloadURL).map {
                ("备用线路", $0)
            }
        }
        let cap = info.size > 0 ? info.size : 256 << 20
        var lastError: Error?
        for route in routes {
            try Task.checkCancellation()
            guard let url = URL(string: route.url) else { continue }
            do {
                progress("下载全量包（\(route.label)）… 0%")
                let file = try await DeltaDownloader.download(
                    url: url, cap: cap, label: "全量包",
                    headers: authHeaders,
                    progress: { fraction in
                        progress(
                            "下载全量包（\(route.label)）… "
                                + "\(Int(fraction * 100))%")
                    })
                do {
                    progress("校验全量包…")
                    let size = (try? file.resourceValues(
                        forKeys: [.fileSizeKey]))?.fileSize ?? -1
                    if info.size > 0, size != info.size {
                        throw UpdateError.message(
                            "全量包大小不对（\(size)/\(info.size)）")
                    }
                    if let expected = info.mirrorSHA256,
                       try sha256Hex(fileAt: file) != expected {
                        throw UpdateError.message(
                            "全量包校验失败")
                    }
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    throw error
                }
                // 分享给 SideStore 要认 .ipa 扩展名
                let target = FileManager.default
                    .temporaryDirectory
                    .appendingPathComponent(
                        "lvguo-\(info.version)-\(info.build)"
                            + "-ios-unsigned.ipa")
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(
                    at: file, to: target)
                if info.isBeta {
                    betaInstalledBuild = info.build
                } else if info.isRollback {
                    betaInstalledBuild = ""
                }
                return target
            } catch is CancellationError {
                throw CancellationError()
            } catch { lastError = error }
        }
        throw lastError ?? UpdateError.message("全量包下载失败")
    }

    /// 增量：流式下载差分包到文件（带进度/上限/
    /// 可取消）→ 流式校验 → 后台解压合并。旧版
    /// 整包 Data 进内存、主线程同步合并冻屏且
    /// 无进度无取消。任一步失败抛错回落全量
    static func downloadDeltaIPA(
        _ info: AppUpdateInfo,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        guard info.hasDelta, let deltaURL = info.deltaURL,
              info.deltaFromBuild == currentBuild else {
            throw UpdateError.message("无匹配当前版本的增量包")
        }
        // 上限：清单给了大小按 2 倍封顶（防镜像回
        // 超大响应吃满磁盘），没给按 128MB
        let cap = info.deltaSize > 0
            ? max(info.deltaSize * 2, 1 << 20) : 128 << 20
        var zipFile: URL?
        var lastError: Error?
        for candidate in candidates(deltaURL) {
            try Task.checkCancellation()
            guard let url = URL(string: candidate) else { continue }
            do {
                progress("下载增量包… 0%")
                zipFile = try await DeltaDownloader.download(
                    url: url, cap: cap,
                    progress: { fraction in
                        progress(
                            "下载增量包… \(Int(fraction * 100))%")
                    })
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch { lastError = error }
        }
        guard let zipFile else {
            throw lastError ?? UpdateError.message("增量包下载失败")
        }
        defer { try? FileManager.default.removeItem(at: zipFile) }
        progress("校验增量包…")
        // 校验+解压+合并全在后台任务，主线程只收
        // 进度文案；取消在文件间隙响应
        return try await Task.detached(priority: .userInitiated) {
            guard try sha256Hex(fileAt: zipFile)
                    == info.deltaSHA256 else {
                throw UpdateError.message("增量包校验失败")
            }
            let zipData = try Data(contentsOf: zipFile)
            let archive = try ZipArchive(data: zipData)
            guard let manifestEntry = archive.entries.first(
                where: { $0.name == "delta.json" }),
                  let manifest = try JSONSerialization.jsonObject(
                    with: archive.extract(
                        manifestEntry, limit: 1 << 20))
                    as? [String: Any],
                  manifest["fromBuild"] as? String == currentBuild,
                  manifest["toBuild"] as? String == info.build
            else { throw UpdateError.message("增量包清单无效") }

            var replacements: [String: Replacement] = [:]
            let files = manifest["files"] as? [[String: Any]] ?? []
            for (index, file) in files.enumerated() {
                try Task.checkCancellation()
                guard let path = file["path"] as? String,
                      path.hasPrefix("Payload/"),
                      !path.contains(".."),
                      let entry = archive.entries.first(
                        where: { $0.name == path })
                else { throw UpdateError.message("增量包文件缺失") }
                // 单文件解压上限 256MB，防 zip 炸弹
                let data = try archive.extract(
                    entry, limit: 256 << 20)
                if let expected = (file["sha256"] as? String)?
                    .lowercased(),
                   CryptoUtils.sha256Hex(data) != expected {
                    throw UpdateError.message("增量文件校验失败")
                }
                // 可执行位：清单 mode/executable 优先，
                // 否则合并时按本机同路径文件权限继承
                let mode = (file["mode"] as? NSNumber)?.intValue
                let executable = (file["executable"] as? Bool)
                    ?? mode.map { $0 & 0o111 != 0 }
                replacements[path] = Replacement(
                    data: data, executable: executable)
                if index % 16 == 0 {
                    progress(
                        "解压增量包… \(index + 1)/\(files.count)")
                }
            }
            let deleted = Set(
                (manifest["deleted"] as? [String] ?? [])
                    .filter {
                        $0.hasPrefix("Payload/")
                            && !$0.contains("..")
                    })
            progress("合并安装包…")
            return try mergeIPA(
                info: info, replacements: replacements,
                deleted: deleted, progress: progress)
        }.value
    }

    private struct Replacement {
        var data: Data
        var executable: Bool?
    }

    /// 本机 .app + 差分变更 → 未签名 IPA（store 写出，
    /// 去旧签名，SideStore 重签）。流式写文件不整包进内存。
    private static func mergeIPA(
        info: AppUpdateInfo,
        replacements: [String: Replacement],
        deleted: Set<String>,
        progress: @escaping @Sendable (String) -> Void
    ) throws -> URL {
        let bundleURL = Bundle.main.bundleURL
        let appName = bundleURL.lastPathComponent
        let prefix = "Payload/\(appName)/"
        let fm = FileManager.default
        let output = fm.temporaryDirectory.appendingPathComponent(
            "lvguo-\(info.version)-ios-unsigned.ipa")
        try? fm.removeItem(at: output)
        fm.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var writer = StreamingZipWriter(handle: handle)

        var written = Set<String>()
        var mergedCount = 0
        let enumerator = fm.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.isRegularFileKey])
        while let fileURL = enumerator?.nextObject() as? URL {
            let relative = String(
                fileURL.path.dropFirst(bundleURL.path.count + 1))
            if relative.hasPrefix("_CodeSignature/")
                || relative.hasPrefix("SC_Info/")
                || relative == "embedded.mobileprovision"
                || relative.contains("/_CodeSignature/") {
                continue
            }
            let path = prefix + relative
            if deleted.contains(path) { continue }
            let isFile = (try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey]))?.isRegularFile
            guard isFile == true else { continue }
            if let replacement = replacements[path] {
                // 替换文件继承本机同路径可执行位：
                // 旧版一律 0644，主程序/框架二进制被
                // 增量替换后丢 +x，SideStore 签完也
                // 起不来。清单给了 executable 以清单
                // 为准，没给读本机权限
                let attrs = try? fm.attributesOfItem(
                    atPath: fileURL.path)
                let permissions = (attrs?[.posixPermissions]
                    as? NSNumber)?.intValue ?? 0o644
                try writer.add(
                    name: path, data: replacement.data,
                    executable: replacement.executable
                        ?? (permissions & 0o111 != 0))
            } else {
                try writer.add(name: path, fileURL: fileURL)
            }
            written.insert(path)
            mergedCount += 1
            if mergedCount % 32 == 0 {
                if Task.isCancelled {
                    throw CancellationError()
                }
                progress("合并安装包… 已处理 \(mergedCount) 个文件")
            }
        }
        for (path, replacement) in replacements
        where !written.contains(path) {
            try Task.checkCancellation()
            // 新增文件：清单没给可执行位时，无扩展名
            // 的 .app/.framework 主二进制按可执行写
            let isMainBinary = path.contains(".app/")
                && !path.split(separator: "/").last!
                    .contains(".")
            try writer.add(
                name: path, data: replacement.data,
                executable: replacement.executable
                    ?? isMainBinary)
        }
        try writer.finish()
        return output
    }

    private static func sha256Hex(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20),
              !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return CryptoUtils.hexLower(Array(hasher.finalize()))
    }

    enum UpdateError: Error, LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let text): return text }
        }
    }
}

/// 流式 ZIP 写出（store）：逐文件写，不整包驻内存；
/// 可执行位按原文件权限写 external attrs。
private struct StreamingZipWriter {
    let handle: FileHandle
    private var central = Data()
    private var count = 0
    private var offset: UInt64 = 0

    init(handle: FileHandle) { self.handle = handle }

    mutating func add(
        name: String, data: Data, executable: Bool = false
    ) throws {
        let handle = self.handle
        try writeEntry(name: name, size: data.count,
                       crc: Self.crc32(data) ^ 0xFFFF_FFFF,
                       executable: executable) {
            try handle.write(contentsOf: data)
        }
    }

    mutating func add(name: String, fileURL: URL) throws {
        let attrs = try FileManager.default
            .attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let permissions = (attrs[.posixPermissions] as? NSNumber)?
            .intValue ?? 0o644
        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }
        var crc: UInt32 = 0xFFFF_FFFF
        while let chunk = try reader.read(upToCount: 1 << 20),
              !chunk.isEmpty {
            crc = Self.crc32(chunk, seed: crc)
        }
        try reader.seek(toOffset: 0)
        let handle = self.handle
        try writeEntry(
            name: name, size: size, crc: crc ^ 0xFFFF_FFFF,
            executable: permissions & 0o111 != 0) {
            while let chunk = try reader.read(upToCount: 1 << 20),
                  !chunk.isEmpty {
                try handle.write(contentsOf: chunk)
            }
        }
    }

    private mutating func writeEntry(
        name: String, size: Int, crc: UInt32,
        executable: Bool, body: () throws -> Void
    ) throws {
        let nameBytes = [UInt8](name.utf8)
        var local = Data()
        local.appendLE32(0x0403_4b50)
        local.appendLE16(20)
        local.appendLE16(0x0800)
        local.appendLE16(0)
        local.appendLE16(0)
        local.appendLE16(0x21)
        local.appendLE32(crc)
        local.appendLE32(UInt32(size))
        local.appendLE32(UInt32(size))
        local.appendLE16(UInt16(nameBytes.count))
        local.appendLE16(0)
        local.append(contentsOf: nameBytes)
        try handle.write(contentsOf: local)
        try body()

        var record = Data()
        record.appendLE32(0x0201_4b50)
        record.appendLE16(0x0314)
        record.appendLE16(20)
        record.appendLE16(0x0800)
        record.appendLE16(0)
        record.appendLE16(0)
        record.appendLE16(0x21)
        record.appendLE32(crc)
        record.appendLE32(UInt32(size))
        record.appendLE32(UInt32(size))
        record.appendLE16(UInt16(nameBytes.count))
        record.appendLE16(0)
        record.appendLE16(0)
        record.appendLE16(0)
        record.appendLE16(0)
        record.appendLE32(
            UInt32(executable ? 0o100755 : 0o100644) << 16)
        record.appendLE32(UInt32(offset))
        record.append(contentsOf: nameBytes)
        central.append(record)
        offset += UInt64(local.count + size)
        count += 1
    }

    mutating func finish() throws {
        try handle.write(contentsOf: central)
        var end = Data()
        end.appendLE32(0x0605_4b50)
        end.appendLE16(0)
        end.appendLE16(0)
        end.appendLE16(UInt16(count))
        end.appendLE16(UInt16(count))
        end.appendLE32(UInt32(central.count))
        end.appendLE32(UInt32(offset))
        end.appendLE16(0)
        try handle.write(contentsOf: end)
    }

    private static let table: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = crc & 1 == 1
                ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1
        }
        return crc
    }

    static func crc32(_ data: Data, seed: UInt32 = 0xFFFF_FFFF)
        -> UInt32 {
        var crc = seed
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)]
                ^ (crc >> 8)
        }
        return crc
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }
    mutating func appendLE32(_ value: UInt32) {
        appendLE16(UInt16(value & 0xFFFF))
        appendLE16(UInt16(value >> 16))
    }
}

/// 增量包流式下载：落临时文件不整包进内存，
/// 进度按已写/预期字节回调，超上限即中止，
/// 调用方取消即终止会话。走代理设置会话
private final class DeltaDownloader: NSObject,
    URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var cap = 0
    var label = "增量包"
    private var finished = false
    private var progress: (@Sendable (Double) -> Void)?
    private var lastReported = -1
    private let lock = NSLock()

    static func download(
        url: URL, cap: Int, label: String = "增量包",
        headers: [String: String] = [:],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let downloader = DeltaDownloader()
        downloader.label = label
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                downloader.start(
                    url: url, cap: cap, headers: headers,
                    progress: progress,
                    continuation: cont)
            }
        } onCancel: {
            downloader.finish(with: .failure(CancellationError()))
        }
    }

    private func start(
        url: URL, cap: Int,
        headers: [String: String] = [:],
        progress: @escaping @Sendable (Double) -> Void,
        continuation: CheckedContinuation<URL, Error>
    ) {
        self.cap = cap
        self.progress = progress
        self.continuation = continuation
        let configuration = ProxySettings.sessionConfiguration()
        configuration.timeoutIntervalForRequest = 60
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(
            configuration: configuration, delegate: self,
            delegateQueue: queue)
        self.session = session
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        session.downloadTask(with: request).resume()
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        guard !finished, let continuation else {
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        let session = self.session
        self.session = nil
        lock.unlock()
        session?.invalidateAndCancel()
        switch result {
        case .success(let url):
            continuation.resume(returning: url)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > Int64(cap) {
            finish(with: .failure(AppUpdate.UpdateError.message(
                "\(label)超过大小上限")))
            return
        }
        guard totalBytesExpectedToWrite > 0 else { return }
        let percent = Int(
            Double(totalBytesWritten)
                / Double(totalBytesExpectedToWrite) * 100)
        // 每 2% 回报一次，不刷主线程
        if percent >= lastReported + 2 || percent == 100 {
            lastReported = percent
            progress?(Double(percent) / 100)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           http.statusCode != 200 {
            finish(with: .failure(AppUpdate.UpdateError.message(
                "\(label)下载失败（HTTP \(http.statusCode)）")))
            return
        }
        // 回调内同步搬走临时文件，回调结束系统即删
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "lvguo-delta-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(
                at: location, to: target)
            finish(with: .success(target))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            finish(with: .failure(error))
        }
    }
}

import Combine
import SwiftUI
import UIKit
import UserNotifications

/// 启动/回前台自动检查更新（218）：旧版只有设置页
/// 手动「检查更新」，主人装了新版也不知道有更新。
/// 口径与安卓自动检查对齐：静默检查（失败/已最新
/// 只记日记不打扰）、有新版才弹提示、一键更新
/// （增量包匹配时下载合并后交 SideStore 分享，
/// 否则开镜像全量直链，覆盖安装不丢数据）。
/// 节流：冷启动延迟 8 秒查（不与首屏/首播抢带
/// 宽），回前台距上次检查满 1 小时才复查；同一
/// build 本次运行点过「稍后」不再弹（下次启动再
/// 提醒）。正在播放时不弹窗打断，延迟到停播后再弹
@MainActor
final class AppUpdateChecker: ObservableObject {
    static let shared = AppUpdateChecker()

    @Published var promptInfo: AppUpdateInfo?
    @Published var statusText: String?

    private var lastCheckAt: Date?
    private var checking = false
    private var updating = false
    private var dismissedBuild = ""
    private var deferredPromptTask: Task<Void, Never>?

    /// 冷启动检查：延迟 8 秒，避开首屏加载与首播
    func checkAfterLaunch() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            await self.autoCheck(reason: "启动", force: true)
        }
    }

    /// 回前台复查：距上次检查满 1 小时才查，
    /// 频繁切后台不反复打更新源
    func checkOnForeground() {
        Task { @MainActor in
            await self.autoCheck(reason: "回前台", force: false)
        }
    }

    private func autoCheck(reason: String, force: Bool) async {
        guard !checking, !updating, promptInfo == nil else { return }
        if !force, let last = lastCheckAt,
           Date().timeIntervalSince(last) < 3600 {
            return
        }
        checking = true
        defer { checking = false }
        lastCheckAt = Date()
        do {
            let info = try await AppUpdate.check()
            guard AppUpdate.isNewer(info) || info.isRollback else {
                DiaryStore.shared.add(
                    "检查更新（自动·\(reason)）当前 "
                        + "\(AppUpdate.currentVersion)"
                        + "(\(AppUpdate.currentBuild))：已是最新")
                return
            }
            DiaryStore.shared.add(
                "检查更新（自动·\(reason)）当前 "
                    + "\(AppUpdate.currentVersion)"
                    + "(\(AppUpdate.currentBuild))："
                    + (info.isBeta ? "有内测包 "
                        : info.isRollback ? "可回滚正式版 "
                        : "有新包 ")
                    + "\(info.version)(\(info.build))")
            guard Self.dismissKey(info) != dismissedBuild
            else { return }
            notifyUpdateIfEnabled(info)
            presentWhenIdle(info)
        } catch {
            DiaryStore.shared.add(
                "检查更新（自动·\(reason)）失败："
                    + error.localizedDescription)
        }
    }

    /// 系统通知投递（改动13）：推送设置主开关 +
    /// 系统通知开关都开且系统已授权时，检查到
    /// 新版发一条本地通知；同一通道+build 只
    /// 发一次（落盘记账），不反复打扰
    private func notifyUpdateIfEnabled(_ info: AppUpdateInfo) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "lvguo.push.enabled"),
              defaults.object(
                  forKey: "lvguo.push.announcement") == nil
                  || defaults.bool(
                      forKey: "lvguo.push.announcement")
        else { return }
        let key = Self.dismissKey(info)
        guard defaults.string(
            forKey: "lvguo.push.lastNotifiedBuild") != key
        else { return }
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional
                    || settings.authorizationStatus == .ephemeral
            else { return }
            let content = UNMutableNotificationContent()
            content.title = "绿果视频有新版本"
            content.body = (info.isBeta ? "内测版 " : "")
                + "\(info.version)（build \(info.build)）"
                + "已可更新，打开应用即可升级。"
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "lvguo-update-\(key)",
                content: content, trigger: nil)
            do {
                try await center.add(request)
                defaults.set(
                    key,
                    forKey: "lvguo.push.lastNotifiedBuild")
            } catch {
                DiaryStore.shared.add(
                    "系统通知投递失败："
                        + error.localizedDescription)
            }
        }
    }

    /// 播放中不弹窗：每 60 秒复看一次，停播/退页
    /// 后再弹；本次运行内最多等 30 分钟，等不到
    /// 就放弃（下次启动/回前台会再查）
    private func presentWhenIdle(_ info: AppUpdateInfo) {
        deferredPromptTask?.cancel()
        deferredPromptTask = Task { @MainActor in
            for _ in 0..<30 {
                if Task.isCancelled { return }
                if !PlaybackEngine.anyAudibleIntent {
                    if self.promptInfo == nil,
                       Self.dismissKey(info) != self.dismissedBuild {
                        self.promptInfo = info
                    }
                    return
                }
                try? await Task.sleep(
                    nanoseconds: 60_000_000_000)
            }
        }
    }

    func dismissPrompt() {
        if let info = promptInfo {
            dismissedBuild = Self.dismissKey(info)
        }
        promptInfo = nil
    }

    /// 忽略记录按通道+build 记：忽略内测包不误杀
    /// 同 build 正式包，反之亦然
    private static func dismissKey(
        _ info: AppUpdateInfo
    ) -> String {
        (info.isBeta ? "beta-" : info.isRollback
            ? "rollback-" : "stable-") + info.build
    }

    /// 一键更新：增量匹配就下载合并、弹分享交
    /// SideStore；增量缺失/失败回落镜像全量直链。
    /// 进度走 statusText 弹窗，不冻界面
    func startUpdate(_ info: AppUpdateInfo) {
        promptInfo = nil
        guard !updating else { return }
        let deltaReady = info.hasDelta
            && info.deltaFromBuild == AppUpdate.currentBuild
        updating = true
        statusText = deltaReady ? "下载增量包… 0%" : "下载全量包… 0%"
        Task { @MainActor in
            defer {
                self.updating = false
            }
            let report: @Sendable (String) -> Void = { status in
                Task { @MainActor in
                    // 用户点了「后台进行」后不再顶回弹窗
                    if AppUpdateChecker.shared.statusText != nil {
                        AppUpdateChecker.shared.statusText = status
                    }
                }
            }
            if deltaReady {
                do {
                    let url = try await AppUpdate.downloadDeltaIPA(
                        info, progress: report)
                    self.statusText = nil
                    DiaryStore.shared.add(
                        "自动更新：增量包已合并 "
                            + "\(info.version)(\(info.build))，"
                            + "交 SideStore 覆盖安装")
                    Self.presentShare(url)
                    return
                } catch {
                    DiaryStore.shared.add(
                        "自动更新：增量失败（"
                            + error.localizedDescription
                            + "），改下全量包")
                }
            }
            // 全量：镜像主线+原线路兜底，校验过了才
            // 交 SideStore；全线都失败才开浏览器直链
            do {
                let url = try await AppUpdate.downloadFullIPA(
                    info, progress: report)
                self.statusText = nil
                DiaryStore.shared.add(
                    "自动更新：全量包已下载校验 "
                        + "\(info.version)(\(info.build))，"
                        + "交 SideStore 覆盖安装")
                Self.presentShare(url)
            } catch {
                self.statusText = nil
                DiaryStore.shared.add(
                    "自动更新：全量下载全线失败（"
                        + error.localizedDescription
                        + "），开浏览器直链兜底")
                self.openFullDownload(info)
            }
        }
    }

    private func openFullDownload(_ info: AppUpdateInfo) {
        guard let url = AppUpdate.fullDownloadURL(info) else {
            return
        }
        UIApplication.shared.open(url)
    }

    private static func presentShare(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: { $0.isKeyWindow })?
                .rootViewController
        else { return }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        let sheet = UIActivityViewController(
            activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(
            x: top.view.bounds.midX, y: top.view.bounds.midY,
            width: 1, height: 1)
        top.present(sheet, animated: true)
    }
}

/// 自动更新两个弹窗（218）：独立 ViewModifier，
/// 不许内联进根视图长链——SwiftUI 类型检查会超时
/// （CI #327 双 macOS 都倒在这）。有新版才弹提示，
/// 增量下载进度弹窗可转后台
struct AppUpdateAlerts: ViewModifier {
    @ObservedObject var checker: AppUpdateChecker

    private var promptTitle: String {
        guard let info = checker.promptInfo else {
            return "发现新版本"
        }
        if info.isBeta {
            return "发现内测版 \(info.version)（\(info.build)）"
        }
        if info.isRollback {
            return "可回滚正式版 \(info.version)（\(info.build)）"
        }
        return "发现新版本 \(info.version)（\(info.build)）"
    }

    private var promptMessage: String {
        let base = "当前 " + AppUpdate.currentVersion + "（"
            + AppUpdate.currentBuild + "）。"
        guard let info = checker.promptInfo else {
            return base + "覆盖安装，数据与设置保留。"
        }
        if info.isBeta {
            return base + "这是按你的绿果账号推送的内测包，"
                + "下载校验后交 SideStore 手动覆盖安装"
                + "（去扩展包优先），数据与设置保留。"
        }
        if info.isRollback {
            return base + "你的账号已切回正式通道，这是"
                + "降级回滚：低版本覆盖若被 SideStore "
                + "拦截，需卸载后重装正式版，数据靠"
                + "绿果账号同步恢复。"
        }
        return base + "覆盖安装，数据与设置保留。"
    }

    func body(content: Content) -> some View {
        content
            .alert(promptTitle, isPresented: promptBinding) {
                Button(
                    checker.promptInfo?.isBeta == true
                        ? "下载内测包"
                        : checker.promptInfo?.isRollback == true
                            ? "下载正式版回滚" : "立即更新"
                ) {
                    if let info = checker.promptInfo {
                        checker.startUpdate(info)
                    }
                }
                Button("稍后", role: .cancel) {
                    checker.dismissPrompt()
                }
            } message: {
                Text(promptMessage)
            }
            .alert("正在更新", isPresented: statusBinding) {
                Button("后台进行", role: .cancel) {
                    checker.statusText = nil
                }
            } message: {
                Text(checker.statusText ?? "")
            }
    }

    private var promptBinding: Binding<Bool> {
        Binding(
            get: { checker.promptInfo != nil },
            set: { shown in
                if !shown { checker.dismissPrompt() }
            })
    }

    private var statusBinding: Binding<Bool> {
        Binding(
            get: { checker.statusText != nil },
            set: { shown in
                if !shown { checker.statusText = nil }
            })
    }
}
