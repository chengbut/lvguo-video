import AVFoundation
import Foundation
import Network

/// JSON 序列化小工具
func serializeJSON(_ value: Any) -> String {
    guard JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value),
          let text = String(data: data, encoding: .utf8) else { return "" }
    return text
}

/// IP 字面量主机证书放行（网飞猫配套）：这类源的直链
/// 是 https://IP:端口/…，证书签给域名、与 IP 对不上，
/// 系统默认校验必拒（URLSession -1202 / FFmpeg 证书
/// 错误），桌面实测须 curl -k / ffmpeg -tls_verify 0
/// 才通。放行口径钉死：只对 IP 字面量主机的
/// server-trust 挑战放行，域名主机一律走系统默认
/// 校验，不给任何源开全局免验口子。AVPlayer 自身
/// 无放行口，IP https 计划由 buildAsset 强制改走
/// 资源代理（本助手在代理侧放行）；软件内核直连
/// 播放列表时经 formatContextOptions tls_verify=0
/// 放行（见 SoftwarePlayerView.makeOptions）。
enum IPLiteralTLS {
    /// 主机是否为 IP 字面量（IPv4 四段十进制 /
    /// IPv6 含冒号的十六进制组；URL.host 已剥掉
    /// IPv6 的方括号）。域名（含数字开头）不算。
    static func isIPLiteralHost(_ host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        if host.contains(":") {
            // IPv6：只许十六进制、冒号与内嵌 IPv4 的点
            return host.allSatisfy {
                $0.isHexDigit || $0 == ":" || $0 == "."
            }
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3
                && part.allSatisfy { $0.isNumber }
                && (Int(part) ?? 256) <= 255
        }
    }

    static func isIPLiteralHTTPS(_ url: URL?) -> Bool {
        url?.scheme == "https" && isIPLiteralHost(url?.host)
    }

    /// URLSession 挑战统一处理：IP 字面量主机放行
    /// 其证书，其余（域名 / 非 server-trust）交回
    /// 系统默认。各取流 delegate 共用这一份口径。
    static func handle(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod
                == NSURLAuthenticationMethodServerTrust,
              isIPLiteralHost(space.host),
              let trust = space.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    /// 无自有 delegate 的会话（下载 HLS 分片会话）
    /// 挂这个共享 delegate，只做 IP 证书放行，
    /// 其余回调不实现、走系统默认。
    static let sharedDelegate = IPLiteralTLSDelegate()
}

final class IPLiteralTLSDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) -> Void
    ) {
        IPLiteralTLS.handle(challenge, completionHandler: completionHandler)
    }
}

/// 一个下载任务：站源集数。落盘形状自成一份
/// （downloads.json），文件放在 downloads/<id>/ 目录里。
struct DownloadJob: Identifiable {
    var id: String
    var title: String = ""
    var subtitle: String = ""           // 集号文本
    var fileName: String = ""           // 完成后的本地文件名（HLS 未合并时为 playlist.m3u8，合并后为 media.mp4）
    var isHLS: Bool = false
    /// 状态集对齐 Flutter DownloadJob：queued / downloading /
    /// converting（HLS 合并处理中）/ paused / completed / failed
    /// （Flutter 还有瞬态 removing，原生删除是本地同步操作，无此态）
    var state: String = "queued"
    /// 附加说明（如 HLS 合并失败后按分片形式保存的原因）
    var note: String = ""
    var bytes: Int64 = 0
    var total: Int64 = 0                // 未知为 0
    var hlsDone: Int = 0
    var hlsTotal: Int = 0
    var error: String = ""
    var createdAt: Date = Date()
    // 站源重取址信息
    var moduleId: String = ""
    var dramaJSON: String = ""
    var chapterJSON: String = ""
    var episodeIndex: Int = 0
    var episodeTotal: Int = 0
    // 已解析地址（首次入队时解析，作兜底）
    var resolvedURL: String = ""
    var resolvedHeadersJSON: String = ""
    /// 按站源分类保存时的子目录名（模块 id）；
    /// 空 = 直接放在 downloads 根下（旧任务与未开启分类时）
    var sourceGroup: String = ""
    /// 规则命名算出的保存名（不含扩展名，修复轮 11 第 10 项）：
    /// 站源集数为「剧名-第X季-第X集」/「剧名-第X集」；
    /// 空 = 按旧规则（直链尾名 / HLS 的 media.mp4）。
    /// 最终文件名 = saveBase + 实际扩展名，
    /// 在 applyResolved / convertHLS 落定时拼
    var saveBase: String = ""

    var progress: Double {
        if state == "completed" { return 1 }
        if isHLS, hlsTotal > 0 { return Double(hlsDone) / Double(hlsTotal) }
        if total > 0 { return min(1, Double(bytes) / Double(total)) }
        return 0
    }

    var stateLabel: String {
        // 文案逐项对齐 Flutter models.dart 的 stateLabel
        switch state {
        case "queued": return "等待下载"
        case "downloading": return "正在下载"
        case "converting": return "正在处理"
        case "paused": return "已暂停"
        case "completed": return "已下载"
        case "failed": return "下载失败"
        default: return "等待更新"
        }
    }

    func toJSON() -> [String: Any] {
        [
            "id": id, "title": title, "subtitle": subtitle,
            "fileName": fileName, "isHLS": isHLS, "state": state,
            "note": note,
            "bytes": bytes, "total": total,
            "hlsDone": hlsDone, "hlsTotal": hlsTotal,
            "error": error, "createdAt": AppData.isoString(createdAt),
            "moduleId": moduleId, "dramaJSON": dramaJSON,
            "chapterJSON": chapterJSON, "episodeIndex": episodeIndex,
            "episodeTotal": episodeTotal,
            "resolvedURL": resolvedURL, "resolvedHeadersJSON": resolvedHeadersJSON,
            "sourceGroup": sourceGroup, "saveBase": saveBase,
        ]
    }

    static func fromJSON(_ dict: [String: Any]) -> DownloadJob? {
        var job = DownloadJob(id: JSON.dictString(dict["id"]))
        guard !job.id.isEmpty else { return nil }
        job.title = JSON.dictString(dict["title"])
        job.subtitle = JSON.dictString(dict["subtitle"])
        job.fileName = JSON.dictString(dict["fileName"])
        job.isHLS = JSON.dictBool(dict["isHLS"])
        job.note = JSON.dictString(dict["note"])
        job.state = JSON.dictString(dict["state"])
        if job.state == "downloading" || job.state == "converting" {
            job.state = "queued"  // 重启后重新排队（合并会重跑）
        }
        job.bytes = JSON.dictInt64(dict["bytes"])
        job.total = JSON.dictInt64(dict["total"])
        job.hlsDone = JSON.dictInt(dict["hlsDone"])
        job.hlsTotal = JSON.dictInt(dict["hlsTotal"])
        job.error = JSON.dictString(dict["error"])
        job.createdAt = AppData.parseISODate(dict["createdAt"]) ?? Date()
        job.moduleId = JSON.dictString(dict["moduleId"])
        job.dramaJSON = JSON.dictString(dict["dramaJSON"])
        job.chapterJSON = JSON.dictString(dict["chapterJSON"])
        job.episodeIndex = JSON.dictInt(dict["episodeIndex"])
        job.episodeTotal = JSON.dictInt(dict["episodeTotal"])
        job.resolvedURL = JSON.dictString(dict["resolvedURL"])
        job.resolvedHeadersJSON = JSON.dictString(dict["resolvedHeadersJSON"])
        job.sourceGroup = JSON.dictString(dict["sourceGroup"])
        job.saveBase = JSON.dictString(dict["saveBase"])
        return job
    }
}

/// 用户暂停信号：run 收尾时据此把任务转 paused 而不是 failed
struct DownloadPausedError: Error {}

/// 下载错误：文案直接展示给用户。
struct DownloadFailure: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// 下载管理：按资源设置的并发数执行（默认 2），进度落盘，
/// 失败可重试（站源重试会重新走 resolveMedia 取址，凭据
/// 过期也能自愈）。仅 Wi-Fi 打开时蜂窝网络下不启动新任务、
/// 单个请求也禁止走蜂窝。
@MainActor
final class DownloadManager: ObservableObject {
    @Published private(set) var jobs: [DownloadJob] = []

    private(set) var downloadsDirectory: URL
    private let jobsFile: URL
    /// 自定义下载文件夹的 security-scoped 访问句柄
    /// （修复轮 11 第 9 项）：进程内保持 start 状态，
    /// 下载才能往用户自选文件夹里写。换选文件夹时旧
    /// 访问不立即释放——迁移还要从旧目录复制文件，
    /// 先停访问会让复制读不到；统一在切回内置位置
    /// 时释放（endAccessingCustomFolder）
    private var accessedFolderURLs: [URL] = []
    /// 自定义文件夹书签失效、已回落默认位置（存储页
    /// 据此显示提示，不静默）
    private(set) var customFolderFallback = false
    /// 正在跑的任务集合（并发泵）：pump 按 downloadConcurrency 上限补位
    private var runningIds: Set<String> = []
    private var runTasks: [String: Task<Void, Never>] = [:]
    /// 被用户暂停的在跑任务：run 收尾时据此转 paused 而不是 failed
    private var pauseRequested: Set<String> = []
    /// 资源设置 / 下载偏好（App 启动时 installSettings 注入）
    private(set) var resourceSettings: ResourceSettingsStore?
    private(set) var downloadPreferences: DownloadPreferencesStore?
    /// 当前网络是否走 Wi-Fi（NWPathMonitor 维护，未知时 nil）
    private let pathMonitor = NWPathMonitor()
    private var pathIsWiFi: Bool?
    private lazy var sessionDelegate = DownloadSessionDelegate(manager: self)
    private var cachedSession: URLSession?
    private var cachedSessionGeneration = -1

    /// 直链下载会话跟随代理代次重建（旧版 lazy
    /// 一次建死，改代理后直链下载仍走旧代理；
    /// HLS 路径已按模块+代次建会话）。旧会话
    /// finishTasks 不打断在途下载
    private var session: URLSession {
        let generation = ProxySettings.generation
        if let cachedSession,
           cachedSessionGeneration == generation {
            return cachedSession
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        ProxySettings.configure(
            config, effective: ProxySettings.effective(forModule: nil)
        )
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let created = URLSession(
            configuration: config, delegate: sessionDelegate,
            delegateQueue: queue)
        cachedSession?.finishTasksAndInvalidate()
        cachedSession = created
        cachedSessionGeneration = generation
        return created
    }

    /// 站源重新取址（App 启动时 installResolvers 注入）
    var stationResolver: ((DownloadJob) async -> (url: String, headers: [String: String])?)?

    init(dataDirectory: URL) {
        // 下载位置（存储页可改）：support 应用内部 / documents
        // 文件 App 可见 / custom 用户自选文件夹（security-scoped
        // 书签，修复轮 11 第 9 项），落盘在 resource-settings.json，
        // init 时直读
        let resourceDict = AppData.readJSONDictionary(
            dataDirectory.appendingPathComponent("resource-settings.json")
        ) ?? [:]
        let locationRaw = JSON.dictString(resourceDict["downloadsLocation"])
        let base: URL
        if locationRaw == "custom",
           let resolved = ResourceSettingsStore.resolveDownloadsFolder(
               bookmarkBase64: JSON.dictString(
                   resourceDict["downloadsFolderBookmark"]
               )
           ) {
            base = resolved.url
            accessedFolderURLs.append(resolved.url)
            _ = resolved.url.startAccessingSecurityScopedResource()
            if resolved.stale {
                DiaryStore.shared.add(
                    "自定义下载文件夹书签已过期，按解析出的地址继续使用（建议在存储页重新选择一次文件夹）"
                )
            }
        } else {
            if locationRaw == "custom" {
                // 书签失效/无权限：回落应用内部存储并留痕，
                // 存储页也会显示回落提示，不静默失败
                customFolderFallback = true
                DiaryStore.shared.add(
                    "自定义下载文件夹书签解析失败，已回落应用内部存储"
                )
            }
            let location = locationRaw == "documents" ? "documents" : "support"
            base = ResourceSettingsStore.downloadsBaseDirectory(
                dataDirectory: dataDirectory, location: location
            )
        }
        downloadsDirectory = base.appendingPathComponent("downloads")
        jobsFile = dataDirectory.appendingPathComponent("downloads.json")
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                guard let self, self.pathIsWiFi != wifi else { return }
                self.pathIsWiFi = wifi
                self.pump()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "lvguo.download.path"))
        try? FileManager.default.createDirectory(
            at: downloadsDirectory, withIntermediateDirectories: true
        )
        if let rows = AppData.readJSON(jobsFile) as? [Any] {
            jobs = rows
                .compactMap { ($0 as? [String: Any]).flatMap(DownloadJob.fromJSON) }
                .map { job -> DownloadJob in
                    // 上次进程退出时还在下的，重启后重新排队
                    var job = job
                    if job.state == "downloading" || job.state == "converting" {
                        job.state = "queued"
                    }
                    return job
                }
                .sorted { $0.createdAt > $1.createdAt }
        }
    }

    /// App 启动时注入取址器并启动泵：站源走模块 resolveMedia。
    func installResolvers(moduleStore: ModuleStore) {
        stationResolver = { job in
            guard let provider = moduleStore.provider(for: job.moduleId),
                  let dramaData = job.dramaJSON.data(using: .utf8),
                  let dramaDict = try? JSONSerialization.jsonObject(with: dramaData) as? [String: Any],
                  let chapterData = job.chapterJSON.data(using: .utf8),
                  let chapterDict = try? JSONSerialization.jsonObject(with: chapterData) as? [String: Any]
            else { return nil }
            let drama = DramaItem.parse(dramaDict, fallbackSource: job.moduleId)
            let chapter = ChapterItem.parse(chapterDict, index: job.episodeIndex)
            do {
                let plan = try await provider.resolveMedia(
                    drama: drama, chapter: chapter,
                    index: job.episodeIndex, total: job.episodeTotal
                )
                guard !plan.url.isEmpty else { return nil }
                return (plan.url, plan.headers)
            } catch {
                return nil
            }
        }
        pump()
    }

    func jobDirectory(_ id: String) -> URL {
        if let job = jobs.first(where: { $0.id == id }),
           !job.sourceGroup.isEmpty {
            return downloadsDirectory
                .appendingPathComponent(job.sourceGroup)
                .appendingPathComponent(id)
        }
        return downloadsDirectory.appendingPathComponent(id)
    }

    /// App 启动时注入资源设置与下载偏好（并发/画质/VIP/
    /// 分类保存都读它们，改完即生效）
    func installSettings(
        resourceSettings: ResourceSettingsStore,
        downloadPreferences: DownloadPreferencesStore
    ) {
        self.resourceSettings = resourceSettings
        self.downloadPreferences = downloadPreferences
    }

    /// 设置页改了并发/仅 Wi-Fi 后调用：重新补位排队任务
    func settingsChanged() {
        pump()
    }

    /// 存储页选定自定义文件夹后调用（修复轮 11 第 9 项）：
    /// 接管该文件夹的 security-scoped 访问——须先于
    /// relocateDownloads 调用，迁移与后续下载都靠它。
    /// 旧文件夹的访问保留到切回内置位置时统一释放
    /// （迁移要从旧目录复制，先停访问会复制失败）
    func beginAccessingCustomFolder(_ url: URL) {
        if !accessedFolderURLs.contains(url) {
            _ = url.startAccessingSecurityScopedResource()
            accessedFolderURLs.append(url)
        }
        customFolderFallback = false
    }

    /// 切回内置位置时释放全部自定义文件夹的访问
    func endAccessingCustomFolder() {
        for url in accessedFolderURLs {
            url.stopAccessingSecurityScopedResource()
        }
        accessedFolderURLs.removeAll()
    }

    /// 迁移下载目录（存储页「更改下载位置」）：有在跑任务时
    /// 拒绝（先暂停全部），其余整体搬目录并切换根路径。
    func relocateDownloads(toBase base: URL) throws {
        let target = base.appendingPathComponent("downloads")
        if target.standardizedFileURL == downloadsDirectory.standardizedFileURL {
            return
        }
        guard runningIds.isEmpty else {
            throw DownloadFailure("有正在下载的任务，请先暂停全部下载再迁移")
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: target, withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: downloadsDirectory.path) {
            for name in try fileManager.contentsOfDirectory(
                atPath: downloadsDirectory.path
            ) {
                let from = downloadsDirectory.appendingPathComponent(name)
                let to = target.appendingPathComponent(name)
                if fileManager.fileExists(atPath: to.path) {
                    try fileManager.removeItem(at: to)
                }
                try fileManager.moveItem(at: from, to: to)
            }
        }
        downloadsDirectory = target
    }

    func localFileURL(_ job: DownloadJob) -> URL? {
        guard job.state == "completed", !job.fileName.isEmpty else { return nil }
        let url = jobDirectory(job.id).appendingPathComponent(job.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - 入队

    /// 任务与剧目是否同剧：dramaJSON 的
    /// source/sourceId 对号，旧任务无 JSON 时
    /// 按标题兜底
    private static func sameDrama(
        _ job: DownloadJob, drama: DramaItem
    ) -> Bool {
        if let data = job.dramaJSON.data(using: .utf8),
           let dict = (try? JSONSerialization.jsonObject(
               with: data)) as? [String: Any] {
            let sourceId = JSON.dictString(dict["sourceId"])
            if !sourceId.isEmpty {
                return sourceId == drama.sourceId
            }
        }
        return job.title == drama.title
    }

    @discardableResult
    func enqueueStation(
        provider: ModuleProvider,
        drama: DramaItem,
        chapter: ChapterItem,
        index: Int,
        total: Int
    ) async throws -> DownloadJob {
        // 去重（181 合并核验）：同源同剧同集已有
        // 任务（排队/下载/暂停/完成）直接回已有
        // 任务，不重复 resolveMedia 打源、不下两
        // 份；失败任务允许重新入队重试
        if let existing = jobs.first(where: {
            $0.state != "failed"
                && $0.moduleId == provider.manifest.id
                && $0.episodeIndex == index
                && Self.sameDrama($0, drama: drama)
        }) {
            return existing
        }
        let plan = try await provider.resolveMedia(
            drama: drama, chapter: chapter, index: index, total: total
        )
        // 下载画质偏好（「我的 → 下载」的默认画质）：指定画质
        // 有对应变体就用它；没有时就近选（不高于指定的最高，
        // 全都更高时取最低）；0 = 自动，用模块的默认计划
        var chosenURL = plan.url
        var chosenHeaders = plan.headers
        var chosenKeyHex = plan.decryptionKeyHex
        if let wanted = downloadPreferences?.quality, wanted != 0 {
            // 按归一标准档选（build255 网飞猫）：
            // 线路 quality 是 q-v 编码，旧版按编
            // 码比会在指定 720 时选到末位线；
            // 同档多线认源序首条（极速蓝光）
            let usable = plan.variants.filter { !$0.url.isEmpty }
            let belowTier = usable.filter {
                $0.displayQuality > 0
                    && $0.displayQuality < wanted
            }.map(\.displayQuality).max()
            let aboveTier = usable.filter {
                $0.displayQuality > 0
            }.map(\.displayQuality).min()
            let pick = usable.first {
                $0.displayQuality == wanted
            } ?? belowTier.flatMap { tier in
                usable.first { $0.displayQuality == tier }
            } ?? aboveTier.flatMap { tier in
                usable.first { $0.displayQuality == tier }
            }
            if let pick {
                chosenURL = pick.url
                chosenHeaders = pick.headers
                chosenKeyHex = pick.decryptionKeyHex
            }
        }
        guard !chosenURL.isEmpty, URL(string: chosenURL) != nil else {
            throw DownloadFailure(
                plan.playlistText.isEmpty
                    ? "模块没有返回可下载地址"
                    : "模块只返回了播放列表文本，暂不支持下载"
            )
        }
        // 下载侧不做 CENC 解密（修复轮 14）：所选变体带
        // decryptionKeyHex 就是加密流，下下来也是播不了
        // 的加密文件——入队时直接拒绝并提示，不再静默
        // 产出坏文件。不带密钥的变体照常入队
        guard chosenKeyHex.isEmpty else {
            throw DownloadFailure("加密内容暂不支持下载")
        }
        var job = DownloadJob(id: Self.newId())
        job.title = drama.title
        job.subtitle = chapter.episodeLabel.isEmpty
            ? "第 \(index + 1) 集" : "第 \(chapter.episodeLabel) 集"
        job.moduleId = provider.manifest.id
        if resourceSettings?.downloadBySource == true {
            job.sourceGroup = Self.sanitizedGroup(provider.manifest.id)
        }
        job.saveBase = Self.episodeSaveBase(title: drama.title, chapter: chapter)
        job.dramaJSON = serializeJSON([
            "id": drama.id, "source": drama.source, "sourceId": drama.sourceId,
            "platform": drama.platform,
            "title": drama.title, "cover": drama.coverURL,
            "episodes": drama.totalEpisodes,
        ])
        job.chapterJSON = serializeJSON(chapter.raw)
        job.episodeIndex = index
        job.episodeTotal = total
        applyResolved(&job, url: chosenURL, headers: chosenHeaders)
        jobs.insert(job, at: 0)
        save()
        pump()
        return job
    }

    /// 分类子目录名清洗（模块 id 一般已安全，兜底处理）
    static func sanitizedGroup(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "_" : cleaned
    }

    /// 文件名清洗（修复轮 11 第 10 项）：路径分隔与
    /// Windows/macOS 非法字符一律换下划线，控制字符
    /// 去掉，首尾空白与点去掉，过长截断；清洗后为空
    /// 返回空串，交给调用方走回落链
    static func sanitizedFileBase(_ raw: String) -> String {
        var result = ""
        for character in raw {
            if "/\\:*?\"<>|".contains(character) {
                result.append("_")
            } else if character.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) {
                result.append(character)
            }
        }
        var cleaned = result.trimmingCharacters(
            in: CharacterSet(charactersIn: " .")
        )
        while cleaned.contains("__") {
            cleaned = cleaned.replacingOccurrences(of: "__", with: "_")
        }
        if cleaned.count > 120 {
            cleaned = String(cleaned.prefix(120))
        }
        return cleaned
    }

    /// 保存名规则（修复轮 11 第 10 项）：有剧名时
    /// 「剧名-第X季-第X集」（季号只在章节原始数据里
    /// 带 season 类字段时才有）/「剧名-第X集」；剧名
    /// 缺失回落集标题；再缺返回空串（调用方回落原
    /// 文件名规则）。集号用 episodeLabel（模块给的
    /// 集号文本，缺失时解析层已按序号兜底）
    static func episodeSaveBase(
        title: String, chapter: ChapterItem
    ) -> String {
        let cleanTitle = sanitizedFileBase(title)
        if !cleanTitle.isEmpty {
            var base = cleanTitle
            if let season = seasonText(chapter.raw), !season.isEmpty {
                base += "-第\(season)季"
            }
            base += "-第\(chapter.episodeLabel)集"
            return base
        }
        return sanitizedFileBase(chapter.title)
    }

    /// 季号提取：章节原始数据里的 season 类字段
    /// （数字或纯数字字符串）；没有返回 nil（大部分
    /// 短剧模块不带季信息，走无季形态）
    static func seasonText(_ raw: [String: Any]) -> String? {
        for key in ["season", "seasonNumber", "season_number", "seasonIndex"] {
            if let number = raw[key] as? NSNumber, number.doubleValue > 0 {
                return String(Int(number.doubleValue))
            }
            if let text = raw[key] as? String {
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty,
                   trimmed.allSatisfy({ $0.isNumber }) {
                    return trimmed
                }
            }
        }
        return nil
    }

    private func applyResolved(_ job: inout DownloadJob, url: String, headers: [String: String]) {
        job.resolvedURL = url
        job.resolvedHeadersJSON = serializeJSON(headers)
        job.isHLS = URL(string: url)?.pathExtension.lowercased() == "m3u8"
        if job.isHLS {
            job.fileName = "playlist.m3u8"
        } else if !job.saveBase.isEmpty {
            // 规则命名（修复轮 11 第 10 项）：名用规则名，
            // 扩展名沿用直链尾名的（无扩展名就不带）
            let ext = URL(string: url)?.pathExtension ?? ""
            job.fileName = ext.isEmpty ? job.saveBase : "\(job.saveBase).\(ext)"
        } else if job.fileName.isEmpty {
            job.fileName = URL(string: url)?.lastPathComponent ?? "video"
        }
    }

    // MARK: - 操作

    func retry(_ job: DownloadJob) {
        update(job.id) { target in
            target.state = "queued"
            target.error = ""
            target.note = ""
            target.bytes = 0
            target.hlsDone = 0
        }
        pump()
    }

    /// 暂停（对齐 Flutter 的 pause）：排队中的直接转 paused；
    /// 正在下的取消当前传输、转 paused（HLS 已落盘分片保留，
    /// 继续时跳过；普通文件重新下）。
    func pause(_ job: DownloadJob) {
        guard job.state == "queued" || job.state == "downloading" else { return }
        if job.state == "queued" {
            update(job.id) { $0.state = "paused" }
            return
        }
        pauseRequested.insert(job.id)
        sessionDelegate.cancelTask(jobId: job.id)
        runTasks[job.id]?.cancel()
    }

    /// 继续（对齐 Flutter 的 resume：paused/failed 都可继续）
    func resume(_ job: DownloadJob) {
        guard job.state == "paused" || job.state == "failed" else { return }
        update(job.id) { target in
            target.state = "queued"
            target.error = ""
        }
        pump()
    }

    func pauseAll() {
        // 批量操作只落盘一次（批次 D 去冗余）：旧版
        // 每个任务各 update+save 一遍全表
        var changed = false
        for job in jobs where job.state == "queued" || job.state == "downloading" {
            if job.state == "queued" {
                update(job.id, persist: false) { $0.state = "paused" }
            } else {
                pauseRequested.insert(job.id)
                sessionDelegate.cancelTask(jobId: job.id)
                runTasks[job.id]?.cancel()
            }
            changed = true
        }
        if changed { save() }
    }

    func resumeAll() {
        var changed = false
        for job in jobs where job.state == "paused" || job.state == "failed" {
            update(job.id, persist: false) { target in
                target.state = "queued"
                target.error = ""
            }
            changed = true
        }
        if changed {
            save()
            pump()
        }
    }

    /// 本地播放失败时的在线回退请求（站源重新取址），
    /// 供播放页的「改为在线播放」与恢复取址用
    func fallbackRequest(for job: DownloadJob) async -> PlaybackRequest? {
        if let stationResolver,
           let resolved = await stationResolver(job),
           let url = URL(string: resolved.url) {
            return PlaybackRequest(
                url: url, headers: resolved.headers,
                title: "\(job.title) \(job.subtitle)"
            )
        }
        return nil
    }

    func delete(_ job: DownloadJob) {
        sessionDelegate.cancel(jobId: job.id)
        sessionDelegate.cancelTask(jobId: job.id)
        pauseRequested.remove(job.id)
        runTasks[job.id]?.cancel()
        // 先取目录再摘除任务：jobDirectory 靠 jobs 里
        // 的 sourceGroup 拼路径，摘除后会拼错位置
        let directory = jobDirectory(job.id)
        jobs.removeAll { $0.id == job.id }
        // 删目录挪出主线程（批次 D）：已下载整集可能
        // 上 GB/上千分片，同步删会卡界面；任务已从
        // 列表摘除，后台删完即可
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: directory)
        }
        save()
        // 正在下的被删时，run 收尾会清 runningIds 并推进队列
    }

    // MARK: - 执行

    /// 仅 Wi-Fi 下载的闸门：打开且当前明确不在 Wi-Fi 上时
    /// 不启动新任务（已在跑的由单请求 allowsCellularAccess 约束）
    private var networkAllowsDownloads: Bool {
        !DownloadPolicy.wifiOnlyDownloads || (pathIsWiFi ?? true)
    }

    private func pump() {
        guard networkAllowsDownloads else { return }
        let limit = max(1, resourceSettings?.downloadConcurrency ?? 2)
        while runningIds.count < limit {
            guard let next = jobs.first(where: { $0.state == "queued" })
            else { return }
            runningIds.insert(next.id)
            update(next.id) { $0.state = "downloading"; $0.error = "" }
            runTasks[next.id] = Task { [weak self] in
                await self?.run(next.id)
            }
        }
    }

    private func run(_ jobId: String) async {
        guard let job = jobs.first(where: { $0.id == jobId }) else {
            runningIds.remove(jobId)
            runTasks.removeValue(forKey: jobId)
            pump()
            return
        }
        do {
            if job.isHLS {
                try await runHLS(job)
            } else {
                try await runDirect(job)
            }
            // HLS 下载完先合并为单文件（converting 态），再标完成
            if job.isHLS {
                await convertHLS(jobId)
            }
            pauseRequested.remove(jobId)
            update(jobId) { target in
                target.state = "completed"
                target.error = ""
                if target.total > 0 { target.bytes = target.total }
            }
        } catch {
            if pauseRequested.remove(jobId) != nil || error is DownloadPausedError {
                update(jobId) { target in
                    target.state = "paused"
                    target.error = ""
                }
            } else {
                update(jobId) { target in
                    target.state = "failed"
                    target.error = error.localizedDescription
                }
                DiaryStore.shared.add(
                    "下载失败：\(job.title) \(job.subtitle)："
                        + error.localizedDescription
                )
            }
        }
        runningIds.remove(jobId)
        runTasks.removeValue(forKey: jobId)
        pump()
    }

    /// HLS 合并为单文件（对齐 Flutter/Go 的合并形态）：用
    /// AVAssetExportSession 直通导出 media.mp4，成功后删分片
    /// 与播放列表。某些编码（如 AV1、AC-3 音频）直通导出会
    /// 失败——那种情况保留分片形式，原因写进 job.note 在
    /// 下载页透出（见 README 对齐表）。
    private func convertHLS(_ jobId: String) async {
        update(jobId) { $0.state = "converting" }
        let directory = jobDirectory(jobId)
        guard let playlistURL = LocalFileServer.shared.url(
            jobId: jobId, fileName: "playlist.m3u8", root: downloadsDirectory
        ) else {
            update(jobId) { $0.note = "本地播放服务启动失败，已按分片形式保存" }
            return
        }
        let asset = AVURLAsset(url: playlistURL)
        guard let exporter = AVAssetExportSession(
            asset: asset, presetName: AVAssetExportPresetPassthrough
        ) else {
            update(jobId) { $0.note = "无法创建合并导出，已按分片形式保存" }
            return
        }
        // 合并产物名（修复轮 11 第 10 项）：有规则名用
        // 规则名 + .mp4，没有沿用 media.mp4
        let saveBase = jobs.first(where: { $0.id == jobId })?.saveBase ?? ""
        let outputName = saveBase.isEmpty ? "media.mp4" : "\(saveBase).mp4"
        let output = directory.appendingPathComponent(outputName)
        try? FileManager.default.removeItem(at: output)
        do {
            try await exporter.export(to: output, as: .mp4)
            let size = (try? FileManager.default.attributesOfItem(
                atPath: output.path
            ))?[.size] as? Int64 ?? 0
            // 分片清理挪出主线程（批次 D）：上千分片
            // 同步逐个删会卡界面，合并产物已就绪
            Task.detached(priority: .utility) {
                for name in (try? FileManager.default
                    .contentsOfDirectory(atPath: directory.path)) ?? []
                where name != outputName {
                    try? FileManager.default.removeItem(
                        at: directory.appendingPathComponent(name)
                    )
                }
            }
            update(jobId) { target in
                target.fileName = outputName
                target.isHLS = false
                target.bytes = size
                target.note = ""
            }
        } catch {
            update(jobId) { target in
                target.note = "合并为单文件失败（\(error.localizedDescription)），已按分片形式保存"
            }
        }
    }

    /// 普通文件：URLSession 下载（带进度、带请求头）
    private func runDirect(_ job: DownloadJob) async throws {
        var current = job
        if current.resolvedURL.isEmpty {
            guard let resolver = stationResolver,
                  let resolved = await resolver(current) else {
                throw DownloadFailure("无法取得下载地址")
            }
            applyResolved(&current, url: resolved.url, headers: resolved.headers)
            update(current.id) { target in
                target.resolvedURL = current.resolvedURL
                target.resolvedHeadersJSON = current.resolvedHeadersJSON
                target.isHLS = current.isHLS
                target.fileName = current.fileName
            }
        }
        guard let url = URL(string: current.resolvedURL) else {
            throw DownloadFailure("下载地址无效")
        }
        var request = URLRequest(url: url)
        request.allowsCellularAccess = !DownloadPolicy.wifiOnlyDownloads
        for (key, value) in current.resolvedHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let directory = jobDirectory(job.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(
            current.fileName.isEmpty ? "video" : current.fileName
        )
        // 响应 Task 取消（批次 D 并发取消）：旧版只靠
        // pause/delete 主动 cancelTask，其它取消路径
        // 会让 continuation 一直挂着
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                sessionDelegate.register(
                    jobId: job.id,
                    destination: destination,
                    continuation: continuation
                )
                let task = session.downloadTask(with: request)
                sessionDelegate.attach(task: task, jobId: job.id)
                if Task.isCancelled {
                    task.cancel()
                }
                task.resume()
            }
        } onCancel: { [sessionDelegate] in
            sessionDelegate.cancelTask(jobId: job.id)
        }
    }

    /// HLS：拉播放列表 → （主列表选最高码率）→ 逐分片下载拼接
    /// 成本地目录（分片文件 + 改写后的 playlist.m3u8），播放走
    /// 本地 HTTP 服务（见 LocalFileServer）。
    private func runHLS(_ job: DownloadJob) async throws {
        var current = job
        // 站源重试时优先重新取址（凭据可能已过期）
        if let resolver = stationResolver,
           let resolved = await resolver(current) {
            applyResolved(&current, url: resolved.url, headers: resolved.headers)
            update(current.id) { target in
                target.resolvedURL = current.resolvedURL
                target.resolvedHeadersJSON = current.resolvedHeadersJSON
            }
        }
        guard let playlistURL = URL(string: current.resolvedURL) else {
            throw DownloadFailure("播放列表地址无效")
        }
        let headers = current.resolvedHeaders
        var playlist = try await fetchText(
            playlistURL, headers: headers, moduleId: job.moduleId
        )
        var mediaURL = playlistURL
        if playlist.contains("#EXT-X-STREAM-INF") {
            guard let variant = Self.pickVariant(playlist, base: playlistURL) else {
                throw DownloadFailure("播放列表里没有可用的清晰度")
            }
            mediaURL = variant
            playlist = try await fetchText(
                variant, headers: headers, moduleId: job.moduleId
            )
        }
        if playlist.contains("METHOD="), !playlist.contains("METHOD=NONE") {
            throw DownloadFailure("加密的播放列表暂不支持下载")
        }
        let directory = jobDirectory(job.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var rewrittenLines: [String] = []
        var segments: [(url: URL, fileName: String)] = []
        var segmentIndex = 0
        var initFileName: String?
        for rawLine in playlist.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-MAP:") {
                if let uri = Self.attributeValue(line, key: "URI"),
                   let initURL = URL(string: uri, relativeTo: mediaURL) {
                    initFileName = "init.mp4"
                    segments.append((initURL.absoluteURL, initFileName!))
                    rewrittenLines.append("#EXT-X-MAP:URI=\"\(initFileName!)\"")
                    continue
                }
            }
            if line.hasPrefix("#") || line.isEmpty {
                rewrittenLines.append(rawLine)
                continue
            }
            guard let segmentURL = URL(string: line, relativeTo: mediaURL) else {
                continue
            }
            segmentIndex += 1
            let ext = segmentURL.pathExtension.isEmpty ? "ts" : segmentURL.pathExtension
            let fileName = String(format: "seg-%05d.%@", segmentIndex, ext)
            segments.append((segmentURL.absoluteURL, fileName))
            rewrittenLines.append(fileName)
        }
        guard segmentIndex > 0 else {
            throw DownloadFailure("播放列表里没有分片")
        }
        // 分片数上限（批次 D）：正常整集远不及此，
        // 防畸形播放列表让下载无限跑下去
        guard segmentIndex <= 20000 else {
            throw DownloadFailure("播放列表分片过多")
        }
        // 断点续传：已完整落盘的分片先计数（分片都是原子写，
        // 存在且非空即完整），循环里直接跳过
        func existingSize(_ fileName: String) -> Int64 {
            let path = directory.appendingPathComponent(fileName).path
            let size = (try? FileManager.default.attributesOfItem(
                atPath: path
            ))?[.size] as? Int64 ?? 0
            return size
        }
        var done = 0
        var totalBytes: Int64 = 0
        for (_, fileName) in segments where fileName != initFileName {
            let size = existingSize(fileName)
            if size > 0 {
                done += 1
                totalBytes += size
            }
        }
        update(job.id) { target in
            target.hlsTotal = segmentIndex
            target.hlsDone = done
            target.bytes = totalBytes
        }
        for (url, fileName) in segments {
            if pauseRequested.contains(job.id) || Task.isCancelled {
                throw DownloadPausedError()
            }
            let destination = directory.appendingPathComponent(fileName)
            if existingSize(fileName) > 0 {
                continue
            }
            // 分片直接落盘不进内存（批次 D）：旧版
            // fetchData 整片读进 Data 再在主线程写盘，
            // 大分片既占内存又卡界面；download(for:)
            // 流式写临时文件，取消也随 Task 传播。
            // 落位仍走 .part 改名，半截分片不算已完成
            let temp = directory.appendingPathComponent(fileName + ".part")
            let written = try await downloadSegment(
                Self.request(url, headers: headers),
                moduleId: job.moduleId, to: temp
            )
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temp, to: destination)
            totalBytes += written
            if fileName != initFileName {
                done += 1
            }
            let snapshot = (done, totalBytes)
            update(job.id, persist: false) { target in
                target.hlsDone = snapshot.0
                target.bytes = snapshot.1
            }
        }
        try rewrittenLines.joined(separator: "\n")
            .write(to: directory.appendingPathComponent("playlist.m3u8"),
                   atomically: true, encoding: .utf8)
        update(job.id) { $0.fileName = "playlist.m3u8" }
    }

    private static func request(_ url: URL, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    /// HLS 拉取用的会话：按（代理 generation + 模块）缓存，
    /// 代理改动自动换新会话。
    private var dataSessions: [String: URLSession] = [:]

    private func dataSession(moduleId: String) -> URLSession {
        let key = "\(ProxySettings.generation)|\(moduleId)"
        if let existing = dataSessions[key] { return existing }
        // 旧代理代次的会话淘汰（批次 D 缓存上限）：
        // 旧版按 generation|module 无上限累积会话；
        // finishTasksAndInvalidate 让在跑请求收尾后
        // 自行释放，不打断正在下的分片
        let prefix = "\(ProxySettings.generation)|"
        for (oldKey, oldSession) in dataSessions
        where !oldKey.hasPrefix(prefix) {
            oldSession.finishTasksAndInvalidate()
            dataSessions[oldKey] = nil
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        ProxySettings.configure(
            config,
            effective: ProxySettings.effective(
                forModule: moduleId.isEmpty ? nil : moduleId
            )
        )
        // IP 字面量主机证书放行（网飞猫配套）：
        // HLS 分片可能是 https://IP:端口，无 delegate
        // 时证书校验必拒，挂共享放行 delegate
        let created = URLSession(
            configuration: config,
            delegate: IPLiteralTLS.sharedDelegate,
            delegateQueue: nil
        )
        dataSessions[key] = created
        return created
    }

    /// 分片流式落盘（批次 D）：返回写入字节数；
    /// 临时文件由调用方改名落位，失败时清理
    private func downloadSegment(
        _ request: URLRequest, moduleId: String, to temp: URL
    ) async throws -> Int64 {
        var request = request
        request.allowsCellularAccess = !DownloadPolicy.wifiOnlyDownloads
        let (location, response) = try await dataSession(
            moduleId: moduleId
        ).download(for: request)
        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: location)
            throw DownloadFailure("服务器响应异常")
        }
        guard (200...299).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: location)
            throw DownloadFailure(
                "分片下载失败（HTTP \(http.statusCode)）"
            )
        }
        try? FileManager.default.removeItem(at: temp)
        try FileManager.default.moveItem(at: location, to: temp)
        let size = (try? FileManager.default.attributesOfItem(
            atPath: temp.path
        ))?[.size] as? Int64 ?? 0
        return size
    }

    private func fetchText(
        _ url: URL, headers: [String: String], moduleId: String = ""
    ) async throws -> String {
        // 播放列表大小上限（批次 D）：先流式落临时
        // 文件、查大小再读入，超大响应不整份进内存
        // （与模块侧 playlist 上限同为 4MB）
        var request = Self.request(url, headers: headers)
        request.allowsCellularAccess = !DownloadPolicy.wifiOnlyDownloads
        let (location, response) = try await dataSession(
            moduleId: moduleId
        ).download(for: request)
        defer { try? FileManager.default.removeItem(at: location) }
        guard let http = response as? HTTPURLResponse else {
            throw DownloadFailure("服务器响应异常")
        }
        guard (200...299).contains(http.statusCode) else {
            throw DownloadFailure("播放列表拉取失败（HTTP \(http.statusCode)）")
        }
        let size = (try? FileManager.default.attributesOfItem(
            atPath: location.path
        ))?[.size] as? Int ?? 0
        guard size <= 4 << 20 else {
            throw DownloadFailure("播放列表过大")
        }
        let data = try await Task.detached(priority: .userInitiated) {
            try Data(contentsOf: location)
        }.value
        guard let text = String(data: data, encoding: .utf8) else {
            throw DownloadFailure("播放列表不是文本")
        }
        return text
    }

    /// 主播放列表里按 BANDWIDTH 选最高的变体
    private static func pickVariant(_ playlist: String, base: URL) -> URL? {
        var best: (bandwidth: Int, url: URL)?
        let lines = playlist.components(separatedBy: .newlines)
        for index in lines.indices {
            let line = lines[index]
            guard line.hasPrefix("#EXT-X-STREAM-INF") else { continue }
            let bandwidth = Int(attributeValue(line, key: "BANDWIDTH") ?? "") ?? 0
            var cursor = index + 1
            while cursor < lines.count {
                let candidate = lines[cursor].trimmingCharacters(in: .whitespaces)
                cursor += 1
                if candidate.isEmpty || candidate.hasPrefix("#") { continue }
                if let url = URL(string: candidate, relativeTo: base)?.absoluteURL {
                    if best == nil || bandwidth > best!.bandwidth {
                        best = (bandwidth, url)
                    }
                }
                break
            }
        }
        return best?.url
    }

    private static func attributeValue(_ line: String, key: String) -> String? {
        guard let range = line.range(of: "\(key)=") else { return nil }
        let rest = line[range.upperBound...]
        if rest.hasPrefix("\"") {
            let inner = rest.dropFirst()
            if let end = inner.firstIndex(of: "\"") {
                return String(inner[..<end])
            }
            return String(inner)
        }
        return rest.split(separator: ",").first.map(String.init)
    }

    // MARK: - 状态维护

    private func update(
        _ id: String, persist: Bool = true, _ mutate: (inout DownloadJob) -> Void
    ) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        var job = jobs[index]
        mutate(&job)
        jobs[index] = job
        if persist { save() }
    }

    fileprivate func downloadProgress(jobId: String, written: Int64, total: Int64) {
        update(jobId, persist: false) { target in
            target.bytes = written
            if total > 0 { target.total = total }
        }
    }

    private func save() {
        AppData.writeJSON(jobs.map { $0.toJSON() }, to: jobsFile)
    }

    static func newId() -> String {
        "\(Int(Date().timeIntervalSince1970 * 1_000_000))"
    }
}

extension DownloadJob {
    var resolvedHeaders: [String: String] {
        guard let data = resolvedHeadersJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var headers: [String: String] = [:]
        for (key, value) in dict {
            headers[key] = JSON.dictString(value)
        }
        return headers
    }
}

/// URLSession 下载进度/完成回调：完成时必须在回调内同步搬走
/// 临时文件（回调返回后系统会删），所以目的地在注册时就定好。
private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate {

    /// IP 字面量主机证书放行（网飞猫配套，口径见
    /// IPLiteralTLS）：只放 IP 主机，域名照常校验
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) -> Void
    ) {
        IPLiteralTLS.handle(challenge, completionHandler: completionHandler)
    }
    private struct Pending {
        var destination: URL
        var continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]       // taskIdentifier → Pending
    private var jobByTask: [Int: String] = [:]
    private var taskByJob: [String: Int] = [:]
    /// 进度转发节流（批次 D）：didWriteData 高频
    /// 回调旧版每次都投递主线程改 @Published jobs，
    /// 下载页整表重绘被打满；每任务最多 4 次/秒，
    /// 完成态由 run 收尾统一落定不靠进度
    private var lastProgressAt: [String: Date] = [:]
    private weak var manager: DownloadManager?

    init(manager: DownloadManager) {
        self.manager = manager
    }

    func register(jobId: String, destination: URL, continuation: CheckedContinuation<Void, Error>) {
        // task 还没建，先用 jobId 占位，attach 时再落 taskIdentifier
        lock.lock()
        pendingByJob[jobId] = Pending(destination: destination, continuation: continuation)
        lock.unlock()
    }

    private var pendingByJob: [String: Pending] = [:]

    private var tasks: [String: URLSessionDownloadTask] = [:]

    func attach(task: URLSessionDownloadTask, jobId: String) {
        lock.lock()
        tasks[jobId] = task
        if let entry = pendingByJob.removeValue(forKey: jobId) {
            pending[task.taskIdentifier] = entry
            jobByTask[task.taskIdentifier] = jobId
            taskByJob[jobId] = task.taskIdentifier
        }
        lock.unlock()
    }

    /// 真正取消在跑的下载任务（暂停/删除用）：取消后
    /// didCompleteWithError 会把错误抛回 run 的等待点
    func cancelTask(jobId: String) {
        lock.lock()
        let task = tasks[jobId]
        lock.unlock()
        task?.cancel()
    }

    func cancel(jobId: String) {
        lock.lock()
        let identifier = taskByJob[jobId]
        lock.unlock()
        // 任务对象不在手边：靠 manager 侧把 job 标删，回调到达时
        // 找不到 job 就丢弃结果。这里只清占位。
        if identifier == nil {
            lock.lock()
            if let entry = pendingByJob.removeValue(forKey: jobId) {
                entry.continuation.resume(throwing: DownloadFailure("下载已取消"))
            }
            lock.unlock()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        let entry = pending.removeValue(forKey: downloadTask.taskIdentifier)
        let jobId = jobByTask.removeValue(forKey: downloadTask.taskIdentifier)
        if let jobId {
            taskByJob.removeValue(forKey: jobId)
            tasks.removeValue(forKey: jobId)
            lastProgressAt[jobId] = nil
        }
        lock.unlock()
        guard let entry else { return }
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            entry.continuation.resume(
                throwing: DownloadFailure("服务器返回 \(http.statusCode)")
            )
            return
        }
        do {
            if FileManager.default.fileExists(atPath: entry.destination.path) {
                try FileManager.default.removeItem(at: entry.destination)
            }
            try FileManager.default.moveItem(at: location, to: entry.destination)
            entry.continuation.resume()
        } catch {
            entry.continuation.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let jobId = jobByTask[downloadTask.taskIdentifier]
        var shouldForward = false
        if let jobId {
            let now = Date()
            if now.timeIntervalSince(
                lastProgressAt[jobId] ?? .distantPast
            ) >= 0.25 {
                lastProgressAt[jobId] = now
                shouldForward = true
            }
        }
        lock.unlock()
        guard shouldForward, let jobId, let manager else { return }
        Task { @MainActor in
            manager.downloadProgress(
                jobId: jobId,
                written: totalBytesWritten,
                total: totalBytesExpectedToWrite
            )
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        lock.lock()
        let entry = pending.removeValue(forKey: task.taskIdentifier)
        let jobId = jobByTask.removeValue(forKey: task.taskIdentifier)
        if let jobId {
            taskByJob.removeValue(forKey: jobId)
            tasks.removeValue(forKey: jobId)
            lastProgressAt[jobId] = nil
        }
        lock.unlock()
        entry?.continuation.resume(throwing: error)
    }
}

// MARK: - 本地 HLS 播放服务

/// 极简本地 HTTP 服务：把下载目录挂到 http://127.0.0.1:<port>/
/// 供 AVPlayer 播本地 HLS（本地 m3u8 文件 AVPlayer 不直接吃，
/// 走回环 HTTP 是通行做法）。只绑回环、只做 GET、路径防穿越。
final class LocalFileServer {
    static let shared = LocalFileServer()

    private var listener: NWListener?
    private var root: URL?
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "lvguo.localserver")
    /// 启动串行锁（优化轮 2.2.7）：护住 ensureStarted 的
    /// 「检查-退役-新建-等待」全过程，防并发调用交错出
    /// 两个监听互相覆盖。监听状态回调跑在服务队列上、
    /// 不取这把锁（等待方正持锁轮询，取了只会互等）
    private let startLock = NSLock()
    /// 媒体代理注册表（修复轮 7）：token → 远端地址/凭据头/来源，
    /// 软件内核经 /proxy/<token> 打开回环地址，实际取流由
    /// MediaProxyFetch 用宿主传输完成（见文件末尾）
    private var proxyRegistrations: [String: MediaProxyRegistration] = [:]
    private let proxyLock = NSLock()
    /// 在途代理连接（连接标识 → 取流对象），防被提前释放
    private var activeProxyFetches: [ObjectIdentifier: MediaProxyFetch] = [:]
    /// 同一资源的在途取流（token|远端地址 → 取流对象，
    /// 优化轮 ⑧）：seek 换 Range 时按它找到并中止旧取流；
    /// 不同子路径（播放列表分片）是不同资源、互不影响
    private var activeProxyFetchByResource: [String: MediaProxyFetch] = [:]
    /// 预热头部暂存（优化轮 2.2.1 线 D）：最多 2 条、
    /// TTL 90 秒，键为远端地址全文；预热器在途登记防
    /// 同地址重复预热。两者都由 headWarmLock 守护
    private var proxyHeadWarms: [ProxyHeadWarmEntry] = []
    private var activeHeadWarmers: [String: MediaProxyHeadWarmer] = [:]
    private let headWarmLock = NSLock()
    /// 整集预下在途登记（优化轮 2.2.3 线 A）：键为远端
    /// 地址全文，防同地址重复整下；完整缓存条目本身
    /// 落在 Caches/proxy-prefetch/ 目录里（文件 + JSON
    /// 元数据），不进内存表，查时读盘校验
    private var activeFullWarmers: [String: MediaProxyFullWarmer] = [:]
    /// 整集预下单并发队列（81 回归）：多条整集预下
    /// 并发和当前播放/换集抢带宽，排队逐条下
    private var queuedFullWarms: [PlaybackRequest] = []
    private let fullWarmLock = NSLock()
    /// 整集预下闸（build263）：当前播放缓冲领先
    /// <8 秒或 stalled 时引擎置真——在途预下
    /// suspend、新预下只排队不启动，缓冲恢复后
    /// resume + 推进队列。旧版全速整下不取消，
    /// 与当前条/切集起播同抢带宽
    private var fullWarmSuspended = false
    private var lastFullWarmGateDiaryAt = Date.distantPast
    private init() {}

    /// 启动（已启动则直接返回基址）。root 是 downloads 目录，
    /// 播放地址形如 <base>/<jobId>/playlist.m3u8。
    /// 冷启动预热回环监听：后台起好，软件内核首开
    /// 不在主线程同步等 ready（上限 1.5 秒冻 UI）
    func prewarm() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = self?.ensureStarted()
        }
    }

    func start(root: URL) -> String? {
        self.root = root
        return ensureStarted()
    }

    /// 只确保服务在跑（不依赖文件根目录）：媒体代理路由用。
    /// 全程持 startLock 串行：检查、退役旧监听、建新监听、
    /// 等新监听 ready 都在一个临界区里。等待上限仍是
    /// 1.5 秒，等不到返回 nil（调用方回退直链），旧口径
    private func ensureStarted() -> String? {
        startLock.lock()
        defer { startLock.unlock() }
        if let listener, listener.state == .ready, port != 0 {
            return "http://127.0.0.1:\(port)"
        }
        // 走到这里说明旧监听不在 ready 态（死了或没起来）：
        // 先退役干净再重建。旧版直接覆盖 listener 且从不清
        // port：旧监听 .failed 后 port 留着旧值，新监听的
        // 等待循环一进就退出、把陈旧端口拼进基址返回，
        // 内核连旧端口 Connection refused（真机坐实）
        if let stale = listener {
            stale.stateUpdateHandler = nil
            stale.newConnectionHandler = nil
            stale.cancel()
            listener = nil
        }
        port = 0
        do {
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .loopback
            let created = try NWListener(using: parameters)
            created.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    // 只认在册监听写的端口：已退役监听的
                    // 迟到回调不许写脏 port
                    if self.listener === created {
                        self.port = created.port?.rawValue ?? 0
                    }
                case .failed:
                    DiaryStore.shared.add(
                        "媒体代理：监听失败，已失效（下次打开将重建）"
                    )
                    if self.listener === created {
                        self.listener = nil
                        // port 只描述在册监听，必须随它一起
                        // 清掉，留着就是下一次的陈旧端口
                        self.port = 0
                    }
                default:
                    break
                }
            }
            created.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener = created
            created.start(queue: queue)
            // 等待条件绑在新监听身上：它自己 ready 且 port
            // 已由它写入才算数，不再看共享 port 的旧值
            // （回环启动很快，上限仍 1.5 秒）
            let deadline = Date().addingTimeInterval(1.5)
            while Date() < deadline {
                if case .failed = created.state { break }
                if listener === created,
                   created.state == .ready, port != 0 { break }
                Thread.sleep(forTimeInterval: 0.02)
            }
            guard listener === created, created.state == .ready,
                  port != 0 else {
                return nil
            }
            return "http://127.0.0.1:\(port)"
        } catch {
            return nil
        }
    }

    func url(jobId: String, fileName: String, root: URL) -> URL? {
        guard let base = start(root: root) else { return nil }
        return URL(string: "\(base)/\(jobId)/\(fileName)")
    }

    // MARK: 媒体代理注册（修复轮 7）

    /// 注册一份远端媒体给软件内核经回环打开：返回回环
    /// 地址与 token（注销用）。服务起不来返回 nil，调用方
    /// 回退直链。注册表只按 token 增删，在途连接持有
    /// 注册对象本身，注销不影响已开始的取流收尾。
    func registerMediaProxy(
        url: URL, headers: [String: String], sourceId: String
    ) -> (url: URL, token: String)? {
        guard let base = ensureStarted() else { return nil }
        let token = UUID().uuidString
            .replacingOccurrences(of: "-", with: "").lowercased()
        proxyLock.lock()
        proxyRegistrations[token] = MediaProxyRegistration(
            token: token, url: url, headers: headers, sourceId: sourceId
        )
        proxyLock.unlock()
        guard let loopback = URL(string: "\(base)/proxy/\(token)") else {
            unregisterMediaProxy(token: token)
            return nil
        }
        return (loopback, token)
    }

    func unregisterMediaProxy(token: String) {
        proxyLock.lock()
        proxyRegistrations.removeValue(forKey: token)
        proxyLock.unlock()
    }

    // MARK: 媒体代理存活查询（优化轮 2.2.5 线 B）

    /// 一次存活查询的结果：该注册名下是否有在途取
    /// 流、在途取流合计已交付字节、最近一次交付时刻
    struct ProxyLiveness {
        let active: Bool
        let forwardedBytes: Int64
        let lastByteAt: Date?
    }

    /// 按注册 token 查存活——引擎接线的口径：
    /// 引擎注册回环代理时拿到的 token（即它保存的
    /// softwareProxyToken）直接当键。聚合该 token
    /// 名下全部在途取流（主资源与播放列表子路径分
    /// 片各一份）：任一在途即活跃，字节为各取流已
    /// 交付字节之和，时刻取最近一次。记录不单独存：
    /// 取流结束即从在途表摘除（见 handleProxy 的
    /// onFinished 清理），查询自然归零，无泄漏面。
    /// 在途表沿用服务队列约束，这里同步读一拍；调
    /// 用方是引擎（主线程），不要在服务队列自身上调
    func proxyLiveness(token: String) -> ProxyLiveness {
        aggregateProxyLiveness { $0.proxyToken == token }
    }

    private func aggregateProxyLiveness(
        matching predicate: (MediaProxyFetch) -> Bool
    ) -> ProxyLiveness {
        var result = ProxyLiveness(
            active: false, forwardedBytes: 0, lastByteAt: nil
        )
        queue.sync {
            var bytes: Int64 = 0
            var latest: Date?
            var any = false
            for fetch in activeProxyFetchByResource.values
            where predicate(fetch) {
                any = true
                let snapshot = fetch.livenessSnapshot()
                bytes += snapshot.deliveredBytes
                if let at = snapshot.lastByteAt,
                   at > (latest ?? .distantPast) {
                    latest = at
                }
            }
            result = ProxyLiveness(
                active: any, forwardedBytes: bytes, lastByteAt: latest
            )
        }
        return result
    }

    // MARK: 媒体代理头部预热（优化轮 2.2.1 线 D）

    /// 下一集头部预热：播放页在上一集播放时调用，把
    /// 下一集远端流的头部字节先取下来暂存；切集时
    /// MediaProxyFetch 命中后先发头部、再从头部长度
    /// 处续上游，省掉首段往返。选址与凭据口径与引擎
    /// 注册回环代理时完全一致（软件内核路由）：非本
    /// 地、http(s)、非播放列表才走代理，预热也只对
    /// 这类地址做；播放列表的分片由内核自行拉取，预
    /// 热无从下手。异步执行、不阻塞，失败静默（只记
    /// 日记）。预热走独立会话直取远端，不登记为资源
    /// 在途取流——不触发 ⑧ 的 seek 掐断旧取流，也
    /// 不被它掐断
    func warmProxyHead(for request: PlaybackRequest) {
        // 磁力回环流不预热：预热请求会登记成
        // 播放窗口扰动 piece 优先（见 MagnetEngine）
        guard !request.isLocal, !request.isMagnetStream,
              let url = request.url,
              url.scheme == "http" || url.scheme == "https" else {
            return
        }
        if url.path.lowercased().hasSuffix(".m3u8") {
            DiaryStore.shared.add(
                "代理头部预热跳过：播放列表地址不预热（\(PlaybackResourceLoader.classify(url))）"
            )
            return
        }
        let key = url.absoluteString
        headWarmLock.lock()
        pruneProxyHeadWarmsLocked()
        let covered = proxyHeadWarms.contains {
            $0.remoteURL.absoluteString == key
        } || activeHeadWarmers[key] != nil
        headWarmLock.unlock()
        guard !covered else { return }
        let warmer = MediaProxyHeadWarmer(
            url: url, headers: request.headers,
            sourceId: request.sourceId
        )
        headWarmLock.lock()
        activeHeadWarmers[key] = warmer
        headWarmLock.unlock()
        warmer.onComplete = { [weak self] entry in
            guard let self else { return }
            self.headWarmLock.lock()
            self.activeHeadWarmers.removeValue(forKey: key)
            self.headWarmLock.unlock()
            if let entry {
                self.storeProxyHeadWarm(entry)
                DiaryStore.shared.add(
                    "代理头部预热完成：\(entry.data.count) 字节"
                )
            } else {
                DiaryStore.shared.add(
                    "代理头部预热失败（静默）：\(PlaybackResourceLoader.classify(url))"
                )
            }
        }
        warmer.start()
    }

    /// 取走一份未过期的预热头部（一次性消费）：远端
    /// 地址须与本次取流的远端地址完全一致才命中
    func takeProxyHeadWarm(for remoteURL: URL) -> ProxyHeadWarmEntry? {
        headWarmLock.lock()
        defer { headWarmLock.unlock() }
        pruneProxyHeadWarmsLocked()
        guard let index = proxyHeadWarms.firstIndex(where: {
            $0.remoteURL.absoluteString == remoteURL.absoluteString
        }) else { return nil }
        return proxyHeadWarms.remove(at: index)
    }

    private func storeProxyHeadWarm(_ entry: ProxyHeadWarmEntry) {
        headWarmLock.lock()
        pruneProxyHeadWarmsLocked()
        proxyHeadWarms.removeAll {
            $0.remoteURL.absoluteString
                == entry.remoteURL.absoluteString
        }
        proxyHeadWarms.append(entry)
        while proxyHeadWarms.count > 2 {
            proxyHeadWarms.removeFirst()
        }
        headWarmLock.unlock()
    }

    /// 过期清理（调用时须已持 headWarmLock）：TTL 90 秒
    private func pruneProxyHeadWarmsLocked() {
        let cutoff = Date().addingTimeInterval(-90)
        proxyHeadWarms.removeAll { $0.storedAt < cutoff }
    }

    // MARK: 媒体代理整集预下（优化轮 2.2.3 线 A）

    /// 整集预下目录：Caches/proxy-prefetch/，每个远端
    /// 地址一份三件套——<键>.bin 完整正文、<键>.json
    /// 元数据（远端地址/总长/类型/完成时刻）、下载中
    /// 的 <键>.part。键是远端地址全文的 SHA256，消费
    /// 时再用元数据里的地址原文全等校验，哈希撞了也
    /// 只会落空、不会喂错字节
    private var fullPrefetchDirectory: URL {
        FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        )[0].appendingPathComponent("proxy-prefetch", isDirectory: true)
    }

    private static func fullPrefetchKey(for url: URL) -> String {
        CryptoUtils.sha256Hex(Data(url.absoluteString.utf8))
    }

    /// 下一集整集预下：用户口径「带宽无所谓，不能因
    /// 为程序让我等待」——直链媒体文件整条先下到本地，
    /// 切集时 MediaProxyFetch 直接从本地文件供流，取
    /// 流段耗时归零。选址口径与 warmProxyHead 一致；
    /// 播放列表（.m3u8）没有单文件正文可下，转调头部
    /// 预热走原逻辑。异步执行、不阻塞，失败静默（只
    /// 记日记）；预下走独立会话，不登记资源在途取流
    /// （与 ⑧ 的 seek 掐断互不干扰，同头部预热口径）
    /// 整集预下闸开关（引擎按当前缓冲/stalled 驱动，
    /// 见 PlaybackEngine.refreshFullWarmGate）：只在
    /// 状态真变化时 suspend/resume 在途任务并落
    /// 日记（10 秒内不重复记，防缓冲在 8 秒线附近
    /// 抖动刷屏）；恢复时推进排队目标
    func setFullWarmSuspended(_ suspended: Bool) {
        fullWarmLock.lock()
        guard fullWarmSuspended != suspended else {
            fullWarmLock.unlock()
            return
        }
        fullWarmSuspended = suspended
        let active = Array(activeFullWarmers.values)
        let queuedCount = queuedFullWarms.count
        let shouldDiary = Date().timeIntervalSince(
            lastFullWarmGateDiaryAt) >= 10
        if shouldDiary { lastFullWarmGateDiaryAt = Date() }
        fullWarmLock.unlock()
        for warmer in active {
            if suspended { warmer.suspend() } else { warmer.resume() }
        }
        if shouldDiary {
            DiaryStore.shared.add(
                suspended
                    ? "整集预下闸：当前缓冲不足/stalled，"
                        + "预下暂停让路（在途 \(active.count)"
                        + " · 排队 \(queuedCount)）"
                    : "整集预下闸：当前缓冲恢复，预下继续")
        }
        if !suspended { advanceFullWarmQueue() }
    }

    /// 切条/切集取消旧整集预下目标（build263）：
    /// 排队目标不在保留集直接丢弃，在途目标不在
    /// 保留集取消下载（.part 残片随取消清理）。
    /// 保留集是新位置的 +1/+2（推荐流）或下一集
    /// （播放页），它们的预下不误杀
    func cancelFullWarms(
        keepingURLs: Set<String>, reason: String
    ) {
        fullWarmLock.lock()
        let queuedBefore = queuedFullWarms.count
        queuedFullWarms.removeAll {
            guard let url = $0.url?.absoluteString
            else { return true }
            return !keepingURLs.contains(url)
        }
        let queuedDropped = queuedBefore - queuedFullWarms.count
        let victims = activeFullWarmers.filter {
            !keepingURLs.contains($0.key)
        }
        fullWarmLock.unlock()
        for (_, warmer) in victims { warmer.cancel() }
        if queuedDropped > 0 || !victims.isEmpty {
            DiaryStore.shared.add(
                "整集预下取消旧目标：\(reason)"
                    + "（在途 \(victims.count)"
                    + " · 排队丢弃 \(queuedDropped)）")
        }
    }

    func warmProxyFull(for request: PlaybackRequest) {
        // 磁力回环流不预热：预热请求会登记成
        // 播放窗口扰动 piece 优先（见 MagnetEngine）
        guard !request.isLocal, !request.isMagnetStream,
              let url = request.url,
              url.scheme == "http" || url.scheme == "https" else {
            return
        }
        if url.path.lowercased().hasSuffix(".m3u8") {
            warmProxyHead(for: request)
            return
        }
        evictFullPrefetchesIfNeeded()
        guard fullPrefetchEntry(for: url) == nil else { return }
        let key = url.absoluteString
        // 占位原子化：预热器先建好（未 start 无副作用），
        // 查 busy 与插入登记同一把锁一次完成——旧版查完
        // 解锁、建好再锁插入，两路并发都看到不忙、都
        // start，单并发队列被绕开
        let warmer = MediaProxyFullWarmer(
            url: url, headers: request.headers,
            sourceId: request.sourceId,
            directory: fullPrefetchDirectory,
            fileKey: Self.fullPrefetchKey(for: url)
        )
        fullWarmLock.lock()
        let alreadyActive = activeFullWarmers[key] != nil
            || queuedFullWarms.contains {
                $0.url?.absoluteString == key
            }
        // build263 闸：当前缓冲不足/stalled 时不
        // 启动新整下，只排队等闸恢复推进
        let busy = !activeFullWarmers.isEmpty
            || fullWarmSuspended
        if busy, !alreadyActive {
            queuedFullWarms.append(request)
            // 队列封顶 2（抖音卡顿修复）：推荐流每滑一
            // 条就排 +1/+2 两整集，旧版队列无上限、过期
            // 条目也照下到底，整集下载长期与当前播放抢
            // 带宽。只留最近 2 条，滑过的直接丢弃
            if queuedFullWarms.count > 2 {
                queuedFullWarms.removeFirst(
                    queuedFullWarms.count - 2
                )
            }
        }
        let claimed = !alreadyActive && !busy
        if claimed {
            activeFullWarmers[key] = warmer
        }
        fullWarmLock.unlock()
        guard claimed else { return }
        let title = request.title
        warmer.onComplete = { [weak self] entry in
            guard let self else { return }
            self.fullWarmLock.lock()
            self.activeFullWarmers.removeValue(forKey: key)
            self.fullWarmLock.unlock()
            self.advanceFullWarmQueue()
            if let entry {
                self.evictFullPrefetchesIfNeeded()
                let label = title.isEmpty
                    ? PlaybackResourceLoader.classify(url) : title
                DiaryStore.shared.add(
                    "代理整集预下完成：\(entry.totalLength) 字节（\(label)）"
                )
            } else if warmer.wasCancelled {
                // 切条/切集主动取消旧目标，不记失败
            } else {
                DiaryStore.shared.add(
                    "代理整集预下失败（静默）：\(PlaybackResourceLoader.classify(url))"
                )
            }
        }
        warmer.start()
    }

    /// 单并发队列推进：循环取队首，已有完整缓存的
    /// 条目直接跳过取下一条——旧版只弹一条转调
    /// warmProxyFull，队首若已被别路下完整集会在
    /// 缓存检查处早退，队列从此再没人推进、后面
    /// 全卡死。转调后复查在途：没占上位（转调间
    /// 隙被缓存/被别路抢先）就继续循环，不停摆
    private func advanceFullWarmQueue() {
        while true {
            fullWarmLock.lock()
            guard activeFullWarmers.isEmpty,
                  !fullWarmSuspended,
                  !queuedFullWarms.isEmpty else {
                fullWarmLock.unlock()
                return
            }
            let next = queuedFullWarms.removeFirst()
            fullWarmLock.unlock()
            if let nextURL = next.url,
               fullPrefetchEntry(for: nextURL) != nil {
                continue
            }
            warmProxyFull(for: next)
            fullWarmLock.lock()
            let claimed = !activeFullWarmers.isEmpty
            fullWarmLock.unlock()
            if claimed { return }
        }
    }

    /// 查一份完整可用的整集预下（不消费：本地文件可
    /// 被多次取流共享）。命中条件全过才返回——元数
    /// 据在、地址原文与查询地址全等、总长为正、正文
    /// 文件实际大小与总长严丝合缝；任一不过（没下完
    /// 的根本没有元数据、被淘汰、文件损坏/被截短）
    /// 清掉残片按未命中处理，取流回退原上游流程
    func fullPrefetchEntry(for remoteURL: URL) -> ProxyFullPrefetchEntry? {
        let fileKey = Self.fullPrefetchKey(for: remoteURL)
        let directory = fullPrefetchDirectory
        let metaURL = directory
            .appendingPathComponent(fileKey + ".json")
        let fileURL = directory
            .appendingPathComponent(fileKey + ".bin")
        let fileManager = FileManager.default
        guard let metaData = try? Data(contentsOf: metaURL) else {
            return nil
        }
        let parsed = (try? JSONSerialization.jsonObject(
            with: metaData
        )) as? [String: Any]
        let storedTotal = (parsed?["total"] as? NSNumber)?.int64Value
        let fileSize = (try? fileManager.attributesOfItem(
            atPath: fileURL.path
        ))?[.size] as? NSNumber
        guard let parsed,
              parsed["url"] as? String == remoteURL.absoluteString,
              let total = storedTotal, total > 0,
              fileSize?.int64Value == total else {
            // 元数据与正文对不上：残片留着只会反复落空，
            // 清掉让下次预下重来
            try? fileManager.removeItem(at: metaURL)
            try? fileManager.removeItem(at: fileURL)
            return nil
        }
        return ProxyFullPrefetchEntry(
            remoteURL: remoteURL,
            fileURL: fileURL,
            totalLength: total,
            contentType: parsed["type"] as? String,
            storedAt: Date(timeIntervalSince1970:
                (parsed["at"] as? NSNumber)?.doubleValue ?? 0)
        )
    }

    /// 缓存总量治理：完整文件最多 2 个、总字节上限
    /// 600MB（夜班精简：旧版 3 个/1.5GB 对小存储机
    /// 型不友好；深度不收——下一集整集预下照旧，
    /// 且最新完成的一份恒不淘汰，单集本身超 600MB
    /// 也保住下一集命中），超限按完成时刻最旧淘汰。
    /// 只动 .bin/.json
    /// 完整条目；下载中的 .part 正在写、绝不碰，无在
    /// 途下载又无完整条目的 .part 是上次崩溃的残片，
    /// 顺手清掉
    private func evictFullPrefetchesIfNeeded() {
        let directory = fullPrefetchDirectory
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(
            atPath: directory.path
        ) else { return }
        fullWarmLock.lock()
        let activeKeys = Set(activeFullWarmers.values.map { $0.fileKey })
        fullWarmLock.unlock()
        var complete: [(key: String, at: Double, size: Int64)] = []
        var totalBytes: Int64 = 0
        for name in names {
            if name.hasSuffix(".json") {
                let key = String(name.dropLast(".json".count))
                let metaURL = directory.appendingPathComponent(name)
                let binURL = directory
                    .appendingPathComponent(key + ".bin")
                guard let metaData = try? Data(contentsOf: metaURL),
                      let parsed = (try? JSONSerialization
                          .jsonObject(with: metaData)) as? [String: Any],
                      let size = (try? fileManager.attributesOfItem(
                          atPath: binURL.path
                      ))?[.size] as? NSNumber else { continue }
                complete.append((
                    key: key,
                    at: (parsed["at"] as? NSNumber)?.doubleValue ?? 0,
                    size: size.int64Value
                ))
                totalBytes += size.int64Value
            } else if name.hasSuffix(".part") {
                let key = String(name.dropLast(".part".count))
                if !activeKeys.contains(key) {
                    try? fileManager.removeItem(
                        at: directory.appendingPathComponent(name)
                    )
                }
            }
        }
        complete.sort { $0.at < $1.at }
        // 最新一份恒保留（下一集命中优先于总量上限）
        while complete.count > 2
            || (totalBytes > 600_000_000 && complete.count > 1) {
            guard let victim = complete.first else { break }
            complete.removeFirst()
            totalBytes -= victim.size
            for ext in ["bin", "json"] {
                try? fileManager.removeItem(at: directory
                    .appendingPathComponent(victim.key + "." + ext))
            }
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(connection, buffer: Data())
    }

    private func receiveRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
            [weak self] data, _, _, error in
            guard let self else { return }
            var combined = buffer
            if let data { combined.append(data) }
            if combined.range(of: Data("\r\n\r\n".utf8)) == nil, error == nil,
               combined.count < 65536 {
                self.receiveRequest(connection, buffer: combined)
                return
            }
            self.respond(connection, request: combined)
        }
    }

    private func respond(_ connection: NWConnection, request: Data) {
        guard let text = String(data: request, encoding: .utf8),
              let firstLine = text.components(separatedBy: "\r\n").first else {
            connection.cancel()
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            send(connection, status: "405 Method Not Allowed", body: Data())
            return
        }
        // 请求头（小写键）：文件路由不用，代理路由要 Range
        var requestHeaders: [String: String] = [:]
        for line in text.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { requestHeaders[name] = value }
        }
        var path = String(parts[1])
        var query: String?
        if let mark = path.firstIndex(of: "?") {
            query = String(path[path.index(after: mark)...])
            path = String(path[..<mark])
        }
        // 媒体代理路由：/proxy/<token>[/<相对子路径>]
        if path.hasPrefix("/proxy/") {
            handleProxy(
                connection, path: path, query: query,
                rangeHeader: requestHeaders["range"]
            )
            return
        }
        guard let root else {
            send(connection, status: "404 Not Found", body: Data())
            return
        }
        let decoded = path.removingPercentEncoding ?? path
        let relative = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let fileURL = root.appendingPathComponent(relative)
        // 防目录穿越：解析后必须仍在 root 之内
        let rootPath = root.standardizedFileURL.path
        guard fileURL.standardizedFileURL.path.hasPrefix(rootPath),
              let data = try? Data(contentsOf: fileURL) else {
            send(connection, status: "404 Not Found", body: Data())
            return
        }
        let contentType: String
        switch fileURL.pathExtension.lowercased() {
        case "m3u8": contentType = "application/vnd.apple.mpegurl"
        case "ts": contentType = "video/mp2t"
        case "mp4", "m4v": contentType = "video/mp4"
        case "mp3": contentType = "audio/mpeg"
        default: contentType = "application/octet-stream"
        }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\n" +
            "Content-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(data)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func send(_ connection: NWConnection, status: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// 代理路由分发：token 后无子路径 = 注册的远端地址
    /// 本身；带子路径 = 按注册地址的目录解析（播放列表
    /// 里的相对分片地址经回环回来时走这条）。取流对象
    /// 由服务持有到连接收尾，客户端断开即中止取流。
    private func handleProxy(
        _ connection: NWConnection, path: String, query: String?,
        rangeHeader: String?
    ) {
        let rest = String(path.dropFirst("/proxy/".count))
        let token: String
        var subpath = ""
        if let slash = rest.firstIndex(of: "/") {
            token = String(rest[..<slash])
            subpath = String(rest[rest.index(after: slash)...])
        } else {
            token = rest
        }
        proxyLock.lock()
        let registration = proxyRegistrations[token]
        proxyLock.unlock()
        guard let registration else {
            send(connection, status: "404 Not Found", body: Data())
            return
        }
        var remote = registration.url
        if !subpath.isEmpty {
            let decoded = subpath.removingPercentEncoding ?? subpath
            if let resolved = URL(string: decoded, relativeTo: registration.url)?
                .absoluteURL {
                remote = resolved
            }
        }
        if let query, !query.isEmpty,
           var components = URLComponents(
               url: remote, resolvingAgainstBaseURL: false
           ) {
            components.percentEncodedQuery = query
            if let withQuery = components.url { remote = withQuery }
        }
        let fetch = MediaProxyFetch(
            registration: registration, remoteURL: remote,
            rangeHeader: rangeHeader, connection: connection
        )
        let key = ObjectIdentifier(connection)
        activeProxyFetches[key] = fetch
        // seek 换 Range（优化轮 ⑧）：同一资源的新请求
        // 到达即中止旧取流。旧版只靠客户端关连接时经
        // stateUpdateHandler 顺带中止——客户端新开连接
        // seek、旧连接还开着时，新旧两条上游流并行占
        // CDN 连接，旧流迟迟不断。不同远端地址（播放
        // 列表子路径分片）键不同，不受影响
        let resourceKey = token + "|" + remote.absoluteString
        if let previous = activeProxyFetchByResource[resourceKey],
           previous !== fetch {
            DiaryStore.shared.add(
                "媒体代理：同资源新请求到达，中止旧取流（seek 换 Range）"
            )
            previous.abort()
        }
        activeProxyFetchByResource[resourceKey] = fetch
        fetch.onFinished = { [weak self] in
            self?.queue.async {
                self?.activeProxyFetches.removeValue(forKey: key)
                if self?.activeProxyFetchByResource[resourceKey] === fetch {
                    self?.activeProxyFetchByResource
                        .removeValue(forKey: resourceKey)
                }
            }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .cancelled, .failed:
                fetch.abort()
            default:
                break
            }
        }
        fetch.start()
    }
}

// MARK: - 媒体回环代理（修复轮 7）

/// 一份代理注册：远端真实地址 + 计划凭据头 + 来源 id。
/// 软件内核（KSPlayer/FFmpeg）的自有网络层在真机上打
/// 不开这类 CDN 地址（1.4 build 6 实证：状态走到
/// buffering 后缓冲恒 0、一个字节都没进来，而 App 自有
/// 传输对同一地址 Range 探针 206 正常）——改由本代理
/// 用宿主传输取流后经回环喂给它，内核只连 127.0.0.1。
final class MediaProxyRegistration {
    let token: String
    let url: URL
    let headers: [String: String]
    let sourceId: String
    /// 已完成的 2xx 取流计数（日记采样用：首个 + 每 25 个记，
    /// 其余静默，防刷满 500 条日记环）
    var completedCount = 0
    let lock = NSLock()

    init(token: String, url: URL, headers: [String: String], sourceId: String) {
        self.token = token
        self.url = url
        self.headers = headers
        self.sourceId = sourceId
    }
}

/// 一份预热头部（优化轮 2.2.1 线 D）：远端流最前面
/// 的一段字节 + 预热响应的定版口径（状态/类型/范围/
/// 预期长度）。消费时状态行与响应头以它为准，账目
/// 推导与 MediaProxyFetch.commit 同规
struct ProxyHeadWarmEntry {
    let remoteURL: URL
    let data: Data
    /// 只存 200 / 206（206 的起点在存入时已验为 0）
    let statusCode: Int
    let contentType: String?
    /// 206 时的原始 Content-Range（头部段范围）
    let contentRange: String?
    /// 预热响应的 expectedContentLength：200 时是全
    /// 长、206 时是头部段长，未知为 -1
    let expectedContentLength: Int64
    /// 预热流是自然收尾（未触 2MB 上限被截停）：为
    /// 真时头部即全量正文，消费时不再发上游请求
    let reachedEnd: Bool
    let storedAt: Date

    /// 资源总长：Content-Range 总量优先，其次 200
    /// 的响应预期长度（全长）。206 无 Content-Range
    /// 时本段长不等于总长，宁可报未知（预热器存入
    /// 时已强制 206 必带 Content-Range，此路只是兜底）
    var totalLength: Int64 {
        if let contentRange,
           let totalText = contentRange.split(separator: "/").last,
           let total = Int64(totalText), total > 0 {
            return total
        }
        if statusCode == 200, expectedContentLength >= 0 {
            return expectedContentLength
        }
        return -1
    }
}

/// 头部预热器（优化轮 2.2.1 线 D）：独立 URLSession
/// 对远端发 Range bytes=0-2097151，收满 2MB 立即截
/// 停、流自然结束也停；只把 200 / 206（起点 0）的
/// 响应交给 LocalFileServer 暂存，其余一律回 nil
/// （失败静默）。凭据头与代理设置与 MediaProxyFetch
/// 同口径；不登记资源在途取流（与 ⑧ 互不干扰）
final class MediaProxyHeadWarmer: NSObject, URLSessionDataDelegate {

    /// IP 字面量主机证书放行（网飞猫配套，口径见
    /// IPLiteralTLS）：只放 IP 主机，域名照常校验
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) -> Void
    ) {
        IPLiteralTLS.handle(challenge, completionHandler: completionHandler)
    }
    static let byteLimit = 2 * 1024 * 1024

    private let remoteURL: URL
    private let headers: [String: String]
    private let sourceId: String
    private var received = Data()
    private var response: HTTPURLResponse?
    private var hitLimit = false
    private var completed = false
    var onComplete: ((ProxyHeadWarmEntry?) -> Void)?

    init(url: URL, headers: [String: String], sourceId: String) {
        self.remoteURL = url
        self.headers = headers
        self.sourceId = sourceId
        super.init()
    }

    func start() {
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 20
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue(
            "bytes=0-\(Self.byteLimit - 1)",
            forHTTPHeaderField: "Range"
        )
        let configuration = URLSessionConfiguration.default
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(
                forModule: sourceId.isEmpty ? nil : sourceId
            )
        )
        let created = URLSession(
            configuration: configuration, delegate: self,
            delegateQueue: nil
        )
        created.dataTask(with: request).resume()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        self.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard !hitLimit else { return }
        received.append(data)
        if received.count >= Self.byteLimit {
            hitLimit = true
            received = Data(received.prefix(Self.byteLimit))
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        session.invalidateAndCancel()
        guard !completed else { return }
        completed = true
        // 被 2MB 上限截停时 error 是 Cancelled，但已
        // 收字节有效、照常存入（reachedEnd 为假）
        let reachedEnd = error == nil && !hitLimit
        guard let http = response, !received.isEmpty else {
            onComplete?(nil)
            return
        }
        var storedRange: String?
        switch http.statusCode {
        case 200:
            break
        case 206:
            let rawRange = http.value(
                forHTTPHeaderField: "Content-Range"
            )
            guard let rawRange, rawRange.hasPrefix("bytes "),
                  Int64(rawRange.dropFirst(6)
                      .split(separator: "-").first ?? "") == 0
            else {
                onComplete?(nil)
                return
            }
            storedRange = rawRange
        default:
            onComplete?(nil)
            return
        }
        onComplete?(ProxyHeadWarmEntry(
            remoteURL: remoteURL,
            data: received,
            statusCode: http.statusCode,
            contentType: http.value(forHTTPHeaderField: "Content-Type"),
            contentRange: storedRange,
            expectedContentLength: http.expectedContentLength,
            reachedEnd: reachedEnd,
            storedAt: Date()
        ))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // 与 MediaProxyFetch 同口径：跳转时补回凭据头
        var request = request
        for (name, value) in headers
        where request.value(forHTTPHeaderField: name) == nil {
            request.setValue(value, forHTTPHeaderField: name)
        }
        completionHandler(request)
    }
}

/// 一份整集预下条目（优化轮 2.2.3 线 A）：正文完整
/// 落在本地文件里，元数据（地址/总长/类型/完成时
/// 刻）在 LocalFileServer 侧以 JSON 存盘、查时校验
/// 后生成本条目。取流命中后从 fileURL 按 Range 切
/// 片供流，可被多次取流共享、不一次性消费
struct ProxyFullPrefetchEntry {
    let remoteURL: URL
    let fileURL: URL
    let totalLength: Int64
    let contentType: String?
    let storedAt: Date
}

/// 整集预下器（优化轮 2.2.3 线 A）：独立 URLSession
/// 把远端直链媒体整条流式写进 Caches/proxy-prefetch/
/// 的 .part 文件，完整且字节数与上游声明严丝合缝
/// 才转正为 .bin 并写元数据；中途失败/字节对不上
/// 一律删残片回 nil（失败静默）。凭据头与代理设置
/// 与 MediaProxyFetch 同口径；不登记资源在途取流
/// （与 ⑧ 互不干扰）。预下与播放全速并行（用户
/// 2026-12-04 口径：带宽无所谓，不许程序让人等；
/// URLSession 下载几乎不占 CPU，不与解码抢资源）
final class MediaProxyFullWarmer: NSObject, URLSessionDataDelegate {

    /// IP 字面量主机证书放行（网飞猫配套，口径见
    /// IPLiteralTLS）：只放 IP 主机，域名照常校验
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) -> Void
    ) {
        IPLiteralTLS.handle(challenge, completionHandler: completionHandler)
    }
    private let remoteURL: URL
    private let headers: [String: String]
    private let sourceId: String
    private let directory: URL
    let fileKey: String
    private var session: URLSession?
    private var fileHandle: FileHandle?
    private var received: Int64 = 0
    private var expectedTotal: Int64 = -1
    private var contentType: String?
    private var responseAccepted = false
    private var writeFailed = false
    private var completed = false
    var onComplete: ((ProxyFullPrefetchEntry?) -> Void)?
    /// build263 闸/取消：任务句柄 + 取消标记（锁护，
    /// cancel/suspend 从引擎/页面线程调，delegate
    /// 回调在会话队列）
    private var dataTask: URLSessionDataTask?
    private var cancelled = false
    private let stateLock = NSLock()
    var wasCancelled: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return cancelled
    }

    /// 闸暂停：suspend 在途任务（已下字节留 .part，
    /// resume 续下，不重下）
    func suspend() {
        stateLock.lock()
        let task = dataTask
        stateLock.unlock()
        task?.suspend()
    }

    func resume() {
        stateLock.lock()
        let task = dataTask
        let isCancelled = cancelled
        stateLock.unlock()
        if !isCancelled { task?.resume() }
    }

    /// 切条/切集取消旧目标：取消任务，收尾走
    /// didCompleteWithError 的残片清理 + onComplete
    /// （wasCancelled 区分主动取消与真失败）
    func cancel() {
        stateLock.lock()
        cancelled = true
        let task = dataTask
        stateLock.unlock()
        if let task {
            // 闸暂停中的任务先 resume 再 cancel，
            // 保证 didComplete 收尾一定送达
            task.resume()
            task.cancel()
        }
        // 还没 start 出任务就被取消：只标记，
        // start() 入口见标记直接 finish 收尾
        // （那时 onComplete 已挂好，不丢清理）；
        // start 进行中被取消则由建任务后的
        // alreadyCancelled 检查走任务取消收尾
    }

    private var partURL: URL {
        directory.appendingPathComponent(fileKey + ".part")
    }
    private var binURL: URL {
        directory.appendingPathComponent(fileKey + ".bin")
    }
    private var metaURL: URL {
        directory.appendingPathComponent(fileKey + ".json")
    }

    init(
        url: URL, headers: [String: String], sourceId: String,
        directory: URL, fileKey: String
    ) {
        self.remoteURL = url
        self.headers = headers
        self.sourceId = sourceId
        self.directory = directory
        self.fileKey = fileKey
        super.init()
    }

    func start() {
        // build263：start 前已被切条/切集取消
        if wasCancelled {
            finish(with: nil)
            return
        }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: partURL.path) {
                try fileManager.removeItem(at: partURL)
            }
            guard fileManager.createFile(atPath: partURL.path, contents: nil),
                  let handle = try? FileHandle(forWritingTo: partURL) else {
                finish(with: nil)
                return
            }
            fileHandle = handle
        } catch {
            finish(with: nil)
            return
        }
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 120
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 3600
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(
                forModule: sourceId.isEmpty ? nil : sourceId
            )
        )
        let created = URLSession(
            configuration: configuration, delegate: self,
            delegateQueue: nil
        )
        session = created
        let dataTask = created.dataTask(with: request)
        // 整集预下是后台活：低优先级让当前播放取流
        // 先行（首页播放卡：预下与当前条同抢带宽，
        // 同优先级时缓冲见底反复卡顿）
        dataTask.priority = URLSessionTask.lowPriority
        stateLock.lock()
        self.dataTask = dataTask
        let alreadyCancelled = cancelled
        stateLock.unlock()
        // build263：start 前已被切条/切集取消的
        // 不再开下，直接走取消收尾
        if alreadyCancelled {
            dataTask.cancel()
        } else {
            dataTask.resume()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        switch http.statusCode {
        case 200:
            expectedTotal = http.expectedContentLength
            responseAccepted = true
        case 206:
            // 没发 Range 却回 206：只认起点 0 且总长有据的
            if let rawRange = http.value(
                   forHTTPHeaderField: "Content-Range"
               ), rawRange.hasPrefix("bytes "),
               Int64(rawRange.dropFirst(6)
                   .split(separator: "-").first ?? "") == 0,
               let totalText = rawRange.split(separator: "/").last,
               let total = Int64(totalText), total > 0 {
                expectedTotal = total
                responseAccepted = true
            }
        default:
            break
        }
        contentType = http.value(forHTTPHeaderField: "Content-Type")
        completionHandler(responseAccepted ? .allow : .cancel)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard !writeFailed, let fileHandle else { return }
        do {
            try fileHandle.write(contentsOf: data)
            received += Int64(data.count)
        } catch {
            writeFailed = true
            dataTask.cancel()
            return
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        session.invalidateAndCancel()
        guard !completed else { return }
        try? fileHandle?.close()
        fileHandle = nil
        let intact = error == nil && responseAccepted && !writeFailed
            && received > 0
            && (expectedTotal <= 0 || received == expectedTotal)
        guard intact else {
            try? FileManager.default.removeItem(at: partURL)
            finish(with: nil)
            return
        }
        // 转正：.part → .bin，再写元数据（地址原文/
        // 总长/类型/完成时刻），消费侧凭元数据校验
        let fileManager = FileManager.default
        do {
            if fileManager.fileExists(atPath: binURL.path) {
                try fileManager.removeItem(at: binURL)
            }
            try fileManager.moveItem(at: partURL, to: binURL)
            var meta: [String: Any] = [
                "url": remoteURL.absoluteString,
                "total": received,
                "at": Date().timeIntervalSince1970,
            ]
            if let contentType { meta["type"] = contentType }
            let metaData = try JSONSerialization.data(
                withJSONObject: meta
            )
            try metaData.write(to: metaURL, options: .atomic)
        } catch {
            try? fileManager.removeItem(at: partURL)
            try? fileManager.removeItem(at: binURL)
            finish(with: nil)
            return
        }
        finish(with: ProxyFullPrefetchEntry(
            remoteURL: remoteURL,
            fileURL: binURL,
            totalLength: received,
            contentType: contentType,
            storedAt: Date()
        ))
    }

    private func finish(with entry: ProxyFullPrefetchEntry?) {
        stateLock.lock()
        guard !completed else {
            stateLock.unlock()
            return
        }
        completed = true
        stateLock.unlock()
        onComplete?(entry)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // 与 MediaProxyFetch 同口径：跳转时补回凭据头
        var request = request
        for (name, value) in headers
        where request.value(forHTTPHeaderField: name) == nil {
            request.setValue(value, forHTTPHeaderField: name)
        }
        completionHandler(request)
    }
}

/// 一次回环连接的远端取流：把客户端（软件内核）的
/// Range 透传给远端，响应流式转发回客户端。
/// 传输与系统内核/模块桥同一套：
/// - 凭据头（计划 headers）逐字带上，重定向时补回；
/// - 传输变体阶梯：标准会话 → 全新临时会话 → 临时
///   会话 + TLS 最高 1.2；连接级失败（握手/连不上/
///   DNS/超时/连接丢失，GET 幂等）才换变体，成功
///   变体按主机记住；
/// - HTTP 403 退避重试：这类 CDN 对同一签名地址逐
///   请求间歇性 403（已知特性），回客户端前先以
///   0.8/1.5 秒退避重试 2 轮；仍 403 才把真实 403
///   转发给内核，由引擎的失败分类进恢复阶梯重取址。
/// 一旦开始向客户端转发字节就不再重试（字节流已出
/// 口），中途失败直接断开连接，内核/引擎侧收尾。
/// 全部状态只在 workQueue 上访问。
final class MediaProxyFetch: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {

    /// IP 字面量主机证书放行（网飞猫配套，口径见
    /// IPLiteralTLS）：只放 IP 主机，域名照常校验
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) -> Void
    ) {
        IPLiteralTLS.handle(challenge, completionHandler: completionHandler)
    }
    /// 与 ModuleHostBridge.TransportVariant 同义的变体阶梯
    private enum Variant: Int, CaseIterable {
        case standard = 0
        case fresh = 1
        case freshTLS12 = 2
    }

    private static var variantByHost: [String: Int] = [:]
    private static let variantLock = NSLock()

    private let registration: MediaProxyRegistration
    private let remoteURL: URL
    private let rangeHeader: String?
    private let connection: NWConnection
    var onFinished: (() -> Void)?

    private let workQueue = DispatchQueue(label: "lvguo.mediaproxy.fetch")
    private lazy var delegateQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.underlyingQueue = workQueue
        return queue
    }()

    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var variantOrder: [Variant] = []
    private var variantIndex = 0
    private var httpRetries = 0
    private var pendingHTTPStatus: Int?
    private let deadline = Date().addingTimeInterval(45)

    private var committed = false
    private var finalStatus = 0
    private var outBuffer = Data()
    private var sending = false
    private var taskSuspended = false
    private var taskDone = false
    private var forwardedBytes: Int64 = 0
    // 存活记录（优化轮 2.2.5 线 B）：已成功交付给客
    // 户端的累计字节与最近一次交付时刻，只在 pump 的
    // 发送成功回调里更新（全部正文/本地供流/预热头部
    // 都经 pump 这一条出口，无第二处）。供引擎首帧看
    // 门狗经 LocalFileServer.proxyLiveness 查询代理是
    // 否还在进字节。自带锁与写点所在的 workQueue 解
    // 耦，查询方跨线程读不必跳队列
    private var deliveredBytes: Int64 = 0
    private var lastDeliveredAt: Date?
    private let livenessLock = NSLock()
    private var finished = false
    private var aborted = false
    // 断点续传（修复轮 38）：已提交响应后上游断流时，
    // 从已收字节处续接同一条客户端流，不整路作废
    private var totalLength: Int64 = -1
    private var rangeStart: Int64 = 0
    private var rangeExpectedBytes: Int64 = -1
    private var resumeAttempts = 0
    /// 上次续传时的已转发字节：续传后有字节推进即
    /// 重置连续失败预算（封顶仍为 6 次连续无推进）
    private var lastResumeForwardedBytes: Int64 = 0
    private var resumeRangeOverride: String?
    // 头部预热消费（优化轮 2.2.1 线 D）：命中预热时
    // 头部先暂存不发，等上游对续传起点的校验通过才
    // 定版发出；校验未过一字节未发、整段弃用走原流程
    private var warmEntry: ProxyHeadWarmEntry?
    private var warmValidationPending = false
    private var warmFallbackRestart = false
    // 整集预下本地供流（优化轮 2.2.3 线 A）：命中完
    // 整预下时从本地文件切片喂流，句柄与剩余字节只
    // 在 workQueue 上访问
    private var localHandle: FileHandle?
    private var localRemaining: Int64 = 0

    init(
        registration: MediaProxyRegistration, remoteURL: URL,
        rangeHeader: String?, connection: NWConnection
    ) {
        self.registration = registration
        self.remoteURL = remoteURL
        self.rangeHeader = rangeHeader
        self.connection = connection
        if let rangeHeader,
           rangeHeader.hasPrefix("bytes=") {
            let parts = rangeHeader.dropFirst(6).split(separator: "-")
            rangeStart = Int64(parts.first ?? "") ?? 0
            if parts.count > 1, let end = Int64(parts[1]),
               end >= rangeStart {
                rangeExpectedBytes = end - rangeStart + 1
            }
        }
    }

    /// 日记描述：远端地址类型@主机 + 本次 Range（不带
    /// 路径明细与签名参数，与资源代理侧同一口径）
    private var logDescription: String {
        let range = rangeHeader.map { "Range \($0)" } ?? "全量"
        return "\(PlaybackResourceLoader.classify(remoteURL)) \(range)"
    }

    /// 注册 token（存活查询的聚合键：引擎注册回环代
    /// 理时拿到的就是这个 token）
    var proxyToken: String { registration.token }

    /// 存活快照：已成功交付给客户端的累计字节与最近
    /// 一次交付时刻（还未交付过任何字节时为 nil）
    func livenessSnapshot() -> (deliveredBytes: Int64, lastByteAt: Date?) {
        livenessLock.lock()
        defer { livenessLock.unlock() }
        return (deliveredBytes, lastDeliveredAt)
    }

    func start() {
        workQueue.async { [weak self] in
            guard let self else { return }
            // 整集预下命中直接本地供流（定版收尾，不
            // 发上游请求）；头部即全量时 adopt 内部定
            // 版收尾（返回 true）；其余情况（含待校验
            // 的续传）照常走尝试轮次
            if self.adoptFullPrefetchIfAvailable() { return }
            if self.adoptWarmHeadIfAvailable() { return }
            self.startRound()
        }
    }

    /// 整集预下认领（优化轮 2.2.3 线 A）：远端地址命
    /// 中一份完整预下时，按客户端 Range 从本地文件
    /// 切片供流——用与上游同形的合成响应走既有
    /// commit() 定版：状态/Content-Range/总长都按切
    /// 片真实值填，commit 的 ⑧ 账目校准照常复核（起
    /// 点由 Content-Range 校准、与本地切片天然一致），
    /// 字节随后经同一条 outBuffer/pump 通道喂出。
    /// Range 解析有一丝不确定（多段/越界/损坏）就整
    /// 段放弃、回退原上游流程。返回 true 表示已定版
    /// 并开始本地供流，不要再走 startRound
    private func adoptFullPrefetchIfAvailable() -> Bool {
        guard let entry = LocalFileServer.shared
            .fullPrefetchEntry(for: remoteURL) else { return false }
        let total = entry.totalLength
        var sliceStart: Int64 = 0
        var sliceLength = total
        var status = 200
        if let rangeHeader, rangeHeader.hasPrefix("bytes=") {
            let parts = rangeHeader.dropFirst(6).split(
                separator: "-", omittingEmptySubsequences: false
            )
            guard parts.count == 2 else { return false }
            if parts[0].isEmpty {
                // 后缀 Range：末尾 N 字节
                guard let count = Int64(parts[1]), count > 0
                else { return false }
                sliceLength = min(count, total)
                sliceStart = total - sliceLength
            } else {
                guard let start = Int64(parts[0]),
                      start >= 0, start < total else { return false }
                sliceStart = start
                if parts[1].isEmpty {
                    sliceLength = total - start
                } else if let end = Int64(parts[1]), end >= start {
                    sliceLength = min(end, total - 1) - start + 1
                } else {
                    return false
                }
            }
            status = 206
        }
        guard let handle = try? FileHandle(forReadingFrom: entry.fileURL)
        else { return false }
        do {
            try handle.seek(toOffset: UInt64(sliceStart))
        } catch {
            try? handle.close()
            return false
        }
        // commit() 的 2xx 成功变体记账要 variantOrder
        // 已就位（平时由 startRound 填）：本地供流不走
        // startRound，这里按同口径提前填好
        variantOrder = Self.variantOrder(for: remoteURL.host ?? "")
        variantIndex = 0
        var fields: [String: String] = [
            "Content-Type": entry.contentType
                ?? "application/octet-stream",
            "Content-Length": "\(sliceLength)",
        ]
        if status == 206 {
            fields["Content-Range"] =
                "bytes \(sliceStart)-\(sliceStart + sliceLength - 1)/\(total)"
        }
        guard let response = HTTPURLResponse(
            url: remoteURL, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: fields
        ) else {
            try? handle.close()
            return false
        }
        // 账面先对齐切片真实值，commit 的校准复核自然
        // 无差，不会把本地供流误记成「起点不一致」
        rangeStart = sliceStart
        rangeExpectedBytes = status == 206 ? sliceLength : -1
        localHandle = handle
        localRemaining = sliceLength
        commit(response)
        DiaryStore.shared.add("代理整集预下命中：本地供流")
        feedLocalFile()
        return true
    }

    /// 本地供流喂数：每步最多往 outBuffer 补 256KB，
    /// 缓冲积压过 1MB 就歇 50ms 等 pump 排空（与上游
    /// 路径的背压口径一致），防大文件整段读进内存。
    /// 文件比元数据短（损坏）时按既有截断口径收尾
    private func feedLocalFile() {
        guard !finished, !aborted, let handle = localHandle else {
            return
        }
        if localRemaining <= 0 {
            try? handle.close()
            localHandle = nil
            taskDone = true
            maybeFinish()
            return
        }
        if outBuffer.count > 1 << 20 {
            workQueue.asyncAfter(deadline: .now() + 0.05) {
                [weak self] in
                self?.feedLocalFile()
            }
            return
        }
        let want = Int(min(Int64(256 * 1024), localRemaining))
        let chunk: Data?
        do {
            chunk = try handle.read(upToCount: want)
        } catch {
            chunk = nil
        }
        guard let chunk, !chunk.isEmpty else {
            try? handle.close()
            localHandle = nil
            localRemaining = 0
            noteTruncationIfIncomplete()
            taskDone = true
            maybeFinish()
            return
        }
        outBuffer.append(chunk)
        forwardedBytes += Int64(chunk.count)
        localRemaining -= Int64(chunk.count)
        pump()
        workQueue.async { [weak self] in self?.feedLocalFile() }
    }

    /// 预热头部认领：只接「从 0 起的开放式请求」——
    /// 定端 Range 的长度账目、后缀 Range 的起点都无
    /// 法由头部顶替，一丝不确定就不用（正确性优先
    /// 于提速）。远端地址须与预热时完全一致（暂存消
    /// 费在 LocalFileServer.takeProxyHeadWarm）。返回
    /// true 表示已定版收尾、不要再走 startRound
    private func adoptWarmHeadIfAvailable() -> Bool {
        let fromZero = rangeHeader.map {
            $0.hasPrefix("bytes=0-")
        } ?? true
        guard rangeStart == 0, rangeExpectedBytes == -1,
              fromZero,
              let entry = LocalFileServer.shared
                  .takeProxyHeadWarm(for: remoteURL)
        else { return false }
        if entry.reachedEnd
            || (entry.totalLength > 0
                && Int64(entry.data.count) >= entry.totalLength) {
            // 头部即全量正文：直接以预热口径定版发
            // 出，不发上游请求
            commitWarmHead(entry, resumeResponse: nil)
            taskDone = true
            maybeFinish()
            return true
        }
        // 头部暂存、先向上游发续传请求验起点：通过
        // 才定版发头部（见 handleWarmValidation）
        warmEntry = entry
        resumeRangeOverride = "bytes=\(entry.data.count)-"
        warmValidationPending = true
        return false
    }

    /// 客户端断开（内核切集/退出/换核）：静默中止
    func abort() {
        workQueue.async { [weak self] in
            guard let self, !self.finished else { return }
            self.aborted = true
            self.task?.cancel()
            self.session?.invalidateAndCancel()
            self.finish()
        }
    }

    // MARK: 尝试轮次（变体阶梯 + 403 退避）

    private func startRound() {
        guard !finished, !aborted else { return }
        variantOrder = Self.variantOrder(for: remoteURL.host ?? "")
        variantIndex = 0
        startAttempt()
    }

    private static func variantOrder(for host: String) -> [Variant] {
        variantLock.lock()
        let preferred = variantByHost[host.lowercased()]
        variantLock.unlock()
        var order: [Variant] = []
        if let preferred, let variant = Variant(rawValue: preferred) {
            order.append(variant)
        }
        for variant in Variant.allCases where !order.contains(variant) {
            order.append(variant)
        }
        return order
    }

    private func startAttempt() {
        guard !finished, !aborted else { return }
        let variant = variantOrder[variantIndex]
        var request = URLRequest(url: remoteURL)
        // 流式代理超时 20→120 秒：慢 CDN/长片分片
        // 20 秒无字节即断会误杀健康慢流，续传兜底仍在
        request.timeoutInterval = 120
        for (name, value) in registration.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let effectiveRange = resumeRangeOverride ?? rangeHeader {
            request.setValue(effectiveRange, forHTTPHeaderField: "Range")
        }
        let configuration: URLSessionConfiguration
        switch variant {
        case .standard:
            configuration = .default
        case .fresh:
            configuration = .ephemeral
        case .freshTLS12:
            configuration = .ephemeral
            configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
            configuration.tlsMaximumSupportedProtocolVersion = .TLSv12
        }
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(
                forModule: registration.sourceId.isEmpty
                    ? nil : registration.sourceId
            )
        )
        let created = URLSession(
            configuration: configuration, delegate: self,
            delegateQueue: delegateQueue
        )
        session = created
        let dataTask = created.dataTask(with: request)
        task = dataTask
        dataTask.resume()
    }

    /// 连接级失败可否换变体重试（与 ModuleHostBridge
    /// isRetryable 同口径；媒体取流恒为 GET 幂等，
    /// 超时/连接丢失也可换）
    private static func isRetryable(code: Int?) -> Bool {
        guard let code else { return false }
        switch code {
        case NSURLErrorSecureConnectionFailed,
             NSURLErrorCannotConnectToHost,
             NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorTimedOut,
             NSURLErrorNetworkConnectionLost:
            return true
        default:
            return false
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !finished, !aborted,
              let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        // 403 退避：先在本层重试（同一签名地址换个
        // 时刻重取常能通），耗尽才把真实 403 转发出去
        if http.statusCode == 403, httpRetries < 2,
           Date() < deadline {
            pendingHTTPStatus = 403
            completionHandler(.cancel)
            return
        }
        if warmValidationPending {
            // 预热头部续传校验（优化轮 2.2.1 线 D）：
            // 头部尚未发给客户端，本响应只决定头部的
            // 去留，校验逻辑见 handleWarmValidation
            handleWarmValidation(
                http, completionHandler: completionHandler
            )
            return
        }
        if committed {
            // 断点续传的响应（修复轮 38）：响应头早已发
            // 给客户端，这里只收正文；且必须是 206 且
            // 起点与已收字节严丝合缝，否则宁可截断也不
            // 能把错位字节接进流里
            let expectedStart = rangeStart + forwardedBytes
            var startMatches = false
            if http.statusCode == 206,
               let contentRange = http.value(
                   forHTTPHeaderField: "Content-Range"
               ),
               contentRange.hasPrefix("bytes ") {
                let startText = contentRange.dropFirst(6)
                    .split(separator: "-").first ?? ""
                startMatches = Int64(startText) == expectedStart
            }
            guard startMatches else {
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
            return
        }
        commit(http)
        completionHandler(.allow)
    }

    /// 响应定版：状态行与关键头转发给客户端，之后只流式转发正文
    private func commit(_ http: HTTPURLResponse) {
        committed = true
        finalStatus = http.statusCode
        // 账目校准（优化轮 ⑧）：rangeStart 此前只是客
        // 户端请求头里的声明值，上游未必按它供数——
        // 200 全量回复（忽略 Range）实际起点是 0，206
        // 的实际起点以 Content-Range 为准，后缀 Range
        //（bytes=-N）在 init 里更是根本算不出起点。续
        // 传的偏移与完整度判定全从 rangeStart 起算，
        // 账面起点与真实首字节一旦错位，续传就会拼出
        // 带洞/重叠的字节流喂给解码器（参考帧丢失、
        // POC 错误的根源之一），而转发给客户端的状态
        // 行/Content-Range/Content-Length 又都是上游
        // 原值、表面自洽，等于把残缺流伪装成连续流。
        // 这里按响应把账面校准到真实起点；转发口径
        // 不动（上游原值本就与真实起点自洽）
        let requestedStart = rangeStart
        if http.statusCode == 200 {
            // 上游忽略 Range 全量供数：正文从第 0 字节起
            rangeStart = 0
            rangeExpectedBytes = -1
        } else if http.statusCode == 206,
                  let contentRange = http.value(
                      forHTTPHeaderField: "Content-Range"
                  ) {
            let rangeText = contentRange.hasPrefix("bytes ")
                ? String(contentRange.dropFirst(6)) : contentRange
            let headText = rangeText.split(separator: "/").first
                .map(String.init) ?? rangeText
            let bounds = headText.split(separator: "-")
            if let first = bounds.first, let actualStart = Int64(first) {
                rangeStart = actualStart
                if bounds.count > 1, let actualEnd = Int64(bounds[1]),
                   actualEnd >= actualStart {
                    rangeExpectedBytes = actualEnd - actualStart + 1
                }
            }
        }
        if rangeStart != requestedStart {
            DiaryStore.shared.add(
                "媒体代理：\(logDescription) 上游实际起点 \(rangeStart) 与请求起点 \(requestedStart) 不一致，续传账目按实际起点校准"
            )
        }
        // 资源总长（修复轮 38，断点续传的依据）：优先
        // Content-Range 的总量，其次 200 的全长，再次
        // 206 的「起点 + 本段长」
        if let contentRange = http.value(
               forHTTPHeaderField: "Content-Range"
           ),
           let totalText = contentRange.split(separator: "/").last,
           let total = Int64(totalText), total > 0 {
            totalLength = total
        } else if http.statusCode == 200,
                  http.expectedContentLength >= 0 {
            totalLength = http.expectedContentLength
        } else if http.statusCode == 206,
                  http.expectedContentLength >= 0 {
            totalLength = rangeStart + http.expectedContentLength
        }
        if (200...299).contains(http.statusCode) {
            let variant = variantOrder[variantIndex]
            let host = (remoteURL.host ?? "").lowercased()
            Self.variantLock.lock()
            if Self.variantByHost[host] != variant.rawValue {
                Self.variantByHost[host] = variant.rawValue
            }
            Self.variantLock.unlock()
        }
        let phrase = HTTPURLResponse.localizedString(
            forStatusCode: http.statusCode
        )
        var head = "HTTP/1.1 \(http.statusCode) \(phrase)\r\n"
        let contentType = http.value(forHTTPHeaderField: "Content-Type")
            ?? "application/octet-stream"
        head += "Content-Type: \(contentType)\r\n"
        if let range = http.value(forHTTPHeaderField: "Content-Range") {
            head += "Content-Range: \(range)\r\n"
        }
        if http.expectedContentLength >= 0 {
            head += "Content-Length: \(http.expectedContentLength)\r\n"
        }
        head += "Accept-Ranges: bytes\r\nConnection: close\r\n\r\n"
        outBuffer.append(Data(head.utf8))
        pump()
    }

    /// 预热头部续传校验（优化轮 2.2.1 线 D）：上游对
    /// 「从头部长度处续」的回应必须是 206 且
    /// Content-Range 起点与头部长度严丝合缝、总长两
    /// 侧都有值时还必须一致、且 206 的总长必须有据
    /// （定版头要按全程范围重写 Content-Range）——
    /// 全过才把头部定版发出并放行本响应续流。回 200
    /// 表示上游忽略 Range 全量供数：弃用暂存头部、
    /// 本响应直接按原流程定版（正文从 0 起、无重复
    /// 无空洞）。其余情况一律取消本响应、弃用头部，
    /// 由 didComplete 按客户端原始请求重开原流程
    private func handleWarmValidation(
        _ http: HTTPURLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let entry = warmEntry else {
            warmValidationPending = false
            completionHandler(.cancel)
            return
        }
        let headCount = Int64(entry.data.count)
        if http.statusCode == 200 {
            DiaryStore.shared.add(
                "媒体代理：\(logDescription) 预热续传被上游忽略（200 全量），弃用预热头部走原流程"
            )
            clearWarmStaging()
            commit(http)
            completionHandler(.allow)
            return
        }
        var startMatches = false
        var resumeTotal: Int64 = -1
        if http.statusCode == 206,
           let contentRange = http.value(
               forHTTPHeaderField: "Content-Range"
           ),
           contentRange.hasPrefix("bytes ") {
            let startText = contentRange.dropFirst(6)
                .split(separator: "-").first ?? ""
            startMatches = Int64(startText) == headCount
            if let totalText = contentRange.split(separator: "/").last,
               let total = Int64(totalText), total > 0 {
                resumeTotal = total
            }
        }
        let warmTotal = entry.totalLength
        let totalsConflict = warmTotal > 0 && resumeTotal > 0
            && warmTotal != resumeTotal
        let totalKnown = warmTotal > 0 || resumeTotal > 0
            || entry.statusCode == 200
        if startMatches, !totalsConflict, totalKnown {
            warmValidationPending = false
            warmEntry = nil
            resumeRangeOverride = nil
            commitWarmHead(entry, resumeResponse: http)
            completionHandler(.allow)
            return
        }
        DiaryStore.shared.add(
            "媒体代理：\(logDescription) 预热续传起点校验未过（状态 \(http.statusCode)），弃用预热头部走原流程"
        )
        clearWarmStaging()
        warmFallbackRestart = true
        completionHandler(.cancel)
    }

    private func clearWarmStaging() {
        warmEntry = nil
        warmValidationPending = false
        resumeRangeOverride = nil
    }

    /// 预热头部定版：以预热时存下的响应口径给客户端
    /// 发状态行与关键头，随后把头部字节作为首段正文
    /// 入队。账目与 commit() 同规：起点恒 0（预热请
    /// 求从 bytes=0- 起取、206 起点在存入时已验为
    /// 0）；总长按预热条目推导、缺失时用续传响应的
    /// Content-Range 总量补；206 的 Content-Range 按
    /// 全程范围重写（预热存的是头部段范围，直接转发
    /// 会把整条流截成头部长度）。定版后上游断流走
    /// 既有 ⑧ 断点续传（expectedStart 按
    /// rangeStart + forwardedBytes 校验，头部字节已
    /// 计入 forwardedBytes，严丝合缝）
    private func commitWarmHead(
        _ entry: ProxyHeadWarmEntry,
        resumeResponse: HTTPURLResponse?
    ) {
        committed = true
        finalStatus = entry.statusCode
        rangeStart = 0
        rangeExpectedBytes = -1
        var total = entry.totalLength
        if total <= 0, let resumeResponse,
           let contentRange = resumeResponse.value(
               forHTTPHeaderField: "Content-Range"
           ),
           let totalText = contentRange.split(separator: "/").last,
           let resumeTotal = Int64(totalText), resumeTotal > 0 {
            total = resumeTotal
        }
        totalLength = total
        if let resumeResponse,
           (200...299).contains(resumeResponse.statusCode) {
            // 与 commit() 同规：成功变体按主机记住
            let variant = variantOrder[variantIndex]
            let host = (remoteURL.host ?? "").lowercased()
            Self.variantLock.lock()
            if Self.variantByHost[host] != variant.rawValue {
                Self.variantByHost[host] = variant.rawValue
            }
            Self.variantLock.unlock()
        }
        let phrase = HTTPURLResponse.localizedString(
            forStatusCode: entry.statusCode
        )
        var head = "HTTP/1.1 \(entry.statusCode) \(phrase)\r\n"
        let contentType = entry.contentType
            ?? "application/octet-stream"
        head += "Content-Type: \(contentType)\r\n"
        if entry.statusCode == 206, total > 0 {
            head += "Content-Range: bytes 0-\(total - 1)/\(total)\r\n"
        }
        if total >= 0 {
            head += "Content-Length: \(total)\r\n"
        }
        head += "Accept-Ranges: bytes\r\nConnection: close\r\n\r\n"
        outBuffer.append(Data(head.utf8))
        outBuffer.append(entry.data)
        forwardedBytes += Int64(entry.data.count)
        DiaryStore.shared.add(
            "代理头部预热命中：先发 \(entry.data.count) 字节"
        )
        pump()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data
    ) {
        guard !finished, !aborted, committed else { return }
        outBuffer.append(data)
        forwardedBytes += Int64(data.count)
        if outBuffer.count > 1 << 20, !taskSuspended {
            taskSuspended = true
            dataTask.suspend()
        }
        pump()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        self.session?.invalidateAndCancel()
        self.session = nil
        self.task = nil
        guard !finished else { return }
        if aborted {
            finish()
            return
        }
        // 预热续传校验未过后的重开（优化轮 2.2.1 线
        // D）：取消是本类在响应校验里自己下的、头部一
        // 字节未发，落到这里只做一件事——按客户端原
        // 始请求从头走原流程（续传覆盖已在校验处清掉）
        if warmFallbackRestart {
            warmFallbackRestart = false
            startRound()
            return
        }
        // 403 退避重试：换一轮（变体顺序重排）再取
        if let status = pendingHTTPStatus {
            pendingHTTPStatus = nil
            httpRetries += 1
            let backoff: [Double] = [0.8, 1.5]
            let delay = backoff[min(httpRetries - 1, backoff.count - 1)]
            DiaryStore.shared.add(
                "媒体代理：\(logDescription) → \(status)（第 \(httpRetries) 次，\(delay) 秒后退避重试）"
            )
            workQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.startRound()
            }
            return
        }
        if let error {
            let nsError = error as NSError
            if !committed {
                let code = nsError.domain == NSURLErrorDomain
                    ? nsError.code : nil
                if Self.isRetryable(code: code),
                   variantIndex + 1 < variantOrder.count,
                   Date() < deadline {
                    DiaryStore.shared.add(
                        "媒体代理：\(logDescription) 传输变体 \(variantOrder[variantIndex].rawValue) 失败（\(nsError.domain) \(nsError.code)），换连接重试"
                    )
                    variantIndex += 1
                    startAttempt()
                    return
                }
                DiaryStore.shared.add(
                    "媒体代理：\(logDescription) 传输失败：\(nsError.domain) \(nsError.code)"
                )
                sendSynthetic(status: 502)
                return
            }
            if nsError.domain != NSURLErrorDomain
                || nsError.code != NSURLErrorCancelled {
                DiaryStore.shared.add(
                    "媒体代理：\(logDescription) 传输中断：\(nsError.domain) \(nsError.code)（已转发 \(forwardedBytes) 字节）"
                )
            }
            // 背压 suspend 期间的失败不计续传预算：
            // 是本端主动暂停远端任务，不是上游断流
            if taskSuspended {
                taskSuspended = false
                if tryResume(countAttempt: false) {
                    return
                }
            } else if nsError.domain == NSURLErrorDomain,
               nsError.code != NSURLErrorCancelled,
               tryResume() {
                return
            }
            noteTruncationIfIncomplete()
            taskDone = true
            maybeFinish()
            return
        }
        // 无错误但字节没传全（上游提前干净收尾）：同样续传
        if committed, tryResume() {
            return
        }
        noteTruncationIfIncomplete()
        taskDone = true
        maybeFinish()
    }

    /// 流收尾完整度核对（优化轮 ⑧）：续传耗尽或上游
    /// 提前收尾、字节没传全时，在日记里标明断点位置
    /// 与缺失量。连接随后按 Content-Length 未兑现关
    /// 闭，解码端能明确按数据缺失处理（丢弃残帧、走
    /// 恢复阶梯），而不是把残缺流误当连续流硬解
    private func noteTruncationIfIncomplete() {
        guard committed, !aborted else { return }
        let target = rangeExpectedBytes >= 0
            ? rangeExpectedBytes
            : (totalLength > 0 ? totalLength - rangeStart : -1)
        guard target > 0, forwardedBytes < target else { return }
        DiaryStore.shared.add(
            "媒体代理：\(logDescription) 流未传全即收尾（已转发 \(forwardedBytes)/\(target) 字节，断点在第 \(rangeStart + forwardedBytes) 字节），按截断关闭"
        )
    }

    /// 断点续传（修复轮 38）：已提交、总长已知、还没
    /// 传全时，从已收字节处重新发 Range 请求，把正文
    /// 接回同一条客户端流。上限 3 次；客户端已断开
    /// （aborted）或已收全时不续。返回 true 表示已安
    /// 排续传、本轮不要收尾
    private func tryResume(countAttempt: Bool = true) -> Bool {
        // 本次请求应收的字节数：定端 Range 按其长度，
        // 开放 Range / 全量按总长折算；已收满不续
        let target = rangeExpectedBytes >= 0
            ? rangeExpectedBytes
            : (totalLength > 0 ? totalLength - rangeStart : -1)
        // 有字节推进重置连续预算：上次续传后又转发了
        // 新字节，说明链路活着，不该累计到封顶
        if forwardedBytes > lastResumeForwardedBytes {
            resumeAttempts = 0
        }
        guard committed, !aborted, !finished,
              target > 0,
              forwardedBytes < target,
              resumeAttempts < 6 else { return false }
        if countAttempt {
            resumeAttempts += 1
        }
        lastResumeForwardedBytes = forwardedBytes
        let resumeFrom = rangeStart + forwardedBytes
        if rangeExpectedBytes >= 0 {
            // 定端 Range：续传也封顶在原请求末端，不多送
            resumeRangeOverride =
                "bytes=\(resumeFrom)-\(rangeStart + rangeExpectedBytes - 1)"
        } else {
            resumeRangeOverride = "bytes=\(resumeFrom)-"
        }
        taskSuspended = false
        DiaryStore.shared.add(
            "媒体代理：\(logDescription) 断点续传第 \(resumeAttempts) 次（从第 \(resumeFrom) 字节起，总长 \(totalLength)）"
        )
        let delay = 0.5 * Double(resumeAttempts)
        workQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.startAttempt()
        }
        return true
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // 跳转时系统会丢掉部分自定义头：把计划凭据头补回
        // （与系统内核资源代理的跳转处理同一口径）
        var request = request
        for (name, value) in registration.headers
        where request.value(forHTTPHeaderField: name) == nil {
            request.setValue(value, forHTTPHeaderField: name)
        }
        completionHandler(request)
    }

    // MARK: 向客户端转发（背压：缓冲过大暂停远端任务）

    private func pump() {
        guard !sending, !outBuffer.isEmpty, !finished else {
            maybeFinish()
            return
        }
        let count = min(outBuffer.count, 256 * 1024)
        let chunk = Data(outBuffer.prefix(count))
        outBuffer.removeFirst(count)
        sending = true
        connection.send(
            content: chunk, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.workQueue.async {
                    self.sending = false
                    if error == nil {
                        // 存活记录（优化轮 2.2.5 线 B）：
                        // 这一段已确认送达客户端，记一笔
                        self.livenessLock.lock()
                        self.deliveredBytes += Int64(count)
                        self.lastDeliveredAt = Date()
                        self.livenessLock.unlock()
                    }
                    if error != nil {
                        // 客户端已断开：中止远端取流
                        self.aborted = true
                        self.task?.cancel()
                        self.session?.invalidateAndCancel()
                        self.finish()
                        return
                    }
                    if self.taskSuspended, self.outBuffer.count < 256 * 1024 {
                        self.taskSuspended = false
                        self.task?.resume()
                    }
                    self.pump()
                }
            }
        )
    }

    /// 合成状态响应（远端连接级失败、连响应都没拿到时，
    /// 给内核一个可分类的状态码而不是无声断开）
    private func sendSynthetic(status: Int) {
        guard !committed, !finished else {
            finish()
            return
        }
        committed = true
        finalStatus = status
        let phrase = HTTPURLResponse.localizedString(forStatusCode: status)
        let head = "HTTP/1.1 \(status) \(phrase)\r\n"
            + "Content-Length: 0\r\nConnection: close\r\n\r\n"
        outBuffer.append(Data(head.utf8))
        taskDone = true
        pump()
    }

    private func maybeFinish() {
        guard taskDone, !sending, outBuffer.isEmpty, !finished else { return }
        if committed, finalStatus > 0 {
            if (200...299).contains(finalStatus) {
                registration.lock.lock()
                registration.completedCount += 1
                let count = registration.completedCount
                registration.lock.unlock()
                if count == 1 || count % 25 == 0 {
                    DiaryStore.shared.add(
                        "媒体代理：\(logDescription) → \(finalStatus)（第 \(count) 个，\(forwardedBytes) 字节）"
                    )
                }
            } else {
                DiaryStore.shared.add(
                    "媒体代理：\(logDescription) → \(finalStatus)（\(forwardedBytes) 字节）"
                )
            }
        }
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        try? localHandle?.close()
        localHandle = nil
        connection.cancel()
        onFinished?()
    }
}
