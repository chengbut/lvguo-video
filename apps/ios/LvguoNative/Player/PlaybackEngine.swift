import AVFoundation
import Combine
import CommonCrypto
import CoreMedia
import Foundation
import UIKit
import UniformTypeIdentifiers

/// 秒数转 Int 的安全口（181）：inf/NaN/超大有限值
/// 直接 Int(Double) 会运行时崩溃（直播无限时长、
/// 内核换址窗口的 inf 时长都真实出现过）。所有把
/// 位置/时长/缓冲写进日记与界面的转换走这里钳制
func safeSecondsInt(_ value: Double) -> Int {
    guard value.isFinite else { return 0 }
    return Int(min(max(value, -86400), 86400 * 7))
}

/// 时长/位置净化（181）：非有限或负数归 0，超大
/// 有限值钳到一周，防后续 Int 转换与进度比例溢出
func sanitizedSeconds(_ value: Double) -> Double {
    guard value.isFinite, value > 0 else { return 0 }
    return min(value, 86400 * 7)
}

/// 一个可选画质（对应模块播放计划里的一个 variant）：
/// 自带地址/播放列表文本/请求头，切换画质与恢复时的
/// 「备用线路」都直接用它重开，不必再问模块。
struct PlaybackVariant {
    var quality: Int = 0
    var url: URL? = nil
    /// 同画质备用线路地址（模块 variants[].backupUrls，
    /// lvguo 每档双 CDN）：主地址播放失败/起播超时时
    /// 播放页恢复链先按序切备用（同清晰度），切完仍
    /// 失败才走既有重新取址/换画质流程
    var backupUrls: [URL] = []
    var playlistText: String? = nil
    var headers: [String: String] = [:]
    /// 线路名（build252，模块 variant 的 lineName）：
    /// 同档多线靠它区分（超清2/极速蓝光/IK）；
    /// 无名源为空，显示回落原画质档不回归。
    /// 声明序在 headers 后：三处 requestFromPlan
    /// 成员初始化器按此序传参
    var lineName: String = ""
    /// 线路 id（模块 variant 的 siteId）：恢复链
    /// 重取址经 task.failedSiteId 回传模块
    var siteId: String = ""
    /// 该变体自带的 CENC 密钥（hex；只在内存流转，
    /// 绝不进日记/失败页，口径见 MediaVariant）
    var decryptionKeyHex: String = ""
    /// 来源源 id/名（build269 共用源画质试点）：
    /// 清晰度面板把勾选共用源的同集画质一起列出
    /// 并标源名，点选即切到该源的流；未勾选源
    /// 永不进面板。普通单源变体可为空
    var sourceId: String = ""
    var sourceName: String = ""

    /// 显示画质归一标准档（build252，安卓同口径）：
    /// 网飞猫用 quality-v 编码线路优先级
    /// （1080/1079/1078 同为 1080 档），离标准档
    /// ±10 内归一，菜单不再显 1079P 这种假档；
    /// 非标准名义值（如 900）原样保留不硬归
    var displayQuality: Int {
        let tiers = [360, 480, 540, 720, 1080, 1440, 2160]
        return tiers.first { abs($0 - quality) <= 10 }
            ?? quality
    }

    /// 清晰度显示名（build252）：有线路名显
    /// 「线路名 · 1080P」（名字已含画质数字不
    /// 重复拼），无名回落原「1080P/默认」
    var label: String {
        let name = lineName.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if name.isEmpty {
            return quality > 0
                ? "\(displayQuality)P" : "默认"
        }
        if quality >= 100,
           !name.contains(String(quality)) {
            return "\(name) · \(displayQuality)P"
        }
        return name
    }

    var isPlayable: Bool { url != nil || playlistText != nil }
}

/// 一次播放请求：与 Flutter 版 PlaybackPlan 对齐。
/// url 与 playlistText 至少有一个：只有播放列表文本时
/// （模块只回 m3u8 文本）经资源代理在本地合成播放。
struct PlaybackRequest {
    var url: URL? = nil
    /// 当前所选变体的同画质备用线路（模块
    /// backupUrls）：恢复链先切它再走既有流程；
    /// withVariant 时随变体一并换
    var backupUrls: [URL] = []
    var playlistText: String? = nil
    var headers: [String: String] = [:]
    var title: String = ""
    /// 续播起始位置（秒），0 = 从头
    var startPosition: Double = 0
    /// 全部可选画质（含当前），多于 1 个时播放页才显示清晰度入口
    var variants: [PlaybackVariant] = []
    /// 当前画质（variants 里对应项的 quality；0 = 自动/默认）
    var quality: Int = 0
    /// 当前所选变体的线路名/id（build252）：工具栏
    /// 当前档显示与恢复链失败反馈认它；withVariant
    /// 随变体一并换，switchedToBackup 切到某变体
    /// 地址时认领该变体身份
    var lineName: String = ""
    var siteId: String = ""
    /// 本地文件（下载目录里的文件）：失败文案与「改为在线播放」按本地处理
    var isLocal: Bool = false
    /// 来源模块 id（站源播放时有值）：资源代理按它取单独代理设置
    var sourceId: String = ""
    /// 平台 id（181）：爱优腾三平台共用一个模块
    /// sourceId，内核记忆只按模块会三平台互相污染
    /// （腾讯播成功的内核被爱奇艺/优酷直接套用）。
    /// 截流/网页源组装请求时填 tencent/iqiyi/youku，
    /// KernelMemoryStore.key 据此分键；普通源为空
    var platformId: String = ""
    /// 计划声明的时长（秒，模块 durationMs）：用于识别「提前结束」
    var expectedDuration: Double = 0
    /// 当前所选变体自带的 CENC 密钥（hex；只在内存
    /// 流转，绝不进日记/失败页）：有值时优先系统
    /// 内核——经资源代理本地解密转明文喂 AVPlayer
    /// （见 CENCResourceDecryptor），失败才回软件
    /// 内核并经 FFmpeg decryption_key 传入
    var decryptionKeyHex: String = ""
    /// 软解兜底标记（2.2.18）：链内解码停滞重建耗尽后改
    /// FFmpeg 软解重开。withVariant 按值复制保留本标记，
    /// 故恢复链换变体也不丢；makeOptions 据它关硬件解码
    var forceSoftwareDecode = false
    /// 推荐流来源标记（修复轮 23）：馈流与播放页共用
    /// 同一套引擎/选项工厂，缓冲定参只按此标记分流
    /// （软件内核起播阈值/缓冲上限、系统内核前向缓冲
    /// 目标），播放页直开的请求不带标记、保持默认
    var isFeedContext: Bool = false
    /// 锁集信息：有值时播放页不装载本请求，只出
    /// 简短提示「该集已锁定」（源不交叉、零弹窗）
    var lockedInfo: LockedEpisodeInfo? = nil
    /// 本地流尝试标记（localStream 取的官方流，
    /// 腾讯等）：确定性传输错误（ATS/TLS/404 类）
    /// 对它立刻判死切线、不走退避与同址直连/软
    /// 件内核白试，全线死了由会话层回网页线。
    /// 只标本地流——红果等原生源的 403 是按签名
    /// 掷骰子的 CDN 行为，死路等待的节奏不能动。
    /// withVariant/switchedToBackup 按值复制保留
    var isLocalStreamAttempt = false
    /// 磁力原始链接（magnetagg 等源 resolveMedia
    /// 回 type:"magnet"、url 即 magnet: 链接）：
    /// load 入口认 url 的 magnet scheme 拦截，
    /// 交 MagnetPlaybackCoordinator 边下边播后
    /// 以回环流地址重装；本字段在重装请求上
    /// 保留原链接，恢复链/重试认它复用同一
    /// BT 会话，不从零重下。withVariant 按值
    /// 复制保留；切到另一条 magnet 变体时
    /// load 以变体 url 为准刷新本字段
    var magnetURI: String = ""
    /// 已路由的磁力回环流标记：url 是本机
    /// MagnetStreamServer 的 127.0.0.1 地址，
    /// 不是远端直链——不走媒体代理二次转发、
    /// 不做变体审计/格式探针（探针 Range 会
    /// 扰动 piece 窗口）、强制软件内核
    /// （MKV 等容器系统内核不认）
    var isMagnetStream = false

    /// 本请求是否磁力计划（还没路由成交换环流）
    var isMagnetPlan: Bool {
        url?.scheme?.lowercased() == "magnet"
    }

    var isPlayable: Bool { url != nil || playlistText != nil }

    /// 换到另一个画质变体（保留起始位置/标题等会话信息）
    func withVariant(_ variant: PlaybackVariant) -> PlaybackRequest {
        var copy = self
        copy.url = variant.url
        copy.backupUrls = variant.backupUrls
        copy.playlistText = variant.playlistText
        copy.headers = variant.headers
        copy.quality = variant.quality
        copy.lineName = variant.lineName
        copy.siteId = variant.siteId
        copy.decryptionKeyHex = variant.decryptionKeyHex
        // build269 切到共用源画质：请求来源随变体
        // 一并换，资源代理/内核记忆按新源走；变体
        // 没标来源时保持原请求来源不乱改
        if !variant.sourceId.isEmpty {
            copy.sourceId = variant.sourceId
            copy.platformId = ""
        }
        return copy
    }

    /// 当前实际所选变体（build252）：先按地址/
    /// 列表文本本体匹配（切备用线路后 quality
    /// 可能还停在旧档，本体才是真值），匹配不到
    /// 再按 quality 找；都没有回 nil，调用方回落
    /// 请求自带 lineName/siteId
    var currentVariant: PlaybackVariant? {
        if let hit = variants.first(where: {
            $0.url != nil && $0.url == url
                && $0.playlistText == playlistText
        }) {
            return hit
        }
        return variants.first {
            $0.quality == quality
                && $0.playlistText == playlistText
                && $0.url == url
        }
    }

    /// 当前档显示名（build252）：认当前变体
    /// label，无变体时按请求自带线路名拼，
    /// 都没有回落原画质档/自动
    var currentQualityLabel: String {
        if let variant = currentVariant {
            // 0 档无名变体工具栏显「自动」（181
            // 口径），不显变体菜单的「默认」
            if variant.quality <= 0,
               variant.lineName.trimmingCharacters(
                   in: .whitespacesAndNewlines).isEmpty {
                return "自动"
            }
            return variant.label
        }
        let name = lineName.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if quality > 0 {
            var probe = PlaybackVariant()
            probe.quality = quality
            probe.lineName = name
            return probe.label
        }
        return name.isEmpty ? "自动" : name
    }
}

/// 带 TTL 的时间戳记忆表（193 精简抽共用）：键 →
/// 记录时刻（timeIntervalSince1970），落盘 AppData
/// 目录 JSON，惰性加载时清过期与超长键，条数封顶
/// 超限淘汰最旧。代理失败记忆与 403 主机记忆共用
/// 本实现，各持独立实例（独立 lock/storage/文件/
/// TTL），语义与抽取前两份逐字实现一致
final class TimestampMemoryStore {
    private let lock = NSLock()
    private var storage: [String: Double]?
    private let fileName: String
    private let ttl: TimeInterval
    private static let maxEntries = 256

    init(fileName: String, ttl: TimeInterval) {
        self.fileName = fileName
        self.ttl = ttl
    }

    private var fileURL: URL {
        AppData.directory.appendingPathComponent(fileName)
    }

    /// 读表（惰性加载 + 过期清理）：调用方须已持 lock
    private func loadLocked() -> [String: Double] {
        if let storage { return storage }
        var dict: [String: Double] = [:]
        if let raw = AppData.readJSONDictionary(fileURL) {
            let now = Date().timeIntervalSince1970
            for (key, value) in raw {
                guard key.count <= 256,
                      let stamp = (value as? NSNumber)?.doubleValue,
                      now - stamp < ttl else { continue }
                dict[key] = stamp
            }
        }
        storage = dict
        return dict
    }

    private func saveLocked(_ dict: [String: Double]) {
        storage = dict
        AppData.writeJSON(dict, to: fileURL)
    }

    /// 该键是否命中未过期的记忆（过期即清除落盘）
    func contains(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        var dict = loadLocked()
        guard let stamp = dict[key] else { return false }
        if Date().timeIntervalSince1970 - stamp >= ttl {
            dict[key] = nil
            saveLocked(dict)
            return false
        }
        return true
    }

    /// 记一次（同键刷新时间戳）；超限淘汰最旧的，
    /// 刚记的键不淘汰
    func record(_ key: String) {
        guard !key.isEmpty, key.count <= 256 else { return }
        lock.lock()
        var dict = loadLocked()
        dict[key] = Date().timeIntervalSince1970
        if dict.count > Self.maxEntries {
            let victims = dict
                .sorted { $0.value < $1.value }
                .prefix(dict.count - Self.maxEntries)
            for victim in victims where victim.key != key {
                dict[victim.key] = nil
            }
        }
        saveLocked(dict)
        lock.unlock()
    }

    /// 清除该键的记忆（无记录时不写盘）
    func clear(_ key: String) {
        guard !key.isEmpty else { return }
        lock.lock()
        var dict = loadLocked()
        if dict[key] != nil {
            dict[key] = nil
            saveLocked(dict)
        }
        lock.unlock()
    }
}

/// 代理 -12881 失败记忆（兜底快修）：某来源/主机经资源
/// 代理打开时被 AVPlayer 以 -12881 custom url not
/// redirect 拒收过，下次同来源/主机直接走直链+请求头，
/// 省掉先失败一轮的 2-3 秒。键复用 KernelMemoryStore.key
/// （src:<模块id> 优先，其次 host:<主机名>）。记忆带
/// 24 小时过期，且代理一旦成功打开即清除——主修分片
/// UTI 纠正后代理应能播，记忆只作兜底，不把能走代理
/// 的源永久打入直链
enum ProxyFailureMemoryStore {
    private static let store = TimestampMemoryStore(
        fileName: "proxy-failure-memory.json", ttl: 24 * 3600
    )

    /// 该请求是否命中未过期的代理失败记忆
    static func shouldSkipProxy(for request: PlaybackRequest) -> Bool {
        store.contains(KernelMemoryStore.key(for: request))
    }

    /// 记一次代理 -12881 失败（同键刷新时间戳）
    static func record(for request: PlaybackRequest) {
        store.record(KernelMemoryStore.key(for: request))
    }

    /// 代理成功打开即清除该来源/主机的失败记忆
    static func clear(for request: PlaybackRequest) {
        store.clear(KernelMemoryStore.key(for: request))
    }
}

/// 403 主机记忆：某 CDN 主机实播吃过严格口径 403
/// （日记 #222：红果 v26 主机全变体 403、备用 v13
/// 主机首帧 345ms），1 小时内起播/预解析优先选
/// backupUrls 的其他主机，不再每条先撞一轮 403
/// + 首帧超时。键只用主机名（403 是主机级拒绝，
/// 与模块无关）。该主机一旦成功出首帧即清除
/// （noteFirstFrameEvidence），不把已恢复的主机
/// 继续打入冷宫
enum Host403MemoryStore {
    private static let store = TimestampMemoryStore(
        fileName: "host-403-memory.json", ttl: 3600
    )

    /// 该主机是否在 1 小时 403 记忆期内
    static func isBlocked(host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        return store.contains(host)
    }

    /// 记一次实播 403（同主机刷新时间戳）
    static func record(host: String?) {
        guard let host, !host.isEmpty else { return }
        store.record(host)
    }

    /// 该主机成功出首帧即清除记忆
    static func clear(host: String?) {
        guard let host, !host.isEmpty else { return }
        store.clear(host)
    }
}

/// 本地流涓流记忆（227 腾讯）：定速已坐实
/// （约 1KB/s、1024 字节块、每请求垫 1 秒），
/// 原因没查实之前不赌形态修法，先让主人别
/// 每集白等。同平台同形态（协议+主机形态+
/// 容器扩展）涓流一次记一小时，期间点集取
/// 到同形态流直接回网页，不再装进播放器撞
/// 一遍；手动重试才放行再试本地（一次性令
/// 牌，见 retryFromUI）。形态变了（源换
/// https 域名/HLS）键就不同，不误伤新线
enum LocalStreamTrickleMemory {
    private static let store = TimestampMemoryStore(
        fileName: "local-stream-trickle-memory.json",
        ttl: 3600
    )
    private static let lock = NSLock()
    private static var manualRetryPlatforms:
        [String: Date] = [:]

    /// 形态键：平台|协议|IP或域名|扩展名。地
    /// 址、主机名、签名都不进键
    static func shapeKey(
        platform: String, url: URL?
    ) -> String {
        guard let url else { return "" }
        let ext = url.pathExtension.lowercased()
        var key = platform.isEmpty ? "未知平台" : platform
        key += "|" + (url.scheme?.lowercased() ?? "?")
        key += "|" + (IPLiteralTLS.isIPLiteralHost(
            url.host) ? "IP" : "域名")
        key += "|" + (ext.isEmpty ? "无扩展" : ext)
        return key
    }

    static func record(for request: PlaybackRequest) {
        store.record(shapeKey(
            platform: request.platformId,
            url: request.url))
    }

    /// 同平台同形态是否在一小时涓流记忆内
    static func isBlocked(
        platform: String, url: URL?
    ) -> Bool {
        store.contains(shapeKey(
            platform: platform, url: url))
    }

    /// 手动重试放行（一次性，2 分钟内消费）：
    /// 主人亲手点重试就是要再试本地，记忆不许
    /// 把人拦在门外；自动点集/连播/恢复链都
    /// 拿不到这个令牌
    static func allowManualRetry(platform: String) {
        guard !platform.isEmpty else { return }
        lock.lock()
        manualRetryPlatforms[platform] = Date()
        lock.unlock()
    }

    static func consumeManualRetry(
        platform: String
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let at = manualRetryPlatforms
            .removeValue(forKey: platform)
        else { return false }
        return Date().timeIntervalSince(at) < 120
    }
}

/// 干净探针（227 腾讯定速取证）：涓流命中、
/// 旧代理任务全取消之后，回网页的同时后台
/// 跑一次——闭区间 bytes=0-262143、5 秒封
/// 顶、只带源声明的头（UA/Referer/语言/
/// Origin），不并发、不补指纹头。228 订正
/// 旧注释：探针不带 Cookie 不是和播放的差
/// 异——播放也没带，cookieHeader 按平台域作
/// 用域算，腾讯 CDN 是 IP/异域主机，本就一
/// 条会话 cookie 都拼不进去；所以定速结论不
/// 能往「探针少了 Cookie」上推，也不做带
/// Cookie 的探针（会话明文出门，否了）。
/// 每平台每小时
/// 最多一次，结果只进日记：闭区间也 1KB/s
/// 就是节点对这条连接/账号定速，闭区间涌
/// 入才轮到怀疑开放尾形态。探针不挡看网页，
/// 失败也只记一行
final class LocalStreamCleanProbe: NSObject,
    URLSessionDataDelegate {
    private static let hourly = TimestampMemoryStore(
        fileName: "local-stream-probe-memory.json",
        ttl: 3600
    )
    private let platform: String
    private let shape: String
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var startedAt = Date()
    private var responseAt: Date?
    private var firstByteAt: Date?
    private var totalBytes: Int64 = 0
    private var chunks: [Int] = []
    private var status = 0
    private var finished = false
    /// 会话强持有 delegate，但会话本身要有人持
    /// 着才活到回调；探针自持到收尾
    private var selfHold: LocalStreamCleanProbe?

    private init(platform: String, shape: String) {
        self.platform = platform
        self.shape = shape
    }

    static func runIfDue(request: PlaybackRequest) {
        guard let url = request.url,
              url.scheme == "http" || url.scheme == "https"
        else { return }
        let platform = request.platformId.isEmpty
            ? "未知平台" : request.platformId
        guard !hourly.contains(platform) else {
            DiaryStore.shared.add(
                "干净探针：\(platform) 一小时内已探过，"
                    + "本轮不重复打")
            return
        }
        hourly.record(platform)
        let probe = LocalStreamCleanProbe(
            platform: platform,
            shape: LocalStreamTrickleMemory.shapeKey(
                platform: platform, url: url))
        probe.start(url: url, request: request)
    }

    private func start(
        url: URL, request: PlaybackRequest
    ) {
        selfHold = self
        var probeRequest = URLRequest(url: url)
        // 只用源声明的头：localStream 契约清洗
        // 后只剩这四类。request.headers 里就算
        // 有宿主按域拼的 Cookie（CDN 异域时本就
        // 没有），探针也一律不带
        let declared: Set<String> = [
            "user-agent", "referer",
            "accept-language", "origin",
        ]
        var sentNames: [String] = []
        for (name, value) in request.headers
        where declared.contains(name.lowercased()) {
            probeRequest.setValue(
                value, forHTTPHeaderField: name)
            sentNames.append(name)
        }
        probeRequest.setValue(
            "bytes=0-262143",
            forHTTPHeaderField: "Range")
        probeRequest.cachePolicy =
            .reloadIgnoringLocalCacheData
        probeRequest.timeoutInterval = 6
        let configuration =
            URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 1
        // 网络通道与播放代理一致（用户配了代理
        // 时探针绕开它，结论就对不上播放实况）
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(
                forModule: request.sourceId.isEmpty
                    ? nil : request.sourceId))
        let session = URLSession(
            configuration: configuration,
            delegate: self, delegateQueue: nil)
        self.session = session
        startedAt = Date()
        let task = session.dataTask(with: probeRequest)
        self.task = task
        DiaryStore.shared.add(
            "干净探针：\(platform) 旧任务已全取消，"
                + "后台闭区间 bytes=0-262143 探一次"
                + "（形态 \(shape) · 头="
                + (sentNames.isEmpty
                    ? "无"
                    : sentNames.sorted()
                        .joined(separator: "/"))
                + "/Range · 不带 Cookie · 5 秒封顶，"
                + "不挡回网页）")
        task.resume()
        DispatchQueue.global().asyncAfter(
            deadline: .now() + 5
        ) { [weak self] in
            self?.task?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler:
            @escaping (URLSession.ResponseDisposition)
                -> Void
    ) {
        lock.lock()
        responseAt = Date()
        status = (response as? HTTPURLResponse)?
            .statusCode ?? 0
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        lock.lock()
        if firstByteAt == nil { firstByteAt = Date() }
        totalBytes += Int64(data.count)
        if chunks.count < 64 { chunks.append(data.count) }
        let done = totalBytes >= 262144
        lock.unlock()
        if done { dataTask.cancel() }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let elapsed = Date().timeIntervalSince(startedAt)
        let ttfb = firstByteAt.map {
            Int($0.timeIntervalSince(startedAt) * 1000)
        }
        let responseMs = responseAt.map {
            Int($0.timeIntervalSince(startedAt) * 1000)
        }
        let bytes = totalBytes
        let chunkList = chunks
        let statusCode = status
        lock.unlock()
        let sinceFirst = firstByteAt.map {
            Date().timeIntervalSince($0)
        } ?? 0
        let rate = sinceFirst > 0.2
            ? Int(Double(bytes) / sinceFirst) : 0
        var line: String = "干净探针结果：\(platform)"
        line += " 状态=\(statusCode)"
        line += " 响应="
            + (responseMs.map { "\($0)ms" } ?? "无")
        line += " TTFB="
            + (ttfb.map { "\($0)ms" } ?? "无字节")
        line += " 总字节=\(bytes)"
        line += " 均速=\(rate) B/s"
        line += " 历时="
            + String(format: "%.1f", elapsed) + "秒"
        line += " 块=\(chunkList.count)个"
        line += chunkList.isEmpty
            ? "(无)"
            : "(" + chunkList.prefix(12)
                .map(String.init)
                .joined(separator: ",")
                + (chunkList.count > 12 ? ",…" : "")
                + " · 最大\(chunkList.max() ?? 0))"
        if let error {
            let nsError = error as NSError
            line += nsError.code == NSURLErrorCancelled
                ? (bytes >= 262144
                    ? " · 闭区间收满"
                    : " · 5秒封顶取消")
                : " · 错误 \(nsError.domain) \(nsError.code)"
        }
        line += " · 闭区间+源声明头+无Cookie，"
            + "与播放涓流同地址对照"
        DiaryStore.shared.add(line)
        session.invalidateAndCancel()
        selfHold = nil
    }
}

/// CENC 系统内核解密失败记忆（2026-12-18 主人定
/// 红果优先系统播放器）：解密准备判定不支持
/// （saiz/saio 无 senc、fMP4、方案未知）或解密后
/// 仍被系统内核格式拒收时，按「来源+画质」记一
/// 小时（只在内存、不落盘），期间同档直走软件内
/// 核，不再每集先撞一轮注定失败的系统尝试；网络
/// 类失败不记（节点抖动不该钉死系统路线），系统
/// 内核真播成功即清。换画质档不互毒（各档容器
/// 布局可能不同）
enum CENCSystemFailureMemory {
    private static let lock = NSLock()
    private static var recordedAt: [String: Date] = [:]
    private static let ttl: TimeInterval = 3600

    private static func key(for request: PlaybackRequest) -> String {
        let source = request.sourceId.isEmpty
            ? (request.url?.host ?? "") : request.sourceId
        return "\(source)|\(request.quality)"
    }

    static func shouldBypassSystem(for request: PlaybackRequest) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let key = key(for: request)
        guard let at = recordedAt[key] else { return false }
        if Date().timeIntervalSince(at) > ttl {
            recordedAt[key] = nil
            return false
        }
        return true
    }

    static func record(for request: PlaybackRequest) {
        lock.lock()
        recordedAt[key(for: request)] = Date()
        if recordedAt.count > 128 {
            let now = Date()
            recordedAt = recordedAt.filter {
                now.timeIntervalSince($0.value) <= ttl
            }
        }
        lock.unlock()
    }

    static func clear(for request: PlaybackRequest) {
        lock.lock()
        recordedAt[key(for: request)] = nil
        lock.unlock()
    }
}

extension PlaybackRequest {
    /// 是否可走「系统内核 + 资源代理本地解密」路线：
    /// 带 CENC 密钥的远端直链文件（非播放列表文本、
    /// 非 .m3u8、非本地文件）。HLS 的 EXT-X-KEY 与
    /// 本地加密文件不在此列，照旧走软件内核
    var isCENCDecryptableRoute: Bool {
        guard !decryptionKeyHex.isEmpty, !isLocal,
              playlistText == nil, let url else { return false }
        guard url.scheme == "http" || url.scheme == "https"
        else { return false }
        return url.pathExtension.lowercased() != "m3u8"
    }

    /// 备用线路候选全集：请求自带 + 当前变体自带
    /// （两处同源去重保序），排除当前地址本身
    var backupCandidates: [URL] {
        var candidates = backupUrls
        if let variant = variants.first(where: {
            $0.quality == quality && $0.url == url
        }) {
            for candidate in variant.backupUrls
            where !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }
        return candidates.filter { $0 != url }
    }

    /// 切到一条备用线路：换地址、丢与原地址绑定的
    /// 播放列表文本，剩余备用保留供下一轮继续切；
    /// 原主地址排到备用队尾（备用全挂时还有机会
    /// 回来试，403 记忆过期/节点恢复后可能已通）
    func switchedToBackup(_ backup: URL) -> PlaybackRequest {
        var switched = self
        let original = url
        switched.url = backup
        switched.playlistText = nil
        var remaining = backupCandidates.filter { $0 != backup }
        if let original, !remaining.contains(original) {
            remaining.append(original)
        }
        switched.backupUrls = remaining
        // 切到的备用地址若正是某变体本体（网飞猫
        // 主变体 backupUrls 挂的是其余线路地址），
        // 认领该变体的画质/线路名/id：菜单选中态、
        // 工具栏当前档与失败反馈都按新线路算；
        // 同档双 CDN 备用不在变体表里，不命中、
        // 身份不变（红果等源行为与此前一致）
        if let hit = variants.first(where: {
            $0.url == backup
        }) {
            switched.quality = hit.quality
            switched.lineName = hit.lineName
            switched.siteId = hit.siteId
            switched.decryptionKeyHex =
                hit.decryptionKeyHex
        }
        return switched
    }

    /// 起播/预解析的 403 主机避让：所选主机在
    /// 1 小时记忆期内、且有其他主机（未被记忆）
    /// 的备用线路时，直接以备用线路起播，省掉
    /// 先撞 403 + 首帧超时的整轮。无可用备用时
    /// 原样返回（照常试主地址，不无路可走）
    func applyingHost403Preference(
        logContext: String,
        excluding triedURLs: Set<String> = []
    ) -> PlaybackRequest {
        guard let host = url?.host,
              Host403MemoryStore.isBlocked(host: host),
              let backup = backupCandidates.first(where: {
                  let backupHost = $0.host ?? ""
                  return !backupHost.isEmpty
                      && backupHost != host
                      && !triedURLs.contains($0.absoluteString)
                      && !Host403MemoryStore.isBlocked(
                          host: backupHost
                      )
              })
        else { return self }
        let backupHost = backup.host ?? ""
        DiaryStore.shared.add(
            "403 主机记忆：\(logContext)主机 \(host) 近期 403，"
                + "优先备用线路主机 \(backupHost) 起播"
        )
        return switchedToBackup(backup)
    }
}

// MARK: - 带头资源代理

/// AVAssetResourceLoaderDelegate：把带 credentials 头的媒体
/// 请求全部收回自己手里发（自定义 scheme lvguo-media）。
/// 这是黑屏根因修复的核心：AVURLAsset 的
/// AVURLAssetHTTPHeaderFieldsKey 只作用于第一个请求，HLS 的
/// 变体列表与分片都不继承，CDN 按 Cookie/UA/Referer 鉴权时
/// 分片直接 403、画面永远黑。现在的做法：
/// - 播放列表与分片请求都经 delegate → 用 URLSession 带头重发；
/// - 播放列表响应做地址改写：相对/绝对地址统一改回自定义
///   scheme，保证后续每一个子请求都回到 delegate；
/// - 只有播放列表文本的计划：首个请求直接回文本（相对地址
///   按 Go NativeURL 的规则对 base 地址解析后再改写）。
final class PlaybackResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate {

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
    static let scheme = "lvguo-media"

    struct Entry {
        var baseURL: URL?
        var headers: [String: String]
        var playlistText: String?
        /// CENC 密钥（hex；只在内存流转）：非空时本
        /// 条目的根媒体文件经本地解密转明文再喂
        /// AVPlayer（等长变换，见 CENCResourceDecryptor）
        var decryptionKeyHex: String = ""
        /// 来源模块 id：解密准备的 moov 拉取按它取
        /// 单独代理设置（与正式取流同口径）
        var sourceId: String = ""
        /// 本地流尝试（localStream 官方流）：根文件
        /// 请求开始/在途字节诊断与字节存活记账只对
        /// 它开——日记 #555/#557 腾讯系统内核探路
        /// 2 字节后静默挂死，日志只在请求完成时记、
        /// 在途字节是盲区；红果等原生源不记、不改
        /// 任何时序（见 LocalStreamByteLiveness）
        var isLocalStreamAttempt = false
    }

    /// 整表加载（播放列表）：先下完、改写地址、再整表回给播放器，
    /// 保证 contentLength 与改写后的字节数一致。
    private struct WholeLoad {
        var request: AVAssetResourceLoadingRequest
        var entry: Entry
        var key: String
        var data = Data()
        var response: HTTPURLResponse?
    }

    /// 流式加载的逐任务状态：Range 透传、服务器忽略 Range 时
    /// 的丢字节对齐、播放列表正文嗅探（#EXTM3U）缓冲。
    private struct StreamingState {
        var request: AVAssetResourceLoadingRequest
        var entry: Entry
        var key: String
        var response: HTTPURLResponse?
        /// 本任务实际发出的 Range 起点（0 = 没发 Range）
        var requestedFrom: Int64 = 0
        /// 本次 dataRequest 只要的字节数（0 = 全段）：
        /// respond 封顶用，服务器忽略 Range 回全段时
        /// 不把整段塞进只要几字节的探针请求（#373）
        var requestedLength: Int = 0
        /// 服务器对 Range 请求回 200 时要丢弃的响应前缀字节数
        var skipBytes: Int64 = 0
        /// 嗅探缓冲：判定是否播放列表前先攒住、不回数据
        var sniffBuffer = Data()
        var sniffDecided = false
        /// 已回给播放器的字节数（诊断计数）
        var respondedBytes: Int64 = 0
        /// 分片缓存累积（网飞猫 seek 无感）：整段 200
        /// 分片边回边攒，收齐入 LRU；seek 回已播区间/
        /// 连点快退/拖回时直接内存回放，不再重下。
        /// nil = 本任务不缓存（非分片/分段请求/超限）
        var cacheBuffer: Data?
        var cacheURL: URL?
        var cacheContentType = ""
        /// CENC 解密变换会话（带密钥根文件才有）：
        /// 逐块等长解密，CBC 链状态按本请求连续性
        /// 维护；nil = 原样直通
        var decryptSession: CENCTransformSession?
        /// 下一待回字节的绝对文件偏移（解密变换的
        /// 定位基准）：从 requestedFrom 起、每回一
        /// 块推进 chunk 长度。嗅探缓冲整段回放时
        /// 同样从此偏移起算，不错位
        var nextRespondOffset: Int64 = 0
        /// 根媒体文件请求（本地流诊断用）：渐进
        /// MP4 的根文件与 HLS 分片在此分开，请求
        /// 开始/在途字节行只记根文件，不刷分片
        var isRootFile = false
        /// 本条目内根文件请求序号（1 起，诊断行
        /// 对照开始/在途/完成用；非根文件恒 0）
        var rootRequestNumber = 0
        /// 本任务已从网络收到的字节（本地流在途
        /// 诊断用；respondedBytes 是已回播放器的，
        /// 嗅探攒住/封顶丢掉的都在差额里）
        var receivedBytes: Int64 = 0
        /// 请求发出时刻（本地流根响应行算首字节
        /// 前的响应耗时用；其余请求不读）
        var startedAt = Date()
    }

    /// 本地流资源代理的字节存活（日记 #555/#557）：
    /// 按资源 key 累计本条目全部流式请求已收字节与
    /// 最近一字节时刻，引擎的首帧看门狗/加载兜底据
    /// 它判「字节还在进、只是慢」延长等待，与软件
    /// 内核读 LocalFileServer.proxyLiveness 同口径。
    /// 只记 isLocalStreamAttempt 条目，其余条目查询
    /// 恒空。诊断节流计数也同住这里：请求开始与
    /// 在途字节行都封顶，播长片不刷日记环
    struct LocalStreamByteLiveness {
        var receivedBytes: Int64 = 0
        var lastByteAt: Date?
        /// 当前在途流式请求数（查询当刻数 pending）
        var activeRequests = 0
        var rootRequests = 0
        var inFlightLogs = 0
        var lastInFlightLogAt: Date?
        /// 吞吐时间线（日记 #562）：首字节时刻 +
        /// URLSession didReceive 块数/最大块/最近
        /// 块。计数点在 didReceive 入口、嗅探与
        /// respond 之前，所以它量的是上游实际交付
        /// 节奏，不是本层转发后的节奏——定速若在
        /// 本层，首块必是网络尺寸的大块；块恒
        /// 1024、均速恒约 1KB/s 就是上游在定速。
        /// 看门狗吞吐判据也吃这三个数
        var firstByteAt: Date?
        var chunkCount = 0
        var maxChunkBytes = 0
        var lastChunkBytes = 0
        /// 文件头 64 字节（227）：偏移 0 的根请
        /// 求攒满 64 即解析 box 类型与大小落一
        /// 行——moov 在头还是 mdat 先行（moov 在
        /// 尾），决定播放器起播要不要再发尾部
        /// Range，定速下这一步的代价完全不同
        var headBytes = Data()
        var headLogged = false
    }

    /// 分片内存缓存（网飞猫长片 seek 无感）：长片
    /// HLS 分片此前零缓存，seek 到任何已播过的位置
    /// 都要重新走网络取段，晚高峰 IP 线一卡就是数
    /// 秒转圈。48MB 上限 LRU（1080P 分片约 3-4MB，
    /// 约覆盖最近 2 分钟），只存整段分片，不存播放
    /// 列表/密钥/渐进文件；随 loader 关停清空
    private struct SegmentCacheEntry {
        var data: Data
        var contentType: String
        var lastUse: Int
    }
    private var segmentCache: [String: SegmentCacheEntry] = [:]
    private var segmentCacheBytes = 0
    private var segmentCacheClock = 0
    private static let segmentCacheLimit = 48 * 1024 * 1024
    private static let segmentCacheItemLimit = 10 * 1024 * 1024
    /// 媒体播放列表分片时间轴（key → 分片起止秒+真实
    /// 地址）：改写列表时顺手记录，拖动 seek 时按目标
    /// 时间预取落点分片进缓存，松手即内存回放
    private var segmentTimelines: [String: [(start: Double, end: Double, url: URL)]] = [:]
    /// 在途预取任务（taskId → 状态）：只保最新目标，
    /// 拖动改向时旧预取取消，不与正式播放抢带宽
    private struct PrefetchState {
        var url: URL
        var key: String
        var headers: [String: String]
        var data = Data()
        var contentType = ""
    }
    private var prefetches: [Int: PrefetchState] = [:]
    /// 在飞任务表（网飞猫 seek 无感）：didCancel 同步
    /// 取消旧分片下载，不再 getAllTasks 异步找回——
    /// 异步窗口里旧段还在下，与 seek 落点新段抢带宽
    private var activeTasks: [Int: URLSessionDataTask] = [:]

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var pending: [Int: StreamingState] = [:]
    private var wholeLoads: [Int: WholeLoad] = [:]
    /// 已关停（修复轮 15，返回闪退候选 4）：关停后拒绝
    /// 新的加载请求，迟到的会话回调按「状态已清」自然
    /// 落空，不再向已销毁页面对应的资源请求回填
    private var isShutdown = false
    /// 改写时记录的子资源角色（key → 改写后地址 → 角色），
    /// 供子请求诊断日志标注密钥/初始化段/媒体组等路径类型
    private var roles: [String: [String: String]] = [:]
    /// 改写时判定的分片容器（key → "TS"/"fMP4"），供流式
    /// 子请求填 contentType 时纠正伪装 mime（见 didReceive
    /// response 的 UTI 纠正：无扩展名分片 + octet-stream
    /// 一类伪装 Content-Type 映射出 public.data/动态 UTI，
    /// AVPlayer 自定义 scheme 下无法认定 TS 分片，
    /// -12881 custom url not redirect 拒收）
    private var containers: [String: String] = [:]
    /// 分片成功计数（按 key）：日志采样，避免刷满日记
    private var segmentOKCounts: [String: Int] = [:]
    /// CENC 解密器登记（资源 key → 解密器）：同条
    /// 目的并行 Range 请求共用一份 moov 解析与样本
    /// 表；unregister/shutdown 随条目一并清掉，密钥
    /// 只活在条目与解密器的内存里
    private var decryptors: [String: CENCResourceDecryptor] = [:]
    /// 内容信息 UTI 日志去重（按资源 key + 路径种类，
    /// 每种只记一行：contentInformation 实际填了什么 UTI
    /// 是 Cannot Open 排查的关键证据，不能靠猜）
    private var contentTypeLogged: Set<String> = []
    /// 本地流字节存活表（资源 key → 累计），
    /// unregister/shutdown 随条目清掉
    private var localStreamLivenessByKey:
        [String: LocalStreamByteLiveness] = [:]
    /// 本地流根请求的 metrics 上下文（227）：
    /// didFinishCollecting 在任务收尾后才来，
    /// pending 那时已摘表，建任务时先记下序号
    /// 与偏移，metrics 到时对账落行
    private var metricsContextByTask:
        [Int: (number: Int, offset: Int64)] = [:]

    /// 取消某条目的全部在途代理任务（227）：
    /// 恢复链换线/回网页之前先停旧任务，旧连
    /// 接还在涓流时新请求与它抢同一节点的定
    /// 速额度，干净探针的结论也会被旧任务污
    /// 染。摘表+取消+以取消错误收尾资源请
    /// 求，AVFoundation 干净收场；回取消个数
    @discardableResult
    func cancelStreamTasks(for key: String) -> Int {
        lock.lock()
        var tasks: [URLSessionDataTask] = []
        var requests: [AVAssetResourceLoadingRequest] = []
        for (id, state) in pending where state.key == key {
            pending.removeValue(forKey: id)
            requests.append(state.request)
            if let task = activeTasks.removeValue(forKey: id) {
                tasks.append(task)
            }
        }
        for (id, prefetch) in prefetches
        where prefetch.key == key {
            prefetches.removeValue(forKey: id)
            if let task = activeTasks.removeValue(forKey: id) {
                tasks.append(task)
            }
        }
        lock.unlock()
        tasks.forEach { $0.cancel() }
        let error = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCancelled)
        requests.forEach {
            $0.finishLoading(with: error)
        }
        if !tasks.isEmpty {
            DiaryStore.shared.add(
                "资源代理：已取消旧任务 \(tasks.count) 个"
                    + "（恢复链先停旧连接再换线/回网页）")
        }
        return tasks.count
    }

    /// URLSessionTaskMetrics（227 定速取证）：
    /// DNS/建连/TLS/请求发出/首字节/收尾各时
    /// 间点 + isProxyConnection——「建连快、
    /// 正文定速」与「代理通道在限速」就此可
    /// 分。只记本地流前 6 个根请求，地址不进
    /// 日记
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        lock.lock()
        let context = metricsContextByTask
            .removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let context,
              let t = metrics.transactionMetrics.last
        else { return }
        let start = metrics.taskInterval.start
        func ms(_ date: Date?) -> String {
            guard let date else { return "无" }
            return "\(Int(date.timeIntervalSince(start) * 1000))ms"
        }
        var line: String = "根文件metrics：第 "
        line += "\(context.number) 个根请求"
        line += "（偏移 \(context.offset)）"
        line += " DNS=" + ms(t.domainLookupEndDate)
        line += " 建连=" + ms(t.connectEndDate)
        line += " TLS=" + ms(t.secureConnectionEndDate)
        line += " 请求发出=" + ms(t.requestEndDate)
        line += " 首字节=" + ms(t.responseStartDate)
        line += " 收尾=" + ms(t.responseEndDate)
        line += " isProxyConnection=\(t.isProxyConnection)"
        line += " 复用连接=\(t.isReusedConnection)"
        line += " 协议=" + (t.networkProtocolName ?? "无")
        line += " 收正文=\(t.countOfResponseBodyBytesReceived)字节"
        DiaryStore.shared.add(line)
    }

    /// 查本地流字节存活（引擎看门狗用）：累计字节
    /// 与最近字节时刻读表，在途请求数当刻数
    /// pending（任务结束即摘表，不单独维护计数防
    /// 漂移）。非本地流/未知 key 回空存活
    func localStreamLiveness(
        for key: String
    ) -> LocalStreamByteLiveness {
        lock.lock()
        defer { lock.unlock() }
        var liveness = localStreamLivenessByKey[key]
            ?? LocalStreamByteLiveness()
        liveness.activeRequests = pending.values
            .filter { $0.key == key }.count
        return liveness
    }

    private func logContentTypeOnce(key: String, kind: String, line: String) {
        lock.lock()
        let inserted = contentTypeLogged.insert(key + kind).inserted
        lock.unlock()
        if inserted {
            DiaryStore.shared.add(line)
        }
    }

    /// 播放列表的内容类型：必须是系统注册的 UTI
    /// （UTType(filenameExtension:"m3u8") = com.apple.mpegurl）。
    /// 此前写死 "public.m3u8" 不是注册 UTI，AVPlayer 无法据此
    /// 认定资产是播放列表，是 Cannot Open 的头号嫌疑。
    static let playlistContentType =
        UTType(filenameExtension: "m3u8")?.identifier ?? "com.apple.mpegurl"

    /// 响应头白名单取值（227）：缺了写无，值
    /// 截 80 字防 Via 一类长串刷日记
    static func whitelistHeader(
        _ http: HTTPURLResponse, _ name: String
    ) -> String {
        guard let value = http.value(
            forHTTPHeaderField: name), !value.isEmpty
        else { return "无" }
        return String(value.prefix(80))
    }

    /// 文件头 box 解析（227）：64 字节里按
    /// size/type 逐只走，走不动就停并写明下一
    /// 只在哪个偏移。moov 没在头里、mdat 先行
    /// = moov 多半在尾，播放器起播还要发尾部
    /// Range
    static func describeHeadBoxes(_ head: Data) -> String {
        let bytes = [UInt8](head.prefix(64))
        guard bytes.count >= 8 else {
            return "头不足 8 字节（\(bytes.count)）"
        }
        func u32(_ at: Int) -> UInt64 {
            var value: UInt64 = 0
            for i in 0..<4 {
                value = value << 8
                    | UInt64(bytes[at + i])
            }
            return value
        }
        var parts: [String] = []
        var offset = 0
        var sawMoov = false
        var sawMdat = false
        while offset + 8 <= bytes.count, parts.count < 6 {
            var size = u32(offset)
            let typeBytes = bytes[(offset + 4)..<(offset + 8)]
            let type = typeBytes.allSatisfy {
                $0 >= 32 && $0 < 127
            } ? String(
                bytes: Array(typeBytes), encoding: .ascii) ?? "?"
                : "非ASCII"
            if type == "moov" { sawMoov = true }
            if type == "mdat" { sawMdat = true }
            if size == 1, offset + 16 <= bytes.count {
                size = u32(offset + 8) << 32
                    | u32(offset + 12)
            }
            parts.append(
                "\(type)@\(offset)+"
                    + (size == 0 ? "至尾" : "\(size)"))
            guard size >= 8,
                  size <= UInt64(Int.max - offset)
            else { break }
            offset += Int(size)
        }
        var text = parts.joined(separator: " ")
        text += sawMoov
            ? " · moov在头"
            : (sawMdat
                ? " · mdat先行、moov不在头64字节(多半在尾)"
                : " · 头64字节无moov无mdat")
        return text
    }

    /// 诊断用地址分类：只给路径类型与主机名，
    /// 不带路径明细、查询与签名参数。
    static func classify(_ url: URL?) -> String {
        guard let url else { return "无地址" }
        let host = url.host ?? "?"
        let kind: String
        switch url.pathExtension.lowercased() {
        case "m3u8": kind = "播放列表"
        case "ts": kind = "分片TS"
        case "m4s": kind = "分片fMP4"
        case "mp4", "m4v", "mov": kind = "媒体文件"
        case "aac", "mp3": kind = "音频"
        case "vtt": kind = "字幕"
        case "key": kind = "密钥"
        case "": kind = "无扩展名资源"
        default: kind = "其他(\(url.pathExtension.lowercased()))"
        }
        return "\(kind)@\(host)"
    }

    /// 播放请求走的会话：带资源设置里的代理（模块单独设置
    /// 优先，其次全局）。代理 generation 或来源变化时重建，
    /// 改完代理下一次播放即生效。
    private var sessionStorage: URLSession?
    private var sessionProxyKey = ""
    private var sessionSourceId = ""

    private var session: URLSession {
        let key = "\(ProxySettings.generation)|\(sessionSourceId)"
        if let sessionStorage, sessionProxyKey == key {
            return sessionStorage
        }
        sessionProxyKey = key
        sessionStorage?.invalidateAndCancel()
        let configuration = URLSessionConfiguration.default
        // seek 落点分片/密钥/下一分片要并行取（网飞猫
        // seek 无感）：默认每主机连接数偏紧，预取与正
        // 式取段同主机时互相排队；放宽到 6，仍远低于
        // CDN 限流阈值，不扇出
        configuration.httpMaximumConnectionsPerHost = 6
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(
                forModule: sessionSourceId.isEmpty ? nil : sessionSourceId
            )
        )
        let created = URLSession(
            configuration: configuration, delegate: self, delegateQueue: nil
        )
        sessionStorage = created
        return created
    }

    /// 注册一份播放资源，返回放进资源 URL 的 key
    func register(_ entry: Entry, sourceId: String = "") -> String {
        sessionSourceId = sourceId
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        lock.lock()
        entries[key] = entry
        lock.unlock()
        return key
    }

    /// 某条目解密器的不支持原因（引擎失败记账用）
    func cencUnsupportedReason(for key: String) -> String? {
        lock.lock()
        let decryptor = decryptors[key]
        lock.unlock()
        return decryptor?.unsupportedReason
    }

    /// 显式新装载复活（关停迟到回调修复）：shutdown 后
    /// 引擎被 load() 复用时清关停旗，会话在 session
    /// getter 里按需重建；旧登记表已在 shutdown 清空，
    /// 不会把旧条目的迟到回调接回来
    func revive() {
        lock.lock()
        isShutdown = false
        lock.unlock()
    }

    func unregister(_ key: String) {
        lock.lock()
        // 切集串段防护：旧集预取取消、旧集分片缓存清掉，
        // 同名分片 URL 不许把上一集的段回放给下一集
        var staleTasks: [URLSessionDataTask] = []
        for (id, prefetch) in prefetches where prefetch.key == key {
            prefetches.removeValue(forKey: id)
            if let task = activeTasks.removeValue(forKey: id) {
                staleTasks.append(task)
            }
        }
        let prefix = key + "|"
        for cacheKey in segmentCache.keys.filter({ $0.hasPrefix(prefix) }) {
            if let old = segmentCache.removeValue(forKey: cacheKey) {
                segmentCacheBytes -= old.data.count
            }
        }
        entries.removeValue(forKey: key)
        decryptors.removeValue(forKey: key)
        roles.removeValue(forKey: key)
        containers.removeValue(forKey: key)
        segmentTimelines.removeValue(forKey: key)
        segmentOKCounts.removeValue(forKey: key)
        localStreamLivenessByKey.removeValue(forKey: key)
        contentTypeLogged = contentTypeLogged.filter { !$0.hasPrefix(key) }
        lock.unlock()
        staleTasks.forEach { $0.cancel() }
    }

    /// 关停（修复轮 15，返回闪退候选 4）：URLSession 以
    /// 本对象为 delegate 会被会话强持有，旧版从不失效
    /// 会话——每次进播放页至少漏一对 loader + session，
    /// 且退出后在途回调继续向已失效的资源请求回填。
    /// 现关停时：失效并取消会话、把未完成的资源请求
    /// 逐个以错误 finish（让 AVFoundation 干净收尾）、
    /// 清空全部登记表；迟到的会话回调查不到状态会
    /// 按既有守卫自行取消。幂等，可重复调用
    func shutdown() {
        lock.lock()
        guard !isShutdown else {
            lock.unlock()
            return
        }
        isShutdown = true
        let outstanding = pending.values.map(\.request)
            + wholeLoads.values.map(\.request)
        pending.removeAll()
        wholeLoads.removeAll()
        prefetches.removeAll()
        activeTasks.removeAll()
        segmentCache.removeAll()
        segmentCacheBytes = 0
        segmentTimelines.removeAll()
        entries.removeAll()
        decryptors.removeAll()
        roles.removeAll()
        containers.removeAll()
        localStreamLivenessByKey.removeAll()
        let session = sessionStorage
        sessionStorage = nil
        lock.unlock()
        session?.invalidateAndCancel()
        let error = NSError(
            domain: "LvguoPlayback", code: -3,
            userInfo: [NSLocalizedDescriptionKey: "播放已结束"]
        )
        for request in outstanding {
            request.finishLoading(with: error)
        }
    }

    deinit {
        // 会话强持有 delegate：不在 deinit 里失效会话，
        // 本对象就永远到不了 deinit（自引用泄漏环）
        sessionStorage?.invalidateAndCancel()
    }

    /// 子请求诊断描述：真实地址的类型/主机 + 改写时记录的角色
    private func requestDescription(key: String, wrapped: URL?, real: URL?) -> String {
        var text = Self.classify(real)
        lock.lock()
        let role = wrapped.flatMap { roles[key]?[$0.absoluteString] }
        lock.unlock()
        if let role {
            text += "（\(role)）"
        }
        return text
    }

    /// URL 的已编码路径/查询（经 URLComponents 取，
    /// 不直接用 URL 的 percentEncoded* 成员，兼容性更稳）
    static func encodedPath(of url: URL) -> String {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .percentEncodedPath ?? url.path
    }

    static func encodedQuery(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .percentEncodedQuery
    }

    /// 资源 URL：lvguo-media://<key><原路径>?<原查询>
    static func assetURL(key: String, original: URL) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = key
        let path = encodedPath(of: original)
        components.percentEncodedPath = path.isEmpty ? "/" : path
        components.percentEncodedQuery = encodedQuery(of: original)
        return components.url ?? original
    }

    /// 纯文本计划的资源 URL（没有原始地址时用固定路径）
    static func textAssetURL(key: String) -> URL {
        URL(string: "\(scheme)://\(key)/playlist.m3u8")!
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let url = loadingRequest.request.url,
              url.scheme == Self.scheme,
              let key = url.host else {
            return false
        }
        lock.lock()
        let entry = isShutdown ? nil : entries[key]
        lock.unlock()
        guard let entry else {
            loadingRequest.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "播放资源已失效"]
            ))
            return true
        }
        // 纯文本计划：根播放列表请求直接回文本
        if let text = entry.playlistText, isRootRequest(url, entry: entry) {
            servePlaylistText(text, entry: entry, key: key, request: loadingRequest)
            return true
        }
        // 播放列表走整表加载（改写地址后再回），其余流式直通；
        // 无 .m3u8 后缀的播放列表在响应到达时按 Content-Type
        // 再转整表模式（见 didReceive response 的处理）
        if url.path.lowercased().hasSuffix(".m3u8") {
            startWholeLoad(url: url, entry: entry, key: key, loadingRequest: loadingRequest)
        } else {
            startRemoteLoad(url: url, entry: entry, key: key, loadingRequest: loadingRequest)
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        lock.lock()
        var taskId = pending.first(where: { $0.value.request === loadingRequest })?.key
        if let found = taskId {
            pending.removeValue(forKey: found)
        }
        if taskId == nil {
            taskId = wholeLoads.first(where: { $0.value.request === loadingRequest })?.key
            if let found = taskId {
                wholeLoads.removeValue(forKey: found)
            }
        }
        let task = taskId.flatMap { activeTasks.removeValue(forKey: $0) }
        lock.unlock()
        // 同步取消（网飞猫 seek 无感）：seek 后旧分片
        // 立刻停下，带宽全给落点新段；旧版 getAllTasks
        // 异步找回，窗口里旧段继续下、首帧被拖慢
        task?.cancel()
    }

    private func isRootRequest(_ url: URL, entry: Entry) -> Bool {
        guard let base = entry.baseURL else { return true }
        return url.path == base.path
    }

    // MARK: 文本播放列表

    private func servePlaylistText(
        _ text: String, entry: Entry, key: String,
        request: AVAssetResourceLoadingRequest
    ) {
        let rewritten = rewritePlaylist(
            text, responseURL: entry.baseURL, key: key, entry: entry
        )
        DiaryStore.shared.add(
            "子请求 播放列表文本 → 本地合成（\(rewritten.summary)）"
        )
        let data = Data(rewritten.text.utf8)
        if let info = request.contentInformationRequest {
            info.contentType = Self.playlistContentType
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = false
            logContentTypeOnce(
                key: key, kind: "|text",
                line: "内容信息（文本播放列表）：UTI \(Self.playlistContentType)"
            )
        }
        if let dataRequest = request.dataRequest {
            dataRequest.respond(with: data)
        }
        request.finishLoading()
    }

    // MARK: 远程加载

    private func startRemoteLoad(
        url: URL, entry: Entry, key: String,
        loadingRequest: AVAssetResourceLoadingRequest
    ) {
        guard let realURL = realURL(for: url, entry: entry) else {
            loadingRequest.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: -2,
                userInfo: [NSLocalizedDescriptionKey: "播放地址无效"]
            ))
            return
        }
        var request = URLRequest(url: realURL)
        for (name, value) in entry.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        // 分片禁 gzip：压缩长度与解压字节对不上，
        // contentLength 失实会被 -12881 拒收（#373）
        if request.value(forHTTPHeaderField: "Accept-Encoding") == nil {
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        // Range 必须按 requestedOffset 发：新数据请求的
        // currentOffset 一开始就等于 requestedOffset，旧写法
        // 判 currentOffset == 0 导致偏移请求从不带 Range、
        // 整段数据被塞到错误偏移上，资产直接损坏打不开。
        var requestedFrom: Int64 = 0
        var requestedLength = 0
        if let dataRequest = loadingRequest.dataRequest {
            let start = dataRequest.requestedOffset
            let length = dataRequest.requestsAllDataToEndOfResource
                ? 0 : dataRequest.requestedLength
            if start > 0 || length > 0 {
                requestedFrom = start
                requestedLength = length
                if length > 0 {
                    request.setValue("bytes=\(start)-\(start + Int64(length) - 1)", forHTTPHeaderField: "Range")
                } else {
                    request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
                }
            }
        }
        // 分片缓存命中（网飞猫 seek 无感）：已播区间/
        // 预取落点直接内存回放，零网络等待。只对整段
        // 或段内 Range 回放，越界走网络如实取
        if let cached = cachedSegment(url: realURL, key: key) {
            let total = cached.data.count
            let start = Int(requestedFrom)
            if start >= total {
                // 段尾 EOF 探针：空回放收尾，不发越界 Range 撞 416
                if let info = loadingRequest.contentInformationRequest {
                    if !cached.contentType.isEmpty {
                        info.contentType = cached.contentType
                    }
                    info.contentLength = Int64(total)
                    info.isByteRangeAccessSupported = true
                }
                loadingRequest.dataRequest?.respond(with: Data())
                loadingRequest.finishLoading()
                return
            }
            if start >= 0, start < total {
                let end = requestedLength > 0
                    ? min(total, start + requestedLength) : total
                if let info = loadingRequest.contentInformationRequest {
                    if !cached.contentType.isEmpty {
                        info.contentType = cached.contentType
                    }
                    info.contentLength = Int64(total)
                    info.isByteRangeAccessSupported = true
                }
                loadingRequest.dataRequest?.respond(
                    with: cached.data.subdata(in: start..<end)
                )
                loadingRequest.finishLoading()
                return
            }
        }
        // 分片请求超时收紧：默认 60 秒，seek 落点分片
        // 挂死时画面冻一分钟；30 秒仍够慢线下完整段
        request.timeoutInterval = 30
        let task = session.dataTask(with: request)
        // 整段分片才攒缓存：角色为分片/子资源、从 0
        // 取全段（分段 Range 攒不全，不缓存）
        lock.lock()
        let role = roles[key]?[url.absoluteString]
        lock.unlock()
        // 带密钥条目不入分片缓存：缓存回放口不做
        // 解密变换，密文/明文混存必串（根媒体文件
        // 本就无分片角色，此为双保险）
        let cacheable = (role == "分片" || role == "子资源")
            && requestedFrom == 0 && requestedLength == 0
            && entry.decryptionKeyHex.isEmpty
        // 正式取段最高优先级，压过预取/影子抢带宽
        task.priority = URLSessionTask.highPriority
        lock.lock()
        if isShutdown {
            lock.unlock()
            task.cancel()
            loadingRequest.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: -3,
                userInfo: [NSLocalizedDescriptionKey: "播放已结束"]
            ))
            return
        }
        // CENC 本地解密（红果优先系统播放器）：带
        // 密钥条目的根媒体文件请求挂解密会话，逐块
        // 等长转明文；子资源（理论上渐进 MP4 没有）
        // 不变换。解密器按资源 key 共用一份，moov
        // 解析未就绪时本任务先不 resume——数据一旦
        // 流进来就必须能定位样本，准备完成（或判定
        // 明文/不支持转直通）再放行，不攒缓冲
        var decryptor: CENCResourceDecryptor?
        var decryptSession: CENCTransformSession?
        let isRootFile = isRootRequest(url, entry: entry)
            || (entry.baseURL?.path.isEmpty == true
                && url.path == "/")
        let isDecryptRoot = isRootFile
        // 本地流根文件请求开始诊断（日记 #555/
        // #557）：旧版只在请求完成时落一行，探路
        // 2 字节后挂死的请求在日记里和「从没发出
        // 过」长一个样。开始即记偏移与请求长，挂
        // 在哪一步一眼可见。低频：每条目前 6 个根
        // 请求逐个记（起播的探路/moov/正文都在这
        // 个窗口里），之后每 25 个记一个，长片拖
        // 动/缓冲的 Range 请求不刷日记环
        var rootRequestNumber = 0
        var rootStartLine: String?
        if entry.isLocalStreamAttempt, isRootFile {
            var liveness = localStreamLivenessByKey[key]
                ?? LocalStreamByteLiveness()
            liveness.rootRequests += 1
            rootRequestNumber = liveness.rootRequests
            localStreamLivenessByKey[key] = liveness
            if rootRequestNumber <= 6
                || rootRequestNumber % 25 == 0 {
                // 传输形态同行记（#562）：定速查到
                // 底要能对「发出去的是什么形态」——
                // Range 形态/头名/编码，值不进日记
                let rangeForm = requestedLength > 0
                    ? "Range闭区间"
                    : (requestedFrom > 0
                        ? "Range开放尾" : "无Range全量")
                let headerNames = entry.headers.keys
                    .sorted().joined(separator: "/")
                // Referer 只记主机形态、UA 只记类
                // 别（227）：定速查因要知道发出去
                // 的身份形态，完整值不进日记
                let referer = entry.headers.first {
                    $0.key.lowercased() == "referer"
                }?.value ?? ""
                let refererShape = referer.isEmpty
                    ? "无"
                    : (URL(string: referer)?.host
                        ?? "非URL")
                let userAgent = entry.headers.first {
                    $0.key.lowercased() == "user-agent"
                }?.value ?? ""
                let uaShape: String
                if userAgent.isEmpty {
                    uaShape = "无(URLSession默认)"
                } else if userAgent.contains("Windows NT")
                    || userAgent.contains("Macintosh") {
                    uaShape = "桌面浏览器"
                } else if userAgent.contains("iPhone")
                    || userAgent.contains("Android")
                    || userAgent.contains("Mobile") {
                    uaShape = "移动浏览器"
                } else if userAgent.lowercased()
                    .contains("ffmpeg")
                    || userAgent.lowercased()
                        .contains("lavf") {
                    uaShape = "FFmpeg"
                } else {
                    uaShape = "其他"
                }
                rootStartLine =
                    "根文件请求开始：\(Self.classify(realURL))"
                    + "（第 \(rootRequestNumber) 个根请求 · "
                    + "偏移 \(requestedFrom) · "
                    + (requestedLength > 0
                        ? "请求长 \(requestedLength) 字节"
                        : "至文件尾")
                    + " · 传输=资源代理URLSession · "
                    + "\(rangeForm) · 头="
                    + (headerNames.isEmpty ? "无" : headerNames)
                    + "/Accept-Encoding:identity"
                    + " · Referer主机=\(refererShape)"
                    + " · UA类别=\(uaShape)"
                    + " · \(realURL.scheme ?? "?")）"
            }
        }
        if !entry.decryptionKeyHex.isEmpty, isDecryptRoot {
            // 外层 lock 已持有（202 核验 P0）：
            // NSLock 不可重入，内层再 lock 必死锁
            if let existing = decryptors[key] {
                decryptor = existing
            } else {
                let created = CENCResourceDecryptor(
                    url: realURL, headers: entry.headers,
                    sourceId: entry.sourceId,
                    decryptionKeyHex: entry.decryptionKeyHex
                )
                decryptors[key] = created
                decryptor = created
            }
            decryptSession = decryptor?.makeSession()
        }
        activeTasks[task.taskIdentifier] = task
        pending[task.taskIdentifier] = StreamingState(
            request: loadingRequest, entry: entry, key: key,
            requestedFrom: requestedFrom,
            requestedLength: requestedLength,
            cacheBuffer: cacheable ? Data() : nil,
            cacheURL: cacheable ? realURL : nil,
            decryptSession: decryptSession,
            nextRespondOffset: requestedFrom,
            isRootFile: isRootFile,
            rootRequestNumber: rootRequestNumber
        )
        if entry.isLocalStreamAttempt, isRootFile,
           rootRequestNumber > 0,
           rootRequestNumber <= 6 {
            metricsContextByTask[task.taskIdentifier] =
                (number: rootRequestNumber,
                 offset: requestedFrom)
        }
        lock.unlock()
        if let rootStartLine {
            DiaryStore.shared.add(rootStartLine)
        }
        if let decryptor, !decryptor.isReady {
            let taskId = task.taskIdentifier
            decryptor.prepare { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillPending =
                    self.pending[taskId]?.request === loadingRequest
                    && !self.isShutdown
                self.lock.unlock()
                // 已被取消/关停摘表的任务不复活（取消
                // 侧已同步 cancel，见 didCancel/shutdown）
                if stillPending { task.resume() }
            }
        } else {
            task.resume()
        }
    }

    private func startWholeLoad(
        url: URL, entry: Entry, key: String,
        loadingRequest: AVAssetResourceLoadingRequest
    ) {
        guard let realURL = realURL(for: url, entry: entry) else {
            loadingRequest.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: -2,
                userInfo: [NSLocalizedDescriptionKey: "播放地址无效"]
            ))
            return
        }
        var request = URLRequest(url: realURL)
        for (name, value) in entry.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.timeoutInterval = 20
        let task = session.dataTask(with: request)
        task.priority = URLSessionTask.highPriority
        lock.lock()
        if isShutdown {
            lock.unlock()
            task.cancel()
            loadingRequest.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: -3,
                userInfo: [NSLocalizedDescriptionKey: "播放已结束"]
            ))
            return
        }
        activeTasks[task.taskIdentifier] = task
        wholeLoads[task.taskIdentifier] = WholeLoad(
            request: loadingRequest, entry: entry, key: key
        )
        lock.unlock()
        task.resume()
    }

    /// 资源 URL → 真实 URL：/_ext/<base64url> 形态是改写时
    /// 塞进来的跨源绝对地址；其余按 base 地址同源换 scheme。
    private func realURL(for url: URL, entry: Entry) -> URL? {
        if url.path.hasPrefix("/_ext/") {
            let encoded = String(url.path.dropFirst("/_ext/".count))
            if let data = Data(base64URLEncoded: encoded),
               let text = String(data: data, encoding: .utf8),
               let target = URL(string: text) {
                return target
            }
            return nil
        }
        guard let base = entry.baseURL else { return nil }
        var components = URLComponents()
        components.scheme = base.scheme
        components.host = base.host
        components.port = base.port
        components.percentEncodedPath = Self.encodedPath(of: url)
        components.percentEncodedQuery = Self.encodedQuery(of: url)
        return components.url
    }

    // MARK: 分片缓存与 seek 预取（网飞猫长片无感）

    /// 入缓存（调用方已持锁外语义：本函数自带锁）
    private func storeSegment(_ data: Data, contentType: String, url: URL, key: String) {
        guard !data.isEmpty, data.count <= Self.segmentCacheItemLimit else { return }
        lock.lock()
        segmentCacheClock += 1
        let cacheKey = key + "|" + url.absoluteString
        if let old = segmentCache[cacheKey] {
            segmentCacheBytes -= old.data.count
        }
        segmentCache[cacheKey] = SegmentCacheEntry(
            data: data, contentType: contentType, lastUse: segmentCacheClock
        )
        segmentCacheBytes += data.count
        while segmentCacheBytes > Self.segmentCacheLimit,
              let victim = segmentCache.min(by: { $0.value.lastUse < $1.value.lastUse }) {
            segmentCacheBytes -= victim.value.data.count
            segmentCache.removeValue(forKey: victim.key)
        }
        lock.unlock()
    }

    private func cachedSegment(url: URL, key: String) -> SegmentCacheEntry? {
        lock.lock()
        defer { lock.unlock() }
        let cacheKey = key + "|" + url.absoluteString
        guard var entry = segmentCache[cacheKey] else { return nil }
        segmentCacheClock += 1
        entry.lastUse = segmentCacheClock
        segmentCache[cacheKey] = entry
        return entry
    }

    /// 拖动/ scrub 目标预取：按分片时间轴找到落点分片
    /// 与下一片，提前下进缓存；松手 seek 时 AVPlayer
    /// 的分片请求直接内存回放。只保最新一组，旧预取
    /// 取消；已缓存/在途的不重复发。无时间轴（渐进
    /// 文件/主列表未到媒体列表）静默跳过
    func prefetchSeekTarget(time: Double, key: String) {
        lock.lock()
        let entry = isShutdown ? nil : entries[key]
        let timeline = segmentTimelines[key] ?? []
        lock.unlock()
        guard let entry, !timeline.isEmpty, time.isFinite else { return }
        let index = timeline.firstIndex { time >= $0.start && time < $0.end }
            ?? timeline.indices.last
        guard let index else { return }
        var targets: [URL] = []
        for offset in 0...1 where timeline.indices.contains(index + offset) {
            targets.append(timeline[index + offset].url)
        }
        // 取消不在新目标内的旧预取（拖动改向）
        lock.lock()
        let stale = prefetches.filter { !targets.contains($0.value.url) }
        var staleTasks: [URLSessionDataTask] = []
        for id in stale.keys {
            prefetches.removeValue(forKey: id)
            if let task = activeTasks.removeValue(forKey: id) {
                staleTasks.append(task)
            }
        }
        let inFlight = Set(prefetches.values.map(\.url))
        lock.unlock()
        staleTasks.forEach { $0.cancel() }
        for target in targets {
            if inFlight.contains(target) || cachedSegment(url: target, key: key) != nil {
                continue
            }
            var request = URLRequest(url: target)
            request.timeoutInterval = 20
            for (name, value) in entry.headers {
                request.setValue(value, forHTTPHeaderField: name)
            }
            let task = session.dataTask(with: request)
            // 预取让正式播放先行：低优先级排队
            task.priority = URLSessionTask.lowPriority
            lock.lock()
            if isShutdown {
                lock.unlock()
                task.cancel()
                continue
            }
            activeTasks[task.taskIdentifier] = task
            prefetches[task.taskIdentifier] = PrefetchState(url: target, key: key, headers: entry.headers)
            lock.unlock()
            task.resume()
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let state = pending[dataTask.taskIdentifier]
        let whole = wholeLoads[dataTask.taskIdentifier]
        let isPrefetch = prefetches[dataTask.taskIdentifier] != nil
        lock.unlock()
        if isPrefetch {
            // seek 预取：非 200 直接弃（不入缓存、不报错，
            // 正式请求到时照常走网络）
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200 else {
                lock.lock()
                prefetches.removeValue(forKey: dataTask.taskIdentifier)
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            let mime = (http.value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";").first.map(String.init) ?? "")
                .trimmingCharacters(in: .whitespaces)
            let mapped = mime.isEmpty ? nil : UTType(mimeType: mime)?.identifier
            lock.lock()
            if var prefetch = prefetches[dataTask.taskIdentifier] {
                // 伪装 mime 同流式路径纠正口径（-12881）
                if let mapped, mapped != "public.data",
                   !mapped.hasPrefix("dyn.") {
                    prefetch.contentType = mapped
                } else {
                    prefetch.contentType =
                        prefetch.url.pathExtension.lowercased() == "m4s"
                        ? (UTType(filenameExtension: "mp4")?.identifier
                            ?? "public.mpeg-4")
                        : (UTType(filenameExtension: "ts")?.identifier
                            ?? "public.mpeg-2-transport-stream")
                }
                prefetches[dataTask.taskIdentifier] = prefetch
            }
            lock.unlock()
            completionHandler(.allow)
            return
        }
        guard state != nil || whole != nil else {
            completionHandler(.cancel)
            return
        }
        if let http = response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            completionHandler(.cancel)
            lock.lock()
            let failedState = pending.removeValue(forKey: dataTask.taskIdentifier)
            let failedWhole = wholeLoads.removeValue(forKey: dataTask.taskIdentifier)
            lock.unlock()
            if let failedState {
                DiaryStore.shared.add(
                    "子请求 \(requestDescription(key: failedState.key, wrapped: failedState.request.request.url, real: response.url)) → HTTP \(http.statusCode)（失败）"
                )
            } else if let failedWhole {
                DiaryStore.shared.add(
                    "子请求 \(requestDescription(key: failedWhole.key, wrapped: failedWhole.request.request.url, real: response.url)) → HTTP \(http.statusCode)（失败）"
                )
            }
            (failedState?.request ?? failedWhole?.request)?.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "媒体请求失败（HTTP \(http.statusCode)）"]
            ))
            return
        }
        if whole != nil {
            // 整表加载：先记下响应（最终地址是改写的解析基准），数据收齐后再回内容信息
            lock.lock()
            wholeLoads[dataTask.taskIdentifier]?.response = response as? HTTPURLResponse
            lock.unlock()
            completionHandler(.allow)
            return
        }
        guard var state, let http = response as? HTTPURLResponse else {
            completionHandler(.allow)
            return
        }
        state.response = http
        // 本地流根响应时间线（#562）：响应头回来
        // 的时刻与形态单独一行——「响应快、正文
        // 定速」和「连响应都慢」是两种定性，旧版
        // 只有请求开始与在途字节两点，分不出来。
        // 只记前 6 个根请求的状态/长度口径/范围
        // 头有无与 Server 名，地址与签名不进日记
        if state.entry.isLocalStreamAttempt, state.isRootFile,
           state.rootRequestNumber <= 6 {
            let contentRange = http.value(
                forHTTPHeaderField: "Content-Range") ?? "无"
            let server = http.value(
                forHTTPHeaderField: "Server") ?? "无"
            var responseLine: String =
                "根文件响应：第 \(state.rootRequestNumber) 个根请求"
            responseLine += "（偏移 \(state.requestedFrom)）"
            responseLine += "状态 \(http.statusCode)"
            responseLine += " · 响应耗时 "
                + "\(Int(Date().timeIntervalSince(state.startedAt) * 1000))ms"
            responseLine += " · Content-Range \(contentRange)"
            responseLine += " · 本段长 \(http.expectedContentLength)"
            responseLine += " · 编码 "
                + (http.value(forHTTPHeaderField: "Content-Encoding") ?? "无")
            responseLine += " · Server \(server)"
            // 响应头白名单（227）：缓存层与连接形
            // 态是定速在哪一层的直接证据，只记这
            // 五样，值截 80 字
            responseLine += " · X-Cache "
                + Self.whitelistHeader(http, "X-Cache")
            responseLine += " · Age "
                + Self.whitelistHeader(http, "Age")
            responseLine += " · Via "
                + Self.whitelistHeader(http, "Via")
            responseLine += " · Connection "
                + Self.whitelistHeader(http, "Connection")
            responseLine += " · Accept-Ranges "
                + Self.whitelistHeader(http, "Accept-Ranges")
            DiaryStore.shared.add(responseLine)
        }
        // 服务器没理会 Range（回 200 而非 206）：喂数据时先
        // 丢掉 requestedFrom 个字节，把偏移对齐回去，否则
        // 播放器拿到错位字节流、资产打不开
        if state.requestedFrom > 0, http.statusCode == 200 {
            state.skipBytes = state.requestedFrom
        }
        // 流式任务收到播放列表响应（无 .m3u8 后缀的列表地址）：
        // 此时数据还没开始流，转成整表模式以便改写地址。
        // 只对整表 200 转，206 分段的列表走正文嗅探后重拉整表。
        let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? "")
            .lowercased()
        if http.statusCode == 200,
           mime.contains("mpegurl") || mime.contains("m3u8") {
            lock.lock()
            // 终态认领：已被取消/关停摘表的请求不许复活
            guard pending[dataTask.taskIdentifier]?.request === state.request else {
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            pending.removeValue(forKey: dataTask.taskIdentifier)
            wholeLoads[dataTask.taskIdentifier] = WholeLoad(
                request: state.request, entry: state.entry,
                key: state.key, response: http
            )
            lock.unlock()
            completionHandler(.allow)
            return
        }
        lock.lock()
        guard pending[dataTask.taskIdentifier]?.request === state.request else {
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        pending[dataTask.taskIdentifier] = state
        lock.unlock()
        guard let info = state.request.contentInformationRequest else {
            completionHandler(.allow)
            return
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type")?
            .split(separator: ";").first.map(String.init) ?? "")
            .trimmingCharacters(in: .whitespaces)
        let mappedType = contentType.isEmpty
            ? nil : UTType(mimeType: contentType)
        // 分片 UTI 纠正（-12881 根修）：taiav/ai2048 一类源
        // 分片无扩展名、Content-Type 伪装成 octet-stream/
        // linguist/mp2t，映射出 public.data 或动态 UTI，
        // AVPlayer 在自定义 scheme 下无法认定这是 TS 分片，
        // -12881 custom url not redirect 直接拒收，每集白
        // 等 2-3 秒切直链。改写时已记录角色：子资源/分片/
        // 初始化段且映射为 public.data/动态 UTI/空时，改填
        // 容器 UTI（容器判定见 rewritePlaylist；无扩展名判
        // 不出时 HLS 分片默认 TS，有初始化段的 fMP4 已在
        // 改写时记下）。密钥/播放列表角色不动，正常 mime
        // 映射（如 video/mp2t、mpegurl）不误伤
        lock.lock()
        let role = state.request.request.url
            .flatMap { roles[state.key]?[$0.absoluteString] }
        let container = containers[state.key]
        lock.unlock()
        let isSegmentRole = role == "子资源" || role == "分片"
            || role == "初始化段"
        let mappedID = mappedType?.identifier
        let isDisguised = mappedID == nil
            || mappedID == "public.data"
            || (mappedID?.hasPrefix("dyn.") ?? false)
        if state.decryptSession != nil, isDisguised {
            // 解密根文件伪装 mime 纠正：octet-stream
            // 一类映射 public.data 时 AVPlayer 在自定
            // 义 scheme 下认不出 MP4（同分片 -12881
            // 口径），按 mp4 UTI 填
            let corrected = UTType(filenameExtension: "mp4")?
                .identifier ?? "public.mpeg-4"
            info.contentType = corrected
            logContentTypeOnce(
                key: state.key, kind: "|cenc",
                line: "内容信息：UTI \(corrected)（CENC 解密文件伪装 mime 纠正，源 Content-Type \(contentType.isEmpty ? "无" : contentType)）"
            )
        } else if isSegmentRole, isDisguised {
            let corrected = container == "fMP4"
                ? (UTType(filenameExtension: "mp4")?.identifier
                    ?? "public.mpeg-4")
                : (UTType(filenameExtension: "ts")?.identifier
                    ?? "public.mpeg-2-transport-stream")
            info.contentType = corrected
            logContentTypeOnce(
                key: state.key, kind: "|stream",
                line: "内容信息：UTI \(corrected)（分片伪装 mime 纠正，源 Content-Type \(contentType.isEmpty ? "无" : contentType)，容器 \(container ?? "TS(默认)")）"
            )
        } else if let type = mappedType {
            info.contentType = type.identifier
            logContentTypeOnce(
                key: state.key, kind: "|stream",
                line: "内容信息：UTI \(type.identifier)（源 Content-Type \(contentType.isEmpty ? "无" : contentType)）"
            )
        } else {
            // 映射不出注册 UTI 就不填：AVPlayer 只能靠字节
            // 内容猜形态，这一行就是下次定位的证据
            logContentTypeOnce(
                key: state.key, kind: "|stream",
                line: "内容信息：未填 UTI（源 Content-Type \(contentType.isEmpty ? "无" : contentType) 无法映射为注册 UTI）"
            )
        }
        // 内容长度必须如实：206 时 expectedContentLength 只是
        // 本段长度，全长只认 Content-Range 的总数部分
        var length: Int64 = http.statusCode == 200 ? http.expectedContentLength : -1
        var byteRangeSupported = false
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let total = range.split(separator: "/").last, let value = Int64(total) {
            length = value
            byteRangeSupported = true
        } else if (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "")
            .lowercased().contains("bytes") {
            byteRangeSupported = true
        }
        // 分片角色一律声明支持字节范围：Range 透传 +
        // 200 skip 对齐本就实现了随机访问；源站缺
        // Accept-Ranges 时填 false，AVPlayer 探针后
        // 无从续取直接 -12881（日记 #373 网飞猫）
        // 解密根文件同理：Range 透传 + 等长变换本就
        // 支持随机访问，源站缺 Accept-Ranges 不许
        // 把 seek 能力声明没了
        if isSegmentRole || http.statusCode == 206
            || state.decryptSession != nil {
            byteRangeSupported = true
        }
        if length >= 0 { info.contentLength = length }
        info.isByteRangeAccessSupported = byteRangeSupported
        if isSegmentRole {
            logContentTypeOnce(
                key: state.key, kind: "|segdiag",
                line: "分片诊断：status \(http.statusCode) expected \(http.expectedContentLength) range \(http.value(forHTTPHeaderField: "Content-Range") ?? "无") acceptRanges \(http.value(forHTTPHeaderField: "Accept-Ranges") ?? "无") encoding \(http.value(forHTTPHeaderField: "Content-Encoding") ?? "无") 请求偏移 \(state.requestedFrom) 请求长 \(state.requestedLength) 填长 \(length)"
            )
        }
        // 分片缓存回放要带同一 UTI（纠正后的值），记回状态
        if state.cacheBuffer != nil, http.statusCode == 200 {
            lock.lock()
            pending[dataTask.taskIdentifier]?.cacheContentType =
                info.contentType ?? ""
            lock.unlock()
        }
        completionHandler(.allow)
    }

    /// 正文嗅探：去掉 BOM 与空白后是否已能判定为播放列表。
    /// true = 是列表；false = 确定不是；nil = 字节还不够判定
    private static func sniffPlaylist(_ data: Data) -> Bool? {
        var bytes = [UInt8](data.prefix(32))
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            bytes.removeFirst(3)
        }
        var index = 0
        while index < bytes.count,
              bytes[index] == 0x20 || bytes[index] == 0x09
                || bytes[index] == 0x0A || bytes[index] == 0x0D {
            index += 1
        }
        let magic = [UInt8]("#EXTM3U".utf8)
        var matched = 0
        while index < bytes.count, matched < magic.count {
            guard bytes[index] == magic[matched] else { return false }
            index += 1
            matched += 1
        }
        return matched == magic.count ? true : nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let isWhole = wholeLoads[dataTask.taskIdentifier] != nil
        if isWhole {
            wholeLoads[dataTask.taskIdentifier]?.data.append(data)
        }
        var state = pending[dataTask.taskIdentifier]
        let isPrefetch = prefetches[dataTask.taskIdentifier] != nil
        if isPrefetch {
            // seek 预取攒段：超单段上限弃缓存（不弃任务
            // 本身无意义，直接取消省带宽）
            if (prefetches[dataTask.taskIdentifier]?.data.count ?? 0)
                + data.count > Self.segmentCacheItemLimit {
                prefetches.removeValue(forKey: dataTask.taskIdentifier)
                lock.unlock()
                dataTask.cancel()
                return
            }
            prefetches[dataTask.taskIdentifier]?.data.append(data)
        }
        lock.unlock()
        if isWhole || isPrefetch { return }
        guard var state else { return }
        // 本地流字节存活 + 根文件在途字节诊断（日记
        // #555/#557）：收到一块记一笔累计与时刻（看
        // 门狗延长判据），在途行低频落日记——首块
        // 先落一行（探路几字节也看得见），之后同条
        // 目至少隔 4 秒一行、总共至多 12 行（覆盖
        // 起播约一分钟，正常播放的持续进字节不刷
        // 日记环）。行内带本请求已收与条目累计：
        // 「请求开始后在途停在 2 字节」和「字节在
        // 涨只是慢」就此可分
        if state.entry.isLocalStreamAttempt {
            state.receivedBytes += Int64(data.count)
            var inFlightLine: String?
            var headLine: String?
            lock.lock()
            if pending[dataTask.taskIdentifier]?.request
                === state.request {
                var liveness =
                    localStreamLivenessByKey[state.key]
                    ?? LocalStreamByteLiveness()
                let now = Date()
                liveness.receivedBytes += Int64(data.count)
                liveness.lastByteAt = now
                if liveness.firstByteAt == nil {
                    liveness.firstByteAt = now
                }
                liveness.chunkCount += 1
                liveness.maxChunkBytes = max(
                    liveness.maxChunkBytes, data.count)
                liveness.lastChunkBytes = data.count
                // 文件头 64 字节（227）：只收偏移
                // 0 的根请求，攒满解析一次 box
                if state.isRootFile,
                   state.requestedFrom == 0,
                   !liveness.headLogged {
                    if liveness.headBytes.count < 64 {
                        liveness.headBytes.append(
                            data.prefix(
                                64 - liveness.headBytes.count))
                    }
                    if liveness.headBytes.count >= 64 {
                        liveness.headLogged = true
                        headLine = "根文件头64字节："
                            + Self.describeHeadBoxes(
                                liveness.headBytes)
                    }
                }
                if state.isRootFile,
                   liveness.inFlightLogs < 12,
                   liveness.lastInFlightLogAt.map({
                       now.timeIntervalSince($0) >= 4
                   }) ?? true {
                    liveness.inFlightLogs += 1
                    liveness.lastInFlightLogAt = now
                    let active = pending.values
                        .filter { $0.key == state.key }.count
                    let sinceFirst = liveness.firstByteAt.map {
                        now.timeIntervalSince($0)
                    } ?? 0
                    let rate = sinceFirst > 0.5
                        ? Int(Double(liveness.receivedBytes)
                            / sinceFirst) : 0
                    inFlightLine =
                        "根文件在途字节：第 "
                        + "\(state.rootRequestNumber) 个根请求"
                        + "（偏移 \(state.requestedFrom)）"
                        + "本请求已收 \(state.receivedBytes) 字节"
                        + " · 本条目累计 \(liveness.receivedBytes) 字节"
                        + " · 在途 \(active) 个请求"
                        // 块节奏（#562）：上游定速的指纹
                        // 是块恒小（1024）+ 均速恒定，
                        // 本层转发慢则首块必大
                        + " · didReceive \(liveness.chunkCount) 块"
                        + "（最大 \(liveness.maxChunkBytes)"
                        + " · 最近 \(liveness.lastChunkBytes)）"
                        + " · 首字节后 \(String(format: "%.1f", sinceFirst)) 秒"
                        + " · 均速 \(rate) B/s"
                }
                localStreamLivenessByKey[state.key] = liveness
            }
            lock.unlock()
            if let inFlightLine {
                DiaryStore.shared.add(inFlightLine)
            }
            if let headLine {
                DiaryStore.shared.add(headLine)
            }
        }

        var chunk = data
        if !state.sniffDecided {
            state.sniffBuffer.append(chunk)
            let verdict = Self.sniffPlaylist(state.sniffBuffer)
            if verdict == nil, state.sniffBuffer.count < 4096 {
                // 还判不了：先攒着，等下一块数据（已被取消
                // 摘表的请求不写回复活）
                lock.lock()
                if pending[dataTask.taskIdentifier]?.request === state.request {
                    pending[dataTask.taskIdentifier] = state
                }
                lock.unlock()
                return
            }
            if verdict == true {
                if state.response?.statusCode == 200 {
                    // 播放列表被当普通资源流式发来（地址无 .m3u8
                    // 后缀且 Content-Type 含糊，这类 CDN 常见）：
                    // 转整表模式收齐、改写地址后再回，否则列表
                    // 里的子地址绕开代理或根本不被认成列表，
                    // 资产直接 Cannot Open
                    lock.lock()
                    guard pending[dataTask.taskIdentifier]?.request === state.request else {
                        lock.unlock()
                        return
                    }
                    pending.removeValue(forKey: dataTask.taskIdentifier)
                    wholeLoads[dataTask.taskIdentifier] = WholeLoad(
                        request: state.request, entry: state.entry,
                        key: state.key, data: state.sniffBuffer,
                        response: state.response
                    )
                    lock.unlock()
                    DiaryStore.shared.add(
                        "子请求 \(requestDescription(key: state.key, wrapped: state.request.request.url, real: state.response?.url)) 正文嗅探为播放列表，转整表改写"
                    )
                } else {
                    // 206 分段只拿到列表一截：取消本任务，
                    // 以整表方式重拉同一资源请求
                    let loadingRequest = state.request
                    let entry = state.entry
                    let key = state.key
                    let wrapped = state.request.request.url
                    lock.lock()
                    pending.removeValue(forKey: dataTask.taskIdentifier)
                    lock.unlock()
                    DiaryStore.shared.add(
                        "子请求 \(requestDescription(key: key, wrapped: wrapped, real: state.response?.url)) 分段响应嗅探为播放列表，改整表重拉"
                    )
                    dataTask.cancel()
                    if let wrapped {
                        startWholeLoad(
                            url: wrapped, entry: entry, key: key,
                            loadingRequest: loadingRequest
                        )
                    }
                }
                return
            }
            // 确定不是列表：把嗅探缓冲整段按流式回放
            state.sniffDecided = true
            chunk = state.sniffBuffer
            state.sniffBuffer = Data()
        }
        if state.skipBytes > 0 {
            let drop = min(Int64(chunk.count), state.skipBytes)
            state.skipBytes -= drop
            if drop > 0 {
                chunk = chunk.subdata(in: Int(drop)..<chunk.count)
            }
        }
        // respond 封顶：只要探针几字节时不塞整段
        var cappedFull = false
        if state.requestedLength > 0 {
            let remaining = Int64(state.requestedLength)
                - state.respondedBytes
            if remaining <= 0 {
                chunk = Data()
                cappedFull = true
            } else if Int64(chunk.count) > remaining {
                chunk = chunk.subdata(in: 0..<Int(remaining))
                cappedFull = true
            }
        }
        if !chunk.isEmpty, let dataRequest = state.request.dataRequest {
            // CENC 等长解密变换（带密钥根文件）：偏移
            // 按 nextRespondOffset 定位样本，长度不变、
            // contentLength 与 Range 口径全不受影响。
            // 本块喂满请求长度即 final：CBC 扣住的
            // 尾块一并交付，尾落加密块中段如实失败
            let isFinalChunk = cappedFull
                || (state.requestedLength > 0
                    && state.respondedBytes
                        + Int64(chunk.count)
                        >= Int64(state.requestedLength))
            let outgoing = transformChunk(
                chunk, state: &state, final: isFinalChunk
            )
            if let reason = state.decryptSession?.failureReason {
                // 变换如实失败（CBC seek 落样本中段
                // 等）：不回密文花屏，本请求带错收
                // 尾，AVPlayer 失败后引擎回软件内核
                lock.lock()
                let claimed = pending.removeValue(
                    forKey: dataTask.taskIdentifier
                )?.request === state.request
                activeTasks.removeValue(
                    forKey: dataTask.taskIdentifier
                )
                lock.unlock()
                DiaryStore.shared.add(
                    "CENC 本地解密变换失败：\(reason)，本请求如实失败回软件内核"
                )
                if claimed {
                    dataTask.cancel()
                    state.request.finishLoading(with: NSError(
                        domain: "LvguoPlayback", code: -6,
                        userInfo: [
                            NSLocalizedDescriptionKey: reason
                        ]
                    ))
                }
                return
            }
            // CBC 尾块扣留时 outgoing 可短于 chunk
            // 甚至为空：下一块拼齐补回，总长不变
            if !outgoing.isEmpty {
                dataRequest.respond(with: outgoing)
            }
            state.respondedBytes += Int64(chunk.count)
        }
        if cappedFull,
           state.respondedBytes >= Int64(state.requestedLength) {
            // 探针已喂满：取消下载并收尾，正式请求随后到
            lock.lock()
            let claimed = pending.removeValue(
                forKey: dataTask.taskIdentifier
            )?.request === state.request
            activeTasks.removeValue(forKey: dataTask.taskIdentifier)
            lock.unlock()
            if claimed {
                // 兜底交付扣住的 CBC 尾块（正常
                // final 变换已交付，此处多为空）
                let flushed = flushTransform(state: &state)
                if let reason = state.decryptSession?
                    .failureReason {
                    DiaryStore.shared.add(
                        "CENC 本地解密变换失败：\(reason)，本请求如实失败回软件内核"
                    )
                    dataTask.cancel()
                    state.request.finishLoading(with: NSError(
                        domain: "LvguoPlayback", code: -6,
                        userInfo: [
                            NSLocalizedDescriptionKey: reason
                        ]
                    ))
                    return
                }
                if !flushed.isEmpty {
                    state.request.dataRequest?
                        .respond(with: flushed)
                }
                dataTask.cancel()
                state.request.finishLoading()
            }
            return
        }
        // 边播边攒分片缓存（整段 200 才攒，超限弃攒
        // 不影响播放）：seek 回来内存回放
        if state.cacheBuffer != nil, state.response?.statusCode == 200 {
            if (state.cacheBuffer?.count ?? 0) + chunk.count
                > Self.segmentCacheItemLimit {
                state.cacheBuffer = nil
                state.cacheURL = nil
            } else {
                state.cacheBuffer?.append(chunk)
            }
        }
        lock.lock()
        if pending[dataTask.taskIdentifier]?.request === state.request {
            pending[dataTask.taskIdentifier] = state
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let state = pending.removeValue(forKey: task.taskIdentifier)
        let whole = wholeLoads.removeValue(forKey: task.taskIdentifier)
        let prefetch = prefetches.removeValue(forKey: task.taskIdentifier)
        activeTasks.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        if let prefetch {
            // seek 预取收齐入缓存；失败/取消静默（正式
            // 请求照常走网络，不进恢复链）
            if error == nil {
                storeSegment(
                    prefetch.data, contentType: prefetch.contentType,
                    url: prefetch.url, key: prefetch.key
                )
            }
            return
        }
        if let whole {
            finishWholeLoad(whole, response: task.response, error: error)
            return
        }
        guard let state else { return }
        let loadingRequest = state.request
        if let error {
            let nsError = error as NSError
            if nsError.domain != NSURLErrorDomain || nsError.code != NSURLErrorCancelled {
                DiaryStore.shared.add(
                    "子请求 \(requestDescription(key: state.key, wrapped: loadingRequest.request.url, real: task.originalRequest?.url)) 传输失败：\(nsError.domain) \(nsError.code)"
                )
            }
            loadingRequest.finishLoading(with: error)
            return
        }
        // 嗅探没凑够字节任务就结束了（极短正文）：最后判定一次
        if !state.sniffDecided, !state.sniffBuffer.isEmpty {
            if Self.sniffPlaylist(state.sniffBuffer) == true {
                finishWholeLoad(
                    WholeLoad(
                        request: loadingRequest, entry: state.entry,
                        key: state.key, data: state.sniffBuffer,
                        response: state.response
                    ),
                    response: task.response, error: nil
                )
                return
            }
            var chunk = state.sniffBuffer
            if state.skipBytes > 0 {
                let drop = min(Int64(chunk.count), state.skipBytes)
                chunk = chunk.subdata(in: Int(drop)..<chunk.count)
            }
            if !chunk.isEmpty {
                var mutableState = state
                let outgoing = transformChunk(
                    chunk, state: &mutableState, final: true
                )
                if let reason = mutableState.decryptSession?
                    .failureReason {
                    DiaryStore.shared.add(
                        "CENC 本地解密变换失败：\(reason)，本请求如实失败回软件内核"
                    )
                    loadingRequest.finishLoading(with: NSError(
                        domain: "LvguoPlayback", code: -6,
                        userInfo: [
                            NSLocalizedDescriptionKey: reason
                        ]
                    ))
                    return
                }
                if !outgoing.isEmpty {
                    loadingRequest.dataRequest?
                        .respond(with: outgoing)
                }
            }
        }
        // 请求收尾交付扣住的 CBC 尾块：尾落加密
        // 块中段（文件截断/Range 尾）如实带错收
        // 尾，不把密文尾巴喂给播放器花屏
        var flushState = state
        let flushed = flushTransform(state: &flushState)
        if let reason = flushState.decryptSession?.failureReason {
            DiaryStore.shared.add(
                "CENC 本地解密变换失败：\(reason)，本请求如实失败回软件内核"
            )
            loadingRequest.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: -6,
                userInfo: [NSLocalizedDescriptionKey: reason]
            ))
            return
        }
        if !flushed.isEmpty {
            loadingRequest.dataRequest?.respond(with: flushed)
        }
        // 整段分片收齐入缓存（seek 回放/预取命中同口径）
        if let buffer = state.cacheBuffer, let cacheURL = state.cacheURL,
           state.response?.statusCode == 200,
           Int64(buffer.count) == state.respondedBytes {
            storeSegment(
                buffer, contentType: state.cacheContentType, url: cacheURL,
                key: state.key
            )
        }
        logStreamingCompletion(state, response: task.response)
        loadingRequest.finishLoading()
    }

    /// CENC 解密变换一口：无解密会话原样返回；有
    /// 会话按绝对偏移等长变换并推进偏移记账。两处
    /// respond（流式块/嗅探尾块）共用，偏移口径一致
    private func transformChunk(
        _ chunk: Data, state: inout StreamingState,
        final: Bool = false
    ) -> Data {
        guard let session = state.decryptSession else {
            state.nextRespondOffset += Int64(chunk.count)
            return chunk
        }
        let offset = state.nextRespondOffset
        state.nextRespondOffset += Int64(chunk.count)
        return session.transform(
            chunk, at: offset, final: final
        )
    }

    /// 交付解密会话扣住的 CBC 尾块（请求收尾
    /// 用）：无会话/无尾块回空；失败看会话
    /// failureReason
    private func flushTransform(
        state: inout StreamingState
    ) -> Data {
        guard let session = state.decryptSession else {
            return Data()
        }
        return session.flushHeldTail()
    }

    /// 流式子请求完成日志：分片只记首个与每 25 个，
    /// 其余类型逐个记，避免刷满 500 条日记环
    private func logStreamingCompletion(_ state: StreamingState, response: URLResponse?) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let description = requestDescription(
            key: state.key, wrapped: state.request.request.url,
            real: response?.url
        )
        if description.hasPrefix("分片") {
            lock.lock()
            let count = (segmentOKCounts[state.key] ?? 0) + 1
            segmentOKCounts[state.key] = count
            lock.unlock()
            if count == 1 || count % 25 == 0 {
                DiaryStore.shared.add(
                    "子请求 \(description) → \(status)（第 \(count) 个分片，\(state.respondedBytes) 字节）"
                )
            }
        } else {
            DiaryStore.shared.add(
                "子请求 \(description) → \(status)（\(state.respondedBytes) 字节）"
            )
        }
    }

    /// 整表加载收尾：改写地址 → 回内容信息（长度按改写后字节数）→ 回数据
    private func finishWholeLoad(_ whole: WholeLoad, response: URLResponse?, error: Error?) {
        let loadingRequest = whole.request
        if let error {
            let nsError = error as NSError
            if nsError.domain != NSURLErrorDomain || nsError.code != NSURLErrorCancelled {
                DiaryStore.shared.add(
                    "子请求 \(requestDescription(key: whole.key, wrapped: loadingRequest.request.url, real: whole.response?.url)) 传输失败：\(nsError.domain) \(nsError.code)"
                )
            }
            loadingRequest.finishLoading(with: error)
            return
        }
        guard let text = String(data: whole.data, encoding: .utf8) else {
            // 解不开文本：把头两字节记下来（如 1F8B = 未被
            // URLSession 解压的 gzip 残留），下次一眼定位
            let magic = whole.data.prefix(2)
                .map { String(format: "%02X", $0) }.joined()
            DiaryStore.shared.add(
                "子请求 \(requestDescription(key: whole.key, wrapped: loadingRequest.request.url, real: whole.response?.url)) 播放列表不是文本（头字节 \(magic)，\(whole.data.count) 字节）"
            )
            loadingRequest.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: -5,
                userInfo: [NSLocalizedDescriptionKey: "播放列表不是文本"]
            ))
            return
        }
        // 内容校验（对齐 Go fetchMediaPlaylist）：200 回个
        // HTML 错误页时正文不是 #EXTM3U 开头，旧写法照样改写
        // 交给播放器，结果就是一句 Cannot Open；这里直接报明
        let trimmed = text
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#EXTM3U") else {
            DiaryStore.shared.add(
                "子请求 \(requestDescription(key: whole.key, wrapped: loadingRequest.request.url, real: whole.response?.url)) 播放列表内容无效（非 #EXTM3U 开头，前 40 字：\(PlaybackEngine.sanitizeDiagnosticText(String(trimmed.prefix(40))))）"
            )
            loadingRequest.finishLoading(with: NSError(
                domain: "LvguoPlayback", code: -6,
                userInfo: [NSLocalizedDescriptionKey: "站源未返回有效的播放列表，链接可能已失效"]
            ))
            return
        }
        let finalURL = whole.response?.url ?? response?.url
        let rewritten = rewritePlaylist(
            text, responseURL: finalURL, key: whole.key, entry: whole.entry
        )
        let status = whole.response?.statusCode
            ?? (response as? HTTPURLResponse)?.statusCode ?? 0
        DiaryStore.shared.add(
            "子请求 \(requestDescription(key: whole.key, wrapped: loadingRequest.request.url, real: finalURL)) → \(status)，已改写（\(rewritten.summary)）"
        )
        let data = Data(rewritten.text.utf8)
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = Self.playlistContentType
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = false
            logContentTypeOnce(
                key: whole.key, kind: "|playlist",
                line: "内容信息（播放列表）：UTI \(Self.playlistContentType)"
            )
        }
        if let dataRequest = loadingRequest.dataRequest {
            let start = Int(dataRequest.requestedOffset)
            if start > 0, start < data.count {
                dataRequest.respond(with: data.subdata(in: start..<data.count))
            } else if start == 0 {
                dataRequest.respond(with: data)
            }
        }
        loadingRequest.finishLoading()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // 跳转时系统会丢掉部分自定义头：把资源头重新贴回去
        lock.lock()
        let entry = pending[task.taskIdentifier]?.entry
            ?? wholeLoads[task.taskIdentifier]?.entry
        let prefetchHeaders = prefetches[task.taskIdentifier]?.headers
        lock.unlock()
        var request = request
        // 跨主机跳转系统会丢 Range：贴回原请求的，
        // 否则最终 200 全段塞进探针请求（#373）
        if request.value(forHTTPHeaderField: "Range") == nil,
           let range = task.originalRequest?
               .value(forHTTPHeaderField: "Range") {
            request.setValue(range, forHTTPHeaderField: "Range")
        }
        if let headers = entry?.headers ?? prefetchHeaders {
            for (name, value) in headers where request.value(forHTTPHeaderField: name) == nil {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        completionHandler(request)
    }

    // MARK: 播放列表改写

    /// 把播放列表里的每个子地址改写成自定义 scheme 地址：
    /// 相对地址先对响应真实地址解析（对齐 Go NativeURL），
    /// 同源的走 /<path> 形态，跨源的走 /_ext/<base64url> 形态，
    /// 保证所有子请求都回到 delegate 并带上资源头。
    /// 返回改写后文本与诊断摘要（子地址构成、是否加密、
    /// 分片容器）；每个子地址的角色同时记进 roles，
    /// 供后续子请求日志标注密钥/初始化段/媒体组/变体。
    /// 覆盖面：独立行地址 + 任意标签的 URI="..." 属性
    /// （EXT-X-KEY / EXT-X-MAP / EXT-X-MEDIA / EXT-X-PART 等
    /// 都走同一条改写路径，漏改任一都会让该子请求绕开
    /// 代理裸奔、进而 Cannot Open）。
    func rewritePlaylist(
        _ text: String, responseURL: URL?, key: String, entry: Entry
    ) -> (text: String, summary: String) {
        let base = responseURL ?? entry.baseURL
        var wrappedRoles: [String: String] = [:]
        var counts = (total: 0, keys: 0, maps: 0, medias: 0, variants: 0)
        var hasEncryptionKey = false
        var container = ""
        var isMaster = false
        func wrap(_ raw: String, role: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return raw }
            if trimmed.hasPrefix("\(Self.scheme)://") { return trimmed }
            let resolved = base.flatMap { URL(string: trimmed, relativeTo: $0)?.absoluteURL }
                ?? URL(string: trimmed)
            guard let resolved else { return raw }
            let wrapped: String
            if let base, resolved.scheme == base.scheme, resolved.host == base.host,
               resolved.port == base.port {
                var components = URLComponents()
                components.scheme = Self.scheme
                components.host = key
                let path = Self.encodedPath(of: resolved)
                components.percentEncodedPath = path.isEmpty ? "/" : path
                components.percentEncodedQuery = Self.encodedQuery(of: resolved)
                wrapped = components.url?.absoluteString ?? raw
            } else {
                let encoded = Data(resolved.absoluteString.utf8).base64URLEncodedString()
                wrapped = "\(Self.scheme)://\(key)/_ext/\(encoded)"
            }
            if wrapped != raw {
                wrappedRoles[wrapped] = role
                counts.total += 1
                switch role {
                case "密钥": counts.keys += 1
                case "初始化段": counts.maps += 1
                case "媒体组": counts.medias += 1
                case "变体列表": counts.variants += 1
                default: break
                }
                if container.isEmpty {
                    switch resolved.pathExtension.lowercased() {
                    case "ts": container = "TS"
                    case "m4s", "mp4": container = "fMP4"
                    default: break
                    }
                }
            }
            return wrapped
        }
        var output: [String] = []
        var previousWasStreamInf = false
        // 分片时间轴（网飞猫 seek 预取）：EXTINF 累计
        // 起止秒 + 分片真实地址；BYTERANGE 分片同址
        // 分段，整段预取会下错范围，出现即弃时间轴
        var timeline: [(start: Double, end: Double, url: URL)] = []
        var timelineClock = 0.0
        var pendingDuration: Double?
        var hasByteRange = false
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#") {
                if line.hasPrefix("#EXT-X-STREAM-INF") { isMaster = true }
                if line.hasPrefix("#EXTINF:") {
                    pendingDuration = Double(
                        line.dropFirst("#EXTINF:".count)
                            .split(separator: ",").first ?? ""
                    )
                }
                if line.hasPrefix("#EXT-X-BYTERANGE") { hasByteRange = true }
                if line.hasPrefix("#EXT-X-KEY") || line.hasPrefix("#EXT-X-SESSION-KEY"),
                   !line.contains("METHOD=NONE") {
                    hasEncryptionKey = true
                }
                if let range = line.range(of: "URI=\"") {
                    let rest = line[range.upperBound...]
                    if let end = rest.firstIndex(of: "\"") {
                        let uri = String(rest[..<end])
                        let head = String(line[..<range.upperBound])
                        let tail = String(rest[end...])
                        let role: String
                        if line.hasPrefix("#EXT-X-KEY") || line.hasPrefix("#EXT-X-SESSION-KEY") {
                            role = "密钥"
                        } else if line.hasPrefix("#EXT-X-MAP") {
                            role = "初始化段"
                        } else if line.hasPrefix("#EXT-X-MEDIA") {
                            role = "媒体组"
                        } else if line.hasPrefix("#EXT-X-PART") {
                            role = "分片"
                        } else {
                            role = "标签资源"
                        }
                        output.append(head + wrap(uri, role: role) + tail)
                        previousWasStreamInf = false
                        continue
                    }
                }
                output.append(rawLine)
                previousWasStreamInf = line.hasPrefix("#EXT-X-STREAM-INF")
            } else if line.isEmpty {
                output.append(rawLine)
            } else {
                if !previousWasStreamInf, let duration = pendingDuration,
                   duration > 0,
                   let resolved = base.flatMap({
                       URL(string: line, relativeTo: $0)?.absoluteURL
                   }) ?? URL(string: line) {
                    timeline.append((
                        start: timelineClock,
                        end: timelineClock + duration,
                        url: resolved
                    ))
                    timelineClock += duration
                }
                pendingDuration = nil
                output.append(wrap(line, role: previousWasStreamInf ? "变体列表" : "子资源"))
                previousWasStreamInf = false
            }
        }
        // 容器判定落表供分片 UTI 纠正读：扩展名判得出用
        // 判定值；判不出（无扩展名分片）但有初始化段 =
        // fMP4；都没有不落表，填 UTI 时按 HLS 默认 TS
        if container.isEmpty, counts.maps > 0 {
            container = "fMP4"
        }
        lock.lock()
        var existing = roles[key] ?? [:]
        existing.merge(wrappedRoles) { _, new in new }
        roles[key] = existing
        if !container.isEmpty, containers[key] == nil {
            containers[key] = container
        }
        // 媒体列表才落时间轴（主列表无分片）；多变体
        // 切档后新列表覆盖，预取按最新档走
        if !isMaster, !hasByteRange, !timeline.isEmpty {
            segmentTimelines[key] = timeline
        }
        lock.unlock()
        var summaryParts = ["子地址 \(counts.total)"]
        if counts.variants > 0 { summaryParts.append("变体 \(counts.variants)") }
        if counts.keys > 0 { summaryParts.append("密钥 \(counts.keys)") }
        if counts.maps > 0 { summaryParts.append("初始化段 \(counts.maps)") }
        if counts.medias > 0 { summaryParts.append("媒体组 \(counts.medias)") }
        summaryParts.append(hasEncryptionKey ? "含加密KEY" : "无加密KEY")
        if isMaster { summaryParts.append("主列表") }
        if !container.isEmpty { summaryParts.append("分片容器 \(container)") }
        return (output.joined(separator: "\n"), summaryParts.joined(separator: " · "))
    }
}

extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded text: String) {
        var value = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        self.init(base64Encoded: value)
    }
}

// MARK: - CENC 本地解密代理（红果优先系统播放器）

/// 宿主资源代理本地解密：带 CENC 密钥的渐进 MP4
/// 不再固定走软件内核——资源代理把加密流在本地
/// 等长转成明文再喂 AVPlayer，系统播放器界面
/// （画质/时长/进度/选集）与硬解全保留，失败由
/// 引擎恢复链回软件内核（FFmpeg decryption_key
/// 原路不动）。
///
/// 等长变换是关键：样本原地解密（长度不变），
/// moov 只改四字节类型名——encv/enca 改回 frma
/// 原始格式（无 frma 时视频 avc1/hvc1 按 avcC/
/// hvcC 判定、音频 mp4a），sinf/senc/saio/saiz/
/// seig 的 sgpd/sbgp/pssh 改名 free。文件总长、
/// stco/co64 偏移、contentLength、Range 口径全部
/// 不变，AVPlayer 的随机访问与 seek 不受影响，
/// 也不必重建 moov/修正偏移（重建版见红果研究
/// 仓 decryptMp4Buffer，本实现是其流式等长版）。
///
/// 方案覆盖 ISO CENC 四方案：cenc/cens 走
/// AES-128-CTR（计数器 = IV 补零到 16 字节 +
/// 块序号大端累加，红果实测形态为 8 字节 nonce
/// + 64 位块计数、无子样本整样本加密），
/// cbc1/cbcs 走 AES-128-CBC（含图案与常量 IV）。
/// senc 在 stbl 的渐进布局才支持；saiz/saio 无
/// senc、fMP4（moof/traf senc）、方案未知一律
/// 判定不支持转直通——AVPlayer 打不开后引擎回
/// 软件内核，行为不比旧版差，日记写明原因。
/// 密钥只在内存流转，绝不进日记/失败页。
final class CENCResourceDecryptor {

    enum Mode {
        case preparing
        /// 已判定明文（带密钥但容器无加密轨）：直通
        case plaintext
        /// 已判定不支持本地解密：直通，靠失败回软件
        case unsupported(String)
        case ready
    }

    struct TrackCrypto {
        var scheme: String = "cenc"
        var ivSize: Int = 8
        var cryptBlocks: Int = 0
        var skipBlocks: Int = 0
        var constantIV: [UInt8] = []
    }

    struct Sample {
        var start: Int64
        var end: Int64
        var track: Int
        var iv: [UInt8]
        /// 子样本 (明文字节, 密文字节) 序列表；
        /// 空 = 整样本加密
        var subsamples: [(clear: Int, encrypted: Int)]
    }

    struct Patch {
        var offset: Int64
        var bytes: [UInt8]
    }

    private let url: URL
    private let headers: [String: String]
    private let sourceId: String
    private let key: [UInt8]
    private let lock = NSLock()
    private var mode: Mode = .preparing
    private var started = false
    private var waiters: [() -> Void] = []
    private var patches: [Patch] = []
    private var samples: [Sample] = []
    private var tracks: [TrackCrypto] = []
    /// 运行期变换失败原因（CBC seek 落样本中段
    /// 无法续链等）：与 mode 分开记——mode 仍为
    /// ready 时翻成 unsupported 会让并行请求改走
    /// 密文直通花屏；只记原因供引擎失败记账
    /// （cencUnsupportedReason），变换侧逐请求
    /// 如实失败
    private var runtimeFailureReason: String?
    private var totalLength: Int64 = -1
    private var fetcher: CENCRangeFetcher?

    init(
        url: URL, headers: [String: String],
        sourceId: String, decryptionKeyHex: String
    ) {
        self.url = url
        self.headers = headers
        self.sourceId = sourceId
        self.key = Self.hexBytes(decryptionKeyHex)
    }

    var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .preparing = mode { return false }
        return true
    }

    func makeSession() -> CENCTransformSession {
        CENCTransformSession(decryptor: self)
    }

    /// 不支持原因（已判定不支持时有值）：引擎据此
    /// 区分确定性不支持（记失败记忆）与网络拉取
    /// 失败（不记，一次抖动不 bench 系统路线）
    var unsupportedReason: String? {
        lock.lock()
        defer { lock.unlock() }
        if let runtimeFailureReason {
            return runtimeFailureReason
        }
        if case .unsupported(let reason) = mode {
            return reason
        }
        return nil
    }

    /// 记运行期变换失败（只记首个）：引擎据此
    /// 判定确定性不支持、记失败记忆，不论系统
    /// 侧失败形态是格式拒收、超时还是停滞
    func noteRuntimeFailure(_ reason: String) {
        lock.lock()
        if runtimeFailureReason == nil {
            runtimeFailureReason = reason
        }
        lock.unlock()
    }

    /// 准备（moov 拉取 + 解析）：并发调用只跑一
    /// 轮，其余挂 waiter；已落定立即回调。回调在
    /// 拉取完成线程触发，调用方只做 resume 任务
    /// 这类线程安全动作
    func prepare(completion: @escaping () -> Void) {
        lock.lock()
        if case .preparing = mode {
            waiters.append(completion)
            let shouldStart = !started
            started = true
            lock.unlock()
            if shouldStart { beginPrepare() }
            return
        }
        lock.unlock()
        completion()
    }

    private func finish(_ newMode: Mode, diary: String) {
        lock.lock()
        mode = newMode
        let pending = waiters
        waiters.removeAll()
        fetcher = nil
        lock.unlock()
        DiaryStore.shared.add(diary)
        for waiter in pending { waiter() }
    }

    /// 变换快照（COW 数组拷贝便宜）：逐块取一份，
    /// 避免与准备线程的写入竞态
    func snapshot() -> (
        mode: Mode, key: [UInt8], patches: [Patch],
        samples: [Sample], tracks: [TrackCrypto]
    ) {
        lock.lock()
        defer { lock.unlock() }
        return (mode, key, patches, samples, tracks)
    }

    // MARK: moov 拉取

    private static let headFetchBytes: Int64 = 1_048_576
    private static let moovFetchCap: Int64 = 33_554_432
    private static let maxBoxSteps = 64

    private func beginPrepare() {
        guard key.count == 16 else {
            finish(
                .unsupported("密钥长度异常"),
                diary: "CENC 本地解密：密钥长度异常，不支持本地解密，直通后失败回软件内核"
            )
            return
        }
        let fetcher = CENCRangeFetcher(
            url: url, headers: headers, sourceId: sourceId
        )
        lock.lock()
        self.fetcher = fetcher
        lock.unlock()
        // 先拉头部 1MB：faststart 文件 moov 多半整
        // 段在内，一次往返即完成准备；moov 在尾部
        // 时按盒子链步进定位（与结构探针同口径）
        fetcher.fetch(
            start: 0, end: Self.headFetchBytes - 1,
            earlyStop: { data in
                Self.headDecisionReady([UInt8](data))
            }
        ) { [weak self] data, status, total in
            guard let self else { return }
            self.noteTotal(total)
            guard let data, status == 200 || status == 206,
                  data.count >= 8 else {
                self.finish(
                    .unsupported("头部拉取失败"),
                    diary: "CENC 本地解密：头部拉取失败（状态 \(status)），直通后失败回软件内核"
                )
                return
            }
            self.walkHead(data)
        }
    }

    private func noteTotal(_ total: Int64) {
        guard total > 0 else { return }
        lock.lock()
        totalLength = total
        lock.unlock()
    }

    private var knownTotal: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return totalLength
    }

    /// 头部拉取早停判定：已到字节足够定位 moov
    /// （moov 已出现、或步进撞上跨缓冲大盒子）就
    /// 停，不等满 1MB——准备耗时直接吃首帧看门
    /// 狗的 8 秒，慢线下等满头部会误杀系统路线
    private static func headDecisionReady(_ bytes: [UInt8]) -> Bool {
        var cursor = 0
        var steps = 0
        while cursor + 8 <= bytes.count, steps < maxBoxSteps {
            steps += 1
            guard let box = readBoxHeader(
                bytes, at: cursor, base: 0, limit: bytes.count
            ) else { return true }
            if box.type == "moov" || box.size <= 0 { return true }
            // 盒子 size 可为近 Int64.max 的脏值：
            // 先比剩余再加，防加法溢出崩溃
            if box.size > Int64(bytes.count - cursor) {
                return true
            }
            cursor += Int(box.size)
        }
        return steps >= maxBoxSteps
    }

    /// 头部缓冲内步进顶层盒子：moov 整段在内直接
    /// 解析；moov 跨出缓冲按其偏移整段拉；步进撞
    /// 上跨缓冲的大盒子（mdat 在前）转盒头步进
    private func walkHead(_ data: Data) {
        let bytes = [UInt8](data)
        var cursor = 0
        var steps = 0
        while cursor + 8 <= bytes.count, steps < Self.maxBoxSteps {
            steps += 1
            let box = Self.readBoxHeader(
                bytes, at: cursor, base: 0, limit: bytes.count
            )
            guard let box else { break }
            if box.type == "moov" {
                if box.size > 0,
                   box.size <= Int64(bytes.count - cursor) {
                    let moovSize = Int(box.size)
                    parseMoov(
                        Array(bytes[cursor..<(cursor + moovSize)]),
                        moovStart: Int64(cursor)
                    )
                } else {
                    fetchMoov(start: Int64(cursor), size: box.size)
                }
                return
            }
            if box.size <= 0 { break }
            // 脏 size 近 Int64.max 时 Int64(cursor)
            // + box.size 直接溢出崩溃：先判越界，
            // 步进偏移用 reporting 加法，溢出判
            // 不支持回软件内核
            if box.size > Int64(bytes.count - cursor) {
                let next = Int64(cursor)
                    .addingReportingOverflow(box.size)
                if next.overflow {
                    finish(
                        .unsupported("盒子偏移溢出"),
                        diary: "CENC 本地解密：顶层盒子偏移溢出，不支持本地解密，直通后失败回软件内核"
                    )
                    return
                }
                stepBoxes(from: next.partialValue, steps: steps)
                return
            }
            cursor += Int(box.size)
        }
        finish(
            .unsupported("moov 未定位"),
            diary: "CENC 本地解密：头部步进未找到 moov，直通后失败回软件内核"
        )
    }

    /// 盒头步进：每次只拉 16 字节盒头，按 size 跳
    /// 下一个，直到 moov 或文件尾（结构探针同法）
    private func stepBoxes(from offset: Int64, steps: Int) {
        // 偏移近 Int64.max 时 offset + 15 /
        // offset + box.size 都会溢出崩溃，先挡
        if offset < 0 || offset > Int64.max - 16 {
            finish(
                .unsupported("盒子偏移溢出"),
                diary: "CENC 本地解密：盒子步进偏移溢出，不支持本地解密，直通后失败回软件内核"
            )
            return
        }
        if steps >= Self.maxBoxSteps {
            finish(
                .unsupported("moov 未定位"),
                diary: "CENC 本地解密：盒子步进超限未找到 moov，直通后失败回软件内核"
            )
            return
        }
        let total = knownTotal
        if total > 0, offset >= total {
            finish(
                .unsupported("moov 未定位"),
                diary: "CENC 本地解密：步进到文件尾未找到 moov，直通后失败回软件内核"
            )
            return
        }
        lock.lock()
        let fetcher = self.fetcher
        lock.unlock()
        guard let fetcher else { return }
        fetcher.fetch(start: offset, end: offset + 15) {
            [weak self] data, status, total in
            guard let self else { return }
            self.noteTotal(total)
            guard let data, status == 206, data.count >= 8 else {
                self.finish(
                    .unsupported("盒头拉取失败"),
                    diary: "CENC 本地解密：盒头拉取失败（偏移 \(offset)，状态 \(status)），直通后失败回软件内核"
                )
                return
            }
            let bytes = [UInt8](data)
            guard let box = Self.readBoxHeader(
                bytes, at: 0, base: offset, limit: bytes.count
            ) else {
                self.finish(
                    .unsupported("盒头异常"),
                    diary: "CENC 本地解密：盒头异常（偏移 \(offset)），直通后失败回软件内核"
                )
                return
            }
            if box.type == "moov" {
                self.fetchMoov(start: offset, size: box.size)
                return
            }
            if box.size <= 0 {
                self.finish(
                    .unsupported("moov 未定位"),
                    diary: "CENC 本地解密：\(box.type) 盒延伸到文件尾，其后无 moov，直通后失败回软件内核"
                )
                return
            }
            let next = offset.addingReportingOverflow(box.size)
            if next.overflow {
                self.finish(
                    .unsupported("盒子偏移溢出"),
                    diary: "CENC 本地解密：盒子步进偏移溢出，不支持本地解密，直通后失败回软件内核"
                )
                return
            }
            self.stepBoxes(
                from: next.partialValue, steps: steps + 1
            )
        }
    }

    private func fetchMoov(start: Int64, size: Int64) {
        if start < 0 || start > Int64.max - Self.moovFetchCap {
            finish(
                .unsupported("盒子偏移溢出"),
                diary: "CENC 本地解密：moov 偏移溢出，不支持本地解密，直通后失败回软件内核"
            )
            return
        }
        var fetchSize = size
        if fetchSize <= 0 {
            let total = knownTotal
            fetchSize = total > start
                ? total - start : Self.moovFetchCap
        }
        guard fetchSize <= Self.moovFetchCap else {
            finish(
                .unsupported("moov 过大"),
                diary: "CENC 本地解密：moov 大小 \(fetchSize) 超上限，直通后失败回软件内核"
            )
            return
        }
        lock.lock()
        let fetcher = self.fetcher
        lock.unlock()
        guard let fetcher else { return }
        fetcher.fetch(start: start, end: start + fetchSize - 1) {
            [weak self] data, status, total in
            guard let self else { return }
            self.noteTotal(total)
            guard let data, status == 206 || status == 200,
                  data.count >= 8 else {
                self.finish(
                    .unsupported("moov 拉取失败"),
                    diary: "CENC 本地解密：moov 拉取失败（状态 \(status)），直通后失败回软件内核"
                )
                return
            }
            self.parseMoov([UInt8](data), moovStart: start)
        }
    }

    // MARK: moov 解析

    struct BoxHeader {
        var type: String
        var start: Int64
        var size: Int64
        var header: Int
    }

    /// 读盒头：bytes 是窗口字节，at 是窗口内下标，
    /// base 是窗口首字节的绝对偏移。size=0（延伸
    /// 到文件尾）回 size 0 由调用方定夺；尺寸异常
    /// 回 nil。largesize 超 Int64 按异常处理
    static func readBoxHeader(
        _ bytes: [UInt8], at: Int, base: Int64, limit: Int
    ) -> BoxHeader? {
        // at 可为脏大值：先比界再加，防 at + 8
        // 溢出；base + at 同理 reporting
        let bound = min(limit, bytes.count)
        guard at >= 0, bound >= 8, at <= bound - 8
        else { return nil }
        let rawSize = u32(bytes, at)
        let type = typeName(bytes, at + 4)
        guard !type.isEmpty else { return nil }
        var size = Int64(rawSize)
        var header = 8
        if rawSize == 1 {
            guard bound >= 16, at <= bound - 16 else { return nil }
            let large = u64(bytes, at + 8)
            guard large <= UInt64(Int64.max) else { return nil }
            size = Int64(large)
            header = 16
        }
        if size != 0, size < Int64(header) { return nil }
        let start = base.addingReportingOverflow(Int64(at))
        guard !start.overflow else { return nil }
        return BoxHeader(
            type: type, start: start.partialValue,
            size: size, header: header
        )
    }

    /// 扫描窗口 [from, to) 内的子盒子（窗口下标
    /// 口径，base 为窗口首字节绝对偏移）；截断盒
    /// 以窗口剩余为界收尾
    static func scanBoxes(
        _ bytes: [UInt8], from: Int, to: Int, base: Int64
    ) -> [BoxHeader] {
        var boxes: [BoxHeader] = []
        var cursor = from
        let limit = min(to, bytes.count)
        guard cursor >= 0, limit >= 8 else { return boxes }
        while cursor <= limit - 8 {
            guard let box = readBoxHeader(
                bytes, at: cursor, base: base, limit: limit
            ) else { break }
            let available = Int64(limit - cursor)
            var size = box.size
            if size == 0 || size > available {
                size = available
                boxes.append(BoxHeader(
                    type: box.type, start: box.start,
                    size: size, header: box.header
                ))
                break
            }
            boxes.append(box)
            cursor += Int(size)
        }
        return boxes
    }

    static func u16(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }

    static func u32(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        var value = 0
        for index in 0..<4 {
            value = value << 8 | Int(bytes[offset + index])
        }
        return value
    }

    static func u64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        let hi = UInt64(u32(bytes, offset))
        let lo = UInt64(u32(bytes, offset + 4))
        return hi << 32 | lo
    }

    static func typeName(_ bytes: [UInt8], _ offset: Int) -> String {
        guard offset >= 0, offset + 4 <= bytes.count else { return "" }
        let slice = bytes[offset..<(offset + 4)]
        guard slice.allSatisfy({ $0 >= 0x20 && $0 < 0x7F })
        else { return "" }
        return String(bytes: slice, encoding: .ascii) ?? ""
    }

    static func hexBytes(_ hex: String) -> [UInt8] {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return [] }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let hi = hexValue(chars[index]),
                  let lo = hexValue(chars[index + 1])
            else { return [] }
            out.append(hi << 4 | lo)
            index += 2
        }
        return out
    }

    private static func hexValue(_ char: UInt8) -> UInt8? {
        switch char {
        case 48...57: return char - 48
        case 97...102: return char - 87
        case 65...70: return char - 55
        default: return nil
        }
    }

    /// 解析 moov：逐轨判定加密/方案、建样本表与
    /// 等长补丁。任一加密轨不支持（无 senc、方案
    /// 未知、IV 缺失、样本表异常）整文件判定不
    /// 支持——半解密的流喂给 AVPlayer 只会更难查，
    /// 不如直通失败回软件内核
    private func parseMoov(_ bytes: [UInt8], moovStart: Int64) {
        guard bytes.count >= 8,
              let moov = Self.readBoxHeader(
                  bytes, at: 0, base: moovStart, limit: bytes.count
              ),
              moov.type == "moov" else {
            finish(
                .unsupported("moov 解析失败"),
                diary: "CENC 本地解密：moov 解析失败，直通后失败回软件内核"
            )
            return
        }
        let moovEnd = moov.size > 0
            && moov.size <= Int64(bytes.count)
            ? Int(moov.size) : bytes.count
        var newPatches: [Patch] = []
        var newSamples: [Sample] = []
        var newTracks: [TrackCrypto] = []
        var encryptedTracks = 0
        var schemeSummary: [String] = []
        let children = Self.scanBoxes(
            bytes, from: moov.header, to: moovEnd, base: moovStart
        )
        for child in children where child.type == "pssh" {
            newPatches.append(Patch(
                offset: child.start + 4,
                bytes: Array("free".utf8)
            ))
        }
        for trak in children where trak.type == "trak" {
            let parsed = parseTrack(
                bytes, trak: trak, moovStart: moovStart,
                trackIndex: newTracks.count
            )
            switch parsed {
            case .plain(let trackPatches):
                newPatches.append(contentsOf: trackPatches)
            case .encrypted(let crypto, let trackSamples, let trackPatches):
                encryptedTracks += 1
                schemeSummary.append(crypto.scheme)
                newTracks.append(crypto)
                newSamples.append(contentsOf: trackSamples)
                newPatches.append(contentsOf: trackPatches)
            case .unsupported(let reason):
                finish(
                    .unsupported(reason),
                    diary: "CENC 本地解密：\(reason)，直通后失败回软件内核"
                )
                return
            }
        }
        if encryptedTracks == 0 {
            // 明文判定不许丢补丁：残留 encv/enca、
            // pssh、senc/saio/saiz、sinf 等标记时
            // 补丁（改回 avc1/mp4a、加密盒改
            // free）必须照样应用，否则 AVPlayer
            // 按加密轨处理明文样本。补丁先落表再
            // 落定 plaintext，transform 在
            // plaintext 态同样应用补丁
            lock.lock()
            patches = newPatches
            samples = []
            tracks = []
            lock.unlock()
            finish(
                .plaintext,
                diary: newPatches.isEmpty
                    ? "CENC 本地解密：带密钥计划实为明文容器，系统内核直开（无须解密）"
                    : "CENC 本地解密：带密钥计划实为明文容器，残留加密标记补丁 \(newPatches.count) 处已应用（条目改回原始格式、加密盒改 free），系统内核直开"
            )
            return
        }
        newSamples.sort { $0.start < $1.start }
        lock.lock()
        patches = newPatches
        samples = newSamples
        tracks = newTracks
        lock.unlock()
        let schemes = Array(Set(schemeSummary)).sorted()
            .joined(separator: "/")
        finish(
            .ready,
            diary: "CENC 本地解密就绪：方案 \(schemes) · 加密轨 \(encryptedTracks) · 样本 \(newSamples.count)，等长转明文喂系统内核"
        )
    }

    private enum TrackParse {
        case plain([Patch])
        case encrypted(TrackCrypto, [Sample], [Patch])
        case unsupported(String)
    }

    private func parseTrack(
        _ bytes: [UInt8], trak: BoxHeader,
        moovStart: Int64, trackIndex: Int
    ) -> TrackParse {
        let trakAt = Int(trak.start - moovStart)
        let trakEnd = trakAt + Int(trak.size)
        let trakChildren = Self.scanBoxes(
            bytes, from: trakAt + trak.header, to: trakEnd,
            base: moovStart
        )
        guard let mdia = trakChildren.first(where: { $0.type == "mdia" })
        else { return .plain([]) }
        let mdiaAt = Int(mdia.start - moovStart)
        let mdiaChildren = Self.scanBoxes(
            bytes, from: mdiaAt + mdia.header,
            to: mdiaAt + Int(mdia.size), base: moovStart
        )
        var handler = ""
        if let hdlr = mdiaChildren.first(where: { $0.type == "hdlr" }) {
            let at = Int(hdlr.start - moovStart) + hdlr.header + 8
            handler = Self.typeName(bytes, at)
        }
        guard let minf = mdiaChildren.first(where: { $0.type == "minf" }),
              let stbl = Self.scanBoxes(
                  bytes,
                  from: Int(minf.start - moovStart) + minf.header,
                  to: Int(minf.start - moovStart) + Int(minf.size),
                  base: moovStart
              ).first(where: { $0.type == "stbl" })
        else { return .plain([]) }
        let stblAt = Int(stbl.start - moovStart)
        let stblChildren = Self.scanBoxes(
            bytes, from: stblAt + stbl.header,
            to: stblAt + Int(stbl.size), base: moovStart
        )
        func child(_ type: String) -> BoxHeader? {
            stblChildren.first { $0.type == type }
        }
        // stsd 首条目：编码类型 + sinf 子树
        var patches: [Patch] = []
        var entryType = ""
        var scheme = ""
        var crypto = TrackCrypto()
        var hasSinf = false
        var isProtected = true
        if let stsd = child("stsd") {
            let stsdAt = Int(stsd.start - moovStart)
            let entryAt = stsdAt + stsd.header + 8
            if entryAt + 8 <= bytes.count {
                let entrySize = Self.u32(bytes, entryAt)
                entryType = Self.typeName(bytes, entryAt + 4)
                let fixedHeader = handler == "soun" ? 36 : 86
                if entrySize > fixedHeader,
                   entryAt + entrySize <= bytes.count {
                    let entryChildren = Self.scanBoxes(
                        bytes, from: entryAt + fixedHeader,
                        to: entryAt + entrySize, base: moovStart
                    )
                    let names = entryChildren.map(\.type)
                    var originalFormat = ""
                    if let sinf = entryChildren.first(
                        where: { $0.type == "sinf" }
                    ) {
                        hasSinf = true
                        let parsed = parseSinf(
                            bytes, sinf: sinf, moovStart: moovStart
                        )
                        scheme = parsed.scheme
                        crypto = parsed.crypto
                        isProtected = parsed.isProtected
                        originalFormat = parsed.originalFormat
                        patches.append(Patch(
                            offset: sinf.start + 4,
                            bytes: Array("free".utf8)
                        ))
                    }
                    // 条目类型改回原始格式（等长四字节）：
                    // encv/enca 无 sinf 也要改（frma 缺失
                    // 按 avcC/hvcC 判定，音频 mp4a）；frma
                    // 本身写 encv/enca 的脏数据同样兜底
                    if entryType == "encv" || entryType == "enca"
                        || hasSinf {
                        let fallback: String
                        if handler == "soun" {
                            fallback = "mp4a"
                        } else if names.contains("hvcC"),
                                  !names.contains("avcC") {
                            fallback = "hvc1"
                        } else {
                            fallback = "avc1"
                        }
                        let usable = originalFormat.count == 4
                            && originalFormat != "encv"
                            && originalFormat != "enca"
                        let restored = usable
                            ? originalFormat : fallback
                        patches.append(Patch(
                            offset: moovStart + Int64(entryAt + 4),
                            bytes: Array(restored.utf8)
                        ))
                    }
                } else if entryType == "encv"
                    || entryType == "enca" {
                    // 条目尺寸脏/截断读不到子盒子时
                    // encv/enca 本身也要改回（音频
                    // mp4a、视频默认 avc1），不许残留
                    // 加密条目名喂给系统内核
                    patches.append(Patch(
                        offset: moovStart + Int64(entryAt + 4),
                        bytes: Array(
                            (handler == "soun" ? "mp4a" : "avc1")
                                .utf8
                        )
                    ))
                }
            }
        }
        let senc = child("senc")
        let encryptedEntry = entryType == "encv" || entryType == "enca"
        // 加密判定认 encv/enca 条目或 sinf；只有
        // senc 残留（条目已是 avc1/mp4a、无 sinf）
        // 是明文轨的残留标记，只清盒不解密——旧
        // 口径把 senc 单独存在也当加密轨，会拿
        // 密钥去解明文样本解出花屏
        let isEncrypted = isProtected
            && (encryptedEntry || hasSinf)
        // 加密标记盒等长改名 free（明文轨也清：
        // senc 残留会让 AVPlayer 按加密轨处理）
        for type in ["senc", "saio", "saiz"] {
            if let box = child(type) {
                patches.append(Patch(
                    offset: box.start + 4,
                    bytes: Array("free".utf8)
                ))
            }
        }
        for type in ["sgpd", "sbgp"] {
            if let box = child(type) {
                let at = Int(box.start - moovStart) + box.header + 4
                if Self.typeName(bytes, at) == "seig" {
                    patches.append(Patch(
                        offset: box.start + 4,
                        bytes: Array("free".utf8)
                    ))
                }
            }
        }
        guard isEncrypted else { return .plain(patches) }
        if scheme.isEmpty { scheme = "cenc" }
        guard ["cenc", "cens", "cbc1", "cbcs"].contains(scheme)
        else {
            return .unsupported("加密方案 \(scheme) 不支持本地解密")
        }
        crypto.scheme = scheme
        guard let senc else {
            let layout = child("saiz") != nil || child("saio") != nil
                ? "saiz/saio 布局无 senc" : "加密轨无 senc"
            return .unsupported(layout)
        }
        if crypto.ivSize == 0, crypto.constantIV.isEmpty {
            return .unsupported("tenc 无每样本 IV 也无常量 IV")
        }
        if crypto.ivSize != 0, crypto.ivSize != 8, crypto.ivSize != 16 {
            return .unsupported("每样本 IV 大小 \(crypto.ivSize) 不支持")
        }
        // CBC 链 IV 必须整块 16 字节：8 字节每
        // 样本 IV 的 cbc1/cbcs 解不了，如实判不
        // 支持，不许变换时静默留密文花屏
        if scheme == "cbc1" || scheme == "cbcs",
           crypto.ivSize != 0, crypto.ivSize != 16 {
            return .unsupported(
                "CBC 每样本 IV 大小 \(crypto.ivSize) 不支持"
            )
        }
        // 样本表：stsz 大小 + stsc 每块样本数 +
        // stco/co64 块偏移，逐样本算绝对偏移
        guard let sizes = sampleSizes(bytes, stbl: stblChildren, moovStart: moovStart),
              let offsets = sampleOffsets(
                  bytes, stbl: stblChildren,
                  moovStart: moovStart, sizes: sizes
              ) else {
            return .unsupported("样本表解析失败")
        }
        guard let entries = sencEntries(
            bytes, senc: senc, moovStart: moovStart,
            ivSize: crypto.ivSize
        ) else {
            return .unsupported("senc 解析失败")
        }
        guard entries.count == sizes.count else {
            return .unsupported(
                "senc 样本数 \(entries.count) 与样本表 \(sizes.count) 不一致"
            )
        }
        let total = knownTotal
        var trackSamples: [Sample] = []
        trackSamples.reserveCapacity(sizes.count)
        for index in sizes.indices {
            let size = Int64(sizes[index])
            let start = offsets[index]
            if size <= 0 { continue }
            // co64 偏移可近 Int64.max：start + size
            // 先 reporting，溢出判不支持不崩溃
            let end = start.addingReportingOverflow(size)
            if start < 0 || end.overflow
                || (total > 0 && end.partialValue > total) {
                return .unsupported("样本偏移越界")
            }
            trackSamples.append(Sample(
                start: start, end: end.partialValue,
                track: trackIndex,
                iv: entries[index].iv,
                subsamples: entries[index].subsamples
            ))
        }
        return .encrypted(crypto, trackSamples, patches)
    }

    /// sinf 子树：frma 原始格式、schm 方案、
    /// schi→tenc 图案/IV 大小/常量 IV。
    /// tenc 布局：FullBox(4) + reserved(1) +
    /// v1 图案字节(高四位 crypt/低四位 skip)或
    /// v0 reserved(1) + isProtected(1) +
    /// Per_Sample_IV_Size(1) + KID(16) +
    /// [IV 大小为 0 时常量 IV 大小(1)+常量 IV]；
    /// KID 值不取、不落盘
    private func parseSinf(
        _ bytes: [UInt8], sinf: BoxHeader, moovStart: Int64
    ) -> (
        originalFormat: String, scheme: String,
        crypto: TrackCrypto, isProtected: Bool
    ) {
        var result = (
            originalFormat: "", scheme: "",
            crypto: TrackCrypto(), isProtected: true
        )
        let sinfAt = Int(sinf.start - moovStart)
        let children = Self.scanBoxes(
            bytes, from: sinfAt + sinf.header,
            to: sinfAt + Int(sinf.size), base: moovStart
        )
        if let frma = children.first(where: { $0.type == "frma" }) {
            let at = Int(frma.start - moovStart) + frma.header
            result.originalFormat = Self.typeName(bytes, at)
        }
        if let schm = children.first(where: { $0.type == "schm" }) {
            let at = Int(schm.start - moovStart) + schm.header + 4
            result.scheme = Self.typeName(bytes, at)
        }
        guard let schi = children.first(where: { $0.type == "schi" })
        else { return result }
        let schiAt = Int(schi.start - moovStart)
        let schiChildren = Self.scanBoxes(
            bytes, from: schiAt + schi.header,
            to: schiAt + Int(schi.size), base: moovStart
        )
        guard let tenc = schiChildren.first(where: { $0.type == "tenc" })
        else { return result }
        let content = Int(tenc.start - moovStart) + tenc.header
        guard content + 8 <= bytes.count else { return result }
        let version = Int(bytes[content])
        if version == 1 {
            let pattern = bytes[content + 5]
            result.crypto.cryptBlocks = Int(pattern >> 4)
            result.crypto.skipBlocks = Int(pattern & 0x0F)
        }
        result.isProtected = bytes[content + 6] != 0
        result.crypto.ivSize = Int(bytes[content + 7])
        if result.crypto.ivSize == 0 {
            let constantAt = content + 8 + 16
            if constantAt < bytes.count {
                let constantSize = Int(bytes[constantAt])
                let start = constantAt + 1
                if constantSize == 16,
                   start + constantSize <= bytes.count {
                    result.crypto.constantIV =
                        Array(bytes[start..<(start + constantSize)])
                }
            }
        }
        return result
    }

    private func sampleSizes(
        _ bytes: [UInt8], stbl: [BoxHeader], moovStart: Int64
    ) -> [Int]? {
        guard let stsz = stbl.first(where: { $0.type == "stsz" })
        else { return nil }
        let at = Int(stsz.start - moovStart) + stsz.header
        guard at + 12 <= bytes.count else { return nil }
        let fixedSize = Self.u32(bytes, at + 4)
        let count = Self.u32(bytes, at + 8)
        guard count >= 0, count <= 2_000_000 else { return nil }
        if fixedSize > 0 {
            return [Int](repeating: fixedSize, count: count)
        }
        guard at + 12 + count * 4 <= bytes.count else { return nil }
        var sizes: [Int] = []
        sizes.reserveCapacity(count)
        for index in 0..<count {
            sizes.append(Self.u32(bytes, at + 12 + index * 4))
        }
        return sizes
    }

    private func sampleOffsets(
        _ bytes: [UInt8], stbl: [BoxHeader],
        moovStart: Int64, sizes: [Int]
    ) -> [Int64]? {
        // 块偏移表（stco 32 位 / co64 64 位）
        var chunkOffsets: [Int64] = []
        if let stco = stbl.first(where: { $0.type == "stco" }) {
            let at = Int(stco.start - moovStart) + stco.header
            guard at + 8 <= bytes.count else { return nil }
            let count = Self.u32(bytes, at + 4)
            guard count >= 0, count <= 2_000_000,
                  at + 8 + count * 4 <= bytes.count else { return nil }
            for index in 0..<count {
                chunkOffsets.append(
                    Int64(Self.u32(bytes, at + 8 + index * 4))
                )
            }
        } else if let co64 = stbl.first(where: { $0.type == "co64" }) {
            let at = Int(co64.start - moovStart) + co64.header
            guard at + 8 <= bytes.count else { return nil }
            let count = Self.u32(bytes, at + 4)
            guard count >= 0, count <= 2_000_000,
                  at + 8 + count * 8 <= bytes.count else { return nil }
            for index in 0..<count {
                let value = Self.u64(bytes, at + 8 + index * 8)
                guard value <= UInt64(Int64.max) else { return nil }
                chunkOffsets.append(Int64(value))
            }
        } else {
            return nil
        }
        // stsc：(首块号, 每块样本数) 分段表
        guard let stsc = stbl.first(where: { $0.type == "stsc" })
        else { return nil }
        let stscAt = Int(stsc.start - moovStart) + stsc.header
        guard stscAt + 8 <= bytes.count else { return nil }
        let entryCount = Self.u32(bytes, stscAt + 4)
        guard entryCount > 0, entryCount <= 100_000,
              stscAt + 8 + entryCount * 12 <= bytes.count
        else { return nil }
        var segments: [(firstChunk: Int, perChunk: Int)] = []
        for index in 0..<entryCount {
            let at = stscAt + 8 + index * 12
            segments.append((
                firstChunk: Self.u32(bytes, at),
                perChunk: Self.u32(bytes, at + 4)
            ))
        }
        var offsets: [Int64] = []
        offsets.reserveCapacity(sizes.count)
        var sampleIndex = 0
        for chunkIndex in chunkOffsets.indices {
            let chunkNumber = chunkIndex + 1
            var perChunk = 1
            for segment in segments where segment.firstChunk <= chunkNumber {
                perChunk = segment.perChunk
            }
            var offset = chunkOffsets[chunkIndex]
            var placed = 0
            while placed < perChunk, sampleIndex < sizes.count {
                offsets.append(offset)
                // 块内样本偏移累加同样防溢出：溢出
                // 整表判解析失败回软件内核
                let next = offset.addingReportingOverflow(
                    Int64(sizes[sampleIndex])
                )
                if next.overflow { return nil }
                offset = next.partialValue
                sampleIndex += 1
                placed += 1
            }
            if sampleIndex >= sizes.count { break }
        }
        guard offsets.count == sizes.count else { return nil }
        return offsets
    }

    /// senc 条目：FullBox(4，flags 低位 0x2 = 带子
    /// 样本表) + sample_count(4) + 逐样本 IV +
    /// [subsample_count(2) + (clear(2), encrypted(4))*]
    private func sencEntries(
        _ bytes: [UInt8], senc: BoxHeader,
        moovStart: Int64, ivSize: Int
    ) -> [(iv: [UInt8], subsamples: [(clear: Int, encrypted: Int)])]? {
        let at = Int(senc.start - moovStart) + senc.header
        let boxEnd = Int(senc.start - moovStart) + Int(senc.size)
        guard at + 8 <= min(boxEnd, bytes.count) else { return nil }
        let flags = Self.u32(bytes, at) & 0x00FF_FFFF
        let hasSubsamples = flags & 0x000002 != 0
        let count = Self.u32(bytes, at + 4)
        guard count >= 0, count <= 2_000_000 else { return nil }
        var cursor = at + 8
        var entries: [(
            iv: [UInt8],
            subsamples: [(clear: Int, encrypted: Int)]
        )] = []
        entries.reserveCapacity(count)
        for _ in 0..<count {
            guard cursor + ivSize <= min(boxEnd, bytes.count)
            else { return nil }
            let iv = ivSize > 0
                ? Array(bytes[cursor..<(cursor + ivSize)]) : []
            cursor += ivSize
            var subsamples: [(clear: Int, encrypted: Int)] = []
            if hasSubsamples {
                guard cursor + 2 <= min(boxEnd, bytes.count)
                else { return nil }
                let subCount = Self.u16(bytes, cursor)
                cursor += 2
                guard cursor + subCount * 6 <= min(boxEnd, bytes.count)
                else { return nil }
                for _ in 0..<subCount {
                    let clear = Self.u16(bytes, cursor)
                    let encrypted = Self.u32(bytes, cursor + 2)
                    subsamples.append((clear, encrypted))
                    cursor += 6
                }
            }
            entries.append((iv, subsamples))
        }
        return entries
    }
}

/// 解密准备的 Range 拉取器：委托式累积并封顶
/// （服务器无视 Range 回 200 全量时到顶即停，
/// 不把整文件收进内存，与结构探针同口径）。
/// 一次只跑一个拉取，准备流程串行使用
final class CENCRangeFetcher: NSObject, URLSessionDataDelegate {
    private let url: URL
    private let headers: [String: String]
    private let sourceId: String
    private var session: URLSession?
    private var received = Data()
    private var cap = 0
    private var status = 0
    private var total: Int64 = -1
    private var capReached = false
    private var earlyStop: ((Data) -> Bool)?
    private var completion: ((Data?, Int, Int64) -> Void)?

    init(url: URL, headers: [String: String], sourceId: String) {
        self.url = url
        self.headers = headers
        self.sourceId = sourceId
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) -> Void
    ) {
        IPLiteralTLS.handle(challenge, completionHandler: completionHandler)
    }

    func fetch(
        start: Int64, end: Int64,
        earlyStop: ((Data) -> Bool)? = nil,
        completion: @escaping (Data?, Int, Int64) -> Void
    ) {
        self.completion = completion
        self.earlyStop = earlyStop
        received = Data()
        status = 0
        capReached = false
        // end - start + 1 在脏偏移下可溢出/超
        // Int：先验界，异常按拉取失败交付（调用
        // 方已在步进层把溢出判为不支持，此为兜底）
        guard start >= 0, end >= start,
              end - start < 67_108_864 else {
            self.completion = nil
            self.earlyStop = nil
            completion(nil, 0, -1)
            return
        }
        cap = Int(end - start + 1)
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if request.value(forHTTPHeaderField: "Accept-Encoding") == nil {
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        request.setValue(
            "bytes=\(start)-\(end)", forHTTPHeaderField: "Range"
        )
        let configuration = URLSessionConfiguration.ephemeral
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(
                forModule: sourceId.isEmpty ? nil : sourceId
            )
        )
        let session = URLSession(
            configuration: configuration, delegate: self,
            delegateQueue: nil
        )
        self.session = session
        session.dataTask(with: request).resume()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
            if let range = http.value(forHTTPHeaderField: "Content-Range"),
               let last = range.split(separator: "/").last,
               let value = Int64(last) {
                total = value
            } else if http.statusCode == 200,
                      http.expectedContentLength > 0 {
                total = http.expectedContentLength
            }
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        if received.count < cap {
            received.append(data.prefix(cap - received.count))
        }
        // 到顶或早停判定成立都按成功交付已到字节
        // （capReached 在完成回调里作成功标记）
        if received.count >= cap || earlyStop?(received) == true {
            capReached = true
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let completion = self.completion
        self.completion = nil
        earlyStop = nil
        session.finishTasksAndInvalidate()
        if self.session === session { self.session = nil }
        if error != nil, !capReached {
            completion?(nil, status, total)
        } else {
            completion?(received, status, total)
        }
    }
}

/// 逐请求解密变换会话：CTR 随机访问（任意
/// Range 起点都能定位块序号）；CBC 靠连续性
/// 记账——本请求内顺序流到的样本续上链。
/// CBC 跨块边界：块尾不足 16 字节的尾部密文
/// 先扣住不回给播放器（已回的字节收不回，
/// 留密文就是花屏），与下一块拼齐整块再解；
/// 请求尾（Range 尾/文件尾）落在加密块中段、
/// 或 seek 新请求落样本中段（上一密文块不在
/// 手里、链 IV 无从得知）一律如实记失败原因
/// 并让本请求失败，引擎回软件内核——不许留
/// 密文假装解对。明文态（残留加密标记）同样
/// 应用等长补丁，只是不解样本
final class CENCTransformSession {
    private let decryptor: CENCResourceDecryptor
    /// CBC 续链键：样本起点 + 密文区间起点
    /// （子样本多区间各自起链，互不串扰）
    private struct ChainKey: Hashable {
        var sampleStart: Int64
        var rangeStart: Int
    }
    /// CBC 续链：键 → (下一样本内偏移, 下一 IV)
    private var cbcChain: [ChainKey: (nextOffset: Int, iv: [UInt8])] = [:]
    /// 跨块扣住的 CBC 尾部密文（绝对偏移 +
    /// 原始字节，未变换）：下一块拼齐再处理，
    /// 请求收尾时 flushHeldTail 交付/如实失败
    private var heldTail: (offset: Int64, bytes: [UInt8])?
    /// 本会话变换失败原因（seek 落样本中段等）：
    /// 非 nil 时加载侧不回数据、finishLoading
    /// 带错，引擎据解密器记账回软件内核
    private(set) var failureReason: String?

    init(decryptor: CENCResourceDecryptor) {
        self.decryptor = decryptor
    }

    private func noteFailure(_ reason: String) {
        guard failureReason == nil else { return }
        failureReason = reason
        decryptor.noteRuntimeFailure(reason)
    }

    /// 变换一块：final = 本请求不会再有后续
    /// 字节（Range 尾/文件尾），此时不扣尾块，
    /// 尾落在加密块中段如实失败
    func transform(
        _ data: Data, at offset: Int64, final: Bool = false
    ) -> Data {
        if failureReason != nil { return Data() }
        var combined = [UInt8](data)
        var chunkStart = offset
        if let held = heldTail {
            heldTail = nil
            let heldEnd = held.offset
                .addingReportingOverflow(Int64(held.bytes.count))
            if heldEnd.overflow
                || offset != heldEnd.partialValue {
                // 扣住的尾块与新块不连续（不该发生
                // 在逐请求顺序流里）：尾块无处交付，
                // 如实失败不拼错位字节
                noteFailure("CBC 跨块续链偏移不连续")
                return Data()
            }
            combined = held.bytes + combined
            chunkStart = held.offset
        }
        if combined.isEmpty { return Data() }
        let snap = decryptor.snapshot()
        let isReady: Bool
        switch snap.mode {
        case .ready:
            isReady = true
        case .plaintext:
            // 明文态只应用补丁（残留 encv/pssh/
            // senc 等），样本表为空不解密
            isReady = false
        case .preparing, .unsupported:
            return Data(combined)
        }
        guard chunkStart >= 0,
              chunkStart <= Int64.max - Int64(combined.count)
        else {
            noteFailure("CENC 变换偏移溢出")
            return Data()
        }
        let chunkEnd = chunkStart + Int64(combined.count)
        // CBC 尾块扣留：块尾落在加密区间中段且
        // 不足整块时，尾部密文扣住等下一块拼齐；
        // 样本/区间真尾的余数是规范明文，不扣
        var hold = 0
        if isReady, !final {
            hold = cbcHoldback(
                samples: snap.samples, tracks: snap.tracks,
                chunkStart: chunkStart, chunkEnd: chunkEnd
            )
        }
        let processCount = combined.count - hold
        if hold > 0 {
            heldTail = (
                offset: chunkStart + Int64(processCount),
                bytes: Array(combined[processCount...])
            )
        }
        var bytes = Array(combined[..<processCount])
        let processEnd = chunkStart + Int64(processCount)
        for patch in snap.patches {
            let patchEndRaw = patch.offset
                .addingReportingOverflow(
                    Int64(patch.bytes.count)
                )
            let patchEnd = patchEndRaw.overflow
                ? Int64.max : patchEndRaw.partialValue
            guard patch.offset >= 0,
                  patch.offset < processEnd,
                  patchEnd > chunkStart
            else { continue }
            let from = max(patch.offset, chunkStart)
            let to = min(patchEnd, processEnd)
            var position = from
            while position < to {
                bytes[Int(position - chunkStart)] =
                    patch.bytes[Int(position - patch.offset)]
                position += 1
            }
        }
        if isReady {
            // 样本二分定位：先找起点 <= chunkStart
            // 的最后一个样本（可能跨界），再向后扫
            var index = Self.firstSampleIndex(
                snap.samples, chunkStart: chunkStart
            )
            while index < snap.samples.count {
                let sample = snap.samples[index]
                if sample.start >= processEnd { break }
                if sample.end > chunkStart,
                   snap.tracks.indices.contains(sample.track) {
                    decryptSamplePortion(
                        &bytes, chunkStart: chunkStart,
                        chunkEnd: processEnd,
                        sample: sample,
                        crypto: snap.tracks[sample.track],
                        key: snap.key, isFinal: final
                    )
                    if failureReason != nil {
                        heldTail = nil
                        return Data()
                    }
                }
                index += 1
            }
        }
        return Data(bytes)
    }

    /// 请求收尾交付扣住的尾块：按 final 变换，
    /// 尾落在加密块中段时 failureReason 置位、
    /// 回空数据，加载侧带错收尾
    func flushHeldTail() -> Data {
        guard let held = heldTail else { return Data() }
        heldTail = nil
        return transform(
            Data(held.bytes), at: held.offset, final: true
        )
    }

    /// 本块尾需要扣住的 CBC 尾部密文字节数：
    /// 块尾落在某 CBC 加密区间中段（非区间真
    /// 尾、非 cbcs 明文图案段）时，扣住不足一
    /// 整块的余数；其余情况 0
    private func cbcHoldback(
        samples: [CENCResourceDecryptor.Sample],
        tracks: [CENCResourceDecryptor.TrackCrypto],
        chunkStart: Int64, chunkEnd: Int64
    ) -> Int {
        var hold = 0
        var index = Self.firstSampleIndex(
            samples, chunkStart: chunkStart
        )
        while index < samples.count {
            let sample = samples[index]
            if sample.start >= chunkEnd { break }
            defer { index += 1 }
            guard sample.end > chunkStart,
                  tracks.indices.contains(sample.track)
            else { continue }
            let crypto = tracks[sample.track]
            guard crypto.scheme == "cbc1"
                || crypto.scheme == "cbcs"
            else { continue }
            guard sample.end > sample.start else { continue }
            let sampleSize = sample.end - sample.start
            for range in Self.encryptedRanges(sample) {
                // 区间须完整落在样本内才谈扣尾；
                // 子样本表脏到区间越样本时不扣，
                // 变换侧按重叠部分处理/失败
                guard range.start >= 0,
                      Int64(range.start) < sampleSize,
                      Int64(range.end) <= sampleSize,
                      range.end > range.start
                else { continue }
                let rangeStart = sample.start
                    + Int64(range.start)
                let rangeEnd = sample.start + Int64(range.end)
                guard rangeStart < chunkEnd,
                      chunkEnd < rangeEnd
                else { continue }
                let inRange = Int(chunkEnd - rangeStart)
                let remainder: Int
                if crypto.scheme == "cbcs",
                   crypto.cryptBlocks > 0,
                   crypto.skipBlocks > 0 {
                    let cryptBytes = crypto.cryptBlocks * 16
                    let cycle = cryptBytes
                        + crypto.skipBlocks * 16
                    let phase = inRange % cycle
                    remainder = phase > 0 && phase < cryptBytes
                        ? phase % 16 : 0
                } else {
                    remainder = inRange % 16
                }
                hold = max(hold, remainder)
            }
        }
        return min(hold, Int(chunkEnd - chunkStart))
    }

    /// 样本的密文区间表（样本内偏移）：无子样
    /// 本表 = 整样本密文；有表逐段切 clear/
    /// encrypted，streamBase 为密文流累计位置
    /// （CTR 块序号定位用）
    private static func encryptedRanges(
        _ sample: CENCResourceDecryptor.Sample
    ) -> [(start: Int, end: Int, streamBase: Int)] {
        let sampleSize = Int(
            max(0, min(sample.end - sample.start, Int64(Int.max)))
        )
        if sample.subsamples.isEmpty {
            return [(0, sampleSize, 0)]
        }
        var ranges: [(start: Int, end: Int, streamBase: Int)] = []
        var position = 0
        var streamBase = 0
        for sub in sample.subsamples {
            let rangeStart = position + sub.clear
            let rangeEnd = rangeStart + sub.encrypted
            if sub.encrypted > 0 {
                ranges.append((rangeStart, rangeEnd, streamBase))
            }
            streamBase += sub.encrypted
            position = rangeEnd
        }
        return ranges
    }

    private static func firstSampleIndex(
        _ samples: [CENCResourceDecryptor.Sample],
        chunkStart: Int64
    ) -> Int {
        var low = 0
        var high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].start <= chunkStart {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return max(0, low - 1)
    }

    /// 解密一个样本与本块重叠的部分：按子样本表
    /// 切出密文区间（无子样本表 = 整样本密文），
    /// 逐区间按方案解密
    private func decryptSamplePortion(
        _ bytes: inout [UInt8], chunkStart: Int64,
        chunkEnd: Int64,
        sample: CENCResourceDecryptor.Sample,
        crypto: CENCResourceDecryptor.TrackCrypto,
        key: [UInt8], isFinal: Bool
    ) {
        guard sample.end > sample.start,
              sample.end - sample.start <= Int64(Int.max)
        else {
            noteFailure("CENC 样本偏移异常")
            return
        }
        let portionStart = Int(
            max(sample.start, chunkStart) - sample.start
        )
        let portionEnd = Int(
            min(sample.end, chunkEnd) - sample.start
        )
        guard portionStart < portionEnd else { return }
        let iv = sample.iv.isEmpty ? crypto.constantIV : sample.iv
        for range in Self.encryptedRanges(sample) {
            let overlapStart = max(range.start, portionStart)
            let overlapEnd = min(range.end, portionEnd)
            guard overlapStart < overlapEnd else { continue }
            switch crypto.scheme {
            case "cenc":
                let streamPos = range.streamBase
                    + (overlapStart - range.start)
                ctrDecrypt(
                    &bytes, chunkStart: chunkStart,
                    sampleStart: sample.start,
                    from: overlapStart, to: overlapEnd,
                    streamPos: streamPos, iv: iv, key: key
                )
            case "cens":
                patternCTRDecrypt(
                    &bytes, chunkStart: chunkStart,
                    sample: sample, range: range,
                    overlapStart: overlapStart,
                    overlapEnd: overlapEnd,
                    crypto: crypto, iv: iv, key: key
                )
            case "cbc1", "cbcs":
                cbcDecrypt(
                    &bytes, chunkStart: chunkStart,
                    sample: sample, range: range,
                    overlapStart: overlapStart,
                    overlapEnd: overlapEnd,
                    crypto: crypto, iv: iv, key: key,
                    isFinal: isFinal
                )
            default:
                break
            }
            if failureReason != nil { return }
        }
    }

    /// AES-CTR 解密样本内 [from, to)：密钥流块序号
    /// 由密文流位置定位，计数器 = IV 补零 16 字节
    /// 后加块序号（128 位大端）。红果 8 字节 nonce
    /// 时即 nonce || 64 位块计数，与实测形态一致
    private func ctrDecrypt(
        _ bytes: inout [UInt8], chunkStart: Int64,
        sampleStart: Int64, from: Int, to: Int,
        streamPos: Int, iv: [UInt8], key: [UInt8]
    ) {
        let length = to - from
        guard length > 0 else { return }
        var iv16 = [UInt8](repeating: 0, count: 16)
        for index in 0..<min(iv.count, 16) {
            iv16[index] = iv[index]
        }
        let firstBlock = streamPos / 16
        let blockOffset = streamPos % 16
        let blockCount = (blockOffset + length + 15) / 16
        var counters = [UInt8](
            repeating: 0, count: blockCount * 16
        )
        for block in 0..<blockCount {
            var counter = iv16
            var carry = firstBlock + block
            var position = 15
            while carry > 0, position >= 0 {
                let sum = Int(counter[position]) + (carry & 0xFF)
                counter[position] = UInt8(sum & 0xFF)
                carry = (carry >> 8) + (sum >> 8)
                position -= 1
            }
            counters.replaceSubrange(
                (block * 16)..<(block * 16 + 16), with: counter
            )
        }
        guard let keystream = Self.aesECBEncrypt(
            key: key, data: counters
        ) else {
            noteFailure("CTR 解密失败")
            return
        }
        let base = Int(sampleStart - chunkStart)
        for index in 0..<length {
            bytes[base + from + index] ^=
                keystream[blockOffset + index]
        }
    }

    /// cens 图案 CTR：每周期 cryptBlocks 块加密、
    /// skipBlocks 块明文，图案在每个密文区间内
    /// 重置；密钥流只被加密块消耗
    private func patternCTRDecrypt(
        _ bytes: inout [UInt8], chunkStart: Int64,
        sample: CENCResourceDecryptor.Sample,
        range: (start: Int, end: Int, streamBase: Int),
        overlapStart: Int, overlapEnd: Int,
        crypto: CENCResourceDecryptor.TrackCrypto,
        iv: [UInt8], key: [UInt8]
    ) {
        let cryptBytes = crypto.cryptBlocks * 16
        let skipBytes = crypto.skipBlocks * 16
        if cryptBytes <= 0 || skipBytes <= 0 {
            let streamPos = range.streamBase
                + (overlapStart - range.start)
            ctrDecrypt(
                &bytes, chunkStart: chunkStart,
                sampleStart: sample.start,
                from: overlapStart, to: overlapEnd,
                streamPos: streamPos, iv: iv, key: key
            )
            return
        }
        let cycle = cryptBytes + skipBytes
        var position = overlapStart
        while position < overlapEnd {
            let inRange = position - range.start
            let phase = inRange % cycle
            if phase >= cryptBytes {
                position += min(cycle - phase, overlapEnd - position)
                continue
            }
            let segmentEnd = min(
                position + (cryptBytes - phase), overlapEnd
            )
            let fullCycles = inRange / cycle
            let cryptBefore = fullCycles * cryptBytes + phase
            ctrDecrypt(
                &bytes, chunkStart: chunkStart,
                sampleStart: sample.start,
                from: position, to: segmentEnd,
                streamPos: range.streamBase + cryptBefore,
                iv: iv, key: key
            )
            position = segmentEnd
        }
    }

    /// cbc1/cbcs 解密：整块 CBC，区间真尾不足
    /// 一块留明文（规范口径）；cbcs 图案的明文
    /// 块不进链。链 IV 取值：区间起点用样本
    /// IV，本请求顺序续到的位置用记账 IV（跨
    /// 块尾块已由扣留拼齐，续到位置必在块边
    /// 界）。seek 落样本中段（无记账链）或请求
    /// 尾落加密块中段：如实记失败，不留密文
    private func cbcDecrypt(
        _ bytes: inout [UInt8], chunkStart: Int64,
        sample: CENCResourceDecryptor.Sample,
        range: (start: Int, end: Int, streamBase: Int),
        overlapStart: Int, overlapEnd: Int,
        crypto: CENCResourceDecryptor.TrackCrypto,
        iv: [UInt8], key: [UInt8], isFinal: Bool
    ) {
        let chainKey = ChainKey(
            sampleStart: sample.start, rangeStart: range.start
        )
        var chainIV: [UInt8]?
        if overlapStart == range.start {
            chainIV = iv
        } else if let chain = cbcChain[chainKey],
                  chain.nextOffset == overlapStart {
            chainIV = chain.iv
        }
        let base = Int(sample.start - chunkStart)
        let cryptBytes = crypto.scheme == "cbcs"
            ? crypto.cryptBlocks * 16 : 0
        let skipBytes = crypto.scheme == "cbcs"
            ? crypto.skipBlocks * 16 : 0
        var position = overlapStart
        while position < overlapEnd {
            var segmentEnd = overlapEnd
            if cryptBytes > 0, skipBytes > 0 {
                let inRange = position - range.start
                let cycle = cryptBytes + skipBytes
                let phase = inRange % cycle
                if phase >= cryptBytes {
                    position += min(
                        cycle - phase, overlapEnd - position
                    )
                    continue
                }
                segmentEnd = min(
                    position + (cryptBytes - phase), overlapEnd
                )
            }
            let blockBytes = (segmentEnd - position) / 16 * 16
            if blockBytes <= 0 {
                // 不足一块：区间真尾是规范明文尾，
                // 无链也可直通；其余是请求尾/seek
                // 落在加密块中段，解不了如实失败
                if segmentEnd == range.end {
                    cbcChain[chainKey] = nil
                    return
                }
                noteFailure(
                    isFinal
                        ? "CBC 请求尾落在加密块中段无法续链"
                        : "CBC seek 落在样本中段无法续链"
                )
                cbcChain[chainKey] = nil
                return
            }
            guard let currentIV = chainIV,
                  currentIV.count == 16 else {
                // seek 落样本中段：上一密文块不在
                // 手里，链 IV 无从得知。留密文只会
                // 花屏且不报错，如实失败回软件
                noteFailure("CBC seek 落在样本中段无法续链")
                cbcChain[chainKey] = nil
                return
            }
            let cipherStart = base + position
            guard cipherStart >= 0,
                  cipherStart + blockBytes <= bytes.count
            else {
                noteFailure("CBC 样本偏移异常")
                cbcChain[chainKey] = nil
                return
            }
            let cipher = Array(
                bytes[cipherStart..<(cipherStart + blockBytes)]
            )
            guard let plain = Self.aesCBCDecrypt(
                key: key, iv: currentIV, data: cipher
            ), plain.count == blockBytes else {
                noteFailure("CBC 解密失败")
                cbcChain[chainKey] = nil
                return
            }
            bytes.replaceSubrange(
                cipherStart..<(cipherStart + blockBytes), with: plain
            )
            chainIV = Array(cipher.suffix(16))
            position += blockBytes
            if position < segmentEnd {
                // 整块后余数：区间真尾留明文收链；
                // 非真尾说明请求尾落块中段（跨块
                // 扣留本应避免，非 final 出现即
                // 续链已断），如实失败
                if segmentEnd == range.end {
                    cbcChain[chainKey] = nil
                    return
                }
                noteFailure(
                    isFinal
                        ? "CBC 请求尾落在加密块中段无法续链"
                        : "CBC 跨块续链断裂"
                )
                cbcChain[chainKey] = nil
                return
            }
        }
        // 顺序续链记账：下一块从 overlapEnd 续，
        // IV 为上一密文块。整段只有图案明文段
        // 且无链时不记账，后续加密段会如实失败
        if let chainIV {
            if cbcChain.count > 4096 {
                cbcChain.removeAll()
            }
            cbcChain[chainKey] = (overlapEnd, chainIV)
        } else {
            cbcChain[chainKey] = nil
        }
    }

    private static func aesECBEncrypt(
        key: [UInt8], data: [UInt8]
    ) -> [UInt8]? {
        aesCrypt(
            operation: CCOperation(kCCEncrypt),
            options: CCOptions(kCCOptionECBMode),
            key: key, iv: nil, data: data
        )
    }

    private static func aesCBCDecrypt(
        key: [UInt8], iv: [UInt8], data: [UInt8]
    ) -> [UInt8]? {
        aesCrypt(
            operation: CCOperation(kCCDecrypt),
            options: CCOptions(0),
            key: key, iv: iv, data: data
        )
    }

    private static func aesCrypt(
        operation: CCOperation, options: CCOptions,
        key: [UInt8], iv: [UInt8]?, data: [UInt8]
    ) -> [UInt8]? {
        guard key.count == 16, !data.isEmpty,
              data.count % 16 == 0 else { return nil }
        var output = [UInt8](repeating: 0, count: data.count)
        var outputLength = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes {
            outputPointer in
            data.withUnsafeBytes { dataPointer in
                key.withUnsafeBytes { keyPointer in
                    if let iv {
                        return iv.withUnsafeBytes { ivPointer in
                            CCCrypt(
                                operation,
                                CCAlgorithm(kCCAlgorithmAES),
                                options,
                                keyPointer.baseAddress, key.count,
                                ivPointer.baseAddress,
                                dataPointer.baseAddress, data.count,
                                outputPointer.baseAddress, data.count,
                                &outputLength
                            )
                        }
                    }
                    return CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        options,
                        keyPointer.baseAddress, key.count,
                        nil,
                        dataPointer.baseAddress, data.count,
                        outputPointer.baseAddress, data.count,
                        &outputLength
                    )
                }
            }
        }
        guard status == kCCSuccess, outputLength == data.count
        else { return nil }
        return output
    }
}

// MARK: - 媒体格式探针

/// 直链计划的格式指纹探针：计划生成（load）时用宿主传输
/// 对目标发一次 bytes=0-15 的 Range 请求（带计划凭据头、
/// 走应用代理设置），按文件头魔数判定容器。
/// 背景（1.3 build 3 真机深日志）：直链文件被 AVPlayer
/// 在解析文件头阶段以「媒体损坏」拒收，代理/直连一致、
/// 确定性复现——先把容器钉死：若是 FLV/Matroska，
/// AVFoundation 根本不支持，换多少次地址都没用；
/// 若是标准 MP4，则要查品牌/编码/盒子结构。
/// 探针只读 16 字节，失败不阻断播放流程。
final class MediaFormatProbe: NSObject, URLSessionDataDelegate {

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
    enum Support {
        /// 容器本身是 AVPlayer 认的（MP4 系 ftyp）
        case supported
        /// AVPlayer 完全不支持（FLV / Matroska）
        case unsupported
        /// 判不出，或容器支持情况不单一（MPEG-TS / 未知）
        case unknown
    }

    struct Verdict {
        var status: Int
        var contentType: String
        var headHex: String
        var container: String
        var support: Support

        /// 日记行：状态 / Content-Type 原文 / 头 16 字节 / 判定
        var diaryLine: String {
            let supportText: String
            switch support {
            case .supported: supportText = "系统播放器支持的容器"
            case .unsupported: supportText = "系统播放器不支持"
            case .unknown: supportText = "支持情况待定"
            }
            return "格式探针：状态 \(status) · Content-Type "
                + "\(contentType.isEmpty ? "无" : contentType) · 头字节 "
                + "\(headHex) · 判定容器 \(container)（\(supportText)）"
        }

        /// 失败页一行摘要
        var pageLine: String { "格式探针：\(container) 格式" }
    }

    /// 魔数判定：FLV = 46 4C 56；MP4 = 偏移 4 处 ftyp；
    /// MPEG-TS = 首字节 47；Matroska = 1A 45 DF A3
    static func detectContainer(_ bytes: [UInt8]) -> (name: String, support: Support) {
        if bytes.count >= 3, bytes[0] == 0x46, bytes[1] == 0x4C, bytes[2] == 0x56 {
            return ("FLV", .unsupported)
        }
        if bytes.count >= 4, bytes[0] == 0x1A, bytes[1] == 0x45,
           bytes[2] == 0xDF, bytes[3] == 0xA3 {
            return ("Matroska", .unsupported)
        }
        if bytes.count >= 8,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            return ("MP4", .supported)
        }
        if bytes.first == 0x47 {
            return ("MPEG-TS", .unknown)
        }
        return ("未知", .unknown)
    }

    private var session: URLSession?
    private var received = Data()
    private var status = 0
    private var contentType = ""
    private var finished = false
    private let completion: (Verdict?) -> Void

    private init(completion: @escaping (Verdict?) -> Void) {
        self.completion = completion
    }

    static func start(
        url: URL, headers: [String: String], sourceId: String,
        completion: @escaping (Verdict?) -> Void
    ) -> MediaFormatProbe {
        let probe = MediaFormatProbe(completion: completion)
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("bytes=0-15", forHTTPHeaderField: "Range")
        let configuration = URLSessionConfiguration.ephemeral
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(
                forModule: sourceId.isEmpty ? nil : sourceId
            )
        )
        let session = URLSession(
            configuration: configuration, delegate: probe, delegateQueue: nil
        )
        probe.session = session
        session.dataTask(with: request).resume()
        return probe
    }

    private func makeVerdict() -> Verdict {
        let bytes = [UInt8](received.prefix(16))
        let (name, support) = Self.detectContainer(bytes)
        return Verdict(
            status: status,
            contentType: contentType,
            headHex: bytes.map { String(format: "%02X", $0) }
                .joined(separator: " "),
            container: name,
            support: support
        )
    }

    private func finish(_ verdict: Verdict?) {
        guard !finished else { return }
        finished = true
        session?.invalidateAndCancel()
        session = nil
        let completion = self.completion
        DispatchQueue.main.async { completion(verdict) }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
            contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data
    ) {
        received.append(data)
        if received.count >= 16 {
            finish(makeVerdict())
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        // 判定 ftyp 需要 8 字节；不足 8 字节算探针失败
        // （上层只记一行失败，不阻断播放）
        finish(received.count >= 8 ? makeVerdict() : nil)
    }
}

// MARK: - MP4 结构探针

/// MP4 结构探针（修复轮 6 立项，修复轮 8 改盒子步进，
/// 修复轮 9 改结构化结论）：
/// 格式探针判定为 MP4 后，解析盒子结构——ftyp 主品牌/
/// 兼容品牌、moov 位置、各轨道 stsd 首条目的编码
/// 类型与视频分辨率——解释 AVPlayer 在盒子/编码层
/// 拒收（-12848）的深层原因、给后续对齐轮留档。
/// 修复轮 8 改步进的理由：旧版头部 64KB + 尾部 128KB
/// 两窗口都定位不到 moov（build 7 真机：尾部拉取
/// 206 成功、字节数足，确认 moov 真不在窗口内——
/// 它在文件中部）。步进法：从文件头按盒子链步进：
/// 读盒头（首步 64 字节兼读 ftyp 内容，后续每步
/// 16 字节）→ 按 size 跳下一个，64 位 largesize
/// 与 size=0（延伸到文件尾）都处理，每步一次小
/// Range，最多 64 步；找到 moov 后整段拉回（上限
/// 4MB）解析 trak→mdia→minf→stbl→stsd，并补报
/// 视频条目的配置子盒（avcC/hvcC）与加密盒
/// （sinf/schm/tenc、stbl 的 senc）有无。任一步
/// 失败只记一行结论并写明卡在哪个偏移/哪一步，
/// 绝不阻断播放。
/// 修复轮 9：结论改结构化（Findings）——除日记行
/// 外带每轨的条目类型/加密判定、schm 的方案名
/// （scheme_type，如 cenc/cbc1）与 tenc 默认 KID
/// 有无（只记有无，绝不记 KID 值），供变体审计与
/// 「明文优先」改选在引擎侧消费；探针实例自持
/// （start 后 retain 自身、结论送达后释放），调用
/// 方无需再单独持有。
final class MP4StructureProbe: NSObject, URLSessionDataDelegate {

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
    /// 一条轨道的结构结论（stsd 首条目）
    struct TrackInfo {
        var handler: String = ""
        var codec: String = ""
        var width: Int = 0
        var height: Int = 0
        var hasAvcC: Bool = false
        var hasHvcC: Bool = false
        /// 视频条目子盒是否真扫过（没扫过不写「无 avcC/hvcC」）
        var configScanned: Bool = false
        var hasSinf: Bool = false
        var hasSchm: Bool = false
        /// schm 的 scheme_type（如 cenc/cbc1），无 schm 时为空
        var scheme: String = ""
        var hasTenc: Bool = false
        /// tenc 默认 KID 是否存在（16 字节任一非零）；
        /// 只记有无，KID 值本身从不读取落盘
        var hasDefaultKID: Bool = false
        var hasSenc: Bool = false

        /// 加密判定：条目类型本身是 encv/enca，或带
        /// 加密信息盒（sinf）/样本加密盒（senc）
        var encrypted: Bool {
            codec == "encv" || codec == "enca" || hasSinf || hasSenc
        }

        /// 日记行片段（与旧版逐轨一行的格式一致，
        /// 修复轮 9 起加密轨补方案名与默认 KID 有无）
        var line: String {
            switch handler {
            case "vide":
                var text = "视频 \(codec)"
                if width > 0, height > 0 {
                    text += " \(width)×\(height)"
                }
                var extras: [String] = []
                if hasAvcC { extras.append("avcC 有") }
                if hasHvcC { extras.append("hvcC 有") }
                if configScanned, !hasAvcC, !hasHvcC, codec != "encv" {
                    extras.append("无 avcC/hvcC")
                }
                extras.append(contentsOf: encryptionExtras)
                if !extras.isEmpty {
                    text += "（\(extras.joined(separator: " · "))）"
                }
                return text
            case "soun":
                var text = "音频 \(codec)"
                let extras = encryptionExtras
                if !extras.isEmpty {
                    text += "（\(extras.joined(separator: " · "))）"
                }
                return text
            default:
                return "轨道(\(handler.isEmpty ? "?" : handler)) \(codec)"
            }
        }

        /// sinf/schm/tenc/senc 一组加密标记（视频/音频共用）
        private var encryptionExtras: [String] {
            var extras: [String] = []
            if hasSinf || hasSchm || hasTenc {
                var enc: [String] = []
                if hasSinf { enc.append("sinf 有") }
                if hasSchm { enc.append("schm 有") }
                if hasTenc { enc.append("tenc 有") }
                extras.append(enc.joined(separator: "/"))
            }
            if hasTenc {
                if !scheme.isEmpty { extras.append("方案 \(scheme)") }
                extras.append(hasDefaultKID ? "默认 KID 有" : "默认 KID 无")
            }
            if hasSenc { extras.append("senc 有") }
            return extras
        }
    }

    /// 结构化结论：line 是完整日记行（旧口径），其余
    /// 字段供变体审计/改选消费；moovFound=false 时
    /// failureNote 给一句简短原因（审计行用）
    struct Findings {
        var line: String = ""
        var moovFound: Bool = false
        var video: TrackInfo?
        var audio: TrackInfo?
        var failureNote: String = ""
        /// 探针实测 HTTP 状态（首条无感播放）：403
        /// 时审计侧记 Host403MemoryStore，后续起播
        /// 直接避让该主机，不再先撞一轮 403
        var httpStatus: Int = 0

        var encrypted: Bool {
            (video?.encrypted ?? false) || (audio?.encrypted ?? false)
        }
    }

    private static let maxSteps = 64
    private static let moovFetchCap = 4 * 1024 * 1024
    private static let firstFetchBytes = 64

    private var session: URLSession?
    private var received = Data()
    private var totalLength: Int64 = -1
    private var status = 0
    private var finished = false
    /// 本步已收字节到上限、主动停下载：
    /// 服务器无视 Range 回 200 全量时，旧版要把整个
    /// 文件收进内存才收尾——大文件直接把内存
    /// 与带宽吃爆、还和播放器抢同一条链路
    private var capReached = false
    /// 本步字节上限：盒头步进只需文件头一带（8MB
    /// 足够扫盒链与多数 moov）；拉 moov 步按
    /// moovFetchCap 加余量（正常 206 响应本就
    /// 不超过它，上限只对 200 全量响应起作用）
    private var fetchCap = 8 * 1024 * 1024
    private var selfRetain: MP4StructureProbe?
    private let url: URL
    private let headers: [String: String]
    private let sourceId: String
    private let completion: (Findings) -> Void

    // 步进状态：mode 0 = 步进盒头，1 = 拉 moov 盒身
    private var mode = 0
    private var step = 0
    private var offset: Int64 = 0
    private var chain: [String] = []
    private var ftypSummary = ""
    private var moovStart: Int64 = 0
    private var moovSize: Int64 = 0
    private var moovHeader = 8

    private init(
        url: URL, headers: [String: String], sourceId: String,
        completion: @escaping (Findings) -> Void
    ) {
        self.url = url
        self.headers = headers
        self.sourceId = sourceId
        self.completion = completion
    }

    static func start(
        url: URL, headers: [String: String], sourceId: String,
        completion: @escaping (Findings) -> Void
    ) -> MP4StructureProbe {
        let probe = MP4StructureProbe(
            url: url, headers: headers, sourceId: sourceId,
            completion: completion
        )
        // 自持：审计会并发起多个探针且结论异步到达，
        // 调用方不再逐个持有（引擎原有的 active 引用
        // 保留也无妨）；结论送达后在 finish 里释放
        probe.selfRetain = probe
        probe.fetch(range: "bytes=0-\(firstFetchBytes - 1)")
        return probe
    }

    private func fetch(range: String) {
        // 已收尾/已取消的不再起新请求（防取消与步进
        // 收尾并发时又挂一轮下载）
        guard !finished else { return }
        fetchCap = mode == 1
            ? Self.moovFetchCap + 262_144 : 8 * 1024 * 1024
        capReached = false
        session?.finishTasksAndInvalidate()
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue(range, forHTTPHeaderField: "Range")
        let configuration = URLSessionConfiguration.ephemeral
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(
                forModule: sourceId.isEmpty ? nil : sourceId
            )
        )
        received = Data()
        let session = URLSession(
            configuration: configuration, delegate: self, delegateQueue: nil
        )
        self.session = session
        session.dataTask(with: request).resume()
    }

    private func finish(_ findings: Findings) {
        guard !finished else { return }
        finished = true
        var findings = findings
        findings.httpStatus = status
        session?.invalidateAndCancel()
        session = nil
        let completion = self.completion
        DispatchQueue.main.async {
            completion(findings)
            self.selfRetain = nil
        }
    }

    /// 外部取消：新一次播放开始时引擎把
    /// 上一轮的审计探针全部作废——停下载、不回调
    /// 结论（结论在引擎侧本就按 generation 丢弃，
    /// 这里连网络与内存占用一并止住）
    func cancel() {
        guard !finished else { return }
        finished = true
        session?.invalidateAndCancel()
        session = nil
        selfRetain = nil
    }

    /// 失败收尾：只有日记行与一句简短原因（审计行用）
    private func finishFailure(_ line: String, note: String) {
        finish(Findings(line: line, moovFound: false, failureNote: note))
    }

    private var summaryPrefix: String {
        ftypSummary.isEmpty ? "" : "\(ftypSummary) · "
    }

    private var chainText: String {
        chain.isEmpty ? "（无）" : chain.joined(separator: " → ")
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
            if let range = http.value(forHTTPHeaderField: "Content-Range"),
               let total = range.split(separator: "/").last,
               let value = Int64(total) {
                totalLength = value
            } else if http.statusCode == 200,
                      http.expectedContentLength > 0 {
                totalLength = http.expectedContentLength
            }
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data
    ) {
        received.append(data)
        if received.count >= fetchCap {
            // 字节到顶：停掉这一步的下载，按已到数据
            // 在 didComplete 里收尾（取消回调会带
            // NSURLErrorCancelled，靠 capReached 区分）
            capReached = true
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if capReached {
            if mode == 0 {
                handleHeader()
            } else {
                handleMoov()
            }
            return
        }
        if let error {
            let nsError = error as NSError
            if mode == 0 {
                finishFailure("结构探针：步进卡在偏移 \(offset)（第 \(step + 1) 步盒头拉取失败，\(nsError.domain) \(nsError.code)）", note: "盒头拉取失败")
            } else {
                finishFailure("结构探针：moov 在偏移 \(moovStart) 已定位，但盒身拉取失败（\(nsError.domain) \(nsError.code)）", note: "moov 盒身拉取失败")
            }
            return
        }
        if mode == 0 {
            handleHeader()
        } else {
            handleMoov()
        }
    }

    // MARK: 盒子步进

    private func handleHeader() {
        let bytes = [UInt8](received)
        let at = offset
        // 服务器无视 Range 回 200：只在首步可接受——
        // 响应体就是整个文件，转本地步进解析
        if status == 200 {
            if step == 0 {
                analyzeWholeBuffer(bytes)
            } else {
                finishFailure("结构探针：步进卡在偏移 \(at)（第 \(step + 1) 步盒头拉取未按 Range 返回，状态 200）", note: "未按 Range 返回")
            }
            return
        }
        guard status == 206 else {
            finishFailure("结构探针：步进卡在偏移 \(at)（第 \(step + 1) 步盒头拉取状态 \(status)，\(bytes.count) 字节）", note: "盒头拉取状态 \(status)")
            return
        }
        guard bytes.count >= 8 else {
            finishFailure("结构探针：步进卡在偏移 \(at)（第 \(step + 1) 步盒头只拿到 \(bytes.count) 字节）", note: "盒头字节不足")
            return
        }
        var size = Int64(Self.u32(bytes, 0))
        let type = Self.typeName(bytes, 4)
        var header = 8
        if size == 1 {
            guard bytes.count >= 16 else {
                finishFailure("结构探针：步进卡在偏移 \(at)（\(type) 盒 largesize 头不全，\(bytes.count) 字节）", note: "盒头不全")
                return
            }
            // largesize 是 UInt64：直接 Int64(UInt64)
            // 在高位为 1 时溢出崩溃（181）。超过
            // Int64.max 的盒子尺寸必是脏数据/伪造头，
            // 按盒头异常收尾，不步进
            let large = Self.u64(bytes, 8)
            guard large <= UInt64(Int64.max) else {
                finishFailure("结构探针：步进卡在偏移 \(at)（\(type) 盒 largesize 溢出：\(large)）", note: "盒头尺寸异常")
                return
            }
            size = Int64(large)
            header = 16
        } else if size == 0 {
            // 盒子延伸到文件尾：其后不可能再有盒子
            if type == "moov" {
                beginMoovFetch(
                    start: at,
                    size: totalLength > at ? totalLength - at : 0,
                    header: header
                )
            } else {
                finishFailure("结构探针：\(summaryPrefix)步进到偏移 \(at) 的 \(type) 盒（大小 0，延伸到文件尾），其后无盒子，未找到 moov（链：\(chainText)）", note: "moov 未定位")
            }
            return
        }
        guard size >= Int64(header), !type.isEmpty else {
            finishFailure("结构探针：步进卡在偏移 \(at)（第 \(step + 1) 步盒头尺寸异常：\(type) \(size)）", note: "盒头尺寸异常")
            return
        }
        if step == 0, type == "ftyp" {
            // size 可达 Int64 量级，Int(size) 在
            // 64 位虽不溢出但无意义：钳到已到字节
            ftypSummary = Self.ftypSummary(
                bytes, boxSize: Int(min(size, Int64(bytes.count))))
        }
        if type == "moov" {
            beginMoovFetch(start: at, size: size, header: header)
            return
        }
        chain.append(type == "mdat" ? "mdat(\(size / 1_048_576)MB)" : type)
        step += 1
        // at + size 溢出守卫（181）：脏 largesize
        // 接近 Int64.max 时加法直接崩溃
        guard size <= Int64.max - at else {
            finishFailure("结构探针：步进卡在偏移 \(at)（\(type) 盒尺寸溢出：\(size)）", note: "盒头尺寸异常")
            return
        }
        offset = at + size
        if step >= Self.maxSteps {
            finishFailure("结构探针：\(summaryPrefix)步进 \(Self.maxSteps) 个盒子仍未找到 moov（链：\(chainText)，停在偏移 \(offset)）", note: "moov 未定位")
            return
        }
        if totalLength > 0, offset >= totalLength {
            finishFailure("结构探针：\(summaryPrefix)步进到文件尾（偏移 \(offset) / 总长 \(totalLength)）未找到 moov（链：\(chainText)）", note: "moov 未定位")
            return
        }
        fetch(range: "bytes=\(offset)-\(offset + 15)")
    }

    private func beginMoovFetch(start: Int64, size: Int64, header: Int) {
        moovStart = start
        moovSize = size
        moovHeader = header
        mode = 1
        if size > 0 {
            let fetchSize = min(size, Int64(Self.moovFetchCap))
            // start + fetchSize 溢出守卫（181）
            let end = fetchSize - 1 <= Int64.max - start
                ? start + fetchSize - 1 : Int64.max
            fetch(range: "bytes=\(start)-\(end)")
        } else {
            // moov 大小未知（size=0 且总长未知）：开区间拉
            fetch(range: "bytes=\(start)-")
        }
    }

    private func handleMoov() {
        let bytes = [UInt8](received)
        guard status == 206 else {
            finishFailure("结构探针：moov 在偏移 \(moovStart) 已定位，但盒身拉取状态 \(status)（\(bytes.count) 字节）", note: "moov 盒身拉取状态 \(status)")
            return
        }
        let tracks = Self.parseTracks(
            bytes, from: moovHeader, to: bytes.count,
            baseOffset: Int(moovStart)
        )
        var line = "结构探针：\(summaryPrefix)盒子链 \(chainText)"
            + " · moov 在偏移 \(moovStart)（大小 \(moovSize)）"
        if moovSize > Int64(bytes.count) {
            line += " · moov 只拉到前 \(bytes.count) 字节，解析限于已到部分"
        }
        line += tracks.isEmpty
            ? " · moov 内未解析出轨道"
            : " · \(tracks.map(\.line).joined(separator: " · "))"
        finish(Findings(
            line: line, moovFound: true,
            video: tracks.first(where: { $0.handler == "vide" }),
            audio: tracks.first(where: { $0.handler == "soun" })
        ))
    }

    /// 服务器回 200 全量时的本地步进（盒子链口径与
    /// 网络步进一致），moov 直接在本地缓冲里解析
    private func analyzeWholeBuffer(_ bytes: [UInt8]) {
        if bytes.count >= 8 {
            ftypSummary = Self.ftypSummary(bytes, boxSize: Self.u32(bytes, 0))
        }
        let boxes = Self.scanBoxes(bytes, from: 0, to: bytes.count, baseOffset: 0)
        var names: [String] = []
        for box in boxes {
            if box.type == "moov" {
                let tracks = box.truncated ? [] : Self.parseTracks(
                    bytes, from: box.start + box.header,
                    to: box.start + box.size, baseOffset: 0
                )
                var line = "结构探针：\(summaryPrefix)盒子链 "
                    + (names.isEmpty ? "（无）" : names.joined(separator: " → "))
                    + " · moov 在偏移 \(box.start)（大小 \(box.size)，服务器未按 Range 返回、整文件本地解析）"
                line += tracks.isEmpty
                    ? " · moov 内未解析出轨道"
                    : " · \(tracks.map(\.line).joined(separator: " · "))"
                finish(Findings(
                    line: line, moovFound: true,
                    video: tracks.first(where: { $0.handler == "vide" }),
                    audio: tracks.first(where: { $0.handler == "soun" })
                ))
                return
            }
            names.append(box.type == "mdat" ? "mdat(\(box.size / 1_048_576)MB)" : box.type)
        }
        finishFailure("结构探针：\(summaryPrefix)整文件本地步进未找到 moov（链：\(names.isEmpty ? "（无）" : names.joined(separator: " → "))）", note: "moov 未定位")
    }

    // MARK: 盒子解析（纯函数，只读字节）

    private struct Box {
        var type: String
        var start: Int // 盒头在整个文件中的偏移
        var size: Int // 含盒头的总长（解析范围内截断时为窗口剩余）
        var header: Int // 盒头长（8 或 16）
        var truncated: Bool
    }

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16
            | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
    }

    /// 64 位大端读（181）：旧版返回 Int 且
    /// hi << 32 在 hi >= 2^31 时溢出崩溃——
    /// largesize 高位为 1 的脏/伪造盒头即可触发。
    /// 改 UInt64 全程无符号，调用方再判范围
    private static func u64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        let hi = UInt64(u32(bytes, offset))
        let lo = UInt64(u32(bytes, offset + 4))
        return hi << 32 | lo
    }

    private static func typeName(_ bytes: [UInt8], _ offset: Int) -> String {
        guard offset >= 0, offset + 4 <= bytes.count else { return "" }
        return String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? ""
    }

    /// 扫描一段字节里的顶层盒子（from/to 是字节数组下标）
    private static func scanBoxes(
        _ bytes: [UInt8], from: Int, to: Int, baseOffset: Int
    ) -> [Box] {
        var boxes: [Box] = []
        var cursor = from
        while cursor + 8 <= to {
            var size = u32(bytes, cursor)
            let type = typeName(bytes, cursor + 4)
            var header = 8
            if size == 1 {
                // largesize 超出本机 Int 范围即截断
                // 盒：钳到 Int.max 走下方 truncated
                // 分支，不做溢出转换（181）
                let large = u64(bytes, cursor + 8)
                size = large > UInt64(Int.max)
                    ? Int.max : Int(large)
                header = 16
            } else if size == 0 {
                size = to - cursor
            }
            guard size >= header, !type.isEmpty else { break }
            let available = to - cursor
            boxes.append(Box(
                type: type, start: baseOffset + cursor,
                size: min(size, available), header: header,
                truncated: size > available
            ))
            if size > available { break }
            cursor += size
        }
        return boxes
    }

    /// ftyp 内容摘要：主品牌 + 兼容品牌（bytes 从盒头起）
    private static func ftypSummary(_ bytes: [UInt8], boxSize: Int) -> String {
        guard bytes.count >= 8, typeName(bytes, 4) == "ftyp" else { return "" }
        var brands: [String] = []
        if bytes.count >= 12 {
            brands.append("主品牌 \(typeName(bytes, 8))")
        }
        var compatibles: [String] = []
        var cursor = 16
        let end = min(boxSize, bytes.count)
        while cursor + 4 <= end {
            let brand = typeName(bytes, cursor)
            if !brand.isEmpty { compatibles.append(brand) }
            cursor += 4
        }
        if !compatibles.isEmpty {
            brands.append("兼容 \(compatibles.joined(separator: "/"))")
        }
        return brands.isEmpty ? "ftyp" : "ftyp \(brands.joined(separator: " · "))"
    }

    /// 解析 moov 内的 trak（修复轮 9 改结构化）：
    /// hdlr 定轨道类型，stsd 首条目给编码类型；
    /// 视频条目另带宽高与条目子盒（avcC/hvcC、
    /// sinf/schm/tenc），音频条目同样扫 sinf；
    /// stbl 的 senc 有无两轨都记。日记行由
    /// TrackInfo.line 按同一份结论拼装。
    private static func parseTracks(
        _ bytes: [UInt8], from: Int, to: Int, baseOffset: Int
    ) -> [TrackInfo] {
        var tracks: [TrackInfo] = []
        for trak in scanBoxes(bytes, from: from, to: to, baseOffset: baseOffset)
        where trak.type == "trak" && !trak.truncated {
            let trakStart = trak.start - baseOffset
            guard let mdia = scanBoxes(
                bytes, from: trakStart + trak.header,
                to: trakStart + trak.size, baseOffset: baseOffset
            ).first(where: { $0.type == "mdia" && !$0.truncated }) else { continue }
            let mdiaStart = mdia.start - baseOffset
            let mdiaChildren = scanBoxes(
                bytes, from: mdiaStart + mdia.header,
                to: mdiaStart + mdia.size, baseOffset: baseOffset
            )
            var handler = ""
            if let hdlr = mdiaChildren.first(where: { $0.type == "hdlr" }) {
                // hdlr 内容：版本/标志(4) + pre_defined(4) + handler(4)
                let at = hdlr.start - baseOffset + hdlr.header + 8
                handler = typeName(bytes, at)
            }
            guard let minf = mdiaChildren.first(
                where: { $0.type == "minf" && !$0.truncated }
            ) else { continue }
            let minfStart = minf.start - baseOffset
            guard let stbl = scanBoxes(
                bytes, from: minfStart + minf.header,
                to: minfStart + minf.size, baseOffset: baseOffset
            ).first(where: { $0.type == "stbl" && !$0.truncated }) else { continue }
            let stblStart = stbl.start - baseOffset
            let stblChildren = scanBoxes(
                bytes, from: stblStart + stbl.header,
                to: stblStart + stbl.size, baseOffset: baseOffset
            )
            guard let stsd = stblChildren.first(
                where: { $0.type == "stsd" }
            ) else { continue }
            let hasSenc = stblChildren.contains { $0.type == "senc" }
            // stsd 内容：版本/标志(4) + 条目数(4) + 条目
            // （条目：长(4) + 类型(4) + 内容）
            let entryAt = stsd.start - baseOffset + stsd.header + 8
            guard entryAt + 8 <= bytes.count else { continue }
            let codec = typeName(bytes, entryAt + 4)
            var info = TrackInfo()
            info.handler = handler
            info.codec = codec
            info.hasSenc = hasSenc
            let entrySize = u32(bytes, entryAt)
            switch handler {
            case "vide":
                // 视觉样本条目：宽在条目头 +32、高 +34
                if entryAt + 36 <= bytes.count {
                    info.width = u16(bytes, entryAt + 32)
                    info.height = u16(bytes, entryAt + 34)
                }
                // 条目子盒：视觉条目定长头 86 字节之后
                // 是配置/加密子盒——avcC/hvcC 决定解码
                // 器能否拿到参数集，sinf 是加密标记
                if entrySize > 86, entryAt + 86 < bytes.count {
                    info.configScanned = true
                    let children = scanBoxes(
                        bytes, from: entryAt + 86,
                        to: min(entryAt + entrySize, bytes.count),
                        baseOffset: baseOffset
                    )
                    let names = children.map(\.type)
                    info.hasAvcC = names.contains("avcC")
                    info.hasHvcC = names.contains("hvcC")
                    if let sinf = children.first(where: { $0.type == "sinf" }) {
                        info.hasSinf = true
                        let parsed = parseSinf(
                            bytes, sinf: sinf, baseOffset: baseOffset
                        )
                        info.hasSchm = parsed.hasSchm
                        info.scheme = parsed.scheme
                        info.hasTenc = parsed.hasTenc
                        info.hasDefaultKID = parsed.hasDefaultKID
                    }
                }
            case "soun":
                // 音频样本条目定长头 36 字节（条目头 8
                // + 样本条目基类 8 + 音频字段 20），其后
                // 是配置/加密子盒（esds、sinf 等）
                if entrySize > 36, entryAt + 36 < bytes.count {
                    let children = scanBoxes(
                        bytes, from: entryAt + 36,
                        to: min(entryAt + entrySize, bytes.count),
                        baseOffset: baseOffset
                    )
                    if let sinf = children.first(where: { $0.type == "sinf" }) {
                        info.hasSinf = true
                        let parsed = parseSinf(
                            bytes, sinf: sinf, baseOffset: baseOffset
                        )
                        info.hasSchm = parsed.hasSchm
                        info.scheme = parsed.scheme
                        info.hasTenc = parsed.hasTenc
                        info.hasDefaultKID = parsed.hasDefaultKID
                    }
                }
            default:
                break
            }
            tracks.append(info)
        }
        return tracks
    }

    /// sinf 子树解析：schm 的方案名（scheme_type）
    /// 与 schi→tenc 的默认 KID 有无。schm 内容 =
    /// 版本/标志(4) + scheme_type(4)；tenc 内容 =
    /// 版本/标志(4) +（v1 图案 2 字节 / v0 保留
    /// 1 字节）+ is_protected(1) + IV 大小(1) +
    /// 默认 KID(16)——KID 字节只判是否全零，
    /// 值本身从不取出、从不落盘。
    private static func parseSinf(
        _ bytes: [UInt8], sinf: Box, baseOffset: Int
    ) -> (scheme: String, hasSchm: Bool, hasTenc: Bool, hasDefaultKID: Bool) {
        var result = (
            scheme: "", hasSchm: false, hasTenc: false, hasDefaultKID: false
        )
        let sinfStart = sinf.start - baseOffset
        let children = scanBoxes(
            bytes, from: sinfStart + sinf.header,
            to: min(sinfStart + sinf.size, bytes.count),
            baseOffset: baseOffset
        )
        if let schm = children.first(where: { $0.type == "schm" }) {
            result.hasSchm = true
            let at = schm.start - baseOffset + schm.header + 4
            result.scheme = typeName(bytes, at)
        }
        if let schi = children.first(where: { $0.type == "schi" }) {
            let schiStart = schi.start - baseOffset
            let schiChildren = scanBoxes(
                bytes, from: schiStart + schi.header,
                to: min(schiStart + schi.size, bytes.count),
                baseOffset: baseOffset
            )
            if let tenc = schiChildren.first(where: { $0.type == "tenc" }) {
                result.hasTenc = true
                let content = tenc.start - baseOffset + tenc.header
                // tenc 两版 KID 同在 content+8（v1 图案
                // 字节与 v0 reserved 各占 1 字节，旧版
                // v0 按 +7 读错一位）
                let kidAt = content + 8
                if kidAt + 16 <= bytes.count {
                    result.hasDefaultKID = bytes[kidAt..<(kidAt + 16)]
                        .contains { $0 != 0 }
                }
            }
        }
        return result
    }
}


/// 软件内核控制通道：引擎在软件内核模式下把
/// play/pause/seek/倍速/静音/截图转发给实际的内核
/// 表面（SoftwarePlayerView 装载时注册，卸载时注销），
/// 播放页原有的控件层因此对两个内核都成立。
protocol SoftwareKernelControlling: AnyObject {
    func kernelPlay()
    func kernelPause()
    /// 内核真实播放态（托管小窗续播看守查）：页面离场
    /// 后 delegate 回写被延迟拆除断开，引擎 isPlaying
    /// 会陈旧，只能现问内核
    func kernelIsPlaying() -> Bool
    /// 引擎关停时的即时拆除：stop 同步执行，不等
    /// 视图拆除（优化轮 ⑥ 软件内核单实例纪律）
    func kernelStop()
    func kernelSeek(to seconds: Double)
    func kernelSetRate(_ rate: Float, realign: Bool)
    func kernelSetMuted(_ muted: Bool)
    /// 音量均衡：软件内核音量上限（0-1）
    func kernelSetVolume(_ volume: Float)
    /// 画面调节（2.3.5，Q1）：把引擎存的 EQ 值下
    /// 发给软件渲染层。实现侧走 KSPlayer 滤镜面
    /// （videoFilters 的 eq 串，逐帧懒重建滤镜图、
    /// 不重开流）；开流时若 EQ 非零须同步关硬解，
    /// 见 SoftwarePlayerView 的 applyEQToOptions
    func kernelSetVideoEQ(brightness: Int, contrast: Int, saturation: Int)
    /// 轨道切换（2.3.5，Q2/Q3）：面板按 id 点选音轨/
    /// 字幕轨，id 带 ks- 前缀（见 noteSoftwareTracks）
    func kernelSelectTrack(id: String)
    func kernelSnapshot() async -> CGImage?
    /// 首帧是否已真正渲染（渲染视图拿到过解码帧；
    /// 位置推进是墙钟推算、与渲染无关，不能单独作数）
    func kernelHasRenderedFrame() -> Bool
    /// 小窗会话是否真的在跑（2.2.16）：问桥的实际状
    /// 态（桥的 isActive / 控制器
    /// isPictureInPictureActive），不看引擎侧的
    /// softwarePipActive 旗——旗是回调写下的二手状
    /// 态，didStop 丢失时会卡死为真
    func kernelPiPActuallyActive() -> Bool
    /// 渲染视图是否已上屏（在 window 内、frame 非零、未隐藏）
    func kernelIsPresented() -> Bool
    /// 视图状态一句话（window/frame/hidden/父链），供日记取证
    func kernelViewStateDescription() -> String
    /// 自暂停自愈计数清零（2.3.7，R2）：回前台时
    /// 引擎调一次，给新前台会话 fresh 的 3 次额度——
    /// 后台反复欠载耗尽后不再永久放弃
    func resetSelfPauseHeal()
    /// 强制重挂渲染视图（在播但未上屏时的一次自愈）
    func kernelRehost()
    /// 切集影子预开（2.2.6 线 2）：为下一集在同一
    /// 表面内预开一个待命层（静音、不可见、解出首
    /// 帧后冻住）；其成败只经引擎的影子记账通道回
    /// 告（noteShadowReady / noteShadowSurfaceGone），
    /// 绝不走正式失败通道
    func kernelPrepareShadow(request: PlaybackRequest)
    /// 释放待命层（引擎侧主动释放时调用；表面自身
    /// 拆除/目标变更时表面内部处理并经
    /// noteShadowSurfaceGone 回告，不走这里）
    func kernelReleaseShadow()
}

// MARK: - 播放引擎

/// AVPlayer 播放引擎。恢复策略对齐 Flutter 版 playback_recovery：
/// 预算 maxAttempts 6 / maxRefreshes 3，退避 0.8/1.5/2.5/4/6 秒，
/// 先重新取地址、再切备用线路、最后报错（症状文案同 Flutter）。
/// 另保留三路即时自愈：外部暂停自动恢复、卡顿通知后重播、
/// 音频中断结束后续播（都受 intentToPlay 门控）。
final class PlaybackEngine: ObservableObject {
    let player = AVPlayer()
    let resourceLoader = PlaybackResourceLoader()

    /// 出声仲裁登记表（2.2.16）：全场引擎的弱引用名
    /// 册——init 时自登记，释放后弱引用自动失效、由
    /// 仲裁/登记时顺手清掉。旧版各引擎各行其是、全
    /// 场没有任何「同一时刻只许一个引擎出声」的约
    /// 束：播放页引擎与推荐流条目引擎能在回前台时
    /// 各自续播、同一集同进度叠成双声道。仲裁本体
    /// 见 claimAudibleFocus（只暂停别人、从不代任何
    /// 引擎续播，续播仍归各页自己的恢复路径）
    private struct WeakEngineBox {
        weak var engine: PlaybackEngine?
    }
    private static var audibleRegistry: [WeakEngineBox] = []

    /// 有无引擎正在播/打算播（218 自动更新提示用）：
    /// 更新弹窗不许打断播放，停播后再弹。判据与出声
    /// 仲裁同口径只看 intentToPlay（影子恒假不误伤）
    static var anyAudibleIntent: Bool {
        audibleRegistry.removeAll { $0.engine == nil }
        return audibleRegistry.contains {
            $0.engine?.intentToPlay == true
        }
    }

    private static func registerForAudibleArbitration(
        _ engine: PlaybackEngine
    ) {
        audibleRegistry.removeAll { $0.engine == nil }
        audibleRegistry.append(WeakEngineBox(engine: engine))
    }

    /// 出声仲裁（2.2.16）：本引擎将要出声（播放页回
    /// 前台恢复续播/重装、起播）前调用——把其他有
    /// 出声意图的引擎逐个暂停并落日记。判据只看
    /// intentToPlay，不看 isPlaying：系统内核缓冲/
    /// 装载中 isPlaying 为假但 intent 已真，旧判据
    /// 漏掉它，它就绪后自行 play 与新视频叠成俩
    /// 声音（下滑换条迅速切页签再播别的视频实
    /// 证）。影子引擎装载时 intentToPlay 恒假、冻
    /// 结时已 pause，天然不在其列，不会被误伤；
    /// 用户手动暂停的引擎 intentToPlay 为假、更不
    /// 会被碰（仲裁只 pause、不 play，任何引擎的
    /// 续播仍归它自己的页面恢复路径）。play() 与
    /// load(autoplay:) 入口统一先 claim，调用方
    /// 漏调也不漏网。全程只是一次名册遍历，不加
    /// 锁、不串行化热路径
    func claimAudibleFocus() {
        Self.audibleRegistry.removeAll { $0.engine == nil }
        for box in Self.audibleRegistry {
            guard let other = box.engine, other !== self
            else { continue }
            guard other.intentToPlay
            else { continue }
            other.pause()
            DiaryStore.shared.add(
                "出声仲裁：《\(currentRequest?.title ?? "未知内容")》"
                    + "将出声，已暂停另一正在出声的引擎"
                    + "《\(other.currentRequest?.title ?? "未知内容")》"
                    + "（同一时刻只许一个引擎出声）"
            )
        }
    }

    enum Phase: Equatable {
        case idle
        case loading
        case ready
        case failed
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isPlaying = false
    @Published private(set) var isStalled = false
    /// 停滞提示文案（243 通用转圈处理）：ready 后
    /// 位置冻结满 3 秒由 StallPolicy 定性后发布，
    /// 空串 = 无提示。旧版停滞只有一只裸圈，用户
    /// 分不清缓冲/线路慢/卡死；播放页圈下槽位
    /// 渲染本串，位置恢复推进/暂停/新装载即清
    @Published private(set) var stallHintText = ""
    @Published private(set) var loadingMessage = "正在准备播放"
    @Published private(set) var failureText = ""
    /// 锁集结构化信息（模块 DOUYIN_LOCKED 透传）：失败页
    /// 据此呈现解锁文案/官方页入口；新装载清零
    @Published private(set) var lockedEpisode: LockedEpisodeInfo?
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var bufferedPosition: Double = 0
    @Published private(set) var presentationSize: CGSize = .zero
    /// 软件内核的画面自然尺寸（coordinator 就绪时从
    /// KSMEPlayer.naturalSize 发布）：弹幕层锚定画面
    /// 矩形要用，系统内核走 presentationSize（修复轮 11）
    @Published private(set) var softwarePresentationSize: CGSize = .zero
    @Published private(set) var networkSpeedText = ""
    /// 静音唯一出口（build263 没声音修复）：desiredMuted
    /// 是正式播放意图（播放页 startMuted / 推荐流恒
    /// 有声），effectiveMuted 是当前实际下发值——影子
    /// 预热临时静音只动 effective、不污染 desired，
    /// 影子摘身份/释放恢复 desired。旧版各处直写
    /// player.isMuted / kernelSetMuted，影子置静音后
    /// 多条摘身份路径不解静音，整段静音播放
    private(set) var desiredMuted = false
    @Published private(set) var effectiveMuted = false

    /// 正式静音意图变更：desired 与实际同步下发
    /// 系统内核 player + 软件内核控制面
    func setMuted(_ muted: Bool) {
        desiredMuted = muted
        applyMuted(muted)
    }

    /// 临时静音（影子预热/冻结）：只动实际值，
    /// desired 原样保留供恢复
    func applyTemporaryMuted(_ muted: Bool) {
        applyMuted(muted)
    }

    /// 摘影子身份/释放后恢复正式意图
    func restoreDesiredMuted() {
        applyMuted(desiredMuted)
    }

    private func applyMuted(_ muted: Bool) {
        if effectiveMuted != muted { effectiveMuted = muted }
        if player.isMuted != muted { player.isMuted = muted }
        // 软件层可能刚换层/接管重置过静音，每次都
        // 下发对齐，不因 effective 未变就跳过
        softwareControl?.kernelSetMuted(muted)
    }

    /// 激活/切集日记的声音状态行（build263 取证）
    var mutedStateDescription: String {
        "desiredMuted=\(desiredMuted)"
            + " effectiveMuted=\(effectiveMuted)"
            + " player.isMuted=\(player.isMuted)"
            + " 音频会话已激活=\(Self.audioSessionActivated)"
    }

    /// 当前缓冲领先秒数（整集预下闸 / 弹幕延迟共用）
    var bufferedLeadSeconds: Double {
        max(0, bufferedPosition - currentTime)
    }
    @Published private(set) var audioOptions: [TrackOption] = []
    @Published private(set) var subtitleOptions: [TrackOption] = []

    struct TrackOption: Identifiable, Equatable {
        var id: String
        var title: String
        var selected: Bool
    }

    /// 进度回调（约每 5 秒一次 + 暂停/结束时）：供历史记录用
    var onProgress: ((Double, Double) -> Void)?
    /// 暂停立即回调（159 暂停立即推）
    var onPaused: ((Double, Double) -> Void)?
    /// 播放结束回调：供自动连播用
    var onEnded: (() -> Void)?
    /// 到达片尾阈值回调（skipOutroSeconds > 0 时）：提前切下一集
    var onOutroReached: (() -> Void)?
    /// 终局失败通知（2.3.0，症状 4 H1）：failNow 落定
    /// 时调用——播放页据此关小窗/把灵动岛置暂停态。
    /// 旧版只靠页面 .onChange(phase)，页面挂起时失败
    /// 变化不经过 onChange，僵尸小窗留存
    var onTerminalFailure: (() -> Void)?
    /// 恢复取址：(症状, 第几次尝试) → 新的播放请求；nil 表示无路可走
    var onRecover: ((String, Int) async -> PlaybackRequest?)?

    var outroThreshold: Double = 0
    private var outroFired = false
    var playbackRate: Float = 1.0 {
        didSet {
            // 倍速即时下发（2.4.0 音画同步）：旧版只是
            // 裸存储，播放中切速要等下次 play() 才生效，
            // 期间界面倍速与内核实际速率不一致、长按
            // 临时速率松手后又跳变，音画时钟被反复扰动
            guard playbackRate != oldValue, intentToPlay else { return }
            applyRateToKernel(playbackRate)
        }
    }

    private(set) var currentRequest: PlaybackRequest?
    private var pendingStartPosition: Double = 0
    private var progressTick = 0
    private var intentToPlay = false
    /// 推荐流影子预热待首帧（81 回归修复）：影子装载
    /// autoplay:false、intentToPlay 为假，但软件内核
    /// 表面 attach 必须自起播解码到首帧再由盒子冻结
    /// ——81 把 attach 改成按 intent 起播后影子永不解
    /// 码、首帧永不到，滑到时冷开流卡顿不播。盒子装
    /// 载前置位，冻结/接管/释放时清除；闸门暂停的正
    /// 式条此标记为假，离窗重建不复活的修复不受影响
    var feedShadowPreheatNeedsFrame = false
    private var wasPlayingBeforeInterruption = false
    /// 外部暂停保持（181）：音频中断进行中置真，
    /// 期间一切程序性 play()（stall 自愈/回前台
    /// 续播/托管看守）一律落空，不顶掉来电等外部
    /// 暂停；用户显式点播（toggle/远程命令）清掉
    private var externalPauseHold = false
    /// 小窗进行中（181）：播放页/托管方同步。系统
    /// 内核在小窗里被用户点暂停时 player 直接停、
    /// intentToPlay 还真，旧版 timeControl 自愈
    /// 立刻 play() 顶掉，用户在小窗里根本暂停不了
    var pictureInPictureActive = false
    /// 音频中断/路由观察者（181）：引擎级常驻，
    /// 不再挂在 AV 条目观察里——纯软件内核从未装
    /// 过 AV 条目时旧版根本没有中断观察者，来电
    /// 时 FFmpeg 照常出声
    private var audioSessionObservers: [NSObjectProtocol] = []

    // 恢复预算（Flutter PlaybackRecoveryBudget）
    private var recoveryAttempts = 0
    private var recoveryRefreshes = 0
    /// 本次用户播放的发起时刻（优化轮 ⑮）：恢复链
    /// 总时限的起算点，只在用户发起的新播放时重置，
    /// 恢复链内的重开不重置
    private var chainStartedAt = Date()
    /// 恢复链变体排除集（2.2.5 线 A）：本链内已在出
    /// 首帧前失败过的变体地址。旧版恢复链重取址后
    /// 按同一选流规则确定性重选画质最高变体，坏节
    /// 点原样重演、其余变体（含异主机）从未被试；
    /// 链内重取址的选流跳过排除集（见
    /// applyRecoveryVariantRotation）。与 chainStartedAt
    /// 同生命周期，链重置时清空
    private var chainExcludedVariantURLs: Set<String> = []
    /// 恢复链挂起累计（2.2.5 线 A）：75 秒总时限改
    /// 按前台活跃时长计——退后台期间恢复链的看门
    /// 狗/退避任务被系统冻结、醒来才补跑，墙钟口径
    /// 下离开几分钟回来必在判定点瞬间判死（真机日
    /// 记查实）。挂起段由 PlayerView 的 scenePhase
    /// 接线经 noteAppBackgrounded/noteAppForegrounded
    /// 喂入；无播放页场景（推荐流）不喂、退化为墙
    /// 钟口径。chainSuspendedSince 非空 = 正在挂起
    private var chainSuspendedTotal: TimeInterval = 0
    private var chainSuspendedSince: Date?
    /// 恢复链主机级失败记账（2.2.5 线 A 补充，真机
    /// 日记 14:37 实证）：主机 → 已首帧前失败的变体
    /// 地址集；另记实播吃过 403 的主机。403 是主
    /// 机级拒绝（v26 主机全变体探针 403、实播 Range
    /// 也 403），同主机其余变体必然同墙——同主机
    /// 累计 2 个变体失败、或任一变体实播 403，该
    /// 主机整台进链级排除（见 chainExcludedHosts）
    private var chainFailedVariantURLsByHost: [String: Set<String>] = [:]
    private var chainHTTP403Hosts: Set<String> = []
    /// 本链已试过的备用线路地址（backupUrls）：引擎
    /// 恢复链切备用时每条只试一次防回环（与播放页
    /// triedBackupURLs 同口径，但引擎层统一记账，
    /// 推荐流/详情页共用）。链重置时清空；地址带
    /// 签名跨集不同，不串集
    private var chainTriedBackupURLs: Set<String> = []
    /// 最近一轮恢复是否真的改选了变体（2.2.5 审
    /// 查修复）：「正在切换备用线路」文案改由它驱
    /// 动——旧版按 recoveryRefreshes>=3 机械出现，
    /// 与轮换是否发生脱钩（没换也显示在切换、真换
    /// 了的前几轮又不显示）。scheduleRecovery 在
    /// 轮换调用点据 applyRecoveryVariantRotation
    /// 的返回值写入，链重置时清零
    private var chainLastRecoveryRotated = false
    /// formatFatal 确认重试的一次性跳过轮换标记
    /// （2.2.5 审查修复）：格式类失败的既有语义是
    /// 「同计划最多再重取 1 次确认」，确认重试不
    /// 该被变体轮换改选到别的变体；handleFailure
    /// 的 formatFatal 分支置位，scheduleRecovery
    /// 的轮换调用点见标记则本轮跳过并消费
    private var chainSkipRotationOnce = false
    /// 恢复链重取址档位已用次数（2.2.10）：轮换无变
    /// 体可换且失败属 403/回环打开失败类时，经模块
    /// 重新取址换新计划的专用额度（每链最多 2 次，
    /// 见 reResolveForChain）；与 chainStartedAt 同
    /// 生命周期，链重置时清零
    private var chainReResolves = 0
    /// 死路等待次数（2.2.13，缺陷 1）：轮换无变体可
    /// 换、重取址只回同一死地址时，scheduleRecovery
    /// 不立即重装同计划、改为按预算摊等待等节点恢
    /// 复；本计数只驱动等待节奏与日记序号，与
    /// chainStartedAt 同生命周期，链重置时清零
    private var chainSameAddressWaits = 0
    /// 解码重建次数（2.2.13，缺陷 4）：卡顿定性为解
    /// 码停滞时同计划同位置重开软件内核重建解码会
    /// 话的次数（每链最多 2 次，见 handleSoftwareStall）；
    /// 与 chainStartedAt 同生命周期，链重置时清零
    private var decodeRebuildsThisChain = 0
    /// 首帧超时次数（2.2.14，小修 B）：同一链内首
    /// 帧看门狗落锤的累计次数，供看门狗在反复超时
    /// 时改走解码重建（见 armFirstFrameWatchdog 落
    /// 锤处）；与 decodeRebuildsThisChain 同生命周
    /// 期，链重置时清零
    private var firstFrameTimeoutsThisChain = 0
    /// 链级解码停滞定性（2.2.17）：本链任一处（ready
    /// 后停滞定性 / 首帧超时定性）判过「解码停滞」
    /// 时把证据记在这里，终局呈现沿用解码类——旧
    /// 版定性只活在重建那一行日记里，链后段改以加
    /// 载超时收口时 softwareKernelFailed 与 failNow
    /// 都按网络类出文案，日记与失败页双双改判
    /// （#57 实证：定性解码停滞、落页却是「网络类
    /// 加载超时」）。与 chainStartedAt 同生命周期：
    /// 链重置与播成功时清零
    private var chainDecodeStallEvidence: String?
    /// 链级后台标记（2.2.17）：本链是否由后台装载
    /// 发起（推荐流预热/影子链，autoplay 为假的装
    /// 载起链）。链开始（load 且非链内重开）时按发
    /// 起方式落定、链内重装不翻（恢复重装一律
    /// autoplay 为真，不能按单次 load 的参数判）；
    /// 前台接管（play()）时清除。failNow 据它分流：
    /// 后台链终局只记日记+释放，不落失败页——旧
    /// 版馈流盒子引擎的 failNow 守卫
    /// （playerPageAttached）恒真（馈流侧从不置
    /// 假），后台链与前台链同走落页口径（#43/
    /// #52/#56 实证）
    private var chainIsBackground = false
    /// 链级 403 见证（2.2.17）：本链任一次失败带严
    /// 格 403 口径时置位，供 failNow 落页文案区分
    /// 「节点 403 拒绝」——终局那次失败的原始错误
    /// 往往已换成内核笼统错误（如 KSPlayer code
    /// 2），403 定性会丢（#54 实证）。链重置时清零
    private var chainSawHTTP403 = false
    /// 链级软解兜底标记（2.2.18）：本链解码停滞重建已
    /// 用满上限仍无首帧时置位，此后本链一切软件内核
    /// 打开（重建、恢复重载、影子接管）都改 FFmpeg
    /// 软解——同解码器同配置再试是 #63 证伪的路。
    /// 链重置与播成功时清零
    private var chainForceSoftwareDecode = false
    /// 恢复链总步数（#108）：解码重建、软解兜底与
    /// scheduleRecovery 取址重装共用一个计数——旧
    /// 版只有取址重装计 recoveryAttempts（上限
    /// 6），重建/软解不计数，两类交替时链能走十余
    /// 步、首帧超时 6 次仍不落失败页（#108 实证：
    /// 后台挂起扣除后 75 秒活跃时限也迟迟不到）。
    /// handleFailure 据它封顶整链步数；链重置与播
    /// 成功时清零
    private var chainRecoverySteps = 0
    /// 本地流终局询问已用（本轮）：备用线路逐条
    /// 切也吃恢复预算，4 条线加一次重取很容易先
    /// 撞 6 次/8 步/75 秒的上限落失败页，会话层
    /// 根本没机会按契约回网页。撞上限时本地流先
    /// 跳过剩余备用、直接问会话层一次（重取新线
    /// 或呈现网页），问过不再问；链重置与播成功
    /// 时清零
    private var chainLocalFinalAskDone = false
    /// 本地流静默挂死后钉住软件内核（日记 #555/
    /// #557）：探针实证流活着、系统内核却首帧超
    /// 时静默挂死（腾讯 http MP4 探路 2 字节后无
    /// 任何回调），问题在 AVPlayer 对这条流的打开
    /// 本身，不在节点——旧版换核逻辑只认明确拒收/
    /// 带密钥，挂死进恢复链轮换四条同档 CDN、每
    /// 条白等 8 秒，FFmpeg 始终没上场。置位后本
    /// 链一切打开（恢复重载、终局询问拿回的新线）
    /// 直走软件内核，恢复链不切同档备用、不轮换
    /// 变体；软件内核首帧前再败即终局问会话层回
    /// 网页。只由本地流（isLocalStreamAttempt）
    /// 的挂死定性置位，链重置与播成功时清零，红
    /// 果等原生源的链永远碰不到它
    private var chainLocalStreamSoftwarePinned = false
    /// 本地流传输阶梯记账（日记 #562）：资源代理
    /// 涓流/静默挂死实证后，本链先换 AVPlayer
    /// 直连（AVFoundation 自己的 http+请求头，
    /// 请求形态与 URLSession 代理完全不同，是
    /// 「定速认不认请求形态」的对照，也是 ATS
    /// 放行后最正当的路），直连再无首帧才钉
    /// FFmpeg 且 FFmpeg 自己 http 带头直连、不
    /// 走回环代理——回环上游还是 URLSession 同
    /// 一批头，换核不换传输只会重演涓流。两旗
    /// 只由本地流挂死定性置位，链重置与播成功
    /// 时清零；triedDirectFallback 每次 load 都
    /// 清，链内重载靠这两个旗记账
    private var chainLocalStreamHangSeen = false
    private var chainLocalStreamAVDirectTried = false
    /// 本链已发出的本地流终局询问次数（撞上限与
    /// 钉核终局共用计数）：会话层契约是同集只重
    /// 取一次、再败回网页，引擎侧封顶 2 次——第
    /// 一次可能拿回新线，第二次会话层额度已尽必
    /// 呈现网页；封顶防会话层异常回新线时引擎无
    /// 限问下去。链重置与播成功时清零
    private var chainLocalStreamFinalAsks = 0
    private var recovering = false
    /// 恢复/重试取址任务句柄（修复轮 14，H6）：旧版两个
    /// Task 不捕获代次、不可取消，醒来无条件 load 旧集
    /// ——用户切集后被顶回去（串集）。现在句柄存下来，
    /// load() 开头统一 cancel，任务内部再校验代次
    private var recoveryTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var lastRawError = ""

    // 看门狗状态
    private var loadGeneration = 0
    /// 回前台恢复接管代次（2.2.16）：播放页每次回前
    /// 台恢复真正接管本引擎（轻量续播 play / 卸空重
    /// 装）时由页面经 noteForegroundRecoveryTakeover
    /// 推进一次。小窗桥的挂起补启在登记时记下合成
    /// 代次、触发时对照——代次已推进 = 引擎已被页
    /// 内恢复接管，补启作废（见 deferredStart
    /// GenerationToken 与两桥的补启校验）
    private(set) var foregroundRecoveryGeneration = 0

    /// 恢复接管留痕（2.2.16）：播放页的回前台恢复路
    /// 径在真正续播/重装本引擎时调用，只推进代次、
    /// 不做别的动作
    func noteForegroundRecoveryTakeover() {
        foregroundRecoveryGeneration += 1
    }

    /// 小窗挂起补启的代次取样（2.2.16）：装载代次与
    /// 恢复接管代次合成一个整数，任一推进都让取样
    /// 变值；两座小窗桥经播放页注入的 provider 读它
    var deferredStartGenerationToken: Int {
        loadGeneration * 100_000 + foregroundRecoveryGeneration
    }
    /// 软件内核会话代次（代次绑定修复）：当前活着的
    /// 软件内核会话是为哪一装载代次打开的，由
    /// startSoftwareKernel 按其 generation 入参写入；
    /// load() 与 shutdown() 先置 -1（无活会话）。软
    /// 件内核的失败/首帧/结束回调不带代次（来自
    /// SoftwarePlayerView 的 coordinator），一律按本
    /// 值认领：与 loadGeneration 不符 = 旧会话迟到回
    /// 调，静默丢弃——旧版只查 activeKernel，旧表面
    /// 延迟拆除期间的迟到失败能打断已取代它的新装
    /// 载、甚至咨询旧恢复链的时钟落失败页（2.2.7
    /// 真机：失败页落下时新装载明明在正常播放）
    private var softwareSessionGeneration = -1
    private var loadStartedAt = Date()
    private var loadWasSwitch = false
    private var lastPosition: Double = 0
    private var lastProgressAt = Date()
    private var timedOut = false

    // 通用停滞判定账本（243，StallPolicy）：近
    // 30 秒窗口起点/缓冲累计/窗口起始位置、最近
    // 供给时刻（缓冲末端实涨或 accessLog 字节
    // 实涨）、上次评估时刻（软件内核 10Hz 回调
    // 节流到 0.5 秒一评）、本轮停滞提示已记日记
    private var stallWindowStartedAt = Date()
    private var stallWindowBufferingSeconds: Double = 0
    private var stallWindowStartPosition: Double = 0
    private var stallLastSupplyAt = Date.distantPast
    private var stallLastBufferedSample: Double = 0
    private var stallLastAccessBytes: Int64 = 0
    private var stallLastEvaluatedAt = Date.distantPast
    private var stallHintLogged = false

    /// 停滞账本复位：新装载/seek 落地/恢复链触发
    /// 后窗口重开，旧集/旧位置的缓冲账不毒新判定
    private func resetStallLedger(position: Double) {
        stallWindowStartedAt = Date()
        stallWindowBufferingSeconds = 0
        stallWindowStartPosition = position
        stallLastSupplyAt = Date()
        stallLastBufferedSample = bufferedPosition
        stallLastAccessBytes = 0
        stallLastEvaluatedAt = Date()
        stallHintLogged = false
        if !stallHintText.isEmpty { stallHintText = "" }
    }

    /// 通用停滞评估（243）：系统内核 tick 与软件
    /// 内核进度回调共用。返回 StallPolicy 定性；
    /// 提示类直接发布文案，恢复类由调用方走各自
    /// 既有恢复入口（handleFailure /
    /// handleSoftwareStall），阶梯口径不变。守卫
    /// 与旧 10 秒位置停滞一致：意图播放、ready、
    /// 非恢复中、未播完、非外部暂停占用
    private func evaluateStall(
        position: Double, buffering: Bool
    ) -> StallAction {
        let now = Date()
        guard intentToPlay, phase == .ready,
              !recovering, !playbackEnded,
              !externalPauseHold else {
            if !stallHintText.isEmpty {
                stallHintText = ""
            }
            return .none
        }
        // 供给信号：缓冲末端实涨 0.5 秒以上、或
        // accessLog 已传字节实涨（系统内核），都
        // 算线路还在供数，冻结 10 秒不误杀
        if bufferedPosition
            >= stallLastBufferedSample + 0.5 {
            stallLastBufferedSample = bufferedPosition
            stallLastSupplyAt = now
        } else if bufferedPosition
            < stallLastBufferedSample {
            // 缓冲回落（seek/切线）：样本跟随下调，
            // 否则旧高位样本挡住后续供给检出
            stallLastBufferedSample = bufferedPosition
        }
        if activeKernel == .avplayer,
           let bytes = player.currentItem?
               .accessLog()?.events.last?
               .numberOfBytesTransferred,
           bytes > stallLastAccessBytes {
            if stallLastAccessBytes > 0 {
                stallLastSupplyAt = now
            }
            stallLastAccessBytes = bytes
        }
        // 窗口滚动：满 30 秒重开窗口（推进量以
        // 窗口起始位置为锚，seek 由调用方复位）
        var windowSeconds = now.timeIntervalSince(
            stallWindowStartedAt)
        if windowSeconds > StallPolicy.windowSeconds
            + 5 {
            stallWindowStartedAt = now
            stallWindowBufferingSeconds = 0
            stallWindowStartPosition = position
            windowSeconds = 0
        }
        let dt = min(
            1.0,
            now.timeIntervalSince(stallLastEvaluatedAt))
        if buffering || isStalled {
            stallWindowBufferingSeconds += max(0, dt)
        }
        stallLastEvaluatedAt = now
        let frozen = now.timeIntervalSince(
            lastProgressAt)
        let lead = max(0, bufferedPosition - position)
        let supplyRecent = now.timeIntervalSince(
            stallLastSupplyAt) <= 6
        let action = StallPolicy.evaluate(
            frozenSeconds: frozen,
            buffering: buffering || isStalled,
            bufferedLeadSeconds: lead,
            supplyActiveRecently: supplyRecent,
            windowSeconds: windowSeconds,
            windowBufferingSeconds:
                stallWindowBufferingSeconds,
            windowAdvanceSeconds: max(
                0, position - stallWindowStartPosition))
        switch action {
        case .none:
            if frozen < StallPolicy.hintAfterSeconds,
               !stallHintText.isEmpty {
                stallHintText = ""
                stallHintLogged = false
            }
        case .hint:
            let text = StallPolicy.hintText(
                frozenSeconds: frozen,
                bufferedLeadSeconds: lead,
                supplyActiveRecently: supplyRecent)
            if stallHintText != text {
                stallHintText = text
            }
            if !stallHintLogged {
                stallHintLogged = true
                DiaryStore.shared.add(
                    "停滞提示：位置冻结 "
                        + "\(safeSecondsInt(frozen)) 秒 · "
                        + "缓冲领先 "
                        + "\(safeSecondsInt(lead)) 秒 · "
                        + "供给\(supplyRecent ? "活跃" : "停滞")"
                        + "，提示「\(text)」")
            }
        case .recoverNoSupply, .recoverDecode,
             .recoverSlowSupply:
            DiaryStore.shared.add(
                "停滞定性：\(action.diaryLabel)（位置"
                    + "冻结 \(safeSecondsInt(frozen)) 秒"
                    + " · 缓冲领先 "
                    + "\(safeSecondsInt(lead)) 秒 · 近"
                    + "\(safeSecondsInt(windowSeconds))"
                    + " 秒窗口缓冲 "
                    + "\(safeSecondsInt(stallWindowBufferingSeconds))"
                    + " 秒 · 推进 "
                    + "\(safeSecondsInt(max(0, position - stallWindowStartPosition)))"
                    + " 秒），进既有恢复链")
            stallHintText = "正在切换线路…"
            resetStallLedger(position: position)
            // reset 清了提示，恢复文案重新落上：
            // 恢复链把 phase 打回 loading 后由
            // loadingMessage 接管，此串只桥接空档
            stallHintText = "正在切换线路…"
        }
        return action
    }

    /// 首帧看门狗（2.2.2 线 C）：内核打开后 8 秒没
    /// 有首帧证据，按一次加载失败走 handleFailure
    /// 恢复链——旧版只有 30 秒加载超时兜底，且软件
    /// 内核自报 ready 后帧永不渲染的假播放（位置是
    /// 墙钟推算、照走不误）任何看门狗都不触发，用户
    /// 只能对着封面/转圈干等。代次守卫与取消口径同
    /// recoveryTask；证据到达即取消
    private var firstFrameWatchdogTask: Task<Void, Never>?
    /// 硬解错误爆发监测（#108）：软件内核打开期间
    /// 0.4 秒一拍读 FFmpeg 日志桥的硬解错误计数，
    /// 爆发（增量 ≥20，与卡顿定性同口径）且 1 秒
    /// 确认窗内进度未恢复/错误仍在涨时，提前进
    /// handleSoftwareStall 走重建/软解阶梯——旧版
    /// 计数只在停滞看门狗（5 秒一拍、位置 10 秒没
    /// 推进）落锤时被动读，#108 退后台硬解会话失
    /// 效（-12903）+ POC 级联 122 次，11 秒后才定
    /// 性。每次 startSoftwareKernel 重新武装（计数
    /// 基线随 beginSession 归零），load/shutdown/
    /// retire 当场取消
    private var hardwareDecodeBurstTask: Task<Void, Never>?
    /// 切后台硬解失效快照（日记 310/311）：播放页
    /// 引擎在软件内核硬解播放中切后台时，记下当刻
    /// 硬解错误计数。VideoToolbox 会话退后台即可能
    /// 被系统作废（-12903 级联），旧版回前台后仍按
    /// 普通停滞走「重建硬解 ×2 → 软解 → 换变体」
    /// 阶梯，后台期间各看门狗还照常落锤烧步数，
    /// 约 30 秒落失败页。快照非空 = 本硬解会话跨过
    /// 一次后台且尚未在前台证明健康；其后硬解错误
    /// 增量 ≥20（与卡顿定性同口径）即定性会话已
    /// 死：后台只标记不烧阶梯，回前台/点播直接改
    /// 软解同位置重开。健康推进（见
    /// noteSoftwareProgress）/新会话打开/新链/关停
    /// 时清除
    private var backgroundHardwareDecodeErrorSnapshot: Int?
    /// 切后台硬解失效已实证（增量 ≥20）但尚未消费：
    /// 后台检出、或回前台时暂停/小窗中不便立即重开
    /// 时置位，待回前台接管/小窗关闭/用户点播时由
    /// consumeBackgroundHardwareDecodeFailure 消费
    private var backgroundHardwareDecodeInvalidated = false
    /// 回前台当刻位置：健康推进判定锚点（位置越过
    /// 它 2 秒且画面上屏、硬解错误未爆发，才算本
    /// 会话跨后台后仍健康，清快照）
    private var foregroundReturnPosition: Double?

    /// 切后台后硬解错误增量（无快照 = 本会话没跨
    /// 过后台，返回 nil）；计数随新会话 beginSession
    /// 归零时快照已由打开口重定基，增量不为负
    private var backgroundHardwareDecodeErrorDelta: Int? {
        guard let snapshot = backgroundHardwareDecodeErrorSnapshot
        else { return nil }
        return max(
            0,
            FFmpegDiaryLogHandler.shared.decodeErrorCount - snapshot
        )
    }

    /// 本硬解会话是否已实证被切后台作废
    private var backgroundHardwareDecodeFailed: Bool {
        backgroundHardwareDecodeInvalidated
            || (backgroundHardwareDecodeErrorDelta ?? 0) >= 20
    }

    /// 清切后台硬解快照（会话已证明健康/已被新会话
    /// 取代/链重置时调用）
    private func clearBackgroundHardwareDecodeSnapshot() {
        backgroundHardwareDecodeErrorSnapshot = nil
        backgroundHardwareDecodeInvalidated = false
        foregroundReturnPosition = nil
    }

    /// 后台检出硬解失效时只标记不烧阶梯：置位待消
    /// 费标记并落一行（重复检出不刷日记）
    private func markBackgroundHardwareDecodeInvalidated(
        source: String
    ) {
        guard !backgroundHardwareDecodeInvalidated else { return }
        backgroundHardwareDecodeInvalidated = true
        DiaryStore.shared.add(
            "\(source)：切后台后硬解错误增量 "
                + "\(backgroundHardwareDecodeErrorDelta ?? 0)，"
                + "硬解会话已失效；不在后台烧恢复阶梯，"
                + "回前台直接改软解重开"
        )
    }

    /// 消费切后台硬解失效：直接改 FFmpeg 软解同计划
    /// 同位置重开，不走硬解重建 ×2、不换变体、不重
    /// 取址。返回是否已消费（未实证失效/已是软解/
    /// 无当前请求时返回假，调用方走原路）
    @discardableResult
    private func consumeBackgroundHardwareDecodeFailure(
        source: String
    ) -> Bool {
        guard activeKernel == .software,
              !chainForceSoftwareDecode,
              backgroundHardwareDecodeFailed,
              let current = currentRequest else { return false }
        let delta = backgroundHardwareDecodeErrorDelta ?? 0
        clearBackgroundHardwareDecodeSnapshot()
        chainDecodeStallEvidence = "切后台后硬解错误增量 \(delta)"
        // 与恢复链解码阶梯的软解最后一搏同口径：链
        // 龄已超 75 秒时顺延 20 秒预算，不让软解刚
        // 打开就被总时限收口
        if chainActiveElapsed > 75 {
            chainStartedAt = chainStartedAt.addingTimeInterval(20)
        }
        DiaryStore.shared.add(
            "\(source)：切后台硬解会话失效（硬解错误增量 "
                + "\(delta)），直接改 FFmpeg 软解同位置重开，"
                + "不走硬解重建/换变体阶梯"
        )
        escalateToSoftwareDecode(reason: source, current: current)
        return true
    }

    /// 本次内核打开的首帧证据已到（软件内核 = 首帧
    /// 已渲染；系统内核 = 条目 readyToPlay，与播放页
    /// 切集卡的既有口径一致）；每次打开由 arm 复位
    private var firstFrameEvidenceSeen = false
    /// 首帧看门狗已延长次数（2.2.5 线 C）：软件内核
    /// 经回环代理取流且代理还在进字节时，每到点延长
    /// 一轮 8 秒，最多 3 次；每次打开由 arm 归零
    private var firstFrameWatchdogExtensions = 0
    /// 卡顿降档记账（1.0.2 老板定默认最优且
    /// 流畅优先）：60 秒内 stall 满 3 次自动降
    /// 一档画质重开（同源下一档），降过清零
    /// 重新记账；无更低档不降
    private var stallTimestamps: [Date] = []
    /// 无解码表面悬停已记账（2.3.3，问题 1）：每装载
    /// 每轮悬停只落一行，防影子久置离屏时 8 秒一行
    /// 刷日记；load() 复位，表面挂上时复位
    private var noSurfaceSuspensionLogged = false
    /// 当前装载已被外部释放（2.2.9）：推荐流影子/
    /// 预热装载被释放时，终止既不走 load()（代次不
    /// 变）也不走 shutdown()（引擎还要复用），旧版
    /// 只 pause——phase 停在 .loading、代次仍是当前
    /// 代次，看门狗与恢复链的一切既有守卫都拦不住，
    /// 8 秒一轮自持重装（2.2.8 真机三连）。只能靠这
    /// 个显式标记作废：load() 复位，
    /// retireCurrentLoad 置位
    private var loadRetired = false

    // 起播阶段计时（2.2.2 线 C）：每次 load 重置，
    // 落 ready 时汇总一行；取不到的阶段记 -。取址
    // 段只有恢复链重取址量得到（发起时刻记在
    // recoveryResolveStartedAt），门控段只有走变体
    // 门控的 load 有，打开/首帧段以两个内核的打开
    // 入口与首帧证据点为准
    private var stageResolveDurationMs: Int?
    private var stageGateDecidedAt: Date?
    private var stageKernelOpenAt: Date?
    private var stageFirstFrameAt: Date?
    private var startupTimingLogged = false
    private var recoveryResolveStartedAt: Date?

    // 画面调节与 A-B 循环
    private var eqBrightness = 0
    private var eqContrast = 0
    private var eqSaturation = 0
    /// 当前 EQ 三值只读口径（2.3.5，Q1）：软件表面
    /// 开流前读它决定是否关硬解（滤镜只在软解帧上
    /// 生效），协调器缓存与此同源
    var currentEQ: (brightness: Int, contrast: Int, saturation: Int) {
        (eqBrightness, eqContrast, eqSaturation)
    }
    @Published private(set) var abA: Double?
    @Published private(set) var abB: Double?

    private var loaderKey: String?
    /// 本次 load 是否走了资源代理、是否已试过直连兜底，
    /// 以及代理路径的失败原文（最终报错时与直连错误合并呈现）
    private var currentLoadUsedProxy = false
    private var triedDirectFallback = false
    private var proxyFailureRaw = ""
    /// 小窗直连条目切换（修复轮 16）：资源代理用自定义
    /// scheme（lvguo-media）打开的条目，系统小窗恒不可用
    /// （isPictureInPicturePossible 永不为真，手动 start
    /// 静默落空、自动小窗永不触发——真机「点小窗没反应、
    /// 不自动进小窗」的系统内核侧根因）。带头直链文件计划
    /// 改走带头直连条目（AVURLAssetHTTPHeaderFieldsKey）
    /// 后小窗才成为可能：自动画中画开启时在首个条目就绪
    /// 后静默切换一次；手动点小窗时按需切换、就绪后由
    /// 播放页接着启动。切换失败（直连打不开）回代理条目
    /// 继续播，小窗让位给播放。修复轮 17：回退后自动
    /// 不再重试（防起播后反复换条目），但下一次用户
    /// 手动点小窗时清掉回退标记、允许再试一次——签名
    /// 地址逐集掷骰子，上次打不开不代表这次打不开，
    /// 旧版「一次失败本链永久放弃」正是按钮永久发暗
    /// 的成因（诊断报告 §1.3）
    var pipAutoEnabled = false
    private var pipDirectSwapDone = false
    private(set) var pipSwapFellBack = false
    /// 手动小窗切直连的一次性就绪回调：直连条目
    /// readyToPlay 时消费一次
    private var pipDirectReadyHandler: (() -> Void)?

    /// 当前条目是否需要为小窗切直连：系统内核 + 本次经
    /// 资源代理打开 + 非播放列表文本计划 + 有直链地址 +
    /// 本链还没因切换失败回退过
    var pipNeedsDirectAsset: Bool {
        activeKernel == .avplayer && currentLoadUsedProxy
            && !pipSwapFellBack
            && currentRequest?.playlistText == nil
            && currentRequest?.url != nil
            // 带密钥解密条目绝不切直连：直连拿到的是
            // 密文，系统内核打不开；小窗沿用资源代理
            // 条目（自定义 scheme 小窗不可用是已知
            // 残余，播放优先于小窗）
            && !(currentRequest?.isCENCDecryptableRoute ?? false)
            // IP 字面量 https 直连必死于证书校验
            // （网飞猫配套）：不切直连，小窗沿用
            // 资源代理条目（同播放列表文本计划）
            && !IPLiteralTLS.isIPLiteralHTTPS(currentRequest?.url)
    }

    /// 手动小窗是否值得走「先准备再启动」（播放页分发
    /// 用）：需要切直连，或切换已在进行中（直连条目还
    /// 没就绪，等它就绪后补启动）
    var pipPreparationWorthwhile: Bool {
        pipNeedsDirectAsset
            || (pipDirectSwapDone && !pipSwapFellBack
                && activeKernel == .avplayer
                && currentRequest?.playlistText == nil
                && currentRequest?.url != nil)
    }
    /// 格式探针（直链计划）：结果供失败分类与失败页文案
    private var probeVerdict: MediaFormatProbe.Verdict?
    /// 探针结论对应的地址：probeVerdict 跨链内重
    /// 开保留、门控还可能改选别的变体，本地流挂
    /// 死定性要认「探的就是当前地址」才算流活着
    /// 的证据，不拿上一条线的 206 替这条线作证
    private var probeVerdictURL: String?
    private var activeProbe: MediaFormatProbe?
    /// 本次 load 是否由恢复阶梯触发：恢复链内的 load
    /// 不重置格式失败计数与定性（新签名地址每轮都不同，
    /// 不能靠地址变化判断是不是新的一轮用户播放）
    private var inRecoveryChain = false
    /// 「媒体损坏/格式不受支持」类失败已用掉的确认重取
    /// 次数（上限 1：确定性失败不进恢复阶梯风暴重试）
    private var formatFailureRetries = 0
    /// 本轮失败链中已确认的格式类定性（代理/直连任一
    /// 路径命中即成立，最终报错按格式类呈现）
    private var chainFormatFatal = false
    /// 双内核路由状态：当前活动内核与软件内核的请求
    /// （播放页据此换表面）；本链试过哪个内核、是否
    /// 已确认播成功并写过内核记忆，都在这里记账
    @Published private(set) var activeKernel: PlaybackKernel = .avplayer
    @Published private(set) var softwareRequest: PlaybackRequest?
    weak var softwareControl: SoftwareKernelControlling? {
        didSet {
            // 软件内核晚挂载/切内核时补应用音量均衡
            softwareControl?.kernelSetVolume(
                volumeNormalizeEnabled ? 0.8 : 1.0)
            // build263：新控制面按当前实际静音对齐
            // （影子期临时静音 / 正式 desiredMuted），
            // 不吃表面 attach 时的陈旧 prop
            softwareControl?.kernelSetMuted(effectiveMuted)
        }
    }
    /// 音量均衡开关镜像（播放页入页下发）
    private(set) var volumeNormalizeEnabled = false

    /// 音量均衡全内核生效：系统内核 AVPlayer 与
    /// 软件内核同设上限，关时恢复满音量
    func applyVolumeNormalize(_ enabled: Bool) {
        volumeNormalizeEnabled = enabled
        player.volume = enabled ? 0.8 : 1.0
        softwareControl?.kernelSetVolume(
            enabled ? 0.8 : 1.0)
    }
    private var triedSoftwareThisChain = false
    private var triedAVPlayerThisChain = false
    private var chainSuccessRecorded = false
    /// 已播完标记（2.2.12）：流到片尾是终局、位置
    /// 不再推进是正常状态——置位后三处停滞判定
    /// （进度回调内、独立看门狗、系统内核 tick）
    /// 全部跳过，不许把播完判成卡死。load() 与
    /// seek() 清零（重开/拖回后恢复判定）
    private var playbackEnded = false
    private var lastProgressCallbackAt = Date.distantPast
    // 软件内核可观测（修复轮 6）：状态日志去重、就绪
    // 时刻、首帧证据、未上屏标记、心跳节流；每次软件
    // 内核尝试（startSoftwareKernel）重置
    private var softwareLastStateName = ""
    private var softwareReadyAt: Date?
    private var softwareFirstFrameSeen = false
    /// 软件小窗活动期间（优化轮 ⑦）：帧走小窗旁路、
    /// 页内进度回调停摆，卡死/未上屏判定一律暂停；
    /// 小窗关闭时由 noteSoftwarePiPActivity 重置进度
    /// 基线，给恢复留出重新推进的宽限
    private var softwarePipActive = false
    /// 小窗旗的真实阻塞判定（2.2.16）：softwarePip
    /// Active 是桥经回调写下的旗，didStop 丢失/迟到
    /// 时会卡死为真——旧版三处自愈守卫（装载完成即
    /// 时复核、未上屏重挂、停滞看门狗）都直接吃这面
    /// 旗，旗一卡死自愈全灭：声音照响、画面永黑、卡
    /// 住也无人管。此后一律改问本判定：旗真且桥的
    /// 真实小窗会话（桥 isActive / 控制器
    /// isPictureInPictureActive）确实在跑才算阻塞；
    /// 旗真而会话不在跑（旗卡死）不阻塞，自愈照常。
    /// 控制面已注销（表面已拆）时同样不阻塞——自愈
    /// 侧的 presented 检查对 nil 控制面本就按未上屏
    /// 处理，重挂是空操作，不误伤
    private var softwarePipActuallyBlocking: Bool {
        guard softwarePipActive else { return false }
        return softwareControl?.kernelPiPActuallyActive()
            ?? false
    }
    private var softwareNotPresentedLogged = false
    /// 装载完成即时上屏复核已评标记（2.2.15）：每轮
    /// 软件装载只评一次，与 softwareNotPresentedLogged
    /// 同处（startSoftwareKernel）复位
    private var softwareImmediatePresentationChecked = false
    /// 软件表面重建代次（2.3.3，问题 2）：容器脱离
    /// window 时容器内重挂必然无效，须让 SwiftUI
    /// 拆除并重建整个表面；格子侧 SoftwarePlayerSurface
    /// 加 .id(softwareSurfaceEpoch)，代次一变即强制
    /// makeUIView 重建（新 coordinator、新容器、新
    /// attach）
    @Published private(set) var softwareSurfaceEpoch = 0
    /// 本装载已强制重建表面次数（2.3.3，问题 2）：
    /// 防 0.8 秒复核与 5 秒看门狗连锁重建，每装载
    /// 最多 1 次，load() 复位
    private var softwareSurfaceRebuildsThisLoad = 0
    /// 上次强制重建表面时刻（2.3.3，问题 2）：与
    /// 次数上限互为兜底，两次重建至少间隔 3 秒
    private var lastSoftwareSurfaceRebuildAt = Date.distantPast
    /// 离窗重建待确认标记（日记294）：离窗常是离开
    /// 推荐流的第一信号，闸门暂停紧随其后；立即重建
    /// 会新建会话在离窗状态自动播放、闸门暂停打在旧
    /// 会话上，新会话心跳未上屏照播。重建延迟确认，
    /// 期间意图消失即取消
    private var softwareSurfaceRebuildPending = false
    /// 未上屏首次检出时刻：重挂/重建后仍未上屏超
    /// 5 秒即暂停，禁止离窗有声无画长期播放
    private var softwareNotPresentedSince: Date?
    private var softwareLastHeartbeatAt = Date.distantPast
    /// 回环媒体代理（修复轮 7）：软件内核本次打开用的
    /// 注册 token，换打开/换内核时延迟注销（等旧表面
    /// 拆除，避免其在途回环请求先撞 404）
    private var softwareProxyToken: String?
    /// 缓冲首次越过 0 已记日记（每次软件内核尝试重置）
    private var softwareBufferedLogged = false
    /// 变体审计探针登记：审计探针自持、
    /// 原先无人登记，新一次 load 开始时统一 cancel，
    /// 避免恢复重开一轮就多挂一轮远端下载
    private var auditProbes: [MP4StructureProbe] = []
    /// 本地流门控决策后停探针的代次（日记 #555/
    /// #557）：取消在途探针还不够——探针结论送达
    /// 口在 decide 返回后会 startNextProbes 补探
    /// 队列里的下一组，队列也得认停。代次对不上
    /// 的新装载不受影响
    private var auditProbesStoppedGeneration: Int?
    /// 变体审计（修复轮 9）：本次 load 的审计目标是否
    /// 已覆盖所选地址——覆盖时格式探针完成回调不再
    /// 单独起结构探针（审计探针的完整结构行会落盘，
    /// 避免同一地址探两遍）
    private var auditCoversChosen = false
    /// 本次 load 经变体审计定性为「全部直链变体均
    /// 加密」：failNow 用如实文案（通用播放器无密钥
    /// 不可解），每次 load 开头重置、审计门控命中时置位
    private var allVariantsEncrypted = false
    private var itemStatusObservation: NSKeyValueObservation?
    private var presentationObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var notificationObservers: [NSObjectProtocol] = []
    private var timeObserver: Any?
    private var speedTick = 0

    init() {
        // 出声仲裁自登记（2.2.16）：弱引用，引擎释
        // 放后名册条目自动失效待清
        Self.registerForAudibleArbitration(self)
        player.automaticallyWaitsToMinimizeStalling = true
        timeControlObservation = player.observe(\AVPlayer.timeControlStatus, options: [.new]) { [weak self] player, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let playingNow = player.timeControlStatus == .playing
                if self.isPlaying != playingNow { self.isPlaying = playingNow }
                // 小窗里用户点播放（181）：系统直接拉起
                // player、intent 还停在暂停态——同步意图，
                // 否则看门狗/续播判据全按暂停处理
                if playingNow, self.pictureInPictureActive,
                   !self.intentToPlay, !self.externalPauseHold,
                   self.phase == .ready {
                    self.intentToPlay = true
                }
                let stalledNow = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                    && self.intentToPlay
                if self.isStalled != stalledNow { self.isStalled = stalledNow }
                if player.timeControlStatus == .paused,
                   self.intentToPlay,
                   player.currentItem?.status == .readyToPlay,
                   !self.recovering {
                    if self.externalPauseHold {
                        // 音频中断中（来电等）：绝不自愈顶掉
                    } else if self.pictureInPictureActive,
                              !self.playbackEnded {
                        // 小窗里用户点暂停（181）：player 被
                        // 系统直接停住、意图还真——落意图为
                        // 暂停并落历史，不自愈顶掉
                        self.intentToPlay = false
                        self.onPaused?(self.currentTime, self.duration)
                        DiaryStore.shared.add("小窗内暂停：按用户意图停住，不自愈顶掉")
                    } else {
                        // 非用户意图的暂停（系统回收等）：恢复播放
                        self.play()
                    }
                }
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            self.tick(time)
        }
        observeAudioSession()
    }

    /// 音频中断 + 路由变化观察（181，引擎级常驻，
    /// 双内核共用）：中断开始保持暂停（软件内核
    /// 主动停、系统内核系统已停），中断结束只看
    /// shouldResume 决定续播——旧版无 shouldResume
    /// 也按意图续播，来电挂断/别的 App 抢音频后
    /// 会自己出声；耳机拔出/蓝牙断开
    /// （oldDeviceUnavailable）落暂停意图，不自愈
    /// 顶掉、不外放续播
    private func observeAudioSession() {
        let center = NotificationCenter.default
        audioSessionObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[
                    AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(
                    rawValue: raw) else { return }
            switch type {
            case .began:
                // 中断开始系统已停用会话（build263）：
                // 激活标记如实清掉，续播 play() 补激活
                // 时才会真调 setActive 并留日记
                Self.audioSessionActivated = false
                self.wasPlayingBeforeInterruption =
                    self.intentToPlay && !self.didShutdown
                    && !self.loadRetired
                if self.wasPlayingBeforeInterruption {
                    self.externalPauseHold = true
                    // 软件内核系统不会替我们停：主动停
                    // 住但保留意图，等中断结束裁决
                    if self.activeKernel == .software {
                        self.softwareControl?.kernelPause()
                        self.isPlaying = false
                    }
                }
                DiaryStore.shared.add(
                    "音频中断开始（中断前\(self.intentToPlay ? "在播" : "未在播")，保持暂停）")
            case .ended:
                let optionsRaw = note.userInfo?[
                    AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(
                    rawValue: optionsRaw)
                let wasPlaying = self.wasPlayingBeforeInterruption
                self.wasPlayingBeforeInterruption = false
                self.externalPauseHold = false
                guard wasPlaying, self.intentToPlay,
                      !self.didShutdown, !self.loadRetired
                else {
                    DiaryStore.shared.add("音频中断结束：不续播")
                    return
                }
                if options.contains(.shouldResume) {
                    Self.activateAudioSession()
                    DiaryStore.shared.add(
                        "音频中断结束：系统建议续播，恢复播放")
                    self.play()
                } else {
                    // 无 shouldResume 不续播（181）：落
                    // 暂停意图+落历史，等用户点播
                    self.intentToPlay = false
                    self.isPlaying = false
                    self.onPaused?(self.currentTime, self.duration)
                    DiaryStore.shared.add(
                        "音频中断结束：系统未建议续播，保持暂停")
                }
            @unknown default:
                break
            }
        })
        audioSessionObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[
                    AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(
                    rawValue: raw),
                  reason == .oldDeviceUnavailable,
                  self.intentToPlay, !self.didShutdown,
                  !self.loadRetired else { return }
            // 耳机拔出/蓝牙断开（181）：落暂停意图，
            // 不自愈顶掉、不切外放续播
            DiaryStore.shared.add("音频路由变化：输出设备断开，保持暂停")
            self.pause()
        })
    }

    /// 外部用户播停同步（181）：软件小窗 setPlaying
    /// 等外部控件直接命令内核时同步意图——暂停落
    /// 意图防自愈顶掉，播放立意图防看门狗误判
    func noteExternalUserPlayState(_ playing: Bool) {
        if playing {
            externalPauseHold = false
            if phase == .ready { intentToPlay = true }
        } else if intentToPlay {
            intentToPlay = false
            isPlaying = false
            onPaused?(currentTime, duration)
        }
    }

    deinit {
        audioSessionObservers.forEach {
            NotificationCenter.default.removeObserver($0)
        }
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        // 观察者显式失效 + 资源代理关停（与 shutdown()
        // 同口径；小窗托管路径下页面先退出、引擎在托管
        // 释放时才走到这里，关停幂等不重复执行）
        itemStatusObservation?.invalidate()
        presentationObservation?.invalidate()
        timeControlObservation?.invalidate()
        resourceLoader.shutdown()
    }

    /// 播放页退出时的显式关停（修复轮 15，返回闪退
    /// 候选 3）：非小窗路径由 PlayerPage.onDisappear
    /// 调用——停播、卸下当前条目、失效全部 KVO、
    /// 关停资源代理，不再靠 @StateObject 的销毁顺序
    /// 兜底（三者同批销毁的窗口期正是 AVKit 脆弱组合）。
    /// 小窗进行中不调用（引擎由 PlaybackKeepAlive 托管）
    private var didShutdown = false
    /// 本引擎是否持有磁力会话（单会话串行在
    /// 协调器侧，本标记只管本引擎退出/切内容
    /// 时停不停任务：推荐流等其他引擎装载
    /// 非磁力内容不许误停播放页的磁力）
    private var magnetSessionOwned = false
    private var magnetTask: Task<Void, Never>?

    /// 磁力 prepare 在途（等元数据/片头，
    /// 1.0.4）：播放页 30 秒加载看门狗据此
    /// 让行——prepare 自带元数据 120 秒+
    /// 片头 240 秒上限并落定性失败，页级
    /// 通用看门狗 30 秒抢先落失败页会让
    /// 120 秒元数据上限永远等不到（#828）
    var magnetLoadInProgress: Bool {
        magnetTask != nil
            && MagnetPlaybackCoordinator.shared.isPreparing
    }

    /// 磁力计划装载：交协调器准备回环流，
    /// 就绪后以 isMagnetStream 请求重走 load
    /// 全流程（路由/看门狗/恢复链照常）；失败
    /// 落失败页带定性文案。代次守门：等待期
    /// 间用户切集/退出（loadGeneration 推进
    /// 或 didShutdown）迟到结果一律落空，
    /// 协调器侧任务由新装载/shutdown 停掉
    private func beginMagnetLoad(
        _ request: PlaybackRequest, generation: Int,
        autoplay: Bool, isSwitch: Bool
    ) {
        guard let magnetURL = request.url else { return }
        // 预热/影子装载（autoplay 假）不启动 BT：
        // 单会话串行下预热会抢走正在播的磁力
        // 会话，推荐流滑过磁力条目也不该 churn
        // 任务。正式激活 autoplay 装载时再 prepare
        guard autoplay else {
            phase = .idle
            DiaryStore.shared.add(
                "磁力计划：预热装载不启动 BT"
                    + "（正式播放时再边下边播）")
            return
        }
        let magnetURI = magnetURL.absoluteString
        magnetSessionOwned = true
        loadingMessage = "正在连接磁力节点…"
        phase = .loading
        DiaryStore.shared.add(
            "磁力计划：交 BT 引擎边下边播"
                + "（标题《\(request.title)》）")
        magnetTask?.cancel()
        magnetTask = Task { [weak self] in
            do {
                let info = try await MagnetPlaybackCoordinator
                    .shared.prepare(
                        magnetURI: magnetURI,
                        startPosition: request.startPosition,
                        expectedDuration:
                            request.expectedDuration,
                        progress: { text in
                            Task { @MainActor [weak self] in
                                guard let self,
                                      generation
                                          == self.loadGeneration,
                                      !self.didShutdown
                                else { return }
                                self.loadingMessage = text
                            }
                        })
                await MainActor.run { [weak self] in
                    guard let self,
                          generation == self.loadGeneration,
                          !self.didShutdown else { return }
                    var routed = request
                    routed.url = info.streamURL
                    routed.magnetURI = magnetURI
                    routed.isMagnetStream = true
                    routed.backupUrls = []
                    routed.playlistText = nil
                    routed.headers = [:]
                    routed.decryptionKeyHex = ""
                    routed.isLocal = false
                    routed.isLocalStreamAttempt = false
                    // 变体只留回环流一条：原变体是
                    // magnet 地址，清晰度菜单切过去
                    // 只会重开 BT 会话；磁力画质由
                    // 种子本身决定，无档可切
                    var variant = PlaybackVariant()
                    variant.quality = request.quality
                    variant.url = info.streamURL
                    variant.lineName = request.lineName
                    variant.siteId = request.siteId
                    variant.sourceId = request.sourceId
                    routed.variants = [variant]
                    self.magnetTask = nil
                    DiaryStore.shared.add(
                        "磁力计划：回环流就绪"
                            + "（\(info.fileName)），"
                            + "重装播放")
                    self.load(
                        routed, autoplay: autoplay,
                        isSwitch: isSwitch)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self,
                          generation == self.loadGeneration,
                          !self.didShutdown else { return }
                    if let magnetError = error
                        as? MagnetPlaybackError,
                       case .cancelled = magnetError {
                        return
                    }
                    self.magnetTask = nil
                    self.magnetSessionOwned = false
                    self.phase = .failed
                    self.failureText = error
                        .localizedDescription
                    DiaryStore.shared.add(
                        "磁力计划失败："
                            + error.localizedDescription)
                }
            }
        }
    }

    /// 播放页在场标记（2.2.13，缺陷 2）：播放页
    /// onAppear 置真、onDisappear（notePlayerPageExited）
    /// 置假；从未被播放页驱动的引擎（推荐流格子引擎
    /// 等）恒为真、行为不变。failNow 据此拦「页面已
    /// 退出后链在后台走完预算、把失败页落在一个没人
    /// 看的引擎上」（#36）
    private var playerPageAttached = true

    func shutdown() {
        guard !didShutdown else { return }
        didShutdown = true
        // 退出播放页停磁力任务（小窗托管不调
        // shutdown，磁力在小窗里继续边下边播；
        // 托管释放走本口时才停）
        magnetTask?.cancel()
        magnetTask = nil
        if magnetSessionOwned {
            magnetSessionOwned = false
            MagnetPlaybackCoordinator.shared.stop(
                reason: "退出播放页")
        }
        // 关停即推进代次+作废装载：迟到的播完/stall/
        // KVO/看门狗回调按旧代次一律落空，不许复活已
        // 退出页面（托管小窗路径不调 shutdown，不误杀；
        // 引擎被显式 load() 复用时在 load 入口清标记）
        loadGeneration += 1
        loadRetired = true
        // 切集影子随引擎关停释放（2.2.6 线 2）：赶在
        // 软件内核同步关停之前，待命层先拆
        releaseEpisodeShadow(reason: "引擎关停")
        // 软件内核同步关停（优化轮 ⑥）：旧版 shutdown
        // 只停系统内核，软件内核全靠视图拆除来停——
        // 拆除被小窗延迟时旧实例继续出声、与新实例
        // 叠成双声音。引擎关停即命令软件内核即时拆除
        if let control = softwareControl {
            DiaryStore.shared.add("播放引擎关停：同步关停软件内核")
            control.kernelStop()
            softwareControl = nil
        }
        softwareSessionGeneration = -1
        recoveryTask?.cancel()
        recoveryTask = nil
        retryTask?.cancel()
        retryTask = nil
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = nil
        hardwareDecodeBurstTask?.cancel()
        hardwareDecodeBurstTask = nil
        clearBackgroundHardwareDecodeSnapshot()
        intentToPlay = false
        player.pause()
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        presentationObservation?.invalidate()
        presentationObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        player.replaceCurrentItem(with: nil)
        if let loaderKey {
            resourceLoader.unregister(loaderKey)
            self.loaderKey = nil
        }
        resourceLoader.shutdown()
        DiaryStore.shared.add("播放引擎已关停（退出播放页）")
    }

    /// 当前装载是否已被外部释放（2.2.11）：推荐流
    /// 在播放页打开时作废本条装载、回来时据此整段
    /// 重新激活，而不是 resume 一个已作废的装载
    var isCurrentLoadRetired: Bool { loadRetired }

    /// 装载被外部释放（2.2.9）：推荐流影子释放等路
    /// 径丢弃当前装载时调用——这类终止既不走 load()
    /// （代次不变）也不走 shutdown()（引擎还要复
    /// 用），只 pause 的话首帧看门狗仍按原代次在 8
    /// 秒开火、恢复链「无剩余变体→重装同一计划」又
    /// 给同一引擎装上新看门狗，形成 8 秒一轮的自持
    /// 循环（2.2.8 真机三连，每轮真发网络请求、随
    /// 时可能与用户真实播放相撞）。作废面：置释放
    /// 标记（看门狗每拍自检、handleFailure 入口与
    /// 恢复链重装前都认它）+ 当场取消看门狗/恢复/
    /// 重试任务并复位恢复中标记。已释放时重复调用
    /// 直接返回，不重复记账；下一次 load() 复位标记
    func retireCurrentLoad(reason: String) {
        guard !loadRetired else { return }
        loadRetired = true
        // 装载被外部释放同样停磁力：释放后没人
        // 消费回环流，BT 任务继续下只抢带宽
        magnetTask?.cancel()
        magnetTask = nil
        if magnetSessionOwned {
            magnetSessionOwned = false
            MagnetPlaybackCoordinator.shared.stop(
                reason: "装载释放（\(reason)）")
        }
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = nil
        hardwareDecodeBurstTask?.cancel()
        hardwareDecodeBurstTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        retryTask?.cancel()
        retryTask = nil
        recovering = false
        clearBackgroundHardwareDecodeSnapshot()
        DiaryStore.shared.add(
            "装载已随释放作废（\(reason)）：看门狗与恢复链终止"
        )
    }

    /// 最近一次音频会话激活记录（修复轮 23 取证）：
    /// 软件内核小窗的启动请求日志引用它，回答「本
    /// App 何时调过 setActive(true)、成没成」——
    /// category/mode 只是配置，系统给不给 possible
    /// 还看会话是否真的激活过
    private(set) static var lastAudioSessionActivationNote: String?

    /// 音频会话是否已激活成功（2.3.3，问题 3）：init
    /// 只配 category、不激活；激活推迟到前台/起播，
    /// 失败时由 .active 回调补调
    private(set) static var audioSessionActivated = false
    /// 前台补激活已退避重试次数（2.3.3，问题 3；2.3.7
    /// 放宽到 3 次，R4）：成功清零，失败最多再退 3 次
    /// （1s/2s/4s）
    private static var audioSessionActivationRetries = 0

    /// 只配 category（2.3.3，问题 3）：启动时 App
    /// 尚未进入前台，后台态调 setActive(true) 会被系
    /// 统拒绝（#97：19:11:26 启动瞬间激活失败，随
    /// 后两次冷启动）。init 只调它，激活另走
    /// activateAudioSession()
    static func configureAudioSessionCategory() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback)
        } catch {
            DiaryStore.shared.add(
                "音频会话配置失败：setCategory(.playback"
                    + "/.moviePlayback)：\(error.localizedDescription)"
            )
        }
    }

    /// 只激活（2.3.3，问题 3）：返回是否成功；失败
    /// 记 NSError code/domain + pid + 前后台状态，
    /// 便于定性是后台拒绝、被抢占还是会话未释放
    @discardableResult
    static func activateAudioSession() -> Bool {
        let session = AVAudioSession.sharedInstance()
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let stamp = formatter.string(from: Date())
        do {
            try session.setActive(true)
            audioSessionActivated = true
            audioSessionActivationRetries = 0
            lastAudioSessionActivationNote =
                "\(stamp) setCategory(.playback/.moviePlayback)"
                + " + setActive(true) 成功"
            DiaryStore.shared.add(
                "音频会话已激活：setCategory(.playback"
                    + "/.moviePlayback) + setActive(true) 成功"
                    + "（\(stamp)）"
            )
            return true
        } catch {
            audioSessionActivated = false
            let nsError = error as NSError
            let stateText: String
            switch UIApplication.shared.applicationState {
            case .active: stateText = "active"
            case .inactive: stateText = "inactive"
            case .background: stateText = "background"
            @unknown default: stateText = "unknown"
            }
            lastAudioSessionActivationNote =
                "\(stamp) 激活失败：\(error.localizedDescription)"
            DiaryStore.shared.add(
                "音频会话激活失败：\(error.localizedDescription)"
                    + "（code=\(nsError.code) domain=\(nsError.domain)"
                    + " state=\(stateText)"
                    + " pid=\(ProcessInfo.processInfo.processIdentifier)"
                    + " \(stamp)）"
            )
            return false
        }
    }

    /// 起播补激活（build263 没声音修复）：load(autoplay)/
    /// play 入口统一调用——切集/影子接管旧版不补
    /// 激活，会话被中断/其他 App 停用后整段无声。
    /// 每次真调 setActive(true)（标记可能陈旧），
    /// 成功且此前已激活时不刷日记，失败/由未激活
    /// 转激活才落行
    @discardableResult
    static func ensureAudioSessionActive(reason: String) -> Bool {
        let wasActivated = audioSessionActivated
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            audioSessionActivated = true
            audioSessionActivationRetries = 0
            if !wasActivated {
                DiaryStore.shared.add(
                    "音频会话补激活：\(reason)"
                        + " setActive(true) 成功")
            }
            return true
        } catch {
            audioSessionActivated = false
            let nsError = error as NSError
            DiaryStore.shared.add(
                "音频会话补激活失败：\(reason)"
                    + " \(error.localizedDescription)"
                    + "（code=\(nsError.code)"
                    + " domain=\(nsError.domain)）")
            return false
        }
    }

    /// 整集预下闸刷新（build263 卡顿修复）：任一有
    /// 出声意图的引擎缓冲领先 <8 秒或 stalled，
    /// 整集预下暂停/不启动，与当前播放抢带宽的
    /// 后台整下先让路；缓冲已到片尾不算不足
    /// （近片尾领先天然 <8，正是该预下下一集时）。
    /// 2Hz 节流，状态变化才真正 suspend/resume
    private static var lastFullWarmGateRefreshAt =
        Date.distantPast
    static func refreshFullWarmGate(force: Bool = false) {
        let now = Date()
        guard force
            || now.timeIntervalSince(
                lastFullWarmGateRefreshAt) >= 0.5
        else { return }
        lastFullWarmGateRefreshAt = now
        audibleRegistry.removeAll { $0.engine == nil }
        let blocked = audibleRegistry.contains { box in
            guard let engine = box.engine,
                  engine.intentToPlay,
                  !engine.playbackEnded else { return false }
            if engine.isStalled { return true }
            let bufferedToEnd = engine.duration > 0
                && engine.bufferedPosition
                    >= engine.duration - 0.5
            return !bufferedToEnd
                && engine.bufferedLeadSeconds < 8
        }
        LocalFileServer.shared.setFullWarmSuspended(blocked)
    }

    /// 前台补激活（2.3.3，问题 3；2.3.7 放宽，R4）：
    /// scene 回 .active 后补调一次；仍失败则 1s/2s/4s
    /// 退避最多 3 次，且仅当前台态才重试，退后台不
    /// 空转。init 里不循环重试（后台态必败且拖慢启动）
    static func retryAudioSessionActivationIfNeeded() {
        guard !audioSessionActivated else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        if activateAudioSession() { return }
        guard audioSessionActivationRetries < 3 else { return }
        audioSessionActivationRetries += 1
        let delay: TimeInterval
        switch audioSessionActivationRetries {
        case 1: delay = 1
        case 2: delay = 2
        default: delay = 4
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            retryAudioSessionActivationIfNeeded()
        }
    }

    static func configureAudioSession() {
        configureAudioSessionCategory()
        activateAudioSession()
    }

    /// 播放后台恢复租约（2.3.7，R1）：音频在退后台
    /// 后断掉时系统会挂起 App，恢复链（看门狗/重建/
    /// 自愈）全是主队列任务、挂起时不执行——租约给
    /// 恢复留约 30 秒执行窗口。仿 DiaryBackgroundLease
    /// 的锁防重复 end；幂等开始（已有未结束租约时不
    /// 重复建）。只在有播放意图时开始；回前台/链终局/
    /// 用户暂停/到期时结束
    private final class PlaybackBackgroundLease {
        private let lock = NSLock()
        private var identifier: UIBackgroundTaskIdentifier = .invalid
        private var ended = false

        func start(named name: String) {
            lock.lock()
            let canStart = !ended && identifier == .invalid
            lock.unlock()
            guard canStart else { return }
            let id = UIApplication.shared.beginBackgroundTask(
                withName: name
            ) { [weak self] in
                guard let self else { return }
                DiaryStore.shared.add(
                    "后台播放恢复租约到期：后台时间被收回"
                )
                self.finish()
            }
            lock.lock()
            if ended {
                lock.unlock()
                if id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                }
                return
            }
            identifier = id
            lock.unlock()
        }

        func finish() {
            lock.lock()
            if ended {
                lock.unlock()
                return
            }
            ended = true
            let target = identifier
            identifier = .invalid
            lock.unlock()
            if target != .invalid {
                UIApplication.shared.endBackgroundTask(target)
            }
        }
    }

    // MARK: 加载

    /// loadKind：initial 首载 / switch 切集（超时按 swap_no_start 归因）
    func load(_ request: PlaybackRequest, autoplay: Bool = true, isSwitch: Bool = false) {
        // 显式新装载 = 复活许可：清关停标记并复活资源
        // 代理（shutdown 已推进代次，旧回调仍按旧代次
        // 落空）；loadRetired 在下方随新装载复位
        if didShutdown {
            didShutdown = false
            resourceLoader.revive()
        }
        // 全局单声音：autoplay 装载即宣告出声意图，
        // 就绪后会自行 play——装载当刻先停掉其他有
        // 出声意图的引擎，别等它出声了才仲裁（那时
        // 俩声音已叠上）。影子预热 autoplay:false
        // 不 claim、不误伤正在播的正式条
        if autoplay {
            claimAudibleFocus()
            // build263：装载起播补激活音频会话
            // （切集同口径，旧版只在进页时激活一次）
            Self.ensureAudioSessionActive(
                reason: isSwitch ? "切集装载" : "装载起播")
        }
        // 403 主机避让（起播口统一兜底）：所选主机
        // 近期实播 403 且有其他主机备用线路时直接
        // 以备用起播——推荐流影子/激活、详情页继续
        // 播放、切集全经此口；工厂组装处已先行避让
        // 的请求在此二次判定无副作用（备用主机不在
        // 记忆内）。本地文件无主机，天然跳过
        let request = request.applyingHost403Preference(
            logContext: "起播",
            excluding: chainTriedBackupURLs
        )
        loadGeneration += 1
        let generation = loadGeneration
        // 切集影子存废（2.2.6 线 2）：切集装载的目
        // 标既不是影子预开的那一集、也不是当前集本
        // 身（同集恢复/换内核不误伤影子——此处
        // currentRequest 还是装载前的当前集）时，影
        // 子立即释放走原路；命中影子的装载由各内核
        // 打开口消费。接管计量随每次装载复位，真接
        // 管时由打开口重新置位
        if isSwitch, shadowState != .none {
            let targetKey = Self.episodeShadowKey(for: request)
            let currentKey = currentRequest.map {
                Self.episodeShadowKey(for: $0)
            }
            if targetKey != shadowIdentityKey,
               targetKey != currentKey {
                releaseEpisodeShadow(reason: "切集目标变更")
            }
        }
        shadowTakeoverPending = false
        shadowTakeoverConfirmed = false
        shadowTakeoverStartedAt = nil
        // 上一轮的变体审计探针全部作废：
        // 它们自持且不随播放切换自动停，恢复重开一轮
        // 就多挂一轮远端下载，与播放器抢带宽
        for probe in auditProbes {
            probe.cancel()
        }
        auditProbes.removeAll()
        // 上一轮的恢复/重试取址任务一并作废（修复轮 14，
        // H6）：它们醒来会无条件 load 旧集，用户切集后
        // 被顶回去（串集）；recovering 同时复位，否则
        // 新集失败会被 handleFailure 的守门挡住无反应
        recoveryTask?.cancel()
        recoveryTask = nil
        retryTask?.cancel()
        retryTask = nil
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = nil
        hardwareDecodeBurstTask?.cancel()
        hardwareDecodeBurstTask = nil
        recovering = false
        // 软件会话代次失效（代次绑定修复）：新装载打
        // 开自己的软件会话前，旧会话的一切迟到回调
        // （失败/首帧/结束）都按过期处理
        softwareSessionGeneration = -1
        intentToPlay = autoplay
        externalPauseHold = false
        wasPlayingBeforeInterruption = false
        currentRequest = request
        pendingStartPosition = sanitizedSeconds(request.startPosition)
        // 残留 seek 状态随新装载作废（日记 311）：
        // 旧装载的 seek 超时/完成回调迟到时不许对
        // 新内容再发一记旧目标 seek 把位置拽走
        avSeekTarget = nil
        avSeekSerial += 1
        softwareSeekInFlight = false
        softwareSeekSerial += 1
        outroFired = false
        progressTick = 0
        // 时长/位置先行显示（该显示都显示）：计划
        // 声明时长与续播点先落界面，控件一进页就
        // 有总时长与进度，不等条目就绪后 tick 才填
        // （旧版加载期恒显 0:00 / 0:00）；真实时长
        // 到达后 tick/软件进度照常覆盖校正
        currentTime = pendingStartPosition
        duration = sanitizedSeconds(request.expectedDuration)
        bufferedPosition = 0
        // build263：新装载缓冲归零，整集预下立即让路
        Self.refreshFullWarmGate(force: true)
        presentationSize = .zero
        lastPosition = 0
        lastProgressAt = Date()
        resetStallLedger(position: pendingStartPosition)
        loadStartedAt = Date()
        loadWasSwitch = isSwitch
        timedOut = false
        // 起播阶段计时重置（2.2.2 线 C）：取址段在
        // 入口处结算——本 load 若由恢复链重取址而来
        // （inRecoveryChain 在入口仍为真），耗时 = 取
        // 址发起（scheduleRecovery 记录）到本 load 入
        // 口；冷启动/切集的取址在引擎外完成，记 -
        if inRecoveryChain, let resolveStarted = recoveryResolveStartedAt {
            stageResolveDurationMs = Int(
                loadStartedAt.timeIntervalSince(resolveStarted) * 1000
            )
        } else {
            stageResolveDurationMs = nil
        }
        recoveryResolveStartedAt = nil
        stageGateDecidedAt = nil
        stageKernelOpenAt = nil
        stageFirstFrameAt = nil
        startupTimingLogged = false
        firstFrameEvidenceSeen = false
        // 装载作废标记随新装载复位（2.2.9）：上一
        // 装载被外部释放不许毒到本次装载
        loadRetired = false
        failureText = ""
        lockedEpisode = nil
        if !inRecoveryChain {
            // 新的一次用户播放：格式失败计数、定性与
            // 探针结果全部重置；恢复链内的重开保留
            chainStartedAt = Date()
            // 恢复预算随新播放清零（2.2.6 线 5 修
            // 1）：旧版 load 从不清这两个计数，预热
            // 在后台把 6 次预算烧光后（预热失败走的
            // 是同一台引擎的恢复链），用户真正点播
            // 时首个失败直接撞 handleFailure 的耗尽
            // 分支、同秒落失败页（2.2.5 真机彻查坐
            // 实）。链内重开（inRecoveryChain）不经
            // 此块，链内计数不受影响
            recoveryAttempts = 0
            recoveryRefreshes = 0
            // 恢复链轮换/计时状态随链重置（2.2.5 线 A）
            chainExcludedVariantURLs.removeAll()
            chainSuspendedTotal = 0
            chainSuspendedSince = nil
            chainFailedVariantURLsByHost.removeAll()
            chainHTTP403Hosts.removeAll()
            chainTriedBackupURLs.removeAll()
            chainLastRecoveryRotated = false
            chainSkipRotationOnce = false
            chainReResolves = 0
            chainSameAddressWaits = 0
            decodeRebuildsThisChain = 0
            firstFrameTimeoutsThisChain = 0
            noSurfaceSuspensionLogged = false
            softwareSurfaceRebuildsThisLoad = 0
            chainDecodeStallEvidence = nil
            chainSawHTTP403 = false
            chainForceSoftwareDecode = false
            chainRecoverySteps = 0
            chainLocalFinalAskDone = false
            chainLocalStreamSoftwarePinned = false
            chainLocalStreamHangSeen = false
            chainLocalStreamAVDirectTried = false
            chainLocalStreamFinalAsks = 0
            // 切后台硬解快照随新链清除（日记 310/311）：
            // 新播放的新会话没跨过后台，旧快照不许毒
            // 到它（链内重开不经此块，快照保留）
            clearBackgroundHardwareDecodeSnapshot()
            // 后台标记按本链发起方式落定（2.2.17）：
            // autoplay 为假 = 后台预热/影子装载起链
            chainIsBackground = !autoplay
            formatFailureRetries = 0
            chainFormatFatal = false
            probeVerdict = nil
            probeVerdictURL = nil
            triedSoftwareThisChain = false
            triedAVPlayerThisChain = false
            chainSuccessRecorded = false
            // 小窗切直连记账随新播放重置（修复轮 16）
            pipDirectSwapDone = false
            pipSwapFellBack = false
            pipDirectReadyHandler = nil
        }
        inRecoveryChain = false
        // 新装载一律清除已播完标记（2.2.12）：链内
        // 重开也不许带着旧终局进新装载
        playbackEnded = false
        if !recovering {
            loadingMessage = "正在准备播放"
        }
        phase = .loading

        if let loaderKey {
            resourceLoader.unregister(loaderKey)
            self.loaderKey = nil
        }
        triedDirectFallback = false
        proxyFailureRaw = ""
        currentLoadUsedProxy = false
        allVariantsEncrypted = false
        DiaryStore.shared.add("播放计划：\(Self.planSummary(request))")
        // 磁力计划拦截（magnetagg type:"magnet"）：
        // url 是 magnet: 链接、播放器不认，先交
        // BT 协调器边下边播，片头就绪后以回环
        // 流地址重走 load（isMagnetStream 标记，
        // 不再进本分支）。拦截点放在装载状态
        // 全部复位之后：上一集的探针/恢复/影子
        // 已作废，phase 已落 loading，等待期间
        // 界面有加载文案而不是旧画面假死。
        // 非磁力新装载若本引擎此前持有磁力会话，
        // 停任务释放带宽（切集/换源即退出磁力）
        if request.isMagnetPlan {
            beginMagnetLoad(
                request, generation: generation,
                autoplay: autoplay, isSwitch: isSwitch)
            return
        }
        if !request.isMagnetStream, magnetSessionOwned {
            magnetSessionOwned = false
            MagnetPlaybackCoordinator.shared.stop(
                reason: "切换非磁力内容")
        }
        // 变体审计目标（修复轮 9）：本地文件不审计；
        // 其余计划把全部可播变体（含所选地址的隐含
        // 目标）列出来，所选地址被覆盖时格式探针不
        // 再单独起结构探针（见下方审计节）
        // HLS 播放列表不做变体审计：审计探的是 MP4
        // moov/加密条目，对 .m3u8 永远「未判定」，门控
        // 却要等探针往返才打开（日记 #373 网飞猫每轮
        // 恢复白等 0.3-2 秒，六轮叠加就是播放极卡）
        let isPlaylistURL = request.url?.pathExtension
            .lowercased() == "m3u8"
        // 磁力回环流不审计：探针的 Range 请求会
        // 登记成播放窗口、把 piece 优先拽去探针
        // 偏移，且回环地址探什么都是本地形态
        let auditTargets = request.isLocal || isPlaylistURL
            || request.isMagnetStream
            ? [] : Self.variantAuditTargets(for: request)
        auditCoversChosen = auditTargets.contains {
            $0.isSelected && $0.url != nil && $0.url == request.url
        }
        // 选流依据一行（修复轮 10）：与老版 Go 核心
        // nativePlaybackChoices 对照后的结论——默认
        // 规则一致（可播变体按画质降序、取最高，密钥
        // 随所选变体），差异只在老版另有「用户指定画
        // 质时过滤到该画质」一档，原生播放侧暂无此
        // 偏好项，默认路径两边等价
        if let selected = auditTargets.first(where: { $0.isSelected }) {
            DiaryStore.shared.add(
                "变体选择：#\(selected.number) \(selected.label)（与老版一致的选流规则：可播变体中画质最高）"
            )
        }
        // 直链计划：并发发一次 16 字节格式探针（不阻断
        // 播放），结果进日记；失败定性与失败页摘要用它
        activeProbe = nil
        if let url = request.url, request.playlistText == nil, !request.isLocal,
           !isPlaylistURL, !request.isMagnetStream,
           url.scheme == "http" || url.scheme == "https" {
            activeProbe = MediaFormatProbe.start(
                url: url, headers: request.headers, sourceId: request.sourceId
            ) { [weak self] verdict in
                guard let self, generation == self.loadGeneration else { return }
                if let verdict {
                    self.probeVerdict = verdict
                    self.probeVerdictURL = url.absoluteString
                    DiaryStore.shared.add(verdict.diaryLine)
                    // MP4 结构探针（修复轮 6）：解析 ftyp
                    // 品牌 / moov 位置 / 轨道编码，解释
                    // 系统内核 -12848 拒收的深层原因；
                    // 只记日记，不据此改路由。修复轮 9：
                    // 变体审计已覆盖所选地址时跳过（审计
                    // 探针会落同一份完整结构行，不重复探）
                    if verdict.container == "MP4", !self.auditCoversChosen,
                       let probeURL = request.url {
                        _ = MP4StructureProbe.start(
                            url: probeURL, headers: request.headers,
                            sourceId: request.sourceId
                        ) { [weak self] findings in
                            DiaryStore.shared.add(findings.line)
                            // codec 透传路由：hvc1/hev1 直走软件
                            guard let self,
                                  generation == self.loadGeneration
                            else { return }
                            self.routeHvc1ToSoftwareIfNeeded(
                                codec: findings.video?.codec,
                                generation: generation
                            )
                        }
                    }
                    // 探针晚于最终失败到达时，补进失败页
                    if self.phase == .failed,
                       !self.failureText.contains("格式探针") {
                        self.failureText += "\n\(verdict.pageLine)"
                    }
                    // 探针分流（只作首次定性：该来源没有
                    // 内核记忆、本链还没试过软件内核时）：
                    // 判定容器不受支持就不等系统内核失败，
                    // 直接切软件内核，省一轮注定失败的尝试
                    // 探针判定系统支持容器（#269）：记忆的
                    // 软件内核不覆盖探针结论——抖音 1440P
                    // MP4 被记忆路由进软件内核，FFmpeg 硬解
                    // 失败刷屏首帧超时；未就绪时切回系统
                    // 内核（带密钥除外，系统失败后
                    // 恢复链仍可回软件）
                    if verdict.support == .supported,
                       self.activeKernel == .software,
                       self.phase != .ready,
                       !self.triedAVPlayerThisChain,
                       // 来源记忆为软件时探针 MP4 判定不覆盖：
                       // 容器支持 != 编码（hvc1 等）系统能解
                       KernelMemoryStore.shared.kernel(for: request)
                           != .software,
                       let current = self.currentRequest,
                       current.decryptionKeyHex.isEmpty {
                        DiaryStore.shared.add(
                            "路由：探针判定 \(verdict.container) 系统内核支持，切系统内核（来源记忆非软件）"
                        )
                        var routed = current
                        if self.currentTime > 1 {
                            routed.startPosition = self.currentTime
                        }
                        self.installAVPlayer(routed, generation: generation)
                    }
                    if verdict.support == .unsupported,
                       self.activeKernel == .avplayer,
                       self.phase != .ready,
                       !self.triedSoftwareThisChain,
                       KernelMemoryStore.shared.kernel(for: request) == nil,
                       let current = self.currentRequest,
                       current.url != nil {
                        DiaryStore.shared.add(
                            "路由：探针判定 \(verdict.container) 不受系统内核支持，切软件内核"
                        )
                        var routed = current
                        if self.currentTime > 1 {
                            routed.startPosition = self.currentTime
                        }
                        self.startSoftwareKernel(routed, generation: generation)
                    }
                } else {
                    DiaryStore.shared.add("格式探针：失败（未拿到文件头）")
                }
            }
        }

        // 变体审计 + 明文优先（修复轮 9）：审计并发跑、
        // 逐变体落结论行；有多个不同直链地址时先门控
        // ——所选变体判定加密才改选明文变体（判定依
        // 据只有 stsd 条目类型这一通用容器事实，无
        // 任何来源/模块特判），全加密则如实失败。
        // 判定未明（探针失败/非 MP4）一律按原计划开，
        // 行为与旧版一致。
        if !auditTargets.isEmpty {
            let httpTargets = auditTargets.filter { Self.isHTTP($0.url) }
            let distinctURLs = Set(httpTargets.compactMap { $0.url?.absoluteString })
            let gateSelected = httpTargets.first(where: { $0.isSelected })
            if request.url != nil, distinctURLs.count >= 2, let gateSelected {
                loadingMessage = "正在检查可用变体"
                runVariantGate(
                    targets: auditTargets, selected: gateSelected,
                    request: request, generation: generation
                )
                return
            }
            if request.isLocalStreamAttempt {
                // 本地流没走门控（单档位、同档备用不
                // 进审计目标）时结构探针纯属后台日记，
                // 还和起播抢同一 CDN——与门控决策后停
                // 探针同一口径，直接不发；16 字节格式
                // 探针照常跑，流活着的证据靠它
                DiaryStore.shared.add(
                    "变体审计：本地流未走门控，不发后台"
                        + "结构探针（不与播放抢同一 CDN）"
                )
            } else {
                probeAllVariants(
                    targets: auditTargets, sourceId: request.sourceId,
                    generation: generation, completion: nil
                )
            }
        }
        openWithRouting(request, generation: generation)
    }

    /// hvc1/hev1 路由：结构探针/变体审计拿到视频
    /// codec 时，HEVC 条目系统内核常以 -11829/-12848
    /// 拒收——未就绪、未试软件、无密钥时直接切软件
    /// 并记负记忆（该来源记软件），不等系统内核先
    /// 失败一轮。已在软件/已就绪不动
    private func routeHvc1ToSoftwareIfNeeded(
        codec: String?, generation: Int
    ) {
        guard let codec, codec == "hvc1" || codec == "hev1",
              generation == loadGeneration, !didShutdown,
              activeKernel == .avplayer, phase != .ready,
              !triedSoftwareThisChain,
              let current = currentRequest, current.url != nil,
              current.decryptionKeyHex.isEmpty
        else { return }
        DiaryStore.shared.add(
            "路由：探针视频编码 \(codec)，直走软件内核并记来源记忆"
        )
        KernelMemoryStore.shared.record(.software, for: current)
        var routed = current
        if currentTime > 1 {
            routed.startPosition = currentTime
        }
        startSoftwareKernel(routed, generation: generation)
    }

    /// 双内核自动路由（178 定版一律自动，193 精简
    /// 删强制档）：带密钥远端直链优先系统内核本地
    /// 解密（失败回软件，见函数内）；有来源记忆先
    /// 用记忆的内核；没记忆先走系统内核，探针分流
    /// 与失败换内核在后续环节处理。只有播放列表文
    /// 本、没有地址的计划进不了软件内核（KSPlayer
    /// 需要真实地址），自然落系统内核。变体改选后
    /// 以最终打开的请求记账（currentRequest 在此统
    /// 一落定，内核记忆按它所属来源记）
    private func openWithRouting(_ request: PlaybackRequest, generation: Int) {
        currentRequest = request
        // 磁力回环流强制软件内核：种子多为 MKV/
        // AVI 等系统内核不认的容器，且回环服务
        // 器挂起等 piece 的形态 FFmpeg 更耐受；
        // 不记内核记忆（来源记忆是给站源流的，
        // 磁力每次都走本分支，不污染也不依赖）
        if request.isMagnetStream, request.url != nil {
            DiaryStore.shared.add(
                "路由：磁力回环流直走软件内核"
                    + "（FFmpeg 认 MKV 等容器）")
            startSoftwareKernel(request, generation: generation)
            return
        }
        // 本地流钉核优先于一切路由（日记 #555/
        // #557）：本链系统内核已静默挂死实证，恢复
        // 重载与终局询问拿回的新线都直走 FFmpeg，
        // 不再让新线先撞一轮 AVPlayer 挂死。本地流
        // 无密钥、必有直链地址，下面的 CENC/记忆分
        // 支本就轮不到它，这里只把顺序钉死
        if chainLocalStreamSoftwarePinned,
           request.isLocalStreamAttempt,
           request.url != nil {
            DiaryStore.shared.add(
                "路由：本地流本链已钉住软件内核"
                    + "（系统内核静默挂死实证），直走 FFmpeg"
            )
            startSoftwareKernel(request, generation: generation)
            return
        }
        // 红果优先系统播放器（2026-12-18 主人定）：
        // 带 CENC 密钥的远端直链先走系统内核，资源
        // 代理本地解密等长转明文喂 AVPlayer（见
        // CENCResourceDecryptor）；打开/首帧/播放
        // 失败由恢复链回软件内核带钥打开（密钥经
        // FFmpeg decryption_key 传入，见
        // SoftwarePlayerSurface.makeOptions）。优先
        // 级高于内核记忆——旧记忆多是「加密流只能
        // 软件」的历史结论，不许压过系统优先；只有
        // 本会话已实证解密路线不通（失败记忆）才
        // 直走软件，不再每集先撞一轮
        if request.isCENCDecryptableRoute {
            if CENCSystemFailureMemory.shouldBypassSystem(
                for: request
            ) {
                DiaryStore.shared.add(
                    "路由：计划自带密钥，本会话系统内核解密路线已实证不通（失败记忆期内），直走软件内核"
                )
                startSoftwareKernel(request, generation: generation)
            } else {
                DiaryStore.shared.add(
                    "路由：计划自带密钥，优先系统内核（资源代理本地解密转明文，失败回软件内核）"
                )
                installAVPlayer(request, generation: generation)
            }
            return
        }
        let hasKey = !request.decryptionKeyHex.isEmpty
            && request.url != nil && !request.isLocal
        if hasKey {
            // 带密钥但非直链文件（播放列表/本地）：
            // 本地解密路线不覆盖，照旧软件内核带钥
            DiaryStore.shared.add(
                "路由：计划自带密钥但非远端直链文件，走软件内核带钥打开"
            )
            startSoftwareKernel(request, generation: generation)
            return
        }
        let memoryKernel = KernelMemoryStore.shared.kernel(for: request)
        if let memoryKernel {
            DiaryStore.shared.add(
                "路由：来源已记住\(memoryKernel.displayName)，优先使用"
            )
        }
        if memoryKernel == .software, request.url != nil {
            startSoftwareKernel(request, generation: generation)
            return
        }
        installAVPlayer(request, generation: generation)
    }

    // MARK: 切集影子预开（2.2.6 线 2）

    /// 影子状态：无 / 预开中 / 首帧就绪可接管
    private enum EpisodeShadowState {
        case none
        case preparing
        case ready
    }

    private var shadowState: EpisodeShadowState = .none
    private var shadowKernel: PlaybackKernel = .avplayer
    /// 影子目标集的身份键（地址 + 播放列表文本）：
    /// 切集装载按它判命中，不含起始位置（同一集续播
    /// 点变化不该让影子作废，接管后由装载侧的起始
    /// 位置逻辑定seek）
    private var shadowIdentityKey = ""
    private var shadowEpisodeNumber = 0
    /// 软件内核影子：预开时已算好的路由结果（回环
    /// 代理地址）与代理 token——接管时整体转交正式
    /// 打开，不再重复注册；未接管释放时延迟注销
    private var shadowRoutedRequest: PlaybackRequest?
    private var shadowProxyToken: String?
    /// 系统内核影子：独立的静音 AVPlayer 持有预开
    /// 条目（暂停冻结、不上屏）；接管时只复用预热过
    /// 的资产新建条目，条目本身不跨播放器移交
    /// （232 切集闪退，见 adoptSystemShadowIfMatching）
    private var shadowPlayer: AVPlayer?
    private var shadowItem: AVPlayerItem?
    private var shadowLoaderKey: String?
    private var shadowUsedProxy = false
    private var shadowItemObservation: NSKeyValueObservation?
    /// 接管计量：装载侧消费影子时置 pending、表面真
    /// 提升影子层（软件）时经 noteShadowAdopted 置
    /// confirmed，两标记齐了才在就绪点落「切集影子
    /// 接管」日记，等待从本次装载起点计
    private var shadowTakeoverPending = false
    private var shadowTakeoverConfirmed = false
    private var shadowTakeoverStartedAt: Date?
    private var shadowMemoryObserver: NSObjectProtocol?
    /// 影子代次（2.2.7 修复 4）：每次预开与每次清
    /// 账各推一格，落定截止任务按它守门——影子已
    /// 换目标 / 接管 / 释放时，旧截止自动作废
    private var shadowGeneration = 0

    private static func episodeShadowKey(
        for request: PlaybackRequest
    ) -> String {
        (request.url?.absoluteString ?? "")
            + "\n" + (request.playlistText ?? "")
    }

    /// 下一集影子预开入口（播放页在当前集就绪、既有
    /// 预热——门控缓存 + 整集预下——之后调用）：只
    /// 为下一集建待命打开，按选核预测开到首帧就绪
    /// 即冻住。影子全程隔离：不写历史（无 onProgress
    /// 接线）、不启小窗/灵动岛（表面侧不接桥）、打
    /// 开失败只静默释放、绝不进正式恢复链；未就绪
    /// 或未命中时切集走原路，不许比现状更慢
    func prepareNextEpisodeShadow(
        request: PlaybackRequest, episodeNumber: Int
    ) {
        let key = Self.episodeShadowKey(for: request)
        if shadowState != .none {
            if shadowIdentityKey == key { return }
            releaseEpisodeShadow(reason: "换目标")
        }
        guard phase == .ready, !didShutdown else { return }
        // 218 切集闪退竞态：预取任务迟到时目标可能已是
        // 正在播的这一集（快速切集后旧任务醒来）——给
        // 当前集再预开一份解码器纯属叠内存/叠解码，
        // 短剧连续切集时多份 HEVC 解码叠加最像闪退链。
        // 当前集一律不预开
        if let current = currentRequest,
           Self.episodeShadowKey(for: current) == key {
            DiaryStore.shared.add(
                "切集影子预开跳过：目标已是当前集（预取迟到）")
            return
        }
        guard let kernel = predictedShadowKernel(for: request)
        else { return }
        shadowState = .preparing
        shadowKernel = kernel
        shadowIdentityKey = key
        shadowEpisodeNumber = episodeNumber
        shadowGeneration += 1
        let deadlineGeneration = shadowGeneration
        armShadowMemoryWarningRelease()
        switch kernel {
        case .software:
            guard activeKernel == .software,
                  let control = softwareControl else {
                resetShadowSlot()
                return
            }
            let routed = routeShadowForSoftwareKernel(request)
            shadowRoutedRequest = routed.request
            shadowProxyToken = routed.token
            control.kernelPrepareShadow(request: routed.request)
        case .avplayer:
            prepareSystemShadow(request: request)
        }
        armShadowSettleDeadline(generation: deadlineGeneration)
    }

    /// 影子落定截止（2.2.7 修复 4）：预开后 15 秒
    /// 仍未落定的影子按「预开超时」释放——旧版没
    /// 有截止，一个永不落定（不出首帧也不报失败）
    /// 的影子会一直挂着解码，直到换目标 / 接管 /
    /// 退页才被清掉，白占解码与网络。命中时影子
    /// 必然还停在 .preparing：已落定（.ready）走
    /// 接管或事件释放、已清账的代次已变，双守门
    /// 都不误伤
    private func armShadowSettleDeadline(generation: Int) {
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 15
        ) { [weak self] in
            guard let self,
                  generation == self.shadowGeneration,
                  self.shadowState == .preparing else { return }
            self.releaseEpisodeShadow(reason: "预开超时")
        }
    }

    /// 影子释放（引擎侧发起）：按内核拆掉待命打开并
    /// 落一行日记；无影子时无操作。表面侧先行拆掉
    /// 时走 noteShadowSurfaceGone，不经这里
    func releaseEpisodeShadow(reason: String) {
        guard shadowState != .none else { return }
        switch shadowKernel {
        case .software:
            softwareControl?.kernelReleaseShadow()
            if let token = shadowProxyToken {
                // 延迟注销与正式打开同口径：等影子层
                // 在途回环请求收尾，避免先撞 404
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 5
                ) {
                    LocalFileServer.shared
                        .unregisterMediaProxy(token: token)
                }
            }
        case .avplayer:
            shadowItemObservation?.invalidate()
            shadowItemObservation = nil
            shadowPlayer?.pause()
            shadowPlayer?.replaceCurrentItem(with: nil)
            if let key = shadowLoaderKey {
                resourceLoader.unregister(key)
            }
        }
        DiaryStore.shared.add("切集影子释放：\(reason)")
        resetShadowSlot()
    }

    /// 影子记账清空（不落日记、不通知表面）：释放与
    /// 接管消费共用。代次随清账推进（2.2.7 修复
    /// 4）：未及触发的落定截止就此作废
    private func resetShadowSlot() {
        shadowGeneration += 1
        shadowState = .none
        shadowIdentityKey = ""
        shadowRoutedRequest = nil
        shadowProxyToken = nil
        shadowPlayer = nil
        shadowItem = nil
        shadowLoaderKey = nil
        shadowUsedProxy = false
        shadowItemObservation = nil
        shadowTakeoverPending = false
        shadowTakeoverConfirmed = false
        shadowTakeoverStartedAt = nil
        disarmShadowMemoryWarningRelease()
    }

    /// 软件内核首帧就绪回告（表面影子层专用通道）：
    /// 只置就绪记账 + 落预开日记，不动 phase/进度
    func noteShadowReady() {
        guard shadowState == .preparing,
              shadowKernel == .software else { return }
        shadowState = .ready
        DiaryStore.shared.add(
            "切集影子预开：首帧就绪（第 \(shadowEpisodeNumber) 集）"
        )
    }

    /// 影子表面已自行拆除回告（表面拆除/切集目标变
    /// 更/影子打开失败，表面侧已停层）：引擎只清自
    /// 己这侧的记账与代理 token，不再反向调表面
    func noteShadowSurfaceGone(reason: String) {
        guard shadowState != .none,
              shadowKernel == .software else { return }
        if let token = shadowProxyToken {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                LocalFileServer.shared
                    .unregisterMediaProxy(token: token)
            }
        }
        DiaryStore.shared.add("切集影子释放：\(reason)")
        resetShadowSlot()
    }

    /// 影子接管确认（表面真提升影子层为主层时回
    /// 告）：与装载侧的消费标记合上，接管日记才落
    func noteShadowAdopted() {
        if shadowTakeoverPending {
            shadowTakeoverConfirmed = true
        }
    }

    /// 接管落定（两内核的就绪点共用）：消费标记齐
    /// 时落一行接管等待，等待从本次装载起点计
    private func noteShadowTakeoverCompletedIfNeeded() {
        guard shadowTakeoverPending,
              shadowTakeoverConfirmed else { return }
        shadowTakeoverPending = false
        shadowTakeoverConfirmed = false
        let waited = shadowTakeoverStartedAt.map {
            Int(Date().timeIntervalSince($0) * 1000)
        } ?? 0
        shadowTakeoverStartedAt = nil
        DiaryStore.shared.add(
            "切集影子接管：切换即播（等待 \(waited) 毫秒）"
        )
    }

    /// 影子选核预测：与 openWithRouting 同口径（带
    /// 密钥直链优先系统本地解密、失败记忆期内软件、
    /// 来源记忆优先、默认系统），只算不落副作用
    private func predictedShadowKernel(
        for request: PlaybackRequest
    ) -> PlaybackKernel? {
        if request.isCENCDecryptableRoute {
            return CENCSystemFailureMemory.shouldBypassSystem(
                for: request
            ) ? .software : .avplayer
        }
        let hasKey = !request.decryptionKeyHex.isEmpty
            && request.url != nil && !request.isLocal
        if hasKey { return .software }
        if let memory = KernelMemoryStore.shared
            .kernel(for: request) {
            if memory == .software {
                return request.url != nil ? .software : .avplayer
            }
            return .avplayer
        }
        return .avplayer
    }

    /// 影子预开的软件内核路由：与 startSoftwareKernel
    /// 同口径（远端直链走回环代理、本地/播放列表直
    /// 开），但不写路由日记、不动引擎状态，只回路由
    /// 后的请求与需托管的代理 token（密钥红线同主
    /// 路：只随请求进内核选项，绝不进日记）
    private func routeShadowForSoftwareKernel(
        _ request: PlaybackRequest
    ) -> (request: PlaybackRequest, token: String?) {
        var routed = request
        guard !request.isLocal, let url = request.url,
              url.scheme == "http" || url.scheme == "https",
              !url.path.lowercased().hasSuffix(".m3u8"),
              let proxy = LocalFileServer.shared
                .registerMediaProxy(
                    url: url, headers: request.headers,
                    sourceId: request.sourceId
                )
        else { return (request, nil) }
        routed.url = proxy.url
        routed.headers = [:]
        return (routed, proxy.token)
    }

    /// 系统内核影子预开：独立静音 AVPlayer 持有条目
    /// 异步装载到 readyToPlay（本仓系统内核的首帧证
    /// 据口径与此一致）即冻住待命；条目失败只静默
    /// 释放，不进 handleFailure
    private func prepareSystemShadow(request: PlaybackRequest) {
        guard let built = buildAsset(for: request) else {
            resetShadowSlot()
            return
        }
        let item = AVPlayerItem(asset: built.asset)
        let player = AVPlayer()
        player.isMuted = true
        shadowPlayer = player
        shadowItem = item
        shadowLoaderKey = built.loaderKey
        shadowUsedProxy = built.usedProxy
        shadowItemObservation = item.observe(
            \AVPlayerItem.status, options: [.new]
        ) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self,
                      self.shadowState == .preparing,
                      self.shadowKernel == .avplayer,
                      // 218：条目身份必须对上当前影子，换目标后
                      // 旧条目的迟到 KVO 不许把新影子误标就绪
                      // 或误释放
                      self.shadowItem === item
                else { return }
                switch item.status {
                case .readyToPlay:
                    self.shadowState = .ready
                    DiaryStore.shared.add(
                        "切集影子预开：首帧就绪"
                            + "（第 \(self.shadowEpisodeNumber) 集）"
                    )
                case .failed:
                    self.releaseEpisodeShadow(reason: "预开失败")
                default:
                    break
                }
            }
        }
        player.replaceCurrentItem(with: item)
    }

    /// 内存警告即释放影子：待命打开是最该让路的内存
    private func armShadowMemoryWarningRelease() {
        guard shadowMemoryObserver == nil else { return }
        shadowMemoryObserver = NotificationCenter.default
            .addObserver(
                forName: UIApplication
                    .didReceiveMemoryWarningNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                self?.releaseEpisodeShadow(reason: "内存警告")
            }
    }

    private func disarmShadowMemoryWarningRelease() {
        if let observer = shadowMemoryObserver {
            NotificationCenter.default.removeObserver(observer)
            shadowMemoryObserver = nil
        }
    }

    /// 资产构建（正式打开与系统内核影子预开共用）：
    /// 需要代理（带头 / 只有播放列表文本）时注册资
    /// 源代理并回传登记 key 与「用了代理」标记，调
    /// 用方各自记账；无地址可开时返回 nil
    private func buildAsset(
        for request: PlaybackRequest
    ) -> (asset: AVURLAsset, loaderKey: String?, usedProxy: Bool)? {
        // IP 字面量 https（网飞猫配套）：默认走资源
        // 代理由代理侧 IPLiteralTLS 放行证书；但日记
        // #373 实证代理分片被 -12881 拒收、136 前直连
        // 反而能播——代理失败记忆命中时不再强制代理，
        // 直连优先（直连再败由失败分支落软件内核）
        let ipLiteralHTTPS = IPLiteralTLS.isIPLiteralHTTPS(request.url)
        // 带密钥解密路线必须走资源代理（本地解密在
        // 代理层做）：无凭据头也强制代理，直连拿到
        // 的是密文、系统内核打不开
        let decryptable = request.isCENCDecryptableRoute
        let needsProxy = !request.headers.isEmpty
            || request.playlistText != nil
            || ipLiteralHTTPS
            || decryptable
        // 代理 -12881 失败记忆兜底：同来源/主机近期被
        // 代理拒收过且有直链地址时，直接带头直连，省掉
        // 先失败一轮；只有播放列表文本的计划没有直链可
        // 走，仍走代理（记忆 24 小时过期、代理成功即清，
        // 见 ProxyFailureMemoryStore）
        if needsProxy, request.playlistText == nil, !decryptable,
           let url = request.url, !request.isLocal,
           ProxyFailureMemoryStore.shouldSkipProxy(for: request) {
            DiaryStore.shared.add(
                "路由：该来源代理曾 -12881 失败，直接走直链+请求头"
            )
            var options: [String: Any] = [:]
            if !request.headers.isEmpty {
                options["AVURLAssetHTTPHeaderFieldsKey"] =
                    request.headers
            }
            return (AVURLAsset(url: url, options: options), nil, false)
        }
        if needsProxy, request.isPlayable {
            let key = resourceLoader.register(
                PlaybackResourceLoader.Entry(
                    baseURL: request.url,
                    headers: request.headers,
                    playlistText: request.playlistText,
                    decryptionKeyHex: decryptable
                        ? request.decryptionKeyHex : "",
                    sourceId: request.sourceId,
                    isLocalStreamAttempt:
                        request.isLocalStreamAttempt
                ), sourceId: request.sourceId
            )
            let assetURL: URL
            if let url = request.url {
                assetURL = PlaybackResourceLoader.assetURL(
                    key: key, original: url
                )
            } else {
                assetURL = PlaybackResourceLoader.textAssetURL(
                    key: key
                )
            }
            let asset = AVURLAsset(url: assetURL)
            asset.resourceLoader.setDelegate(
                resourceLoader,
                queue: DispatchQueue(label: "lvguo.playback.loader")
            )
            return (asset, key, true)
        } else if let url = request.url {
            return (AVURLAsset(url: url), nil, false)
        }
        return nil
    }

    // MARK: 变体审计与明文优先（修复轮 9）

    /// 一个审计目标：计划里的一个可播变体（或所选
    /// 地址不在变体表时的隐含目标）。number 是审计
    /// 行与改选行共用的序号（1 起，按计划顺序）。
    private struct VariantAuditTarget {
        var number: Int
        var label: String
        /// 画质（181）：门控改选按画质降序挑，不按
        /// 计划序号——序号靠前可能是低档，改选到
        /// 低档等于无故降画质
        var quality: Int = 0
        var url: URL?
        var playlistText: String?
        var headers: [String: String]
        var isSelected: Bool
        /// 该变体是否自带 CENC 密钥（只记有无，绝不记值）
        var hasKey: Bool
        /// 改选时 withVariant 的原材料；隐含目标为 nil
        var variant: PlaybackVariant?
    }

    /// 单个变体的加密定性：只来自结构探针的 stsd
    /// 条目类型（encv/enca 或加密盒）这一通用容器
    /// 事实；探不到、非 MP4、未解析出轨道一律
    /// unknown——unknown 永不当明文用，也不据此失败
    private enum VariantVerdict {
        case encrypted(scheme: String, hasDefaultKID: Bool)
        case plaintext
        case unknown(String)
    }

    private static func isHTTP(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// 计划 → 审计目标：变体表按原顺序编号；所选
    /// 地址不在表中（外层字段直给）时补一个隐含
    /// 目标占首位，保证所选变体永远有审计结论
    private static func variantAuditTargets(
        for request: PlaybackRequest
    ) -> [VariantAuditTarget] {
        var targets: [VariantAuditTarget] = []
        var represented = false
        for variant in request.variants where variant.isPlayable {
            let selected = request.url != nil && variant.url == request.url
            if selected { represented = true }
            targets.append(VariantAuditTarget(
                number: targets.count + 1,
                label: variant.label,
                quality: variant.quality,
                url: variant.url,
                playlistText: variant.playlistText,
                headers: variant.headers,
                isSelected: selected,
                hasKey: !variant.decryptionKeyHex.isEmpty,
                variant: variant
            ))
        }
        if let url = request.url, !represented {
            targets.insert(VariantAuditTarget(
                number: 0,
                label: request.quality > 0 ? "\(request.quality)P" : "默认",
                quality: request.quality,
                url: url,
                playlistText: nil,
                headers: request.headers,
                isSelected: true,
                hasKey: !request.decryptionKeyHex.isEmpty,
                variant: nil
            ), at: 0)
            for index in targets.indices {
                targets[index].number = index + 1
            }
        }
        return targets
    }

    /// 结构探针结论 → 变体定性
    private static func verdict(
        from findings: MP4StructureProbe.Findings?
    ) -> VariantVerdict {
        guard let findings else { return .unknown("探针失败") }
        guard findings.moovFound else {
            return .unknown(
                findings.failureNote.isEmpty ? "moov 未定位" : findings.failureNote
            )
        }
        if findings.encrypted {
            let scheme = findings.video?.scheme.isEmpty == false
                ? findings.video!.scheme
                : (findings.audio?.scheme ?? "")
            let kid = (findings.video?.hasDefaultKID ?? false)
                || (findings.audio?.hasDefaultKID ?? false)
            return .encrypted(scheme: scheme, hasDefaultKID: kid)
        }
        guard findings.video != nil || findings.audio != nil else {
            return .unknown("未解析出轨道")
        }
        return .plaintext
    }

    // MARK: 变体门控预热缓存（优化轮 2.2.1 线 C）

    /// 预热缓存条目：定性结论 + 写入时刻（TTL 判定）
    private struct VariantVerdictCacheEntry {
        var verdict: VariantVerdict
        var storedAt: Date
    }

    /// 门控结论缓存：变体 URL → 定性。详情页/推荐流
    /// 预解析出下一集计划后，播放页经 warmVariantGate
    /// 提前探完，切集 load 的门控直接命中、省掉探针
    /// 往返。只存确定性结论（加密/明文）：unknown 多
    /// 是探针瞬时失败，缓存它会把一次抖动放大成
    /// 5 分钟的误判窗口，且旧行为里 unknown 在每次
    /// load 都有机会被实探纠正——不因预热改变这一点
    private static var variantVerdictCache:
        [String: VariantVerdictCacheEntry] = [:]
    private static let variantVerdictCacheLock = NSLock()
    private static let variantVerdictCacheTTL: TimeInterval = 300
    private static let variantVerdictCacheLimit = 64
    /// 门控预热在途合并：同 URL 探针在飞时重复预热
    /// 直接跳过，不重复发多步 Range 抢连接
    private static var variantProbeInFlight: Set<String> = []
    /// 主机明文计数节流：一集多个同主机变体/重复探
    /// 针不许一次 load 就凑满 ≥3 阈值，每主机 60 秒
    /// 最多计一次，阈值代表跨集多次明文证据
    private static var hostPlaintextCountedAt: [String: Date] = [:]
    /// 主机明文记忆：同一 CDN 主机累计 ≥3 次明文
    /// 且从未见加密，后续集数门控不等探针先行打开
    /// （探针转后台回写）。抖音每集新签名 URL，
    /// 按 URL 缓存永远未命中，旧版每集都等结构探
    /// 针多步 Range 往返才打开；主机口径才跨集
    /// 生效。见过加密的主机永久不走此路，加密源
    /// 行为不变
    // 主机记忆落盘：纯内存时每次冷启动清零、首条必
    // 实等一轮结构探针；落盘后历史明文主机冷开直接
    // 免等（探针后台回写，判加密则永久退出免等）
    private static var hostPlaintextCount: [String: Int] =
        UserDefaults.standard.dictionary(
            forKey: "hostPlaintextCount"
        ) as? [String: Int] ?? [:]
    private static var hostEncryptedSeen: Set<String> = Set(
        UserDefaults.standard.stringArray(
            forKey: "hostEncryptedSeen"
        ) ?? []
    )

    private static func hostGateBypass(for url: URL?) -> Bool {
        guard let host = url?.host else { return false }
        variantVerdictCacheLock.lock()
        defer { variantVerdictCacheLock.unlock() }
        return (hostPlaintextCount[host] ?? 0) >= 3
            && !hostEncryptedSeen.contains(host)
    }

    /// 查缓存：过期即删并按未命中处理
    private static func cachedVariantVerdict(
        for urlString: String
    ) -> VariantVerdict? {
        variantVerdictCacheLock.lock()
        defer { variantVerdictCacheLock.unlock() }
        return cachedVariantVerdictLocked(for: urlString)
    }

    /// 同上，调用方已持 variantVerdictCacheLock 时用
    private static func cachedVariantVerdictLocked(
        for urlString: String
    ) -> VariantVerdict? {
        guard let entry = variantVerdictCache[urlString] else {
            return nil
        }
        if Date().timeIntervalSince(entry.storedAt)
            > variantVerdictCacheTTL {
            variantVerdictCache[urlString] = nil
            return nil
        }
        return entry.verdict
    }

    /// 写缓存：unknown 不入缓存（见缓存声明处注释）；
    /// 超过容量上限先清过期条目，仍满则淘汰最旧一条
    private static func storeVariantVerdict(
        _ verdict: VariantVerdict, for urlString: String
    ) {
        if case .unknown = verdict { return }
        variantVerdictCacheLock.lock()
        if let host = URL(string: urlString)?.host {
            switch verdict {
            case .plaintext:
                let now = Date()
                if let last = hostPlaintextCountedAt[host],
                   now.timeIntervalSince(last) < 60 {
                    // 同轮变体/重复探针不重复计数
                } else {
                    hostPlaintextCountedAt[host] = now
                    hostPlaintextCount[host, default: 0] += 1
                }
            case .encrypted:
                hostEncryptedSeen.insert(host)
                hostPlaintextCount[host] = 0
            case .unknown:
                break
            }
            if hostPlaintextCount.count > 128 {
                hostPlaintextCount = hostPlaintextCount.filter {
                    $0.value >= 3
                        || hostEncryptedSeen.contains($0.key)
                }
            }
            UserDefaults.standard.set(
                hostPlaintextCount, forKey: "hostPlaintextCount"
            )
            UserDefaults.standard.set(
                Array(hostEncryptedSeen),
                forKey: "hostEncryptedSeen"
            )
        }
        defer { variantVerdictCacheLock.unlock() }
        if variantVerdictCache[urlString] == nil,
           variantVerdictCache.count >= variantVerdictCacheLimit {
            let now = Date()
            variantVerdictCache = variantVerdictCache.filter {
                now.timeIntervalSince($0.value.storedAt)
                    <= variantVerdictCacheTTL
            }
            if variantVerdictCache.count
                >= variantVerdictCacheLimit,
               let oldest = variantVerdictCache.min(by: {
                   $0.value.storedAt < $1.value.storedAt
               }) {
                variantVerdictCache[oldest.key] = nil
            }
        }
        variantVerdictCache[urlString] = VariantVerdictCacheEntry(
            verdict: verdict, storedAt: Date()
        )
    }

    /// 门控预热（优化轮 2.2.1 线 C）：播放页在当前集
    /// 就绪后对下一集计划调用——按 load() 相同口径构
    /// 建审计目标（本地文件不审计、目标构建共用
    /// variantAuditTargets，不另抄一份），对未缓存/
    /// 已过期的直链变体提前发结构探针回写缓存，切集
    /// 时门控直接命中。全程异步、失败静默（探针失败
    /// 只得出 unknown、不入缓存，切集时照旧实探）
    static func warmVariantGate(for request: PlaybackRequest) {
        // 磁力计划/回环流不预热探针：magnet 地址
        // 探不了，回环流探针会扰动 piece 窗口
        guard !request.isLocal, !request.isMagnetStream,
              !request.isMagnetPlan else { return }
        let targets = variantAuditTargets(for: request)
        var firstByURL: [String: VariantAuditTarget] = [:]
        for target in targets where isHTTP(target.url) {
            let key = target.url!.absoluteString
            if firstByURL[key] == nil { firstByURL[key] = target }
        }
        let total = firstByURL.count
        guard total > 0 else { return }
        // 查 + 占位同一临界区，防并发预热双探同 URL
        variantVerdictCacheLock.lock()
        let pending = firstByURL.filter {
            cachedVariantVerdictLocked(for: $0.key) == nil
                && !variantProbeInFlight.contains($0.key)
        }
        // 预热探针限 2 个（首条无感播放）：所选变体
        // 优先、其余按序号，剩下的切集 load 时门控
        // 实探补齐——预热本是后台活，不许一排探针
        // 和当前播放抢带宽
        // 403 主机跳过预热探针：已知被拒主机不再发探
        // 针抢带宽，也不刷新其 403 记忆 TTL
        let warmable = pending.values.filter {
            !Host403MemoryStore.isBlocked(host: $0.url?.host)
        }
        let orderedPending = warmable.sorted {
            ($0.isSelected ? 0 : 1, $0.number)
                < ($1.isSelected ? 0 : 1, $1.number)
        }.prefix(2)
        let jobs: [(key: String, target: VariantAuditTarget, url: URL)] =
            orderedPending.compactMap { target in
                guard let url = target.url else { return nil }
                return (
                    key: url.absoluteString,
                    target: target, url: url
                )
            }
        for job in jobs { variantProbeInFlight.insert(job.key) }
        variantVerdictCacheLock.unlock()
        guard !jobs.isEmpty else {
            DiaryStore.shared.add(
                "变体门控预热完成：\(request.title)（探 \(total) 个变体，0 个新探）"
            )
            return
        }
        let counterLock = NSLock()
        var remaining = jobs.count
        for job in jobs {
            _ = MP4StructureProbe.start(
                url: job.url, headers: job.target.headers,
                sourceId: request.sourceId
            ) { findings in
                variantVerdictCacheLock.lock()
                variantProbeInFlight.remove(job.key)
                variantVerdictCacheLock.unlock()
                // 后台预热探针不记/不刷新 403 TTL：预热
                // 403 只说明该变体此刻被拒，TTL 只由实播
                // 403 记账（handleFailure/审计实探）
                storeVariantVerdict(
                    verdict(from: findings), for: job.key
                )
                counterLock.lock()
                remaining -= 1
                let done = remaining == 0
                counterLock.unlock()
                if done {
                    DiaryStore.shared.add(
                        "变体门控预热完成：\(request.title)（探 \(total) 个变体，\(jobs.count) 个新探）"
                    )
                }
            }
        }
    }

    /// 审计结论一行：序号、标注、主机 → 加密/明文/未判定
    private static func variantAuditLine(
        target: VariantAuditTarget, verdict: VariantVerdict,
        findings: MP4StructureProbe.Findings?
    ) -> String {
        var head = "变体审计：#\(target.number) \(target.label)"
        if target.isSelected { head += "（当前所选）" }
        if let host = target.url?.host { head += " @\(host)" }
        var tracks: [String] = []
        if let video = findings?.video { tracks.append("视频 \(video.codec)") }
        if let audio = findings?.audio { tracks.append("音频 \(audio.codec)") }
        switch verdict {
        case .encrypted(let scheme, let hasDefaultKID):
            if !scheme.isEmpty { tracks.append("方案 \(scheme)") }
            tracks.append(hasDefaultKID ? "默认 KID 有" : "默认 KID 无")
            // 密钥只记存在性（修复轮 10 红线）
            if target.hasKey { tracks.append("计划自带密钥：有") }
            return "\(head) → 加密（\(tracks.joined(separator: " · "))）"
        case .plaintext:
            return "\(head) → 明文（\(tracks.joined(separator: " · "))）"
        case .unknown(let note):
            return "\(head) → 未判定（\(note)）"
        }
    }

    /// 探全部审计目标（同地址去重、并发），每个目标
    /// 一行审计日记；所选目标额外落完整结构行（与
    /// 旧版单探针同样的细节量）。completion 在全部
    /// 直链目标有结论时回调（序号 → 定性）；探针
    /// 结论都经主队列送达，计数无竞态。命中预热缓存
    /// 的地址不发探针、结论经主队列直接送达，
    /// completion 第二参报告本次结论是否全部来自
    /// 缓存；实探结论回写缓存供后续命中
    private func probeAllVariants(
        targets: [VariantAuditTarget], sourceId: String, generation: Int,
        onTargetVerdict: ((VariantAuditTarget, VariantVerdict) -> Void)? = nil,
        completion: (([Int: VariantVerdict], Bool) -> Void)?
    ) {
        for target in targets where target.url == nil {
            DiaryStore.shared.add(
                "变体审计：#\(target.number) \(target.label)"
                + (target.isSelected ? "（当前所选）" : "")
                + " → 播放列表文本（不做盒子探针）"
            )
        }
        let urlTargets = targets.filter { Self.isHTTP($0.url) }
        for target in targets where target.url != nil && !Self.isHTTP(target.url) {
            DiaryStore.shared.add(
                "变体审计：#\(target.number) \(target.label)"
                + (target.isSelected ? "（当前所选）" : "")
                + " → 未判定（地址非 http(s)）"
            )
        }
        guard !urlTargets.isEmpty else {
            completion?([:], true)
            return
        }
        var byURL: [String: [VariantAuditTarget]] = [:]
        for target in urlTargets {
            byURL[target.url!.absoluteString, default: []].append(target)
        }
        var verdicts: [Int: VariantVerdict] = [:]
        var remaining = byURL.count
        var allFromCache = true
        // 结论送达统一口（缓存命中与实探共用）：记账、
        // 快速决策回调、审计日记的顺序与旧版实探路径
        // 完全一致；缓存命中的组没有 findings，审计行
        // 不带轨道明细、所选组也不再补完整结构行
        let deliver: (
            [VariantAuditTarget], VariantVerdict,
            MP4StructureProbe.Findings?
        ) -> Void = { [weak self] group, verdict, findings in
            guard let self else { return }
            for target in group {
                verdicts[target.number] = verdict
                onTargetVerdict?(target, verdict)
            }
            if generation == self.loadGeneration {
                // codec 透传路由：所选变体 hvc1/hev1 直走软件
                if group.contains(where: { $0.isSelected }) {
                    self.routeHvc1ToSoftwareIfNeeded(
                        codec: findings?.video?.codec,
                        generation: generation
                    )
                }
                for target in group {
                    DiaryStore.shared.add(Self.variantAuditLine(
                        target: target, verdict: verdict, findings: findings
                    ))
                }
                if let findings,
                   group.contains(where: { $0.isSelected }) {
                    DiaryStore.shared.add(findings.line)
                }
            }
            remaining -= 1
            if remaining == 0 {
                self.auditProbes.removeAll()
                completion?(verdicts, allFromCache)
            }
        }
        // 探针并发限 2（首条无感播放）：所选变体组
        // 先探、其余排队，探完一个补一个——旧版全部
        // 变体探针并发齐发，和首条起播抢带宽/连接；
        // 门控快速决策只等所选结论，其余本就是后台
        // 审计，排队不拖决策。缓存命中/链内 403 跳
        // 过不占探针名额，照常异步送达
        var probeQueue: [([VariantAuditTarget], URL)] = []
        let orderedGroups = byURL.values.sorted { a, b in
            let aSel = a.contains { $0.isSelected }
            let bSel = b.contains { $0.isSelected }
            if aSel != bSel { return aSel }
            return (a.first?.number ?? 0) < (b.first?.number ?? 0)
        }
        for group in orderedGroups {
            guard let first = group.first, let url = first.url else { continue }
            // 链内探针经济（2.2.10）：该主机在本链已
            // 被实播 403 判死（chainHTTP403Hosts）时，
            // 盒头探针必然再吃一遍 403、结论也只会是
            // 未判定——跳过实探，按未判定经同一送达
            // 口送回（审计行写明跳过原因，与 403 探
            // 针的实际结论口径一致）。只认本链判死
            // 集：新链 load 已清集，正常首开的探针
            // 语义分毫不动；跳过结论不入静态结论缓
            // 存（与「未判定不入缓存」的既有口径一
            // 致）。代理对正常首开的重试语义不在此列
            if Host403MemoryStore.isBlocked(host: url.host) {
                DispatchQueue.main.async {
                    deliver(
                        group,
                        .unknown("主机在 403 记忆期内，跳过探针"),
                        nil
                    )
                }
                continue
            }
            if let host = url.host,
               chainHTTP403Hosts.contains(host) {
                DispatchQueue.main.async {
                    deliver(
                        group,
                        .unknown("链内同主机已 403，跳过重复探针"),
                        nil
                    )
                }
                continue
            }
            if let cached = Self.cachedVariantVerdict(
                for: url.absoluteString
            ) {
                // 命中预热缓存：不发探针，结论经主队列
                // 异步送达（与实探同一时序口径，调用方
                // 的防重入/代次守卫照常生效）
                DispatchQueue.main.async {
                    deliver(group, cached, nil)
                }
                continue
            }
            allFromCache = false
            probeQueue.append((group, url))
        }
        var probesInFlight = 0
        func startNextProbes() {
            // 本地流门控已决策停探针（见 runVariantGate
            // 的 decide）：队列里排着的组也不许再起——
            // 结论送达口是 decide 返回后才调到这里的，
            // 只取消在途探针拦不住补探
            if auditProbesStoppedGeneration == generation {
                probeQueue.removeAll()
                return
            }
            while probesInFlight < 2, !probeQueue.isEmpty {
                let (group, url) = probeQueue.removeFirst()
                guard let first = group.first else { continue }
                probesInFlight += 1
                let probe = MP4StructureProbe.start(
                    url: url, headers: first.headers,
                    sourceId: sourceId
                ) { findings in
                    // 探针实测 403 记主机记忆（首条无感
                    // 播放）：后续起播/预解析直接避让该
                    // 主机切备用，不再先撞一轮
                    if findings.httpStatus == 403 {
                        Host403MemoryStore.record(host: url.host)
                    }
                    let verdict = Self.verdict(from: findings)
                    Self.storeVariantVerdict(
                        verdict, for: url.absoluteString
                    )
                    probesInFlight -= 1
                    deliver(group, verdict, findings)
                    startNextProbes()
                }
                // 探针自持至结论送达（见
                // MP4StructureProbe.start）；引擎另登记
                // 一份，新一次 load 时统一作废
                auditProbes.append(probe)
            }
        }
        startNextProbes()
    }

    /// 明文优先门控（优化轮改快速决策）：探针并发跑，
    /// 但不再等全部探完——所选变体的结论一到且无须
    /// 找替代（明文/未判定/自带密钥）就立即打开，其
    /// 余变体的审计转后台只落日记；只有所选加密且无
    /// 密钥时才等齐结论找明文/带钥替代。整体上限 4
    /// 秒：到时按已得结论处理。决策规则——所选变体
    /// 明文/未判定 → 按原计划打开；所选加密且有明文
    /// 变体 → 改选序号最靠前的明文变体；全部直链变
    /// 体均加密且无播放列表变体兜底 → 如实失败（不
    /// 进恢复阶梯：重取地址只会再拿到同一批加密变
    /// 体）。迟到的结论只落审计行、不再改选。
    /// 修复轮 10 的优先级调整：所选变体自带密钥时
    /// 排在明文优先之前（不改选，路由层固定软件内
    /// 核带钥打开）；所选无密钥、无明文时再改选自
    /// 带密钥的加密变体；「全部加密不可解」只在无
    /// 任何变体带密钥时成立。2.2.14 根因 1：hasKey
    /// 时不等所选探针结论——探针发出后立即按原计
    /// 划打开，结论只落后台审计（见函数尾）
    private func runVariantGate(
        targets: [VariantAuditTarget], selected: VariantAuditTarget,
        request: PlaybackRequest, generation: Int
    ) {
        // 预热全命中留痕（优化轮 2.2.1 线 C）：本次门控
        // 参与决策的全部直链变体在缓存里都有新鲜结论
        // 时记一行——决策仍走下面的探针/缓存统一送达
        // 口，evaluate/decide 规则与未预热时完全一致，
        // 只是省掉网络往返
        let gateHTTPURLs = Set(
            targets.filter { Self.isHTTP($0.url) }
                .compactMap { $0.url?.absoluteString }
        )
        if !gateHTTPURLs.isEmpty,
           gateHTTPURLs.allSatisfy({
               Self.cachedVariantVerdict(for: $0) != nil
           }) {
            DiaryStore.shared.add("变体门控命中预热缓存（切集）")
        }
        var decided = false
        let decide: (PlaybackRequest?, Bool) -> Void = { [weak self] finalRequest, allEncrypted in
            guard let self, !decided,
                  generation == self.loadGeneration else { return }
            decided = true
            // 门控决策点（2.2.2 线 C 起播计时）：快速
            // 决策与等齐结论最终都经此收口
            self.stageGateDecidedAt = Date()
            // 本地流决策后停结构探针（日记 #555/
            // #557）：旧版其余审计转后台继续多步
            // Range 步进，和播放器抢同一 CDN 的连接
            // 与带宽——腾讯挂死现场探针在后台续跑，
            // 是不是帮凶说不清，但决策已定、结论只剩
            // 日记价值，不值得让它和起播同抢一条线。
            // 只限本地流：红果等原生源的后台审计还
            // 担着结论缓存回写与 hvc1 路由，行为不
            // 动。取消在途 + 记停探代次拦队列补探，
            // 迟到结论随 cancel 不回调
            if request.isLocalStreamAttempt {
                self.auditProbesStoppedGeneration = generation
                if !self.auditProbes.isEmpty {
                    DiaryStore.shared.add(
                        "变体审计：本地流门控已决策，停掉其余"
                            + "结构探针（在途取消、队列不再补探，"
                            + "不与播放抢同一 CDN）"
                    )
                }
                for probe in self.auditProbes {
                    probe.cancel()
                }
                self.auditProbes.removeAll()
            }
            if allEncrypted {
                self.allVariantsEncrypted = true
                let count = targets.filter { Self.isHTTP($0.url) }.count
                DiaryStore.shared.add(
                    "变体审计：全部 \(count) 个直链变体均为加密流（encv/enca），通用播放器无密钥不可解"
                )
                self.failNow(reason: "open_exception", raw: "")
                return
            }
            self.openWithRouting(finalRequest ?? request, generation: generation)
        }
        var collected: [Int: VariantVerdict] = [:]
        let evaluate: ([Int: VariantVerdict]) -> Void = { [weak self] verdicts in
            guard let self, !decided else { return }
            guard case .encrypted = verdicts[selected.number] ?? .unknown("") else {
                decide(nil, false)
                return
            }
            // 所选变体自带密钥：不改选，按原计划打开
            // ——路由层优先系统内核本地解密、失败回
            // 软件内核带钥。等齐结论的明文改选只服务
            // 所选无密钥；带密钥时明文优先只认缓存
            // 结论（见函数尾），不为找明文等探针
            if selected.hasKey {
                decide(nil, false)
                return
            }
            let urlTargets = targets.filter { Self.isHTTP($0.url) }
            // 改选按画质降序（181）：同画质再按序号
            let plaintext = urlTargets
                .sorted(by: {
                    $0.quality != $1.quality
                        ? $0.quality > $1.quality
                        : $0.number < $1.number
                })
                .first { target in
                    if case .plaintext = verdicts[target.number] ?? .unknown("") {
                        return true
                    }
                    return false
                }
            if let plaintext, let variant = plaintext.variant {
                DiaryStore.shared.add(
                    "变体 #\(selected.number) \(selected.label) 为加密流，改选明文变体 #\(plaintext.number) \(plaintext.label)"
                )
                var switched = request.withVariant(variant)
                // 明文改选剥密钥（同缓存改选口径）：
                // 变体自带密钥不许把明文拖回解密路线
                switched.decryptionKeyHex = ""
                if self.currentTime > 1 {
                    switched.startPosition = self.currentTime
                }
                decide(switched, false)
                return
            }
            // 无明文变体时再退一步：改选自带密钥的
            // 加密变体（软件内核带钥打开）
            let keyed = urlTargets
                .sorted(by: {
                    $0.quality != $1.quality
                        ? $0.quality > $1.quality
                        : $0.number < $1.number
                })
                .first { target in
                    guard target.hasKey, target.variant != nil else {
                        return false
                    }
                    if case .encrypted = verdicts[target.number] ?? .unknown("") {
                        return true
                    }
                    return false
                }
            if let keyed, let variant = keyed.variant {
                DiaryStore.shared.add(
                    "变体 #\(selected.number) \(selected.label) 为加密流且无自带密钥，改选自带密钥的变体 #\(keyed.number) \(keyed.label)"
                )
                var switched = request.withVariant(variant)
                if self.currentTime > 1 {
                    switched.startPosition = self.currentTime
                }
                decide(switched, false)
                return
            }
            let hasPlaylistFallback = targets.contains {
                $0.url == nil && $0.playlistText != nil
            }
            let allEncrypted = urlTargets.allSatisfy { target in
                if case .encrypted = verdicts[target.number] ?? .unknown("") {
                    return true
                }
                return false
            }
            // 全部加密「不可解」的定性只在没有任何
            // 变体自带密钥时成立
            let anyKeyed = urlTargets.contains { $0.hasKey }
            decide(nil, allEncrypted && !anyKeyed && !hasPlaylistFallback)
        }
        // 整体上限 4 秒：到时按已得结论处理（未判定
        // 的变体在 evaluate 里按未判定走，与旧超时口径
        // 一致，但不再干等全部探针探完）
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, generation == self.loadGeneration,
                  !decided else { return }
            DiaryStore.shared.add("变体审计：检查超时，按已得结论处理")
            evaluate(collected)
        }
        probeAllVariants(
            targets: targets, sourceId: request.sourceId,
            generation: generation,
            onTargetVerdict: { [weak self] target, verdict in
                guard let self, generation == self.loadGeneration,
                      !decided else { return }
                collected[target.number] = verdict
                guard target.isSelected else { return }
                // 所选变体已判定且无须找替代（明文 /
                // 未判定 / 自带密钥）→ 立即打开；其余
                // 变体的审计继续在后台跑完、只落日记
                if case .encrypted = verdict, !selected.hasKey {
                    return
                }
                DiaryStore.shared.add(
                    "变体审计：所选变体已判定，先行打开（其余审计转后台）"
                )
                decide(nil, false)
            },
            completion: { [weak self] verdicts, _ in
                guard let self, !decided else { return }
                evaluate(verdicts)
            }
        )
        // 所选变体自带密钥先行打开（2.2.14，根因 1）：
        // hasKey 时 evaluate 的每条结论分支都收敛到
        // 同一决策——明文/未判定直接打开、加密也因
        // 自带密钥按原计划打开（decide(nil, false)），
        // 等探针纯属白等（推荐流冷起播实测门控长尾
        // 2–3 秒、全在这道等待上，影子预开同样被它
        // 拖住）。探针已在上面并发发出，这里立即决
        // 策打开；探针照常跑完，审计日记与结论缓存
        // 回写都在 probeAllVariants 的送达口内独立
        // 完成、不受 decided 影响（与既有「先行打
        // 开、其余审计转后台」同一口径）。其余依赖
        // 探针结论的分支语义不变：403 定性走实播失
        // 败记账（chainHTTP403Hosts），不经门控结
        // 论；「全部加密不可解」在 evaluate 里本就
        // 排在 hasKey 分支之后、hasKey 时永不成立。
        // 明文优先（红果优先系统播放器）：不等探针
        // 的前提下，只用已缓存结论改选——缓存已知
        // 有不低于所选画质的明文变体时改选明文
        // （系统内核直开、免解密）；明文档更低时保
        // 所选画质走本地解密，不为明文降画质。所选
        // 本身缓存判定明文时剥掉密钥按明文直开
        // （恢复小窗直连资格、不挂解密代理）
        if selected.hasKey {
            var cachedPlaintext: VariantAuditTarget?
            for target in targets where Self.isHTTP(target.url) {
                guard target.variant != nil,
                      target.quality >= selected.quality,
                      let url = target.url,
                      let verdict = Self.cachedVariantVerdict(
                          for: url.absoluteString
                      ),
                      case .plaintext = verdict
                else { continue }
                if let current = cachedPlaintext {
                    if target.quality > current.quality
                        || (target.quality == current.quality
                            && target.number < current.number) {
                        cachedPlaintext = target
                    }
                } else {
                    cachedPlaintext = target
                }
            }
            if let plaintext = cachedPlaintext,
               let variant = plaintext.variant,
               !plaintext.isSelected {
                DiaryStore.shared.add(
                    "变体审计：缓存已知明文变体 #\(plaintext.number) \(plaintext.label) 不低于所选画质，改选明文系统内核直开"
                )
                var switched = request.withVariant(variant)
                // 缓存判定明文改选必须剥密钥：变体
                // 自带密钥会被 withVariant 带过来，
                // 不剥就仍挂解密代理走 CENC 路线，
                // 明文直开与小窗直连资格都落空
                switched.decryptionKeyHex = ""
                if currentTime > 1 {
                    switched.startPosition = currentTime
                }
                decide(switched, false)
            } else if cachedPlaintext?.isSelected == true {
                DiaryStore.shared.add(
                    "变体审计：所选变体缓存判定明文，剥密钥按明文系统内核直开"
                )
                var plain = request
                plain.decryptionKeyHex = ""
                decide(plain, false)
            } else {
                DiaryStore.shared.add(
                    "变体审计：所选变体 #\(selected.number) \(selected.label) 自带密钥，不等探针结论先行打开（其余审计转后台）"
                )
                decide(nil, false)
            }
        } else if Self.hostGateBypass(for: selected.url) {
            // 主机明文记忆命中：不等探针先行打开，
            // 探针照常后台跑完回写（若这集真加密，
            // 播放失败恢复链换变体/内核兜底，且该
            // 主机从此不再走此路）
            DiaryStore.shared.add(
                "变体审计：主机明文记忆命中，不等探针结论先行打开（其余审计转后台）"
            )
            decide(nil, false)
        }
    }

    /// 系统内核打开：组装 AVURLAsset（带头走资源代理）
    /// 并装上 item 状态观察
    private func installAVPlayer(_ request: PlaybackRequest, generation: Int) {
        releaseSoftwareProxy()
        FFmpegDiaryLogHandler.shared.endSession()
        activeKernel = .avplayer
        softwareRequest = nil
        triedAVPlayerThisChain = true
        // 切集影子（2.2.6 线 2）：目标集与影子身份一
        // 致时按影子实际内核分流——系统内核影子已就
        // 绪就整条目接管；影子是软件内核的（路由改
        // 判）释放走原路；切集途中门控改选了别的变
        // 体（身份已变）同样释放
        if shadowState != .none {
            let key = Self.episodeShadowKey(for: request)
            if key == shadowIdentityKey {
                if shadowKernel == .software {
                    releaseEpisodeShadow(reason: "内核路由变更")
                } else if adoptSystemShadowIfMatching(
                    request, generation: generation
                ) {
                    return
                } else {
                    // 218 切集闪退竞态：同集影子还在 preparing
                    // 时旧版不释放就现开第二份——日记 #543
                    // 实证同集两份 CENC 解密 + 双 AVPlayer
                    // 同时装载。现开前先拆影子，同一集同一
                    // 时刻只许一份解码
                    releaseEpisodeShadow(reason: "同集现开先拆影子")
                }
            } else if shadowKernel == .avplayer, loadWasSwitch {
                releaseEpisodeShadow(reason: "切集目标变更")
            }
        }
        guard let built = buildAsset(for: request) else {
            failNow(reason: "open_exception", raw: "没有可播放的地址")
            return
        }
        currentLoadUsedProxy = built.usedProxy
        if let oldKey = loaderKey, oldKey != built.loaderKey {
            resourceLoader.unregister(oldKey)
        }
        loaderKey = built.loaderKey
        installItem(asset: built.asset, generation: generation)
    }

    /// 系统内核影子接管：影子已就绪时复用影子预热
    /// 过的资产（轨道已载、资源代理的整集缓存与解
    /// 密器都挂在同一登记 key 上），经正式条目安装
    /// 口新建条目装上主播放器——观察/看门狗/起始
    /// 位置都走正式口径；资源代理登记 key 与代理
    /// 标记转交本装载记账。未就绪不接管（走原路现
    /// 开，不许比现状更慢），影子留待装载就绪后由
    /// 预开入口换目标或按释放条件收尾
    ///
    /// 232 切集闪退（日记 #545/#546/#590）：旧版把
    /// 影子播放器上已 readyToPlay 的活 AVPlayerItem
    /// 摘下后同步装上主播放器。三份日记里这条路从
    /// 未成功落行过——影子首帧就绪后切集（自动连
    /// 播与手动都算，HLS 无密钥同样），路由行之后
    /// 无任何日志即 SIGABRT；影子未就绪时走「同集
    /// 现开先拆影子」则不崩。AVPlayerItem 同一时刻
    /// 只许属一个 AVPlayer，摘下的解除关联不保证在
    /// 同一同步段内落定，主播放器还挂着小窗控制器
    /// 与播放层。条目不再跨播放器移交：资产可以共
    /// 享，条目每次新建，新条目从 unknown 起步、就
    /// 绪经正常 KVO 到达，与现开那条已验路径同形
    private func adoptSystemShadowIfMatching(
        _ request: PlaybackRequest, generation: Int
    ) -> Bool {
        guard shadowState == .ready,
              let item = shadowItem,
              let player = shadowPlayer,
              // 资产拿不到就当没接管成：调用方按「同集
              // 现开先拆影子」释放并现开，不硬凑
              let asset = item.asset as? AVURLAsset
        else { return false }
        // 接管前先落行（232）：旧版这条路在完成之前
        // 一行日记都不写，闪退时看不出走到哪一步
        DiaryStore.shared.add(
            "切集影子接管：影子资产已预热，新建条目装载"
                + "（不跨播放器移交条目）"
        )
        shadowItemObservation?.invalidate()
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentLoadUsedProxy = shadowUsedProxy
        if let oldKey = loaderKey, oldKey != shadowLoaderKey {
            resourceLoader.unregister(oldKey)
        }
        loaderKey = shadowLoaderKey
        resetShadowSlot()
        // 接管日记只记真切集装载的接管（恢复重载/小
        // 窗换直连同集命中影子时不冒名）
        if loadWasSwitch {
            shadowTakeoverPending = true
            shadowTakeoverConfirmed = true
            shadowTakeoverStartedAt = loadStartedAt
        }
        // 影子播放器与旧条目活到新条目装完再放：不
        // 让它们的拆除和主播放器装载在同一刻抢
        withExtendedLifetime((player, item)) {
            installItem(asset: asset, generation: generation)
        }
        DiaryStore.shared.add(
            "切集影子接管：新条目已装上主播放器，等就绪"
        )
        return true
    }

    /// 建 AVPlayerItem 并装上状态观察（首载与直连兜底共用）
    private func installItem(asset: AVURLAsset, generation: Int) {
        let item = AVPlayerItem(asset: asset)
        installItem(item, generation: generation)
    }

    /// 装条目并挂状态观察：新建条目与切集影子接管
    /// 的已就绪条目（2.2.6 线 2）共用——接管条目装
    /// 观察时已是 readyToPlay、KVO 只报变化不会再
    /// 触发，就绪处理在观察装好后按当前状态补发一
    /// 次（见函数尾）
    private func installItem(_ item: AVPlayerItem, generation: Int) {
        // 前向缓冲目标（修复轮 23）：默认 0 是「由
        // 系统决定」，馈流后半集容易饿缓冲卡顿，显
        // 式给目标（只影响缓冲深度，不推迟起播）
        // 画质不封顶、流畅深缓冲：HLS 自适应不许被
        // 码率/分辨率上限压低；前向缓冲馈流 12 秒、
        // 播放页 15 秒兜抖动（不推迟起播判定）。
        // 馈流旧值 5 秒：影子预热/整集预下同抢带宽
        // 时当前条缓冲见底反复卡顿（首页播放卡），
        // 加深到 12 秒吸收抖动，画质不降
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = .zero
        item.preferredForwardBufferDuration =
            currentRequest?.isFeedContext == true ? 12 : 15
        // 变速音调算法钉 timeDomain（2.4.0 音画同步）：
        // 默认 spectral 延迟更高，倍速下音频处理延迟
        // 与画面时钟差更明显；timeDomain 延迟低、同步稳
        item.audioTimePitchAlgorithm = .timeDomain
        applyVideoEQ(to: item)
        // 221：旧条目观察先显式失效再挂新条目。旧版
        // 靠 NSKeyValueObservation 赋值替换时自动失效，
        // 但失效时机在新观察已挂上之后，快速重开
        // （切集/恢复重载）时旧条目迟到 KVO 与新条目
        // 观察短暂并存；显式先拆，同一时刻只许一份
        // 条目观察（与 218 影子 KVO 身份守门同口径）
        itemStatusObservation?.invalidate()
        presentationObservation?.invalidate()
        itemStatusObservation = item.observe(\AVPlayerItem.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration else { return }
                switch item.status {
                case .readyToPlay:
                    self.handleReadyItem(item, generation: generation)
                case .failed:
                    let raw = Self.rawErrorText(item)
                    self.logItemDiagnostics(
                        item, stage: self.triedDirectFallback ? "直连" : "代理"
                    )
                    // 小窗直连条目打开失败（修复轮 16）：
                    // 回资源代理条目继续播，小窗让位给
                    // 播放；自动不再重试切换，下一次手动
                    // 点小窗时清标记再试一次（修复轮 17，
                    // 见 switchToDirectAssetForPiP）
                    if self.pipDirectSwapDone, !self.pipSwapFellBack,
                       let request = self.currentRequest,
                       request.url != nil, request.playlistText == nil {
                        self.pipSwapFellBack = true
                        self.pipDirectReadyHandler = nil
                        DiaryStore.shared.add(
                            "路由：小窗直连条目打开失败，回资源代理条目继续播放：\(raw)"
                        )
                        self.installAVPlayer(
                            request, generation: generation)
                        return
                    }
                    let formatFatal = Self.isFormatFatalError(
                        item.error.map { $0 as NSError }
                    ) || self.failureIsFormatFatal
                    // 带密钥系统解密尝试失败（红果优先
                    // 系统播放器）：直连兜底拿到的是密
                    // 文、必然同错，不走；直接回软件内
                    // 核带钥打开。格式类拒收记解密失败
                    // 记忆（本会话同档不再先撞系统），
                    // 不记内核负记忆毒害同源明文变体；
                    // 403 除外——那是节点拒绝，留给恢复
                    // 链换备用线路/变体（见 helper）
                    if self.fallbackToSoftwareAfterCENCSystemFailure(
                        raw: raw, formatFatal: formatFatal,
                        generation: generation
                    ) {
                        return
                    }
                    if formatFatal {
                        self.chainFormatFatal = true
                        // 负记忆：-11829/-12848 类拒收后该
                        // 来源记软件，下次起播不再先撞系统
                        if let request = self.currentRequest {
                            KernelMemoryStore.shared.record(
                                .software, for: request
                            )
                        }
                    }
                    if formatFatal, !self.triedSoftwareThisChain,
                       let request = self.currentRequest, request.url != nil {
                        // 系统内核格式拒收且软件内核还没
                        // 试过：直连兜底对同一文件必然同
                        // 错，跳过它，直接换软件内核。
                        DiaryStore.shared.add("路由：系统内核格式拒收，换软件内核")
                        var routed = request
                        if self.currentTime > 1 {
                            routed.startPosition = self.currentTime
                        }
                        self.startSoftwareKernel(routed, generation: generation)
                        return
                    }
                    // 本地流确定性传输失败不试同址直
                    // 连：ATS/404 换个打开方式同墙，
                    // TLS 直连只会更严（代理侧还有
                    // IPLiteralTLS 放行）。直接进恢复
                    // 链切备用线路，超时类照旧直连对照
                    if self.currentLoadUsedProxy, !self.triedDirectFallback,
                       self.localStreamDeterministicLabel(raw) == nil,
                       let request = self.currentRequest,
                       request.url != nil, !request.isLocal,
                       !request.isCENCDecryptableRoute {
                        // IP 字面量 https 也试直连：日记 #373
                        // 代理分片 -12881 循环换线不出画，
                        // 136 前直连能播；证书真不过时直连
                        // 失败分支立刻落软件内核，不进恢复预算
                        // 打开失败兜底（恢复阶梯新增一档）：绕开
                        // 资源代理，AVURLAsset 带 headers 直连再
                        // 试一次；直连也失败才进恢复预算
                        self.triedDirectFallback = true
                        self.proxyFailureRaw = raw
                        // -12881 记入失败记忆：下次同来源/主机
                        // 直接走直链，省掉先失败一轮（24 小时过期、
                        // 代理成功即清，只作 UTI 主修的兜底）
                        if raw.contains("-12881")
                            || raw.contains("custom url not redirect") {
                            ProxyFailureMemoryStore.record(for: request)
                        }
                        DiaryStore.shared.add("代理打开失败，改走直链+请求头重试：\(raw)")
                        self.installDirectFallback(generation: generation)
                    } else if !self.proxyFailureRaw.isEmpty,
                              !self.triedSoftwareThisChain,
                              let request = self.currentRequest,
                              IPLiteralTLS.isIPLiteralHTTPS(request.url) {
                        // 代理与直连都败的 IP https 线：同线
                        // 换变体重开只会重复 -12881（日记
                        // #373 六轮循环），直接换软件内核
                        // （tls_verify=0 已下发）同计划再试
                        DiaryStore.shared.add(
                            "路由：IP 线代理与直连均失败，换软件内核"
                        )
                        var routed = request
                        if self.currentTime > 1 {
                            routed.startPosition = self.currentTime
                        }
                        self.startSoftwareKernel(routed, generation: generation)
                    } else if !self.proxyFailureRaw.isEmpty {
                        self.handleFailure(
                            reason: "open_exception",
                            raw: "代理打开失败：\(self.proxyFailureRaw)；直连打开失败：\(raw)",
                            formatFatal: formatFatal,
                            generation: generation
                        )
                    } else {
                        self.handleFailure(
                            reason: "open_exception", raw: raw,
                            formatFatal: formatFatal,
                            generation: generation
                        )
                    }
                default:
                    break
                }
            }
        }
        presentationObservation = item.observe(\AVPlayerItem.presentationSize, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration,
                      !self.didShutdown,
                      self.player.currentItem === item else { return }
                self.presentationSize = item.presentationSize
            }
        }
        observeItemNotifications(item, generation: generation)
        player.replaceCurrentItem(with: item)
        scheduleLoadTimeout(generation: generation)
        // 首帧看门狗（2.2.2 线 C）：系统内核的打开
        // 入口在此（直连兜底与小窗直连切换也经本函
        // 数，与 scheduleLoadTimeout 同点挂载）
        noteKernelOpenStarted(generation: generation)
        // 影子接管补发（2.2.6 线 2）：接管的条目在装
        // 观察前已 readyToPlay，KVO 不会再报——按当
        // 前状态补一次就绪处理；新建条目此刻状态为
        // unknown，不触发此分支，行为与旧版一致
        if item.status == .readyToPlay {
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      generation == self.loadGeneration
                else { return }
                self.handleReadyItem(item, generation: generation)
            }
        }
    }

    /// 条目就绪处理（原 installItem 的 KVO
    /// readyToPlay 分支，新建与影子接管共用）：置就
    /// 绪、记首帧证据、刷轨道、消费小窗直连就绪回
    /// 调、按起始位置 seek 或直接播放
    private func handleReadyItem(
        _ item: AVPlayerItem, generation: Int
    ) {
        phase = .ready
        // 代理条目成功打开：清除该来源/主机的 -12881
        // 失败记忆，后续恢复正常走代理（记忆只作兜底）
        if currentLoadUsedProxy, !triedDirectFallback,
           let request = currentRequest,
           // IP 线/HLS ready 只是播放列表打开，分片还没
           // 验：此时清记忆会把刚记的 -12881 抹掉
           // （#373）；分片推进后在 recordChainSuccess
           // 里清
           !IPLiteralTLS.isIPLiteralHTTPS(request.url),
           request.playlistText == nil,
           request.url?.pathExtension.lowercased() != "m3u8" {
            ProxyFailureMemoryStore.clear(for: request)
        }
        // 首帧证据（2.2.2 线 C）：系统内核以条目
        // readyToPlay 为首帧/上屏证据（与播放页切集
        // 卡口径一致：帧随至）
        noteFirstFrameEvidence()
        // 恢复预算不在这里清零：「打开
        // 成功」不等于「播得动」——地址能开却撑不住
        // 播放时（ready 后立刻 FailedToPlayToEnd），
        // 旧版在这里清零会让恢复阶梯每轮都从满预算
        // 重来、永远到不了失败页，黑屏无限循环。预
        // 算改到 recordChainSuccessIfNeeded 里、位置
        // 真推进后才清
        refreshTracks(item)
        // 小窗切直连的就绪回调（修复轮 16）：手动点
        // 小窗触发的切换以本条目就绪为完成信号，消费
        // 一次后由播放页接着启动
        if let handler = pipDirectReadyHandler {
            pipDirectReadyHandler = nil
            handler()
        }
        // 自动画中画的静默切换（修复轮 16）：代理条
        // 目就绪后换直连条目，小窗才成为可能；已是直
        // 连条目时内部守门跳过
        maybeSwapToDirectAssetForPiP(generation: generation)
        // 续播点 ≤1 秒也续（181）：旧版 >1 才 seek，
        // 0~1 秒的续播点被静默忽略从头播
        if pendingStartPosition > 0 {
            let target = pendingStartPosition
            pendingStartPosition = 0
            // 续播 seek 走守卫路径（日记 311）：seek
            // 落地前 tick 还会报 seek 前的旧位置（如
            // 续播 35.867 秒后位置跳回 103 秒并被写
            // 回历史），守卫期间不采纳远离目标的旧位
            seekAV(to: target) { [weak self] in
                guard let self else { return }
                if self.intentToPlay { self.play() }
            }
        } else if intentToPlay {
            play()
        }
        // 切集影子接管落定（2.2.6 线 2）：接管装载
        // 的就绪在此落接管等待日记（非接管装载无标
        // 记、无操作）
        noteShadowTakeoverCompletedIfNeeded()
    }

    /// 「媒体损坏 / 格式不受支持」类确定性失败判定：
    /// AVFoundation -11829（AVErrorFileFailedToParse，
    /// 失败原因 "This media may be damaged."）/ -11828
    /// （AVErrorFileFormatNotRecognized，格式无法识别）/
    /// -11853（数据无法解析），或错误链中带 NSOSStatus
    /// -12848（1.3 build 3 真机实测的 -11829 组合）。
    /// 这类失败发生在解析文件头阶段，与网络、地址新旧
    /// 无关：同一计划重取多少次结果都一样，不进恢复
    /// 阶梯风暴重试（见 handleFailure 的格式分支）。
    static func isFormatFatalError(_ error: NSError?) -> Bool {
        guard let error else { return false }
        if error.domain == AVFoundationErrorDomain,
           error.code == -11829 || error.code == -11828 || error.code == -11853 {
            return true
        }
        var current: NSError? = error
        while let item = current {
            if item.code == -12848 { return true }
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// 本次失败是否已定性为格式类：本链任一路径的错误
    /// 命中分类，或探针判定容器不受系统播放器支持
    private var failureIsFormatFatal: Bool {
        chainFormatFatal || probeVerdict?.support == .unsupported
    }

    /// 回环代理打开失败判定（2.2.7 修复 3）：四条
    /// 全中才成立——①本次实际打开地址是
    /// LocalFileServer 的回环代理地址（127.0.0.1
    /// 的 /proxy/ 路径，只有软件内核会打开它）；
    /// ②失败原文带打开类特征（can't open input /
    /// connection refused / could not connect /
    /// 连接被拒）；③原文不带格式类特征（子串表
    /// 与 classifySoftwareFailure 的格式口径同一
    /// 份：读到过字节再报 invalid data 一类的真
    /// 损坏文件不许混进来）；④探针未判 .unsupported
    /// （探针定性原样优先）。成立时 handleFailure
    /// 跳过格式分支、按网络类走正常恢复阶梯
    private static func isLoopbackOpenFailure(
        openedURL: URL?, raw: String, probeUnsupported: Bool
    ) -> Bool {
        guard !probeUnsupported,
              let url = openedURL,
              url.host == "127.0.0.1",
              url.path.hasPrefix("/proxy/") else { return false }
        let text = raw.lowercased()
        let openFeatures = [
            "can't open input", "cannot open input",
            "connection refused", "could not connect",
            "连接被拒",
        ]
        let hasOpenFeature = openFeatures.contains { text.contains($0) }
        guard hasOpenFeature else { return false }
        let formatFeatures = [
            "invalid data", "moov atom not found",
            "decoder not found", "demuxer not found",
            "could not find codec", "unsupported",
        ]
        let hasFormatFeature = formatFeatures.contains {
            text.contains($0)
        }
        return !hasFormatFeature
    }

    /// AVPlayerItem 失败时的系统错误原文（含错误日志里的底层原因）
    static func rawErrorText(_ item: AVPlayerItem) -> String {
        var text = item.error?.localizedDescription ?? "未知错误"
        // 带上错误码：-12881 等定性靠它，localized
        // 文案里没有（日记 #373 分片失败漏检根源）
        if let error = item.error as NSError? {
            text += " [\(error.domain) \(error.code)]"
        }
        if let event = item.errorLog()?.events.last,
           event.errorStatusCode != 0 {
            text += " [errorLog \(event.errorStatusCode)]"
        }
        if let event = item.errorLog()?.events.last,
           let comment = event.errorComment, !comment.isEmpty,
           !text.contains(comment) {
            text += "（\(comment)）"
        }
        return text
    }

    /// 直连兜底：绕开资源代理，AVURLAsset 带 headers 直接打开。
    /// 凭据头只作用于首个请求，对直链文件与简单源有效；同时
    /// 它也是对照实验——直连能开，问题就锁定在代理层。
    private func installDirectFallback(generation: Int) {
        guard let request = currentRequest, let url = request.url else { return }
        var options: [String: Any] = [:]
        if !request.headers.isEmpty {
            // 键名即 AVURLAssetHTTPHeaderFieldsKey：该常量在本
            // SDK 的 Swift 导入里不可见（一期已踩过），用字面量
            options["AVURLAssetHTTPHeaderFieldsKey"] = request.headers
        }
        let asset = AVURLAsset(url: url, options: options)
        // 已是直连条目：清代理标记，自动画中画的静默切换
        // 不再重复打开同一地址（pipNeedsDirectAsset 随之
        // 不成立，小窗直接可用）
        currentLoadUsedProxy = false
        phase = .loading
        installItem(asset: asset, generation: generation)
    }

    // MARK: 小窗直连条目切换（修复轮 16）

    /// 自动画中画开启时，代理条目就绪后静默换直连条目：
    /// 一链只换一次，换后小窗（手动与自动）才成为可能
    private func maybeSwapToDirectAssetForPiP(generation: Int) {
        // 已走过直连兜底（当前条目就是直连）不重复切换
        guard pipAutoEnabled, pipNeedsDirectAsset,
              !pipDirectSwapDone, !triedDirectFallback else { return }
        pipDirectSwapDone = true
        DiaryStore.shared.add(
            "路由：自动画中画已开，带头直链计划换直连条目以启用小窗"
        )
        installDirectAssetPreservingPosition(generation: generation)
    }

    /// 手动点小窗时按需切换：直连条目就绪后经 completion
    /// 通知播放页接着启动小窗；不需要切换时立即回调。
    /// 修复轮 17：此前切换失败回退过（pipSwapFellBack）
    /// 时，本次手动请求先清回退与已切换标记，重新走
    /// 一次切换——回退时已重装代理条目（currentLoadUsed
    /// Proxy 已恢复为真），pipNeedsDirectAsset 随之重新
    /// 成立；再失败仍会走 installItem 的回退分支重新
    /// 置位，不会失控
    func switchToDirectAssetForPiP(completion: @escaping () -> Void) {
        if pipSwapFellBack {
            pipSwapFellBack = false
            pipDirectSwapDone = false
            DiaryStore.shared.add(
                "路由：手动小窗重试，清直连切换回退标记后再试一次"
            )
        }
        // 切换已在进行中（多为自动画中画的静默切换）：
        // 直连条目还没就绪就把回调挂上，已就绪则直接回调
        if pipDirectSwapDone, !pipSwapFellBack,
           activeKernel == .avplayer,
           currentRequest?.playlistText == nil,
           currentRequest?.url != nil {
            if phase == .ready {
                completion()
            } else {
                pipDirectReadyHandler = completion
            }
            return
        }
        guard pipNeedsDirectAsset, !pipDirectSwapDone else {
            completion()
            return
        }
        pipDirectSwapDone = true
        pipDirectReadyHandler = completion
        DiaryStore.shared.add(
            "路由：手动小窗请求，带头直链计划换直连条目"
        )
        installDirectAssetPreservingPosition(generation: loadGeneration)
    }

    /// 换带头直连条目并保留播放位置：注销本次资源代理
    /// 注册（防泄漏口径同 load 开头），位置经
    /// pendingStartPosition 由就绪分支的既有逻辑接续，
    /// 播放意图（intentToPlay）原样保留
    private func installDirectAssetPreservingPosition(generation: Int) {
        guard let request = currentRequest, let url = request.url
        else { return }
        if let loaderKey {
            resourceLoader.unregister(loaderKey)
            self.loaderKey = nil
        }
        currentLoadUsedProxy = false
        // 直连兜底名额一并用掉：本条目失败走小窗回退
        // 分支（回代理条目），不再重复走直连兜底
        triedDirectFallback = true
        // 位置取「待接续位置」与「当前进度」的较大者：
        // 首个条目就绪即切换（自动画中画）时当前进度
        // 还是 0，不能把续播位置覆盖掉
        pendingStartPosition = max(pendingStartPosition, currentTime)
        var options: [String: Any] = [:]
        if !request.headers.isEmpty {
            // 键名即 AVURLAssetHTTPHeaderFieldsKey（同
            // installDirectFallback 的字面量口径）
            options["AVURLAssetHTTPHeaderFieldsKey"] = request.headers
        }
        let asset = AVURLAsset(url: url, options: options)
        phase = .loading
        installItem(asset: asset, generation: generation)
    }

    // MARK: 软件内核（双内核路由）

    /// 切到软件内核打开：停掉系统内核的 item 防双声，
    /// 播放页按 softwareRequest 换上软件内核表面。
    /// 30 秒没就绪按软件内核失败处理（看门狗）
    private func startSoftwareKernel(_ request: PlaybackRequest, generation: Int) {
        guard request.url != nil else { return }
        // 软件会话代次落定（代次绑定修复）：此后协调
        // 器回调按本代次认领，直到下一次 load 失效
        softwareSessionGeneration = generation
        triedSoftwareThisChain = true
        activeKernel = .software
        softwarePresentationSize = .zero
        softwareLastStateName = ""
        softwareReadyAt = nil
        softwareFirstFrameSeen = false
        softwareNotPresentedLogged = false
        softwareImmediatePresentationChecked = false
        softwareLastHeartbeatAt = Date.distantPast
        softwareBufferedLogged = false
        // 卡死判定基线从本次打开起算（修复轮 14，H7）：
        // 不刷新会把上一次播放的停滞时间算进新一轮，
        // 看门狗可能一就绪就误杀
        lastProgressAt = Date()
        // FFmpeg 日志桥（修复轮 8）：把 FFmpeg 的
        // av_log 接进播放调试日记（会话随软件内核
        // 开/关，见 SoftwarePlayerView 的日志桥）
        FFmpegDiaryLogHandler.install()
        FFmpegDiaryLogHandler.shared.beginSession()
        // 软件内核改走本机回环代理取流（修复轮 7）：
        // KSPlayer/FFmpeg 自有网络层在真机上打开这类
        // CDN 地址后缓冲恒 0（build 6 实证），而 App
        // 自有传输对同一地址完全正常——远端直链计划
        // 一律先注册到 LocalFileServer 的媒体代理，
        // 内核只打开 127.0.0.1，凭据头由代理在远端
        // 侧注入，软件表面拿到的请求因此清空头。
        // 本地文件与远端播放列表（.m3u8）不走代理：
        // 前者无需取流，后者 FFmpeg 要按列表里的地址
        // 自行拉分片、且它直连时凭据头是全局生效的
        // 切集影子接管（2.2.6 线 2）：影子已按同一计
        // 划预开就绪时，复用影子的路由结果与代理
        // token（不再重复注册），表面在 update 里按
        // 地址命中影子层直接提升；影子未就绪/未命中
        // 走下面原路现开。目标同集但影子是系统内核
        // 的（选核改判）在此释放
        var shadowAdopted: (
            request: PlaybackRequest, token: String?
        )?
        if shadowState != .none,
           Self.episodeShadowKey(for: request)
            == shadowIdentityKey {
            if shadowKernel == .avplayer {
                releaseEpisodeShadow(reason: "内核路由变更")
            } else if shadowState == .ready,
                      let routedShadow = shadowRoutedRequest {
                shadowAdopted = (routedShadow, shadowProxyToken)
                resetShadowSlot()
                shadowTakeoverPending = true
                shadowTakeoverStartedAt = loadStartedAt
            } else {
                // 218：同集软件影子未就绪同系统内核口径，
                // 现开前先拆，不让两份 FFmpeg 会话同集并跑
                releaseEpisodeShadow(reason: "同集现开先拆影子")
            }
        }
        releaseSoftwareProxy()
        var routed = request
        if let adopted = shadowAdopted {
            routed = adopted.request
            softwareProxyToken = adopted.token
        } else if !request.isLocal, !request.isMagnetStream,
           let url = request.url,
           url.scheme == "http" || url.scheme == "https" {
            // 磁力回环流不进媒体代理：它本身已是
            // 127.0.0.1，再经 URLSession 转发一层
            // 只多一层超时与 Range 形态风险，内核
            // 直连 MagnetStreamServer 即可
            if url.path.lowercased().hasSuffix(".m3u8") {
                DiaryStore.shared.add(
                    "路由：软件内核打开播放列表地址，直连取流（回环代理只覆盖直链媒体）"
                )
            } else if chainLocalStreamHangSeen,
                      request.isLocalStreamAttempt {
                // 换核同时换传输（#562）：本链资源代理
                // 的 URLSession 形态已被 CDN 定速/挂
                // 死实证，回环代理上游还是 URLSession
                // 同一批头（只少一个 Accept-Encoding:
                // identity），走它等于同形态再撞一遍。
                // FFmpeg 自己 http 带头直连：头经
                // makeOptions 的 appendHeader 整体透
                // 传（routed.headers 不清空），Range/
                // 连接形态全是 FFmpeg 自己的。无代理
                // token，首帧看门狗 8 秒硬判、30 秒兜
                // 底不顺延，涓流骗不了延长
                let headerNames = request.headers.keys
                    .sorted().joined(separator: "/")
                DiaryStore.shared.add(
                    "路由：软件内核直连取流（传输=FFmpeg自有http"
                        + " · \(url.scheme ?? "?") · 头="
                        + (headerNames.isEmpty ? "无" : headerNames)
                        + " · 不走回环代理，避开已实证涓流的"
                        + " URLSession 形态；远端 "
                        + "\(PlaybackResourceLoader.classify(url))）"
                )
            } else if let proxy = LocalFileServer.shared.registerMediaProxy(
                url: url, headers: request.headers,
                sourceId: request.sourceId
            ) {
                softwareProxyToken = proxy.token
                routed.url = proxy.url
                routed.headers = [:]
                DiaryStore.shared.add(
                    "路由：软件内核改走本机回环代理取流（远端 \(PlaybackResourceLoader.classify(url))）"
                )
            } else {
                DiaryStore.shared.add("软件内核回环代理不可用，回退直链打开")
            }
        }
        // 解码停滞软解兜底（2.2.18）：链内已决定改软解
        // 后，本链后续一切软件内核打开都沿用软解——
        // 影子接管会把 routed 换成影子请求、代理分支
        // 会改 routed 的地址与头，故本句必须落在接管/
        // 代理分支之后、softwareRequest 赋值之前；
        // makeOptions 据 routed 的标记关硬件解码
        if chainForceSoftwareDecode {
            routed.forceSoftwareDecode = true
        }
        // 切后台硬解快照随会话打开重定基（日记
        // 310/311）：软解会话无硬解可失效，清快照；
        // 后台新开的硬解会话从出生就跨后台，基线归
        // 零（beginSession 已把计数归零）待回前台凭
        // 增量判定；前台新开的硬解会话没跨过后台，
        // 清旧快照不误伤；影子接管的会话在后台预开
        // 过、快照在场时同样归零重定基
        if routed.forceSoftwareDecode {
            clearBackgroundHardwareDecodeSnapshot()
        } else if UIApplication.shared.applicationState != .active {
            backgroundHardwareDecodeErrorSnapshot = 0
            backgroundHardwareDecodeInvalidated = false
            foregroundReturnPosition = nil
        } else if shadowAdopted == nil {
            clearBackgroundHardwareDecodeSnapshot()
        } else if backgroundHardwareDecodeErrorSnapshot != nil {
            backgroundHardwareDecodeErrorSnapshot = 0
            backgroundHardwareDecodeInvalidated = false
            foregroundReturnPosition = nil
        }
        // 软解生效留痕（#108）：旧版标记注入无日记，
        // 恢复链换变体后是否仍走软解无从核对——每次
        // 打开落一行，巡查可直接确认标记跨变体保留
        if routed.forceSoftwareDecode {
            DiaryStore.shared.add(
                "软件内核打开：软解标记生效（关硬件解码，FFmpeg 软解）"
            )
        }
        softwareRequest = routed
        // 密钥使用只记存在性（修复轮 10 红线）：值经
        // makeOptions 进 FFmpeg 选项字典，不经过这里
        if !routed.decryptionKeyHex.isEmpty {
            DiaryStore.shared.add("计划自带密钥：有，已使用（随软件内核打开传入）")
        }
        phase = .loading
        // 轨道残留清零（2.3.5，Q2/Q3）：AV→软件切核
        // 时旧的 audioOptions/subtitleOptions 若不
        // 清，面板在新轨回填前会短暂显示上一条流的
        // 轨；协调器就绪后经 noteSoftwareTracks 重填
        audioOptions = []
        subtitleOptions = []
        if !recovering {
            loadingMessage = "正在用软件内核打开"
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        // 首帧看门狗（2.2.2 线 C）：8 秒无首帧证据
        // 进恢复链，先于下面 30 秒加载超时兜底
        noteKernelOpenStarted(generation: generation)
        scheduleSoftwareLoadFallback(generation: generation, deferrals: 0)
        // ready 之后的独立看门狗（修复轮 14，H7）：
        // 上面这只只管 loading 阶段；就绪后内核挂死、
        // 进度回调停摆由这只兜底
        armSoftwareStallWatchdog(generation: generation)
        // 硬解错误爆发监测（#108）：爆发即提前进解码
        // 阶梯，不等停滞看门狗 10 秒无进度才定性
        armHardwareDecodeBurstMonitor(generation: generation)
    }

    /// 软件内核加载兜底（30 秒无首帧进展的最后收
    /// 口；2.2.6 线 5 修 3 与首帧看门狗存活延长对
    /// 齐）：旧版是 startSoftwareKernel 里的一次性
    /// 30 秒定时器，与看门狗的代理存活延长（2.2.5
    /// 线 C）互不知情——真机实证：看门狗因代理在
    /// 进字节一路延长、要到 32 秒才落锤，兜底却在
    /// 30 秒抢先以「没有开始播放」误杀（字节明明
    /// 在流），终局文案还误导排查。现在兜底开火前
    /// 先查同一份 proxyLiveness（口径与看门狗延长
    /// 判定一致：活跃、有字节、最近字节在 5 秒
    /// 内）：仍在进字节就顺延 8 秒再判，最多顺延
    /// 3 次（与看门狗延长上限一致），耗尽才落锤。
    /// 只对经回环代理取流的软件内核生效——
    /// softwareProxyToken 为空（直连/本地/播放列
    /// 表）时不顺延、维持 30 秒原判。与看门狗互
    /// 斥：谁先落锤都汇入 handleFailure，其
    /// !recovering 入口守卫挡退避期内的二次进入；
    /// 落 failNow 时看门狗任务被取消且 phase 置
    /// .failed，恢复重开则经 load() 推进
    /// loadGeneration——两边的代际/phase 守卫随即
    /// 双双失效，不会重复落锤
    private func scheduleSoftwareLoadFallback(
        generation: Int, deferrals: Int
    ) {
        let delay: TimeInterval = deferrals == 0 ? 30 : 8
        DispatchQueue.main.asyncAfter(
            deadline: .now() + delay
        ) { [weak self] in
            guard let self,
                  generation == self.loadGeneration,
                  self.activeKernel == .software,
                  self.phase == .loading else { return }
            // 用户暂停意图闸（2.2.14，小修 A）：用户
            // 手动暂停时 intentToPlay 为假——暂停态下
            // 心跳本就冻结、无帧无进度，下面的真实状
            // 态核对必然不通过，30 秒一到照样误报
            // 「加载超时」（#42 实证：17:46 手动暂停、
            // 位置停在 12/111 仍落锤）。暂停时不开
            // 火、本次兜底撤销；恢复播放后若装载真卡
            // 死，装载期的首帧看门狗（8 秒口径）仍在
            // 岗、不受本闸影响。真停滞（想播却没帧）
            // 时 intentToPlay 为真，不经此闸、原样落锤
            if !self.intentToPlay {
                DiaryStore.shared.add(
                    "软件内核加载兜底：30 秒超时撤销（用户已暂停）"
                )
                return
            }
            // 无解码表面悬停（2.3.3，问题 1）：与首帧
            // 看门狗同理；无表面时不落「30 秒没有开始
            // 播放」。重武装一只新的 30 秒兜底继续等
            // 表面；链龄超 75 秒不悬停，落到下面原落
            // 锤路径
            if self.softwareControl == nil,
               self.chainActiveElapsed <= 75 {
                self.logNoSurfaceSuspensionOnce()
                self.scheduleSoftwareLoadFallback(
                    generation: generation,
                    deferrals: 0
                )
                return
            }
            // 真实状态核对（2.2.13，缺陷 3）：本兜底由
            // 每次 startSoftwareKernel 武装，同代次重开
            //（换核回退/小窗层恢复重开等）会再叠一只；
            // 重开把 phase 拉回 .loading 后，若就绪状态
            // 回调没有再跃迁，phase 会一直停在 .loading
            // 而帧与进度都在走——旧版到点只认 phase，
            // 健康播放照样落锤（#35/#36 三次实证：位置
            // 91/99 缓冲已满、心跳已上屏时报「30 秒没
            // 有开始播放」）。开火前先核对装载的真实状
            // 态：已有首帧证据、或位置已越过起点且近
            // 期有进度推进的，说明装载实际已起播，本
            // 次超时撤销；phase 仍停 .loading 的按首帧
            // 置就绪口径对齐（与 noteSoftwareFirstFrame
            // 同），真卡死由 ready 后的停滞看门狗接管
            let hasFrameEvidence = self.softwareFirstFrameSeen
                || self.firstFrameEvidenceSeen
                || (self.softwareControl?.kernelHasRenderedFrame()
                    ?? false)
            if hasFrameEvidence {
                DiaryStore.shared.add(
                    "软件内核加载兜底：已有首帧证据，30 秒超时撤销（装载实际已起播）"
                )
                self.noteSoftwareReady()
                return
            }
            if self.currentTime
                > (self.currentRequest?.startPosition ?? 0) + 1,
               Date().timeIntervalSince(self.lastProgressAt) <= 35 {
                DiaryStore.shared.add(
                    "软件内核加载兜底：位置已推进至 \(safeSecondsInt(self.currentTime)) 秒且近期有进度，30 秒超时撤销（装载实际已起播）"
                )
                self.noteSoftwareReady()
                return
            }
            if deferrals < 3, let token = self.softwareProxyToken {
                let liveness = LocalFileServer.shared
                    .proxyLiveness(token: token)
                if liveness.active, liveness.forwardedBytes > 0,
                   let lastByteAt = liveness.lastByteAt,
                   Date().timeIntervalSince(lastByteAt) <= 5 {
                    DiaryStore.shared.add(
                        "软件内核加载兜底：代理仍在进字节，顺延（第 \(deferrals + 1) 次）"
                    )
                    self.scheduleSoftwareLoadFallback(
                        generation: generation,
                        deferrals: deferrals + 1
                    )
                    return
                }
            }
            // 切后台硬解失效（日记 310/311）：30 秒
            // 兜底正是旧版「切后台约 30 秒落失败」的
            // 落锤点——会话跨后台且硬解错误已爆发时
            // 不落失败进恢复链：回前台直接软解；仍
            // 在后台/小窗中只标记并顺延兜底等消费时
            // 机（软解重开会武装自己的兜底，本只顺
            // 延的到点时 phase 多半已转 ready 自行作
            // 废）
            if self.backgroundHardwareDecodeFailed {
                if UIApplication.shared.applicationState == .active,
                   !self.softwarePipActuallyBlocking,
                   self.consumeBackgroundHardwareDecodeFailure(
                       source: "回前台加载兜底"
                   ) {
                    return
                }
                self.markBackgroundHardwareDecodeInvalidated(
                    source: "加载兜底"
                )
                self.scheduleSoftwareLoadFallback(
                    generation: generation,
                    deferrals: 0
                )
                return
            }
            self.softwareKernelFailed(
                message: "软件内核加载超时（30 秒没有开始播放）",
                error: nil, forcedKind: .network, generation: generation
            )
        }
    }

    /// 注销本次软件内核的回环代理注册：延迟 5 秒执行，
    /// 等旧软件表面拆除、其内核停稳，避免在途回环
    /// 请求先撞上 404 误报失败
    private func releaseSoftwareProxy() {
        guard let token = softwareProxyToken else { return }
        softwareProxyToken = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            LocalFileServer.shared.unregisterMediaProxy(token: token)
        }
    }

    /// 软件内核失败分类（修复轮 6）：错误对象全文里
    /// 辨认——FFmpeg 的 HTTP 错误经 av_strerror 给出
    /// 「Server returned 403 Forbidden (access denied)」
    /// 类原文（底层 AVError 的 message），挂在
    /// KSPlayerErrorDomain 错误的 NSUnderlyingErrorKey 上
    enum SoftwareFailureKind: Equatable {
        case http(Int)
        case network
        case format
        case other

        var diaryText: String {
            switch self {
            case .http(let code): return "HTTP \(code)"
            case .network: return "网络类"
            case .format: return "格式类"
            case .other: return "未分类"
            }
        }
    }

    static func classifySoftwareFailure(
        error: NSError?, message: String
    ) -> SoftwareFailureKind {
        var texts: [String] = [message]
        var domains: [String] = []
        var topDomain = ""
        var topCode = 0
        var current = error
        var isTop = true
        while let item = current {
            domains.append(item.domain)
            if isTop {
                topDomain = item.domain
                topCode = item.code
                isTop = false
            }
            texts.append(item.localizedDescription)
            if let underlying = item.userInfo[NSUnderlyingErrorKey] as? NSError {
                current = underlying
            } else if let underlying = item.userInfo[NSUnderlyingErrorKey] {
                // AVError 等非 NSError 底层错误：描述里
                // 带 FFmpeg 原始码与 av_strerror 文本
                texts.append(String(describing: underlying))
                current = nil
            } else {
                current = nil
            }
        }
        let joined = texts.joined(separator: " ").lowercased()
        if let regex = try? NSRegularExpression(
            pattern: "server returned\\s+(\\d{3})"
        ), let match = regex.firstMatch(
            in: joined, range: NSRange(joined.startIndex..., in: joined)
        ), let range = Range(match.range(at: 1), in: joined),
           let code = Int(joined[range]) {
            return .http(code)
        }
        if domains.contains(NSURLErrorDomain)
            || joined.contains("timed out") || joined.contains("timeout")
            || joined.contains("connection") || joined.contains("network")
            || joined.contains("unreachable") || joined.contains("could not resolve")
            || joined.contains("nodename") || joined.contains("offline") {
            return .network
        }
        if joined.contains("invalid data") || joined.contains("moov atom not found")
            || joined.contains("decoder not found")
            || joined.contains("demuxer not found")
            || joined.contains("could not find codec")
            || joined.contains("unsupported") {
            return .format
        }
        // KSPlayerErrorDomain 的码：5 = formatFindStreamInfo、
        // 9 = codecContextFindDecoder、17 = videoTracksUnplayable
        if topDomain.contains("KSPlayer"), [5, 9, 17].contains(topCode) {
            return .format
        }
        return .other
    }

    /// 软件内核错误的完整原文（失败页呈现用）：
    /// 域/码/描述 + 底层错误（含 FFmpeg 原始码与文本）
    static func softwareErrorText(_ error: NSError) -> String {
        var text = "\(error.domain) code \(error.code)：\(error.localizedDescription)"
        if let underlying = error.userInfo[NSUnderlyingErrorKey] {
            text += "（底层：\(sanitizedDiagnosticValue(underlying))）"
        }
        return text
    }

    /// 软件内核失败的错误全文落盘（与系统内核侧
    /// logItemDiagnostics 同格式，地址脱敏）
    private func logSoftwareError(_ error: NSError) {
        DiaryStore.shared.add(
            "播放器错误[软件]：\(error.domain) code \(error.code)"
        )
        for (key, value) in error.userInfo.sorted(by: { $0.key < $1.key }) {
            if key == NSLocalizedDescriptionKey { continue }
            DiaryStore.shared.add(
                "  \(key) = \(Self.sanitizedDiagnosticValue(value))"
            )
        }
    }

    /// 软件内核失败（无错误对象的看门狗路径）：超时与
    /// 卡死按网络类处理——重新取址是唯一可用的解法，
    /// 且受恢复预算约束不会无限重试
    func softwareKernelFailed(_ message: String) {
        softwareKernelFailed(
            message: message, error: nil, forcedKind: .network,
            generation: softwareSessionGeneration
        )
    }

    /// 软件内核失败（coordinator 回调，带错误对象）：
    /// 先分类再进与系统内核相同的闭环（修复轮 6）：
    /// HTTP/网络类——这类 CDN 的签名地址逐请求被拒是
    /// 已知特性，同一地址换内核同样被拒，不换内核，
    /// 走恢复阶梯重新取址（退避与预算沿用）；格式类
    /// 才换另一个内核；未分类沿旧行为（没试过系统
    /// 内核先换它）；双内核都败或预算耗尽才落失败
    /// 页，失败页呈现软件内核的真实错误原文
    func softwareKernelFailed(message: String, error: NSError?) {
        softwareKernelFailed(
            message: message, error: error, forcedKind: nil,
            generation: softwareSessionGeneration
        )
    }

    private func softwareKernelFailed(
        message: String, error: NSError?, forcedKind: SoftwareFailureKind?,
        generation: Int
    ) {
        // 代次绑定（代次绑定修复）：失败只许作用于它
        // 所属的装载代次。协调器回调按软件会话代次认
        // 领（见 softwareSessionGeneration），引擎内看
        // 门狗按其武装时捕获的代次认领；代次已被新装
        // 载取代的一律静默丢弃——不进恢复链、不触发
        // 整段重载、更不许落失败页
        guard generation == loadGeneration else {
            DiaryStore.shared.add(
                "软件内核失败（过期代次 \(generation)，当前 \(loadGeneration)）：已忽略"
            )
            return
        }
        guard activeKernel == .software else { return }
        let kind = forcedKind
            ?? Self.classifySoftwareFailure(error: error, message: message)
        // 定性沿用（2.2.17）：本链已判解码停滞时，
        // 本次失败（多半是重建后新会话挂死引发的加
        // 载超时）的日记定性行沿用解码类，不许被强
        // 制的网络类改判——#57 实证：定性行是解码
        // 停滞、失败行却是「软件内核失败（网络
        // 类）：加载超时」，巡查被带偏。路由（下面
        // 按 kind 进链）不变，只改呈现定性
        if let decodeEvidence = chainDecodeStallEvidence {
            DiaryStore.shared.add(
                "软件内核失败（解码类）：本链已定性解码停滞"
                    + "（\(decodeEvidence)），本次失败不改判"
                    + "（本次原始定性 \(kind.diaryText)：\(message)）"
            )
        } else {
            DiaryStore.shared.add("软件内核失败（\(kind.diaryText)）：\(message)")
        }
        if let error {
            logSoftwareError(error)
        }
        let fullText = error.map { Self.softwareErrorText($0) } ?? message
        // 切后台硬解失效（日记 310/311）：会话跨后台
        // 且硬解错误已爆发时，内核报错的根源是 VT
        // 会话被作废，不按格式类换系统内核、也不进
        // 恢复链换变体——后台/暂停/小窗中只标记待
        // 消费，回前台直接软解。严格 403 是数据面
        // 证据，不被旧解码定性钉死，照旧进链
        if backgroundHardwareDecodeFailed,
           !Self.failureLooksLikeHTTP403Strict(fullText) {
            if UIApplication.shared.applicationState != .active
                || !intentToPlay
                || softwarePipActuallyBlocking {
                markBackgroundHardwareDecodeInvalidated(
                    source: "软件内核失败"
                )
                return
            }
            if consumeBackgroundHardwareDecodeFailure(
                source: "回前台软件内核失败"
            ) {
                return
            }
        }
        switch kind {
        case .http, .network:
            handleFailure(
                reason: "open_exception", raw: fullText, formatFatal: false,
                generation: generation
            )
        case .format:
            if !triedAVPlayerThisChain {
                swapToAVPlayerAfterSoftwareFailure()
            } else {
                handleFailure(
                    reason: "open_exception", raw: fullText, formatFatal: true,
                    generation: generation
                )
            }
        case .other:
            if !triedAVPlayerThisChain {
                swapToAVPlayerAfterSoftwareFailure()
            } else {
                handleFailure(
                    reason: "open_exception", raw: fullText,
                    formatFatal: chainFormatFatal, generation: generation
                )
            }
        }
    }

    /// 带密钥系统解密尝试失败回软件内核（红果优
    /// 先系统播放器）：条目打开失败、首帧超时、播
    /// 放停滞等一切系统侧失败汇到这里，一链只回一
    /// 次（triedSoftwareThisChain 把关，软件再败
    /// 走既有恢复链，不回环）。严格 403 不回——节
    /// 点拒绝换内核同址照样 403，留给恢复链换备
    /// 用线路/变体；格式类拒收记解密失败记忆，
    /// 网络类不记。返回是否已接管
    private func fallbackToSoftwareAfterCENCSystemFailure(
        raw: String, formatFatal: Bool, generation: Int
    ) -> Bool {
        guard activeKernel == .avplayer,
              !triedSoftwareThisChain,
              let request = currentRequest,
              request.isCENCDecryptableRoute,
              !Self.failureLooksLikeHTTP403Strict(raw)
        else { return false }
        // 失败记忆口径：解密器已判定确定性不支
        // 持（cencUnsupportedReason 非 nil 且非
        // 拉取失败，含 CBC seek 无法续链等运行
        // 期失败）时，不论系统侧失败形态是格式
        // 拒收、首帧超时还是停滞都记——旧口径只
        // 在 formatFatal 时记，超时/停滞形态每
        // 集都要先撞一轮注定失败的系统尝试。拉
        // 取失败是节点抖动不记，下一集照常先试；
        // 无判定原因时沿旧口径：格式拒收才记
        let reason = loaderKey.flatMap {
            resourceLoader.cencUnsupportedReason(for: $0)
        }
        if let reason {
            if !reason.contains("拉取失败") {
                CENCSystemFailureMemory.record(for: request)
            }
        } else if formatFatal {
            CENCSystemFailureMemory.record(for: request)
        }
        DiaryStore.shared.add(
            "路由：系统内核本地解密尝试失败，回软件内核带钥打开：\(raw)"
        )
        var routed = request
        if currentTime > 1 {
            routed.startPosition = currentTime
        }
        startSoftwareKernel(routed, generation: generation)
        return true
    }

    /// 软件内核失败后换系统内核同计划再试（表面随
    /// activeKernel 翻转被播放页 dismantle）
    private func swapToAVPlayerAfterSoftwareFailure() {
        releaseSoftwareProxy()
        softwareRequest = nil
        activeKernel = .avplayer
        guard var current = currentRequest else { return }
        DiaryStore.shared.add("路由：软件内核失败，换系统内核")
        if currentTime > 1 {
            current.startPosition = currentTime
        }
        installAVPlayer(current, generation: loadGeneration)
    }

    /// 软件内核状态变化（coordinator 转发 KSPlayerState
    /// 的 description）：全程进日记（修复轮 6），连续
    /// 重复状态去重，避免 buffering 抖动刷满日记环
    func noteSoftwareState(_ name: String) {
        guard activeKernel == .software else { return }
        guard name != softwareLastStateName else { return }
        softwareLastStateName = name
        DiaryStore.shared.add("软件内核状态：\(name)")
    }

    /// 软件内核首帧已渲染（coordinator 以渲染视图
    /// 拿到解码帧为准）：记一行视图状态作上屏证据
    func noteSoftwareFirstFrame() {
        // 会话代次守卫（代次绑定修复）：旧会话迟到的
        // 首帧证据不许替新装载记证据/置就绪/撤看门狗
        guard activeKernel == .software,
              softwareSessionGeneration == loadGeneration,
              !softwareFirstFrameSeen else { return }
        softwareFirstFrameSeen = true
        // 首帧证据（2.2.2 线 C）：先记证据再走下面
        // 的置就绪，起播汇总里首帧段才量得到
        noteFirstFrameEvidence()
        DiaryStore.shared.add(
            "软件内核首帧已渲染（视图状态：\(softwareControl?.kernelViewStateDescription() ?? "无视图")）"
        )
        // 首帧即就绪证据（优化轮 ②）：readyToPlay 状
        // 态回调丢失/迟到时，位置（墙钟推算）照走、
        // 封面却永不撤，就是用户看到的假播放——解码
        // 帧真到了就按首帧置就绪、撤封面；反之帧永
        // 远不到时 phase 停在 loading，30 秒加载超时
        // 会如实失败，不再无限假播放
        if phase == .loading {
            DiaryStore.shared.add(
                "软件内核首帧先于就绪状态到达，按首帧置就绪"
            )
            noteSoftwareReady()
        }
    }

    /// 软件内核已就绪（出画面前一步）：置 ready，
    /// 真正的「播成功」要等位置推进后才记（见
    /// recordChainSuccessIfNeeded）
    func noteSoftwareReady() {
        guard activeKernel == .software else { return }
        if softwareReadyAt == nil {
            softwareReadyAt = Date()
        }
        phase = .ready
        isStalled = false
        // 起播耗时汇总（2.2.2 线 C）：软件内核先
        // ready 后首帧时内部会等首帧证据再落行
        logStartupTimingIfNeeded()
        // 切集影子接管落定（2.2.6 线 2）：接管装载
        // 的就绪在此落接管等待日记（需装载侧消费标
        // 记与表面提升确认两齐，非接管装载无操作）
        noteShadowTakeoverCompletedIfNeeded()
        // 装载完成即时上屏复核（2.2.15）：ready 落
        // 定即排一次复核，不等 5 秒未上屏看门狗
        scheduleImmediatePresentationCheck()
    }

    /// 解码表面已挂上（2.3.3，问题 1）：表面出现即
    /// 重武装首帧看门狗 + 30 秒加载兜底——影子预开
    /// 离屏时看门狗悬停不计超时，表面出现后计时从
    /// 此刻重算。由 Coordinator.attach 在
    /// engine.softwareControl = self 后调；主链表面
    /// 在 load 后数百毫秒内即挂上，重武装只把 8 秒
    /// 窗口起点从装载挪到表面出现，行为不变
    /// 呈现复核标记随每次表面挂上复位（2.3.3，问题
    /// 2）：格子重建/滑回重挂都是新表面，未上屏复
    /// 核须能再评一次，不被上一轮的已评标记堵死
    func noteSoftwareSurfaceAttached() {
        // 画面调节恢复（2.3.5，Q1）：新表面开流前把
        // 引擎存的 EQ 值推给协调器缓存——用户在系统
        // 内核下拖过滑杆、再切软件内核时也生效；值
        // 为零即清滤镜。放守门之前：表面重建时
        // phase 已是 ready，守门会拦住推送
        softwareControl?.kernelSetVideoEQ(
            brightness: eqBrightness, contrast: eqContrast,
            saturation: eqSaturation
        )
        softwareNotPresentedLogged = false
        softwareImmediatePresentationChecked = false
        guard activeKernel == .software, phase == .loading,
              !firstFrameEvidenceSeen else { return }
        noSurfaceSuspensionLogged = false
        armFirstFrameWatchdog(generation: loadGeneration)
        scheduleSoftwareLoadFallback(
            generation: loadGeneration, deferrals: 0
        )
    }

    /// SwiftUI 表面强制重建（2.3.3，问题 2）：容器
    /// 脱离 window 时容器内重挂（kernelRehost）必然
    /// 无效（#97 实证：重挂后仍 window 无），须让
    /// SwiftUI 拆除并重建整个表面（新 coordinator、
    /// 新容器、新 attach）。只在控制面存在但未上屏、
    /// 意图仍在播、非小窗阻塞时触发；每装载最多 1
    /// 次且间隔 3 秒，防复核与看门狗连锁重建。
    /// 重建前把续播位置写进表面请求（新层经
    /// startPlayTime 从该位置起播），并复位呈现复
    /// 核标记与首帧证据，令新层生命周期从头计时
    func requestSoftwareSurfaceRebuild(reason: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.requestSoftwareSurfaceRebuild(reason: reason)
            }
            return
        }
        guard activeKernel == .software,
              !softwarePipActuallyBlocking,
              !isPaused,
              phase == .ready || phase == .loading,
              softwareSurfaceRebuildsThisLoad < 1,
              Date().timeIntervalSince(lastSoftwareSurfaceRebuildAt) >= 3
        else { return }
        guard softwareControl?.kernelIsPresented() == false else { return }
        // 延迟确认（日记294）：离窗→重建→闸门挂起仅
        // 差0.1秒，立即重建的新会话逃过暂停、离窗照播
        // 60秒未上屏。等0.4秒复核意图仍在播且仍未
        // 上屏才重建；离开页面时意图已消失，取消重建
        guard !softwareSurfaceRebuildPending else { return }
        softwareSurfaceRebuildPending = true
        let generation = loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.softwareSurfaceRebuildPending = false
            guard generation == self.loadGeneration,
                  self.activeKernel == .software,
                  !self.softwarePipActuallyBlocking,
                  self.intentToPlay, !self.isPaused,
                  self.phase == .ready || self.phase == .loading,
                  self.softwareSurfaceRebuildsThisLoad < 1,
                  self.softwareControl?.kernelIsPresented() == false
            else { return }
            self.performSoftwareSurfaceRebuild(reason: reason)
        }
    }

    private func performSoftwareSurfaceRebuild(reason: String) {
        softwareSurfaceRebuildsThisLoad += 1
        lastSoftwareSurfaceRebuildAt = Date()
        if var req = softwareRequest, currentTime > 1 {
            req.startPosition = currentTime
            softwareRequest = req
        }
        softwareNotPresentedLogged = false
        softwareNotPresentedSince = nil
        softwareImmediatePresentationChecked = false
        softwareReadyAt = nil
        softwareFirstFrameSeen = false
        DiaryStore.shared.add(
            "软件表面强制重建（\(reason)，位置 \(safeSecondsInt(currentTime)) 秒续播）"
        )
        softwareSurfaceEpoch += 1
    }

    /// 无表面悬停记账（2.3.3，问题 1）：每装载每轮
    /// 悬停只落一行，防影子久置离屏时 8 秒一行刷日记
    private func logNoSurfaceSuspensionOnce() {
        guard !noSurfaceSuspensionLogged else { return }
        noSurfaceSuspensionLogged = true
        DiaryStore.shared.add(
            "无解码表面，悬停等待表面挂上（影子预开离屏格子未实例化），不计超时、不判解码停滞"
        )
    }

    /// 装载完成/接管落点即时上屏复核（2.2.15）：
    /// 未上屏自愈旧版只在进度回调里等 ready 满 5
    /// 秒才触发（handleSoftwareProgress 的呈现检
    /// 查）——馈流接管/装载完成时表面已脱钩的
    /// 话，用户要对着冻结帧等满 5 秒。现在在装载
    /// 完成（noteSoftwareReady）与接管落点
    ///（play）各排一次 0.8 秒后的即时复核：帧已
    /// 解出（softwareFirstFrameSeen）但渲染视图
    /// 不在屏上（脱钩）就当场走既有 kernelRehost
    /// 重挂自愈，判定与动作和 5 秒看门狗同一口
    /// 径，本方法只加触发点、不改自愈逻辑；看门
    /// 狗仍在后面兜底（本复核不动它的标记）。
    /// 每轮软件装载只评一次（标记随
    /// startSoftwareKernel 复位）；影子装载
    ///（intentToPlay 为假）不评、不消耗标记，留
    /// 给接管后的 play 触发点
    private func scheduleImmediatePresentationCheck() {
        guard activeKernel == .software else { return }
        let generation = loadGeneration
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.8
        ) { [weak self] in
            guard let self,
                  generation == self.loadGeneration,
                  self.activeKernel == .software,
                  self.phase == .ready,
                  !self.softwarePipActuallyBlocking,
                  self.intentToPlay,
                  !self.softwareImmediatePresentationChecked
            else { return }
            self.softwareImmediatePresentationChecked = true
            guard self.softwareFirstFrameSeen,
                  !(self.softwareControl?.kernelIsPresented()
                    ?? false)
            else { return }
            DiaryStore.shared.add(
                "软件内核装载完成即时复核：画面未上屏"
                    + "（视图状态：\(self.softwareControl?.kernelViewStateDescription() ?? "无视图")），"
                    + "当场重挂不等 5 秒看门狗"
            )
            self.softwareControl?.kernelRehost()
        }
    }

    func noteSoftwareBuffering(_ buffering: Bool) {
        guard activeKernel == .software else { return }
        isStalled = buffering && intentToPlay
    }

    /// 软件内核落 paused（coordinator 状态回调转发）：
    /// 进度回调随暂停停发，isPlaying 不在此如实回写
    /// 就会陈旧停在 true，把播放页回前台补续播的
    /// 判据（!isPlaying）堵死（2.2.4 线 A；系统内核
    /// 侧由 KVO 直接写 isPlaying，无此问题）
    func noteSoftwarePaused() {
        guard activeKernel == .software else { return }
        isPlaying = false
    }

    /// 软件内核失效时清 isPlaying（2.3.0，症状 1 H3）：
    /// .error/拆除入口只报失败不回写 isPlaying，进度回
    /// 调一停 isPlaying 就冻在最后一次的值，堵死回前
    /// 台补续播的 !isPlaying 判据
    func noteSoftwareInvalid() {
        guard activeKernel == .software else { return }
        isPlaying = false
    }

    /// 软件内核画面自然尺寸（修复轮 11）：coordinator
    /// 在 readyToPlay 时发布，供播放页算弹幕锚定矩形；
    /// 换内容时由 startSoftwareKernel 的状态重置归零
    func noteSoftwarePresentationSize(_ size: CGSize) {
        guard activeKernel == .software else { return }
        if size.width > 0, size.height > 0, size != softwarePresentationSize {
            softwarePresentationSize = size
        }
    }

    /// 软件内核轨道回填（2.3.5，Q2/Q3）：协调器在
    /// 轨道信息就绪时把 KSPlayer 枚举到的音轨/字幕
    /// 轨推过来，面板据此出「音轨」「字幕」Section。
    /// id 带 ks- 前缀（ks-audio-<trackID> /
    /// ks-sub-<trackID> / ks-sub-off），防与系统内核
    /// 的 audio-N/sub-N 撞号；select 时按前缀分发
    func noteSoftwareTracks(audio: [TrackOption], subtitle: [TrackOption]) {
        guard activeKernel == .software else { return }
        audioOptions = audio
        subtitleOptions = subtitle
    }

    /// 软件内核播放结束：与系统内核同一套收尾
    /// （进度落盘 + 连播回调由播放页的接线处理）
    func noteSoftwareEnded() {
        // 会话代次守卫（代次绑定修复）：旧会话迟到的
        // 结束回调不许替新装载触发连播或提前结束定性
        guard activeKernel == .software,
              softwareSessionGeneration == loadGeneration,
              !playbackEnded else { return }
        if duration > 0 {
            onProgress?(duration, duration)
        }
        let expected = currentRequest?.expectedDuration ?? 0
        if expected > 0, duration > 0, expected - currentTime > 30,
           phase != .failed {
            handleFailure(
                reason: "early_completion", raw: lastRawError,
                generation: softwareSessionGeneration
            )
            return
        }
        // 播完即终局（2.2.12）：位置不再推进是正常
        // 状态，置位后停滞看门狗不再把它当卡死；重复
        // 的结束回调由上方守卫去重，不许连播两次
        playbackEnded = true
        onEnded?()
    }

    /// 软件内核进度回调（约每秒一次）：写回引擎状态，
    /// 顺带做成功判定、进度落盘节流、片尾/A-B 检查
    /// 与卡顿看门狗（与系统内核 tick 同口径）
    func noteSoftwareProgress(
        time: Double, duration: Double, buffered: Double, playing: Bool
    ) {
        guard activeKernel == .software else { return }
        // 净化（181）：内核 inf/NaN/超大时长与缓冲
        // 不进状态，防 Int 转换崩溃与缓冲条高估
        // （缓冲不许超过总长）
        let time = sanitizedSeconds(time)
        let duration = sanitizedSeconds(duration)
        var buffered = sanitizedSeconds(buffered)
        if duration > 0 { buffered = min(buffered, duration) }
        // 掉帧修复：软件内核进度约 10Hz 回调，@Published
        // 无等值去重、同值重写也失效整页。时长/缓冲/播放态
        // 只在真变化时发布，位置量化到 0.25 秒（10Hz→4Hz，
        // 弹幕本地插值、进度条拖动量化本就是 0.25 秒）
        if duration > 0,
           abs(self.duration - duration) > 0.01 {
            self.duration = duration
        }
        if abs(bufferedPosition - buffered) >= 0.5 {
            bufferedPosition = buffered
        }
        if isPlaying != playing { isPlaying = playing }
        // seek 在飞时远离目标的进度是 seek 前的旧
        // 位置（日记 311：seek 35.867 后位置跳
        // 103）：不采纳、不写历史、不触发片尾/A-B，
        // 界面位置钉在目标位等落地（完成回调或进
        // 入目标 2 秒内解除，6 秒超时兜底回原位）
        if softwareSeekInFlight,
           abs(time - softwareSeekIssuedTarget) > 2 {
            if abs(currentTime - softwareSeekLatestTarget) > 0.01 {
                currentTime = softwareSeekLatestTarget
            }
            return
        }
        if abs(currentTime - time) >= 0.25 || time < currentTime {
            currentTime = time
        }
        // seek 落地探测（优化轮 ㉔）：内核 seek 完成
        // 回调没来时，位置进入目标 2 秒内也算落地
        if softwareSeekInFlight,
           abs(time - softwareSeekIssuedTarget) <= 2 {
            noteSoftwareSeekFinished()
        }
        // 缓冲首次越过 0 单独记一行（修复轮 7）：build 6
        // 的故障形态正是缓冲恒 0，这一跃迁是取流活
        // 过来的最早证据，与恒 0 挂起一眼可分
        if buffered > 0, !softwareBufferedLogged {
            softwareBufferedLogged = true
            DiaryStore.shared.add(
                "软件内核缓冲推进：已缓冲 \(safeSecondsInt(buffered)) 秒（位置 \(safeSecondsInt(time)) / 总长 \(safeSecondsInt(duration))）"
            )
        }
        if time > lastPosition + 0.25 {
            lastPosition = time
            lastProgressAt = Date()
            // 链时钟随健康播放续命（2.2.12）：75 秒
            // 预算计的是失败/恢复耗时，不是健康播放
            // 时长——位置每推进一次就把链起点推到此
            // 刻（2.2.6 线 5 修 2 只在首次成功推一
            // 次，长集播完预算早已被健康播放耗尽：
            // #33 首个失败即撞 75 秒零重试）。恢复
            // 预算（次数）不随进度清零，仍只在首次成
            // 功时清零，抖动流不会无限重试
            if phase == .ready {
                chainStartedAt = Date()
                chainSuspendedTotal = 0
                chainSuspendedSince = nil
            }
        }
        recordChainSuccessIfNeeded(kernel: .software, position: time)
        // 切后台硬解健康证明（日记 310/311）：回前台
        // 后位置越过锚点 2 秒、首帧已渲染且画面上
        // 屏（或小窗真在播）、硬解错误增量未爆发，
        // 说明本 VT 会话跨后台后仍活着，清快照回正
        // 常阶梯口径；增量已爆发时不清——位置可能
        // 是音频/墙钟推算，画面早已冻住
        if backgroundHardwareDecodeErrorSnapshot != nil,
           !backgroundHardwareDecodeInvalidated,
           (backgroundHardwareDecodeErrorDelta ?? 0) < 20,
           let returnPosition = foregroundReturnPosition,
           phase == .ready, softwareFirstFrameSeen,
           time > returnPosition + 2,
           softwarePipActuallyBlocking
            || (softwareControl?.kernelIsPresented() ?? false) {
            clearBackgroundHardwareDecodeSnapshot()
            DiaryStore.shared.add(
                "回前台后硬解会话健康（位置已推进至 "
                    + "\(safeSecondsInt(time)) 秒且画面上屏），清切后台快照"
            )
        }
        // 呈现检查（修复轮 6）：已就绪 5 秒后仍未满足
        // 上屏条件（首帧已渲染 + 视图在 window 内且
        // frame 非零）→ 明确记「在播但画面未上屏」并
        // 触发一次重挂自愈，与「真失败」区分开
        if phase == .ready, !softwarePipActuallyBlocking,
           !softwareNotPresentedLogged,
           let readyAt = softwareReadyAt,
           Date().timeIntervalSince(readyAt) > 5,
           !(softwareFirstFrameSeen
             && (softwareControl?.kernelIsPresented() ?? false)) {
            softwareNotPresentedLogged = true
            softwareNotPresentedSince = Date()
            DiaryStore.shared.add(
                "软件内核在播但画面未上屏（视图状态：\(softwareControl?.kernelViewStateDescription() ?? "无视图")）"
            )
            softwareControl?.kernelRehost()
        }
        // 未上屏兜底暂停（日记294）：重挂/重建后仍
        // 离窗未上屏超5秒，暂停禁止有声无画长期播；
        // 回到页面闸门恢复/用户点播再续。已上屏清标记
        if softwareFirstFrameSeen,
           softwareControl?.kernelIsPresented() == true {
            softwareNotPresentedSince = nil
        } else if phase == .ready, intentToPlay,
                  !softwarePipActuallyBlocking,
                  let since = softwareNotPresentedSince,
                  Date().timeIntervalSince(since) > 5 {
            softwareNotPresentedSince = nil
            DiaryStore.shared.add(
                "软件内核未上屏超5秒，暂停防离窗有声无画（\(softwareControl?.kernelViewStateDescription() ?? "无视图")）"
            )
            pause()
        }
        // 心跳（每 10 秒一行）：软件内核不再是黑箱，
        // 挂起时能看到位置停在哪、呈现状态如何
        if Date().timeIntervalSince(softwareLastHeartbeatAt) > 10 {
            softwareLastHeartbeatAt = Date()
            let presented = softwareFirstFrameSeen
                && (softwareControl?.kernelIsPresented() ?? false)
            DiaryStore.shared.add(
                "软件内核心跳：位置 \(safeSecondsInt(time)) / 总长 \(safeSecondsInt(duration)) · 缓冲 \(safeSecondsInt(buffered)) · \(presented ? "已上屏" : "未上屏")"
            )
        }
        if Date().timeIntervalSince(lastProgressCallbackAt) > 5 {
            lastProgressCallbackAt = Date()
            onProgress?(currentTime, self.duration)
        }
        Self.refreshFullWarmGate()
        if outroThreshold > 0, !outroFired,
           self.duration > 0, self.duration - time <= outroThreshold, time > 0 {
            outroFired = true
            onOutroReached?()
        }
        if let a = abA, let b = abB, time >= b {
            seek(to: a)
        }
        // 通用停滞判定（243）：与系统内核 tick 同
        // 口径，恢复走 handleSoftwareStall 既有
        // 解码阶梯（重建/软解/换变体）不变
        if !softwarePipActuallyBlocking,
           evaluateStall(
               position: time,
               buffering: isStalled).isRecovery {
            lastProgressAt = Date()
            handleSoftwareStall(generation: softwareSessionGeneration)
        }
    }

    /// 「播成功」的统一判定：进入 ready 且播放位置已
    /// 越过起始位置 1 秒以上（不是打开没报错就算数）。
    /// 命中后把内核按来源记住（变化才落盘与记日记）。
    /// 软件内核再加严（修复轮 6）：其位置是墙钟推算
    /// （MEPlayerItem.currentPlaybackTime = 时钟 - 起始
    /// 时刻，与帧渲染无关），1.4 真机出现过「记了播
    /// 成功、画面全黑」的假阳性——必须同时有首帧
    /// 渲染证据且渲染视图真在 window 内、frame 非零
    private func recordChainSuccessIfNeeded(
        kernel: PlaybackKernel, position: Double
    ) {
        guard !chainSuccessRecorded, phase == .ready,
              let request = currentRequest else { return }
        guard position > request.startPosition + 1 else { return }
        if kernel == .software {
            guard softwareFirstFrameSeen,
                  softwareControl?.kernelIsPresented() ?? false else { return }
        }
        chainSuccessRecorded = true
        // 系统内核解密真播成功：清解密失败记忆，
        // 后续集数继续系统优先（记忆只惩罚实证
        // 不通，不许成功后还绕开系统路线）
        if kernel == .avplayer, request.isCENCDecryptableRoute {
            CENCSystemFailureMemory.clear(for: request)
            DiaryStore.shared.add(
                "路由：系统内核本地解密播成功，已清解密失败记忆"
            )
        }
        // 分片已真推进（位置越过起始点）：代理 -12881
        // 失败记忆到此才清，HLS 播放列表 ready 不清
        if kernel == .avplayer, currentLoadUsedProxy,
           !triedDirectFallback {
            ProxyFailureMemoryStore.clear(for: request)
        }
        // 真播出进度才清恢复预算：与上面的
        // 成功判定同一口径（位置越过起始点 1 秒、软件
        // 内核另有首帧与上屏证据）。旧版在 item
        // readyToPlay 时无条件清零，能开不能播的地址
        // 会让恢复阶梯无限重来
        recoveryAttempts = 0
        recoveryRefreshes = 0
        formatFailureRetries = 0
        chainFormatFatal = false
        chainDecodeStallEvidence = nil
        chainForceSoftwareDecode = false
        chainRecoverySteps = 0
        chainLocalFinalAskDone = false
        // 钉核随成功清零（与软解标记同口径，真播成
        // 功即视为新链）：软件内核已按来源记进内核
        // 记忆，本集后续恢复照样先走软件，不靠钉核
        // 续命，也不把一次挂死带进后面的集
        chainLocalStreamSoftwarePinned = false
        chainLocalStreamHangSeen = false
        chainLocalStreamAVDirectTried = false
        chainLocalStreamFinalAsks = 0
        // 链起点随成功续命（2.2.6 线 5 修 2）：旧版
        // chainStartedAt 只在新播放重置，长播放中
        // 途出故障时链龄早已超过 75 秒、首个失败即
        // 撞总时限零恢复机会。真播成功即视为新链：
        // 起点推到此刻、挂起累计一并清零（与
        // chainActiveElapsed 的「墙钟链龄 − 挂起
        // 累计」口径对齐，清后已消耗时长归零）。
        // 连续失败链没有成功介入，75 秒约束照旧
        chainStartedAt = Date()
        chainSuspendedTotal = 0
        chainSuspendedSince = nil
        // 带密钥流软件播成功不记内核记忆：那只证明
        // 加密流软件能解，不证明同源明文也要软件；
        // 记了会毒害明文变体的系统优先。系统解密
        // 成功照常记（同源后续直走系统）
        let skipKernelMemory = kernel == .software
            && request.isCENCDecryptableRoute
        if !skipKernelMemory,
           KernelMemoryStore.shared.record(kernel, for: request) {
            DiaryStore.shared.add(
                "路由：\(kernel.displayName)播成功，已记住（来源 \(KernelMemoryStore.displaySource(forKey: KernelMemoryStore.key(for: request)))）"
            )
        }
    }

    /// 播放计划摘要（诊断用）：类型/主机/变体数/加密与
    /// 凭据头的名字，不含地址明细与任何头的值
    static func planSummary(_ request: PlaybackRequest) -> String {
        var parts: [String] = []
        parts.append(request.playlistText != nil ? "类型 播放列表文本" : "类型 直链")
        parts.append("主机 \(request.url?.scheme ?? "?")://\(request.url?.host ?? "无")")
        parts.append("变体 \(max(request.variants.count, 1))")
        if let text = request.playlistText {
            let encrypted = text.contains("#EXT-X-KEY")
                && !text.contains("METHOD=NONE")
            parts.append(encrypted ? "含加密KEY" : "无加密KEY")
        }
        parts.append(request.headers.isEmpty
            ? "凭据头 无"
            : "凭据头 \(request.headers.keys.sorted().joined(separator: "/"))")
        if request.isLocal { parts.append("本地文件") }
        if request.isMagnetPlan {
            parts.append("磁力计划")
        }
        if request.isMagnetStream {
            parts.append("磁力回环流")
        }
        parts.append(
            request.decryptionKeyHex.isEmpty ? "密钥 无" : "密钥 有"
        )
        if request.expectedDuration > 0 {
            parts.append("声明时长 \(safeSecondsInt(request.expectedDuration))s")
        }
        return parts.joined(separator: " · ")
    }

    /// 播放失败的底层诊断落盘：NSError 全量（地址脱敏）、
    /// errorLog 事件列表、accessLog 末条。此前日记只有一句
    /// Cannot Open，无法判断断在哪一层，这轮补齐。
    private func logItemDiagnostics(_ item: AVPlayerItem, stage: String) {
        if let error = item.error as NSError? {
            DiaryStore.shared.add(
                "播放器错误[\(stage)]：\(error.domain) code \(error.code)"
            )
            for (key, value) in error.userInfo.sorted(by: { $0.key < $1.key }) {
                if key == NSLocalizedDescriptionKey { continue }
                DiaryStore.shared.add(
                    "  \(key) = \(Self.sanitizedDiagnosticValue(value))"
                )
            }
        }
        if let events = item.errorLog()?.events, !events.isEmpty {
            DiaryStore.shared.add("错误日志（共 \(events.count) 条，记最近 8 条）：")
            for event in events.suffix(8) {
                let uri = PlaybackResourceLoader.classify(
                    event.uri.flatMap { URL(string: $0) }
                )
                let server = event.serverAddress ?? "-"
                let status = event.errorStatusCode
                let domain = event.errorDomain
                var line = "  \(uri) 服务器 \(server) HTTP \(status) \(domain)"
                if let comment = event.errorComment, !comment.isEmpty {
                    line += " \(Self.sanitizeDiagnosticText(comment))"
                }
                DiaryStore.shared.add(line)
            }
        }
        if let access = item.accessLog()?.events.last {
            // 访问日志事件没有错误码字段，记地址类型与流量即可
            DiaryStore.shared.add(
                "访问日志末条：\(PlaybackResourceLoader.classify(access.uri.flatMap { URL(string: $0) }))，已下载 \(access.numberOfBytesTransferred) 字节，卡顿 \(access.numberOfStalls) 次"
            )
        }
    }

    private static func sanitizedDiagnosticValue(_ value: Any) -> String {
        if let error = value as? NSError {
            return "\(error.domain) code \(error.code)"
        }
        let text = sanitizeDiagnosticText(String(describing: value))
        return text.count > 200 ? String(text.prefix(200)) + "…" : text
    }

    private static let diagnosticURLPattern = try? NSRegularExpression(
        pattern: "https?://[^\\s\"'<>]+"
    )

    /// 把文本里的完整地址替换成「类型@主机」，避免把带
    /// 签名参数的地址写进日记
    static func sanitizeDiagnosticText(_ text: String) -> String {
        guard let diagnosticURLPattern else { return text }
        var result = ""
        var lastEnd = text.startIndex
        diagnosticURLPattern.enumerateMatches(
            in: text, range: NSRange(text.startIndex..., in: text)
        ) { match, _, _ in
            guard let match,
                  let range = Range(match.range, in: text) else { return }
            result += text[lastEnd..<range.lowerBound]
            result += PlaybackResourceLoader.classify(
                URL(string: String(text[range]))
            )
            lastEnd = range.upperBound
        }
        result += text[lastEnd...]
        return result
    }

    /// 小窗活动状态通知（优化轮 ⑦）：小窗开启 → 暂
    /// 停卡死与未上屏判定；小窗关闭 → 进度基线与就
    /// 绪时刻从恢复当刻重算。旧版小窗期间页内进度
    /// 停摆、基线冻结，恢复后 0.2 秒看门狗就误判
    /// 「画面长时间没有进度」、触发整条无谓重载链
    /// 软件小窗活动状态外发（优化轮 ㉗）：播放页借
    /// 它在小窗期间关灵动岛活动、小窗关闭再恢复
    var onSoftwarePiPActivity: ((Bool) -> Void)?
    func noteSoftwarePiPActivity(_ active: Bool) {
        if active {
            softwarePipActive = true
        } else {
            softwarePipActive = false
            lastProgressAt = Date()
            if phase == .ready { softwareReadyAt = Date() }
            DiaryStore.shared.add("软件内核小窗关闭：卡死判定基线已重置（恢复宽限）")
            // 切后台硬解失效待消费（日记 310/311）：
            // 回前台时小窗托管中暂缓的直接软解，在小
            // 窗关闭、页面已回前台且仍有播放意图时消
            // 费；仍在后台关小窗则继续待消费，不在后
            // 台重开烧阶梯
            if intentToPlay,
               UIApplication.shared.applicationState == .active {
                consumeBackgroundHardwareDecodeFailure(
                    source: "小窗关闭回前台"
                )
            }
        }
        onSoftwarePiPActivity?(active)
    }

    /// 软件内核卡顿定性（2.2.13，缺陷 4）：画面停滞
    /// 时先分数据面与解码面。缓冲领先 ≥10 秒或已缓
    /// 冲到片尾，说明取流没断、帧却不前进——是解码
    /// 停滞（#35 实证：缓冲 146 已满、位置卡 72/146
    /// 约 76 秒，却定性「网络类」失败、走换节点/重
    /// 取址的网络手段，注定无效）；硬解错误计数
    ///（FFmpeg 日志桥，-12903 会话失效 / -17694 输
    /// 出为空一类）≥20 同向佐证。返回定性与证据文案
    private func softwareStallIsDecodeStall() -> (Bool, String) {
        let bufferedAhead = bufferedPosition - currentTime
        let bufferFull = duration > 0
            && bufferedPosition >= duration - 0.5
        let decodeErrors = FFmpegDiaryLogHandler.shared.decodeErrorCount
        // bufferFull 不得单独定性：短片/近片尾天然缓冲
        // 至尾，须叠加硬解错误或缓冲领先才算解码停滞
        let isDecode = bufferedAhead >= 10 || decodeErrors >= 20
            || (bufferFull
                && (decodeErrors >= 20 || bufferedAhead >= 10))
        let evidence = "缓冲领先 \(safeSecondsInt(bufferedAhead)) 秒"
            + (bufferFull ? "（已缓冲至片尾）" : "")
            + " · 硬解错误计数 \(decodeErrors)"
        return (isDecode, evidence)
    }

    /// 首帧超时（ready 之前）的解码面证据（2.2.14，
    /// 小修 B）：ready 后的 softwareStallIsDecode
    /// Stall 靠缓冲领先判解码停滞，ready 之前没有
    /// 缓冲可量，改用三路既有信号——硬解错误计数
    /// ≥20（与 ready 后同口径）、格式探针已判可支
    /// 持（探针取流读文件成功、日记里的「探针
    /// 206」一路）、回环代理仍在进字节（数据面活
    /// 着、帧不出）。任一成立返回证据文案，都不成
    /// 立返回 nil（按普通打开失败走恢复链）
    private func firstFrameTimeoutDecodeEvidence() -> String? {
        let decodeErrors = FFmpegDiaryLogHandler.shared.decodeErrorCount
        if decodeErrors >= 20 {
            return "硬解错误计数 \(decodeErrors)"
        }
        if probeVerdict?.support == .supported {
            return "格式探针已判可支持（探针取流正常）"
        }
        if let token = softwareProxyToken {
            let liveness = LocalFileServer.shared
                .proxyLiveness(token: token)
            if liveness.active, liveness.forwardedBytes > 0,
               let lastByteAt = liveness.lastByteAt,
               Date().timeIntervalSince(lastByteAt) <= 5 {
                return "代理仍在进字节（已送 \(liveness.forwardedBytes) 字节）"
            }
        }
        return nil
    }

    /// 软件内核画面停滞的统一入口（2.2.13，缺陷 4）：
    /// 进度回调与独立看门狗两处停滞判定共用——先定
    /// 性再动手，不再一律按网络失败进链。解码停滞
    /// 的恢复是重建解码会话（同计划同位置重开软件
    /// 内核：新开一条 KSPlayer 会话，失效的硬解会
    /// 话随旧会话拆除），不换节点、不重取址、不记
    /// 变体排除；每链最多 2 次，仍不恢复才回既有
    /// softwareKernelFailed 按网络口径进链收口（换
    /// 变体可能换到能正常解码的编码）。非解码停滞
    /// 沿旧路分毫不动；2.2.12 的 playbackEnded 守卫
    /// 在两处调用点原样保留（播完不进本函数）
    private func handleSoftwareStall(generation: Int) {
        guard generation == loadGeneration,
              activeKernel == .software else { return }
        // 后台/暂停/近片尾只标记不进阶梯：非前台且小
        // 窗未真播时位置停滞多为系统挂起，App 主动暂停
        // 本就不该判停滞，距片尾 <=10 秒等播完收尾；
        // 刷新基线防看门狗每拍重复进，回前台/续播后
        // 真停滞仍会被重新检出
        let nearEnd = duration > 0 && duration - currentTime <= 10
        if !intentToPlay || nearEnd
            || (UIApplication.shared.applicationState != .active
                && !softwarePipActuallyBlocking) {
            if backgroundHardwareDecodeFailed {
                markBackgroundHardwareDecodeInvalidated(
                    source: "后台停滞判定（只标记）"
                )
            }
            lastProgressAt = Date()
            return
        }
        // 后台恢复租约（2.3.7，R1）：后台检出停滞
        // 时开始——退后台后一段时间才出现的停滞，
        // 退后台那一刻的租约可能已到期，重开一个
        if UIApplication.shared.applicationState != .active,
           intentToPlay {
            beginPlaybackBackgroundLeaseIfNeeded()
        }
        // 切后台硬解失效（日记 310/311）：本会话跨过
        // 后台且硬解错误增量已爆发，停滞根源已定性
        // 为 VT 会话被作废——后台只标记待消费（不在
        // 后台重建硬解烧阶梯，刷新停滞基线防看门狗
        // 每拍重复进），回前台直接软解，不先重建两
        // 次硬解再兜底
        if backgroundHardwareDecodeFailed {
            if UIApplication.shared.applicationState != .active
                || softwarePipActuallyBlocking {
                markBackgroundHardwareDecodeInvalidated(
                    source: "后台停滞判定"
                )
                lastProgressAt = Date()
                return
            }
            if consumeBackgroundHardwareDecodeFailure(
                source: "回前台停滞判定"
            ) {
                return
            }
        }
        let (isDecode, evidence) = softwareStallIsDecodeStall()
        // 链级定性落账（2.2.17）：判过解码停滞就把
        // 证据记到链上，终局呈现沿用解码类，不许后
        // 来的加载超时改判网络类
        if isDecode {
            chainDecodeStallEvidence = evidence
        }
        if isDecode, decodeRebuildsThisChain < 2,
           let current = currentRequest {
            decodeRebuildsThisChain += 1
            chainRecoverySteps += 1
            DiaryStore.shared.add(
                "软件内核卡顿定性：解码停滞（\(evidence)），"
                    + "重建解码会话（第 \(decodeRebuildsThisChain) 次，"
                    + "同计划同位置重开，不换节点）"
            )
            var reopen = current
            if currentTime > 1 {
                reopen.startPosition = currentTime
            }
            lastProgressAt = Date()
            startSoftwareKernel(reopen, generation: loadGeneration)
            logDecodeRebuildRearmed()
            return
        }
        if isDecode {
            // 软解兜底（2.2.18）：重建已达上限但软解还
            // 没试过时，先改软解重开，不直接回恢复链；
            // 链龄超 75 秒不兜（总时限即将收口，再开也
            // 来不及出首帧），直接走下面原路
            if !chainForceSoftwareDecode, chainActiveElapsed <= 75,
               let current = currentRequest {
                escalateToSoftwareDecode(
                    reason: "解码停滞分类", current: current
                )
                return
            }
            DiaryStore.shared.add(
                "软件内核卡顿定性：解码停滞（\(evidence)），"
                    + "重建已达 2 次仍未恢复，回既有恢复链收口"
            )
        }
        softwareKernelFailed(
            message: "软件内核画面长时间没有进度",
            error: nil, forcedKind: .network, generation: generation
        )
    }

    /// 解码重建衔接留痕（2.2.17）：重建走
    /// startSoftwareKernel 同代次重开，新会话与全新
    /// 装载同等待遇——首帧看门狗重新武装、30 秒加
    /// 载兜底重新计时、停滞看门狗续跑，链内计数
    /// （首帧超时/解码重建）不清零继续累计。旧版重
    /// 建后这些衔接全是静默的：#57 重建后 105 秒无
    /// 任何看门狗行，巡查无从判断是看门狗没武装、
    /// 被证据误撤还是被挂起吞掉——重建落点固定记
    /// 这一行，行在而后续无落锤行即可缩小范围
    private func logDecodeRebuildRearmed() {
        DiaryStore.shared.add(
            "解码重建衔接：首帧看门狗已重新武装（8 秒墙钟口径）、"
                + "加载兜底重新计时，链内计数保留"
                + "（首帧超时 \(firstFrameTimeoutsThisChain) 次 · "
                + "解码重建 \(decodeRebuildsThisChain)/2 次）"
        )
    }

    /// 解码停滞软解兜底（2.2.18，#63）：重建上限用满
    /// 仍无首帧时调用。重建只换一个变量（全新 KSPlayer
    /// 会话），同编码同解码器同配置——#63 两条链各 2
    /// 次重建 + 6 次变体轮换 0 首帧，证明这条路对本
    /// 族停滞已证伪；变体轮换也救不了（同编码、不同
    /// CDN 而已，探针 206 正常、无 403、地址没问题）。
    /// 最后一次换变量：同一变体、同一位置，关硬件解
    /// 码改 FFmpeg 软解重开。VT 硬解对非标准流直接拒
    /// 解，软解容忍度高，是本族唯一尚未试过的变量。
    /// 链内只兜一次；软解也停滞则落回原路
    /// （softwareKernelFailed → 恢复链 → failNow）。
    /// 看门狗衔接与重建同口径：首帧看门狗重新武装、
    /// 加载兜底重新计时（startSoftwareKernel 内），
    /// 链内计数保留
    private func escalateToSoftwareDecode(
        reason: String, current: PlaybackRequest
    ) {
        guard !chainForceSoftwareDecode else { return }
        chainForceSoftwareDecode = true
        chainRecoverySteps += 1
        // 标记同时盖到当前请求（#108）：链标记只活
        // 在引擎状态里，currentRequest 本身不带——
        // withVariant 复制、手动重试重开当前请求等
        // 路径都靠请求自带标记才不丢软解
        currentRequest?.forceSoftwareDecode = true
        DiaryStore.shared.add(
            "解码停滞软解兜底：改 FFmpeg 软解"
                + "重开同一变体（\(reason)；链内首帧超时 "
                + "\(firstFrameTimeoutsThisChain) 次 · 解码重建 "
                + "\(decodeRebuildsThisChain)/2 次）"
        )
        var reopen = current
        if currentTime > 1 {
            reopen.startPosition = currentTime
        }
        lastProgressAt = Date()
        startSoftwareKernel(reopen, generation: loadGeneration)
        logDecodeRebuildRearmed()
    }

    /// 硬解错误爆发监测（#108）：0.4 秒一拍读日志
    /// 桥硬解错误计数（-12903 会话失效 / -17694 输
    /// 出为空 / hardware accelerator failed 三类签
    /// 名，beginSession 时归零，基线在武装当刻同步
    /// 捕获）。增量 ≥20（与 softwareStallIsDecode
    /// Stall 定性同口径）进入 1 秒确认窗：窗内进度
    /// 恢复且错误不再涨 = 瞬时抖动，基线前移不误
    /// 杀；进度冻结、或位置靠墙钟/音频在走但错误
    /// 仍在涨 = 硬解会话已死，提前进
    /// handleSoftwareStall 走既有阶梯（重建 ≤2 →
    /// 软解兜底 → 落页），不等停滞看门狗凑满 10
    /// 秒无进度（#108 爆发后 11 秒才定性）。守卫：
    /// 无播放意图（影子/预热/用户暂停）不触发且基
    /// 线随计数前移（暂停期错误不攒到恢复时误
    /// 杀，会话真失效会在恢复后重新爆发）；小窗真
    /// 在播时不抢（与停滞看门狗同口径，基线不前
    /// 移，小窗关闭后仍可检出）；已切软解的会话无
    /// 硬解可爆发，直接收手。计数是日志桥全局量
    /// （多引擎共用，定性既有口径），靠播放意图守
    /// 卫把触发面收在正在播的那台引擎
    private func armHardwareDecodeBurstMonitor(generation: Int) {
        hardwareDecodeBurstTask?.cancel()
        let baselineAtArm = FFmpegDiaryLogHandler.shared
            .decodeErrorCount
        hardwareDecodeBurstTask = Task { [weak self] in
            var baseline = baselineAtArm
            var candidateAt: Date?
            var candidateCount = 0
            var candidatePosition = 0.0
            var candidateProgressAt = Date.distantPast
            while true {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled,
                      generation == self.loadGeneration,
                      self.activeKernel == .software,
                      !self.loadRetired, !self.didShutdown,
                      self.phase != .failed,
                      !self.playbackEnded
                else { return }
                if self.chainForceSoftwareDecode { return }
                let count = FFmpegDiaryLogHandler.shared
                    .decodeErrorCount
                if count < baseline {
                    // 新会话 beginSession 已把计数归零
                    // （本监测未及重新武装）：基线跟随
                    baseline = count
                    candidateAt = nil
                    continue
                }
                // 切后台硬解失效（日记 310/311）：会话
                // 跨过后台且硬解错误增量已爆发时，后台
                // 只标记待回前台直接软解，不进停滞阶梯
                // 在后台重建硬解（新 VT 会话在后台同样
                // 会被作废，纯烧步数）；已回前台则不在
                // 此拦截，下面的爆发确认照常进
                // handleSoftwareStall，由它凭快照直接软
                // 解。基线前移防回前台后拿后台增量重复
                // 触发普通爆发阶梯
                if self.backgroundHardwareDecodeErrorSnapshot != nil,
                   UIApplication.shared.applicationState != .active,
                   (self.backgroundHardwareDecodeErrorDelta ?? 0)
                    >= 20 {
                    self.markBackgroundHardwareDecodeInvalidated(
                        source: "后台硬解爆发监测"
                    )
                    baseline = count
                    candidateAt = nil
                    continue
                }
                guard self.intentToPlay, !self.recovering,
                      self.phase == .ready
                        || self.phase == .loading,
                      !self.softwarePipActuallyBlocking
                else {
                    if !self.intentToPlay {
                        baseline = count
                    }
                    candidateAt = nil
                    continue
                }
                if candidateAt == nil {
                    guard count - baseline >= 20 else {
                        continue
                    }
                    candidateAt = Date()
                    candidateCount = count
                    candidatePosition = self.currentTime
                    candidateProgressAt = self.lastProgressAt
                    continue
                }
                guard let since = candidateAt,
                      Date().timeIntervalSince(since) >= 1.0
                else { continue }
                let progressed = self.currentTime
                    > candidatePosition + 0.25
                    || self.lastProgressAt > candidateProgressAt
                if progressed, count <= candidateCount {
                    // 瞬时爆发已自愈：进度在走、错误停
                    // 涨，基线前移，本轮不触发
                    baseline = count
                    candidateAt = nil
                    continue
                }
                DiaryStore.shared.add(
                    "硬解错误爆发：计数 \(count)（增量 "
                        + "\(count - baseline)），确认窗内"
                        + (progressed
                            ? "错误仍在涨" : "进度未恢复")
                        + "，提前进解码阶梯，不等停滞看门狗"
                )
                self.lastProgressAt = Date()
                self.handleSoftwareStall(generation: generation)
                return
            }
        }
    }

    /// 软件内核独立看门狗（修复轮 14，H7）：每 5 秒
    /// 自查一轮，不依赖任何进度回调——旧版卡死判定
    /// 写在 noteSoftwareProgress 内部，内核挂死、回
    /// 调一停就永远触发不了，ready 后挂死就是永久
    /// 黑屏。这里与回调无关：意图播放、已就绪、位置
    /// 10 秒没推进（修复轮 38 由 20 秒收紧）→ 走既
    /// 有软件内核失败路径。用户主动暂停
    /// （intentToPlay = false）不触发；代次变化（切
    /// 集/重开）或切走软件内核时自停
    private func armSoftwareStallWatchdog(generation: Int) {
        guard !didShutdown, !loadRetired else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, !self.didShutdown, !self.loadRetired,
                  generation == self.loadGeneration,
                  self.activeKernel == .software else { return }
            self.armSoftwareStallWatchdog(generation: generation)
            guard self.intentToPlay, self.phase == .ready,
                  !self.softwarePipActuallyBlocking,
                  !self.playbackEnded,
                  Date().timeIntervalSince(self.lastProgressAt) > 10
            else { return }
            // 先刷新计时防连环触发：失败处理会进恢复
            // 链或换内核，代次/内核随之变化，看门狗
            // 自然停摆
            self.lastProgressAt = Date()
            self.handleSoftwareStall(generation: generation)
        }
    }

    /// 加载看门狗：30 秒没就绪且毫无进度 → 超时失败，不许无限转圈。
    /// 本地流字节存活顺延（日记 #555/#557，与软件
    /// 内核加载兜底同口径）：首帧看门狗因资源代理
    /// 在进字节一路延长时，本兜底不许 30 秒抢先误
    /// 杀——到点先查同一份字节存活，还在进就顺延
    /// 8 秒、最多 3 次，字节停了照旧落锤
    private func scheduleLoadTimeout(
        generation: Int, deferrals: Int = 0
    ) {
        guard !didShutdown, !loadRetired else { return }
        let delay: TimeInterval = deferrals == 0 ? 30 : 8
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.didShutdown, !self.loadRetired,
                  generation == self.loadGeneration,
                  self.phase == .loading,
                  self.player.currentItem?.status != .readyToPlay else { return }
            // 吞吐判据先于存活顺延（#562）：首帧看
            // 门狗正常在 8 秒就该命中，这里是漏网
            // 兜底——涓流不顺延，带定性原文落锤进
            // 恢复链换传输（06:08:03.8 本兜底一边
            // 顺延、播放页看门狗同秒落失败页的打架
            // 就此两边同口径）
            if let trickle = self.localStreamTrickleVerdict() {
                DiaryStore.shared.add(
                    "加载看门狗：\(trickle)，不顺延，跳过传输阶梯直接回网页"
                )
                self.timedOut = true
                self.handleFailure(
                    reason: self.loadWasSwitch
                        ? "swap_no_start" : "open_exception",
                    raw: trickle,
                    generation: generation
                )
                return
            }
            // 磁力回环流顺延（1.0.4，与首帧看门狗
            // 磁力延长同口径）：回环流不走资源代理，
            // 上面字节存活认不出它，磁力仍在下载
            // （速度>0）就顺延，上限放宽到 12 次
            // （约 126 秒）；无速度照旧落锤
            if deferrals < 12,
               self.currentRequest?.isMagnetStream == true,
               MagnetPlaybackCoordinator.shared
                   .downloadRate > 0 {
                DiaryStore.shared.add(
                    "加载看门狗：磁力仍在下载"
                        + "（\(MagnetPlaybackCoordinator.shared.downloadRate / 1024) KB/s），"
                        + "顺延（第 \(deferrals + 1) 次）"
                )
                self.scheduleLoadTimeout(
                    generation: generation,
                    deferrals: deferrals + 1
                )
                return
            }
            if deferrals < 3,
               let liveness = self.localStreamByteLiveness(),
               liveness.activeRequests > 0,
               liveness.receivedBytes > 0,
               let lastByteAt = liveness.lastByteAt,
               Date().timeIntervalSince(lastByteAt) <= 5 {
                DiaryStore.shared.add(
                    "加载看门狗：本地流系统内核仍在进字节"
                        + "（资源代理已收 \(liveness.receivedBytes) 字节），"
                        + "顺延（第 \(deferrals + 1) 次）"
                )
                self.scheduleLoadTimeout(
                    generation: generation,
                    deferrals: deferrals + 1
                )
                return
            }
            self.timedOut = true
            self.handleFailure(
                reason: self.loadWasSwitch ? "swap_no_start" : "open_exception",
                raw: "加载超时（30 秒没有开始播放）",
                generation: generation
            )
        }
    }

    /// 内核打开开始（2.2.2 线 C）：记打开阶段时间
    /// 戳（同代次内换内核重开不覆盖首个打开点，打
    /// 开→首帧段因此含换核耗时）并挂首帧看门狗。
    /// 两个内核的打开入口都经这里：软件内核
    /// startSoftwareKernel、系统内核 installItem
    private func noteKernelOpenStarted(generation: Int) {
        if stageKernelOpenAt == nil {
            stageKernelOpenAt = Date()
        }
        armFirstFrameWatchdog(generation: generation)
    }

    /// 首帧看门狗（2.2.2 线 C）：打开后 8 秒没有
    /// 首帧证据，按一次加载失败走 handleFailure 恢
    /// 复链（换变体/重取址等既有规则，75 秒总截止
    /// 仍在 handleFailure 里作上限，本狗只是把「挂
    /// 死无失败回调」的情况变成一次普通失败）。开
    /// 火面：仍在 .loading（两内核通用），或软件内
    /// 核已自报 .ready 但帧永不渲染的假播放；系统
    /// 内核落 .ready 即已记证据、先被证据守卫挡下。
    /// 代理存活联动（2.2.5 线 C）：软件内核经回环
    /// 代理取流时，到点先查代理存活——还在进字节
    /// 就延长再等一轮（最多 3 次），不抢在代理自
    /// 愈（20–45 秒尺度）之前落锤；字节已停、无字
    /// 节、非代理流或系统内核维持原判
    /// 解码风暴早退（代次绑定修复，缺陷 2）：等待
    /// 改为 0.4 秒一拍轮询（8 秒总长与延长口径不
    /// 变）。没有结构化解码错误信号可用（FFmpeg
    /// 日志桥的折叠计数是 SoftwarePlayerView 内的
    /// 私有状态、无查询接口；KSPlayer 委托在风暴
    /// 期间不报失败），改用代理信号：软件内核经回
    /// 环代理取流时，若数据持续涌入（采样间隔内
    /// 字节显著增长、总量过 1MB）而解码零帧、可播
    /// 缓冲恒为零——数据在被消耗却解不出任何帧，
    /// 即流已损坏的解码错误风暴（2.2.7 真机：POC
    /// 找不到参考帧类错误 0.4 秒折叠上百次，旧版
    /// 仍白等满 8 秒）——提前结束本次尝试进恢复链
    /// 换变体。开火下限 waited 满 4 秒且风暴形态持
    /// 续采样满 1.6 秒才成立（2.2.8 审查修正）：健
    /// 康慢起播在解封装探测期同样零缓冲零帧（真机
    /// 远端 MKV 首帧 4.9 秒、其间字节早过 1MB），
    /// 下限过低会误杀健康起播、把好变体记进链内排
    /// 除；4 秒仍比原 8 秒超时快一半。与延长口径的分工：缓冲有
    /// 增长（流活着、只是慢）走延长；缓冲恒零 +
    /// 字节狂涨才走早退。直连/本地/播放列表（无代
    /// 理 token）无此信号，维持 8 秒原判
    /// 装载生命期绑定（2.2.9）：装载被外部释放
    /// （retireCurrentLoad）时本任务被当场取消，漏
    /// 网时每拍先查释放标记作废；软件内核每拍顺带
    /// 以 kernelHasRenderedFrame 对齐首帧证据（详
    /// 见循环内注释）
    private func armFirstFrameWatchdog(generation: Int) {
        firstFrameWatchdogTask?.cancel()
        firstFrameEvidenceSeen = false
        firstFrameWatchdogExtensions = 0
        firstFrameWatchdogTask = Task { [weak self] in
            // 本轮（两次延长判定之间）计时起点与风暴
            // 采样基线：延长一轮后双双重置重计。已等
            // 时长按墙钟量（2.2.17）：旧版按轮询拍数
            // 累加（每拍 +0.4 秒），App 挂起/任务冻结
            // 期间拍数不走、墙钟照走——挂起一段回来，
            // 看门狗账面才等了几秒，墙钟口径的 30 秒
            // 加载兜底却已逾期先行落锤，首帧超时该走
            // 的解码重建/换变体阶梯被抢在前面，整链
            // 静默到加载超时收口（#57 实证）。改按
            // Date 量真实已等时长：挂起回来第一拍即
            // 按真实时长判定，不再补等一轮 8 秒
            var waitStart = Date()
            var stormSampleBytes: Int64 = -1
            var stormSampleStart: Date?
            while true {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self else { return }
                // 装载已随释放作废（2.2.9）：释放路径
                // 已当场取消本任务，这里是漏网兜底兼
                // 验证落点——标记在则落一行收手，绝不
                // 进 handleFailure 给已丢弃的装载续命。
                // 每拍只多一次布尔读，不构造字符串
                if self.loadRetired {
                    DiaryStore.shared.add("首帧看门狗随装载释放作废")
                    return
                }
                guard !Task.isCancelled,
                      generation == self.loadGeneration,
                      !self.firstFrameEvidenceSeen else { return }
                guard self.phase == .loading
                        || (self.activeKernel == .software
                            && self.phase == .ready) else { return }
                // 后台不落锤（与 chainSuspended 挂起口径
                // 对齐）：非前台且小窗未真播时首帧计时悬
                // 停、挂起段不计入 8 秒，回前台从悬停点
                // 重新计时，不拿后台冻结时长判超时
                if UIApplication.shared.applicationState != .active,
                   !self.softwarePipActuallyBlocking {
                    waitStart = Date()
                    stormSampleBytes = -1
                    stormSampleStart = nil
                    continue
                }
                // 首帧证据对齐（2.2.9）：软件内核的证
                // 据置位只挂在 KSPlayer 状态委托回调
                // 里（SoftwarePlayerView 状态回调内查
                // kernelHasRenderedFrame 后转发）——已
                // 暂停/脱离窗口的装载帧真渲染了也可能
                // 再无状态跃迁把证据送达（2.2.8 真机：
                // 采样层帧在流、看门狗证据恒假、满 8
                // 秒误开火）。与推荐流影子证据同一口
                // 径（kernelHasRenderedFrame 查
                // pixelBuffer 有无，O(1)），每拍顺带核
                // 对一次：帧已渲染即按证据到达处理
                if self.activeKernel == .software,
                   self.softwareControl?.kernelHasRenderedFrame()
                    == true {
                    // 收手留痕（2.2.17）：旧版此出口静
                    // 默返回，事后无从分辨看门狗是被证
                    // 据撤的还是根本没跑——落一行再收
                    DiaryStore.shared.add(
                        "起播首帧看门狗：采样层已有解码帧，"
                            + "按首帧证据到达收手（状态回调未送达）"
                    )
                    self.noteFirstFrameEvidence()
                    return
                }
                let waited = Date().timeIntervalSince(waitStart)
                // 解码风暴早退判定（见函数头注）：仅软
                // 件内核 + 回环代理 + 缓冲恒零时成立
                if self.activeKernel == .software,
                   let token = self.softwareProxyToken,
                   self.bufferedPosition == 0 {
                    let liveness = LocalFileServer.shared
                        .proxyLiveness(token: token)
                    var flowing = false
                    if liveness.active, liveness.forwardedBytes > 0,
                       let lastByteAt = liveness.lastByteAt,
                       Date().timeIntervalSince(lastByteAt) <= 1.5 {
                        flowing = true
                    }
                    if flowing,
                       liveness.forwardedBytes >= 512_000 {
                        if stormSampleStart == nil {
                            stormSampleBytes = liveness.forwardedBytes
                            stormSampleStart = Date()
                        } else if waited >= 4.0,
                                  let sampleStart = stormSampleStart,
                                  Date().timeIntervalSince(sampleStart)
                                    >= 1.6,
                                  liveness.forwardedBytes
                                    >= stormSampleBytes + 256_000,
                                  liveness.forwardedBytes >= 1_000_000 {
                            DiaryStore.shared.add(
                                "起播首帧看门狗：代理已流入 \(liveness.forwardedBytes) 字节仍零帧零缓冲，疑似解码错误风暴，提前结束本次尝试"
                            )
                            self.handleFailure(
                                reason: self.loadWasSwitch
                                    ? "swap_no_start" : "open_exception",
                                raw: "起播首帧提前终止（数据流入但解码零帧零缓冲，疑似解码错误风暴）",
                                generation: generation
                            )
                            return
                        }
                    } else {
                        // 字节停涨/未成规模：基线作废，
                        // 不拿陈旧采样误判后续慢开播
                        stormSampleBytes = -1
                        stormSampleStart = nil
                    }
                } else {
                    stormSampleBytes = -1
                    stormSampleStart = nil
                }
                // 本地流吞吐判据每拍查（#562 立、227
                // 提速）：226 把判据排在 waited>=8 后
                // 面，首字节后 4 秒均速早已定性，硬
                // 是又陪等 4 秒才落锤。现 0.4 秒一拍
                // 就查，判据本身以首字节为零点满 4
                // 秒、均速不足 32KB/s 才命中，慢建连
                // 不吃误判。命中跳过传输阶梯直接回
                // 网页（见 handleFailure 涓流支），阶
                // 梯只留静默挂死
                if let trickle = self.localStreamTrickleVerdict() {
                    self.firstFrameTimeoutsThisChain += 1
                    DiaryStore.shared.add(
                        "起播首帧看门狗：\(trickle)，不等 8 秒，跳过传输阶梯直接回网页"
                    )
                    self.handleFailure(
                        reason: self.loadWasSwitch
                            ? "swap_no_start" : "open_exception",
                        raw: trickle,
                        generation: generation
                    )
                    return
                }
                guard waited >= 8 else { continue }
                // 无解码表面悬停（2.3.3，问题 1）：#97
                // 实证——推荐流影子预开时 LazyVStack 离
                // 屏格子不实例化，SoftwarePlayerSurface
                // 从不创建，attach 不执行，softwareControl
                // 恒为 nil；引擎却对着不存在的解码器走
                // 重建/软解/失败全链。无表面时不计超时、
                // 不判解码停滞、不重建、不换软解、不落失
                // 败，只重武装看门狗；表面出现时 attach
                // 调 noteSoftwareSurfaceAttached() 重新
                // 计时。链龄超 75 秒不悬停，落到下面原
                // 路径收口（防无表面永久空转）
                if self.activeKernel == .software,
                   self.softwareControl == nil,
                   self.chainActiveElapsed <= 75 {
                    self.logNoSurfaceSuspensionOnce()
                    waitStart = Date()
                    stormSampleBytes = -1
                    stormSampleStart = nil
                    continue
                }
                if self.activeKernel == .software,
                   let token = self.softwareProxyToken,
                   self.firstFrameWatchdogExtensions < 3 {
                    let liveness = LocalFileServer.shared
                        .proxyLiveness(token: token)
                    if liveness.active, liveness.forwardedBytes > 0,
                       let lastByteAt = liveness.lastByteAt,
                       Date().timeIntervalSince(lastByteAt) <= 5 {
                        self.firstFrameWatchdogExtensions += 1
                        DiaryStore.shared.add(
                            "起播首帧看门狗：代理仍在进字节（已送 \(liveness.forwardedBytes) 字节），延长等待（第 \(self.firstFrameWatchdogExtensions) 次）"
                        )
                        waitStart = Date()
                        stormSampleBytes = -1
                        stormSampleStart = nil
                        continue
                    }
                }
                // 磁力回环流首帧延长（1.0.2）：回环
                // 流直连 127.0.0.1 不走代理，上面两
                // 条字节存活延长都认不出它，旧版 8
                // 秒硬切进恢复链、同流重装三轮落失
                // 败（日记 #820）。磁力仍在下载
                // （速度>0）就延长一轮，共用延长计
                // 数但上限放宽到 7 次（约 64 秒）；
                // 无速度不延长，照旧落锤
                if self.currentRequest?.isMagnetStream
                    == true,
                   self.firstFrameWatchdogExtensions < 7,
                   MagnetPlaybackCoordinator.shared
                       .downloadRate > 0 {
                    self.firstFrameWatchdogExtensions += 1
                    DiaryStore.shared.add(
                        "起播首帧看门狗：磁力仍在下载"
                            + "（\(MagnetPlaybackCoordinator.shared.downloadRate / 1024) KB/s），"
                            + "延长等待（第 \(self.firstFrameWatchdogExtensions) 次）"
                    )
                    waitStart = Date()
                    stormSampleBytes = -1
                    stormSampleStart = nil
                    continue
                }
                // 本地流系统内核字节存活延长（日记
                // #555/#557）：旧版延长只给了软件内核，
                // AVPlayer 这边 8 秒硬切——字节明明在
                // 进、只是 moov 大/节点慢的流和探路
                // 2 字节后静默挂死的流吃同一刀。现在
                // 查资源代理的字节存活（口径与软件侧
                // 一致：在途、有字节、最近字节在 5 秒
                // 内），在进就延长一轮、共用 3 次上
                // 限；挂死形态最近字节早已过期，不延
                // 长，照旧 8 秒落锤进挂死定性换核
                if self.firstFrameWatchdogExtensions < 3,
                   let liveness = self.localStreamByteLiveness(),
                   liveness.activeRequests > 0,
                   liveness.receivedBytes > 0,
                   let lastByteAt = liveness.lastByteAt,
                   Date().timeIntervalSince(lastByteAt) <= 5 {
                    self.firstFrameWatchdogExtensions += 1
                    DiaryStore.shared.add(
                        "起播首帧看门狗：本地流系统内核仍在"
                            + "进字节（资源代理已收 "
                            + "\(liveness.receivedBytes) 字节 · "
                            + "在途 \(liveness.activeRequests) 个请求），"
                            + "延长等待（第 \(self.firstFrameWatchdogExtensions) 次）"
                    )
                    waitStart = Date()
                    stormSampleBytes = -1
                    stormSampleStart = nil
                    continue
                }
                // 切后台硬解失效（日记 310/311）：会话
                // 跨后台后硬解错误已爆发、无首帧，根源
                // 已定性，不计首帧超时、不等第二次超时
                // 再重建——后台/暂停/小窗中悬停等待消
                // 费时机（与无表面悬停同口径），回前台
                // 有播放意图直接软解。App 挂起期间本任
                // 务被冻结、回前台第一拍 waited 已远超
                // 8 秒，也在此直接软解，不落恢复链换
                // 变体
                if self.activeKernel == .software,
                   self.backgroundHardwareDecodeFailed {
                    if UIApplication.shared.applicationState
                        != .active
                        || !self.intentToPlay
                        || self.softwarePipActuallyBlocking {
                        self.markBackgroundHardwareDecodeInvalidated(
                            source: "首帧看门狗"
                        )
                        waitStart = Date()
                        stormSampleBytes = -1
                        stormSampleStart = nil
                        continue
                    }
                    if self.consumeBackgroundHardwareDecodeFailure(
                        source: "回前台首帧看门狗"
                    ) {
                        return
                    }
                }
                // 首帧超时计数（2.2.14，小修 B）：同链
                // 累计，供下面的解码重建定性用；随新链
                // 在 load() 与 decodeRebuildsThisChain
                // 同处重置
                self.firstFrameTimeoutsThisChain += 1
                // 解码重建补口（2.2.14，小修 B）：#43 实
                // 证——同链 7 次首帧超时 + 换变体 5 次、
                // 探针 206 正常、无 403，最终落失败页；
                // 2.2.13 的解码重建只从 ready 后停滞触
                // 发，流没到 ready 永远轮不到。同链首帧
                // 超时反复（≥2 次）且证据指向解码面时，
                // 不再回恢复链换变体/重解析，直接重建
                // 解码会话（同计划同位置重开软件内核，
                // 与 handleSoftwareStall 同一动作、共用
                // decodeRebuildsThisChain 每链 ≤2 上
                // 限）；链总时限 75 秒照旧把关，证据不
                // 足或预算/次数耗尽仍走下面原落锤路径
                // 钉核本地流除外（#562）：本链定性是
                // 传输涓流/挂死，探针 206 在这里不是
                // 解码面证据；同传输重建/软解只会各
                // 白等 8 秒拖延回网页，直接落锤进终
                // 局询问
                if self.activeKernel == .software,
                   !self.chainLocalStreamSoftwarePinned,
                   self.firstFrameTimeoutsThisChain >= 2,
                   self.decodeRebuildsThisChain < 2,
                   self.chainActiveElapsed <= 75,
                   let current = self.currentRequest,
                   let evidence =
                    self.firstFrameTimeoutDecodeEvidence() {
                    self.decodeRebuildsThisChain += 1
                    self.chainRecoverySteps += 1
                    // 链级定性落账（2.2.17）：与
                    // handleSoftwareStall 同口径，终局
                    // 呈现沿用解码类
                    self.chainDecodeStallEvidence = evidence
                    DiaryStore.shared.add(
                        "起播首帧超时定性：同链第 \(self.firstFrameTimeoutsThisChain) 次首帧超时，"
                            + "解码停滞（\(evidence)），重建解码会话"
                            + "（第 \(self.decodeRebuildsThisChain) 次，同计划同位置重开，不换节点）"
                    )
                    var reopen = current
                    if self.currentTime > 1 {
                        reopen.startPosition = self.currentTime
                    }
                    self.lastProgressAt = Date()
                    self.startSoftwareKernel(
                        reopen, generation: self.loadGeneration
                    )
                    self.logDecodeRebuildRearmed()
                    return
                }
                // 软解兜底（2.2.18）：重建上限已用满、证据仍
                // 指解码面时，不再回恢复链换变体——同解码
                // 器同配置再试是 #63 证伪的路。改软解重开
                // 同一变体（链内只兜一次）；链龄超 75 秒
                // 不兜，直接落到下面原落锤路径
                if self.activeKernel == .software,
                   !self.chainLocalStreamSoftwarePinned,
                   self.firstFrameTimeoutsThisChain >= 2,
                   self.decodeRebuildsThisChain >= 2,
                   !self.chainForceSoftwareDecode,
                   self.chainActiveElapsed <= 75,
                   let current = self.currentRequest,
                   let evidence =
                    self.firstFrameTimeoutDecodeEvidence() {
                    self.chainDecodeStallEvidence = evidence
                    self.escalateToSoftwareDecode(
                        reason: "首帧超时定性解码停滞",
                        current: current
                    )
                    return
                }
                // 落锤口径（2.2.5 审查修复）：没延长过
                // 时文案与旧版逐字一致；延长过则带上次
                // 数——旧版写死「8 秒」，延长后实际等
                // 了 16/24/32 秒，日记会误导排查。新
                // 文案不含独立 403，不误触 403 匹配
                let extensions = self.firstFrameWatchdogExtensions
                if extensions > 0 {
                    DiaryStore.shared.add(
                        "起播首帧超时（已延长 \(extensions) 次仍无首帧）（\(self.activeKernel.displayName)），进入恢复链"
                    )
                } else {
                    DiaryStore.shared.add(
                        "起播首帧超时 8 秒（\(self.activeKernel.displayName)），进入恢复链"
                    )
                }
                self.handleFailure(
                    reason: self.loadWasSwitch ? "swap_no_start" : "open_exception",
                    raw: extensions > 0
                        ? "起播首帧超时（已延长 \(extensions) 次仍无首帧）"
                        : "起播首帧超时（8 秒没有首帧）",
                    generation: generation
                )
                return
            }
        }
    }

    /// 首帧证据到达（2.2.2 线 C）：记首帧阶段时间
    /// 戳、撤首帧看门狗，并尝试落起播汇总（软件内
    /// 核已先 ready 时汇总在此补落）。软件内核由
    /// noteSoftwareFirstFrame 转发；系统内核在条目
    /// readyToPlay 置 ready 的同一点记
    private func noteFirstFrameEvidence() {
        // 成功出首帧即清除该主机的 403 记忆：节点
        // 已恢复，后续起播不再避让它
        Host403MemoryStore.clear(
            host: currentRequest?.url?.host
        )
        if stageFirstFrameAt == nil {
            stageFirstFrameAt = Date()
        }
        firstFrameEvidenceSeen = true
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = nil
        logStartupTimingIfNeeded()
    }

    /// 起播耗时汇总（2.2.2 线 C）：落 ready 时记一
    /// 行，各段为相邻事件点之间的耗时；事件点缺失
    /// 的段记 -。软件内核先 ready 后首帧时等首帧证
    /// 据到齐再落行（帧永不到则由首帧看门狗接手，
    /// 不落汇总）；切集与冷启动都记
    private func logStartupTimingIfNeeded() {
        guard !startupTimingLogged, phase == .ready else { return }
        if activeKernel == .software, stageFirstFrameAt == nil {
            return
        }
        startupTimingLogged = true
        func segment(_ from: Date?, _ to: Date?) -> String {
            guard let from, let to else { return "-" }
            return "\(Int(to.timeIntervalSince(from) * 1000))ms"
        }
        let resolveText = stageResolveDurationMs.map { "\($0)ms" } ?? "-"
        let gateText = segment(loadStartedAt, stageGateDecidedAt)
        let openText = segment(
            stageGateDecidedAt ?? loadStartedAt, stageKernelOpenAt
        )
        let frameText = segment(stageKernelOpenAt, stageFirstFrameAt)
        DiaryStore.shared.add(
            "起播耗时：取址 \(resolveText) · 门控 \(gateText)"
                + " · 打开 \(openText) · 首帧 \(frameText)"
                + "（\(currentRequest?.title ?? "")）"
        )
    }

    // MARK: 播放控制

    /// 用户显式点播（181）：清外部暂停保持后播放，
    /// 远程命令/暂停标记等明确用户动作走这里；
    /// 程序性续播走 play() 受保持门控
    func playFromUserCommand() {
        externalPauseHold = false
        play()
    }

    func play() {
        // 关停门：迟到的续播（中断结束/stall 自愈/看门
        // 狗）不许把已关停引擎拉回出声；显式 load 已清
        // 标记，正常复用不受影响
        guard !didShutdown, !loadRetired else { return }
        // 外部暂停保持门（181）：音频中断中程序性
        // 续播一律落空，不顶掉来电暂停
        guard !externalPauseHold else { return }
        // 全局单声音：任何新播放开始前先停掉其他有
        // 出声意图的引擎（含缓冲中未 isPlaying 的），
        // 不靠各调用方记得 claim
        claimAudibleFocus()
        // build263：play 入口补激活音频会话（影子
        // 接管/续播/切集后 play 都经此，不再无声）
        Self.ensureAudioSessionActive(reason: "play 起播")
        intentToPlay = true
        Self.refreshFullWarmGate(force: true)
        // 后台链前台接管（2.2.17）：play() 是装载被
        // 呈现给用户的落点（影子接管/续播/手势播放
        // 都经此），链自此按前台链对待——之后终局
        // 失败照常落失败页，不走后台链的静默收口
        chainIsBackground = false
        // 恢复播放刷新卡死判定基线（修复轮 14，H7）：
        // 暂停期间位置本就不动，那段时间不算停滞，
        // 否则长暂停后一恢复就被看门狗误判卡死
        lastProgressAt = Date()
        if activeKernel == .software {
            // 切后台硬解已失效待消费（日记 310/311）：
            // 后台暂停回来点播、或失败态点播时，不对
            // 死会话 kernelPlay 空转等爆发监测再走重
            // 建阶梯，直接软解同位置重开（重开后由内
            // 核按 intentToPlay 自动起播）
            if consumeBackgroundHardwareDecodeFailure(
                source: "点播"
            ) {
                isPlaying = true
                return
            }
            // 失败态空转（2.3.0，症状 1 H3）：死会话的
            // kernelPlay 无操作，却把 isPlaying 置 true，
            // 堵死回前台补续播的 !isPlaying 判据——失败态
            // 不碰内核、isPlaying 如实落假
            guard phase != .failed else {
                isPlaying = false
                return
            }
            softwareControl?.kernelPlay()
            softwareControl?.kernelSetRate(playbackRate, realign: false)
            isPlaying = true
            // 接管落点即时上屏复核（2.2.15）：接管/
            // 续播的 play 是画面该上屏的时刻，排一
            // 次复核（装载期已评过则自动跳过）
            scheduleImmediatePresentationCheck()
            return
        }
        player.rate = playbackRate
    }

    func pause() {
        intentToPlay = false
        // build263：暂停后整集预下可恢复（无出声
        // 意图时不与播放抢带宽）
        Self.refreshFullWarmGate(force: true)
        if !stallHintText.isEmpty { stallHintText = "" }
        // 中断中用户明确暂停：中断结束不再续播
        wasPlayingBeforeInterruption = false
        // 用户暂停即结束租约（2.3.7，R1）：无播放
        // 意图，后台恢复不必再留时间
        endPlaybackBackgroundLease()
        if activeKernel == .software {
            softwareControl?.kernelPause()
            isPlaying = false
            onPaused?(currentTime, duration)
            return
        }
        player.pause()
        onPaused?(currentTime, duration)
    }

    /// 软件内核 seek 串行化状态（优化轮 ㉔）：队列
    /// 深度 1——在飞一个、只记最新目标；旧版每次调
    /// 用都直发内核，拖动时一串 seek 叠着取流解密，
    /// 卡界面甚至挂死不播
    private var softwareSeekInFlight = false
    private var softwareSeekIssuedTarget: Double = 0
    private var softwareSeekLatestTarget: Double = 0
    private var softwareSeekOrigin: Double = 0
    private var softwareSeekSerial = 0
    /// 系统内核 seek 在飞目标（日记 311）：落地前
    /// tick 报的仍是 seek 前旧位置，靠它守卫不采
    /// 纳；完成回调清掉，串号防旧回调清新 seek
    private var avSeekTarget: Double?
    private var avSeekSerial = 0

    func seek(to seconds: Double) {
        // 钳制（181）：NaN/inf 直接落空；已知时长时
        // 不许 seek 到时长之外（旧版只钳下限，拖过
        // 片尾/远程命令给超大位置会把位置钉在片外、
        // 触发假播完或 seek 永不落地）。上限留
        // 0.5 秒不贴片尾终点
        guard seconds.isFinite else { return }
        var target = max(0, seconds)
        if duration.isFinite, duration > 0 {
            target = min(target, max(0, duration - 0.5))
        }
        lastProgressAt = Date()
        // 拖回进度即续播（2.2.12）：播完后拖回片头/
        // 片中是重看，清除已播完标记、恢复停滞判定
        playbackEnded = false
        if activeKernel == .software {
            requestSoftwareSeek(target)
            return
        }
        seekAV(to: target)
    }

    /// 拖动 seek 预取（网飞猫长片无感）：手指拖动/
    /// scrub 期间按目标时间预下落点分片进 loader
    /// 缓存，松手 seek 命中内存回放。节流：目标移动
    /// 不足 4 秒不重复触发；软件内核直连 FFmpeg 无
    /// 此缓存，跳过
    private var lastSeekPrefetchTarget = -Double.infinity
    private var lastSeekPrefetchAt = Date.distantPast
    func prefetchSeekTarget(_ target: Double) {
        guard activeKernel != .software, let loaderKey,
              duration > 300 else { return }
        let now = Date()
        guard abs(target - lastSeekPrefetchTarget) >= 4
            || now.timeIntervalSince(lastSeekPrefetchAt) >= 0.8
        else { return }
        lastSeekPrefetchTarget = target
        lastSeekPrefetchAt = now
        resourceLoader.prefetchSeekTarget(time: target, key: loaderKey)
    }

    /// 包含位置的已缓冲区间向前还有多少秒（187：
    /// 从 seek 落地/stall 恢复两处链式 map/filter/map/max
    /// 抽出显式类型小函数，防整表达式 type-check 超时；
    /// 口径不变：start ≤ 位置+0.5 且 end > 位置的区间
    /// 取 end-位置 最大值，无此区间回 0）
    private static func loadedAheadSeconds(
        item: AVPlayerItem, from position: Double
    ) -> Double {
        var best: Double = 0
        let ranges: [NSValue] = item.loadedTimeRanges
        for value in ranges {
            let range: CMTimeRange = value.timeRangeValue
            let start: Double = range.start.seconds
            let end: Double = range.end.seconds
            guard start <= position + 0.5, end > position else {
                continue
            }
            let candidate: Double = end - position
            if candidate > best {
                best = candidate
            }
        }
        return best
    }

    /// 系统内核 seek（日记 311）：先把界面位置钉
    /// 到目标并立守卫，落地前 tick 的旧位置不采
    /// 纳（见 tick）；完成回调撤守卫，之后位置以
    /// 内核实报为准（关键帧落点偏差如实显示）
    private func seekAV(
        to target: Double, completion: (() -> Void)? = nil
    ) {
        avSeekSerial += 1
        let serial = avSeekSerial
        avSeekTarget = target
        currentTime = target
        lastPosition = target
        lastProgressAt = Date()
        resetStallLedger(position: target)
        // 连点/连拖时取消在飞 seek 直达最新目标，
        // 容差前后各 1 秒走关键帧快落（zero 容差
        // 精确 seek 是双击/拖拽落位慢的主因）
        player.currentItem?.cancelPendingSeeks()
        // stall 加深过的前向缓冲目标随 seek 复位（网
        // 飞猫 seek 无感）：卡过一次加深到 30 秒后不
        // 复位，后续每次 seek 的「攒够」门槛都更深、
        // 越 seek 越慢；复位回场景基线，stall 再加深
        // 不复位 stall 加深过的前向缓冲：138 复位到 15
        // 后晚高峰线路 seek 落地反复欠载碎卡，装前正常
        // 的口径是只加深不回退
        // 187 拆表达式：时间/容差先落显式类型局部量，
        // 完成回调只转发小函数（本体见
        // handleAVSeekCompletion），整段不再一个表达式
        // 套嵌套闭包+链式计算，防 type-check 超时；
        // completion 仍无条件补发（含 self 已释放时）
        let seekTime: CMTime = CMTime(
            seconds: target, preferredTimescale: 600)
        let seekTolerance: CMTime = CMTime(
            seconds: 1, preferredTimescale: 600)
        player.seek(
            to: seekTime,
            toleranceBefore: seekTolerance,
            toleranceAfter: seekTolerance
        ) { [weak self] finished in
            if let self {
                self.handleAVSeekCompletion(
                    finished: finished, serial: serial, target: target)
            }
            completion?()
        }
        // 系统 seek 硬超时 6 秒（181，与软件内核同
        // 口径）：旧版完成回调不来时 avSeekTarget
        // 守卫永不撤、tick 位置被钉死在目标位、续播
        // completion 永不触发。超时撤守卫、推进串号
        // 使迟到回调落空、补发 completion 让续播
        // 链继续，意图在播则 play() 抢恢复
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            [weak self] in
            guard let self, self.avSeekSerial == serial,
                  self.avSeekTarget != nil else { return }
            DiaryStore.shared.add(
                "系统内核 seek 超时 6 秒，撤守卫按实报位置继续")
            self.avSeekTarget = nil
            self.avSeekSerial += 1
            completion?()
            if self.intentToPlay, self.phase == .ready {
                self.play()
            }
        }
    }

    /// 系统内核 seek 完成回调本体（187 从 seekAV 的
    /// 尾随闭包抽出单独 type-check，逻辑逐字不变）：
    /// 串号对上才撤守卫；落地抢播见内注
    private func handleAVSeekCompletion(
        finished: Bool, serial: Int, target: Double
    ) {
        guard avSeekSerial == serial else { return }
        avSeekTarget = nil
        // seek 落地抢播（网飞猫 seek 无感）：
        // automaticallyWaitsToMinimizeStalling
        // 会等缓冲攒够 likelyToKeepUp 才恢复，
        // 落点分片已到也要多转一截。落点前向
        // 已有 ≥1.5 秒或系统判可续播就
        // playImmediately 立刻出画；缓冲还空
        // 则不硬抢，等 stall 抢恢复路径兜底，
        // 防抢播后立刻二次 stall 更碎
        guard finished, intentToPlay,
              let item = player.currentItem else { return }
        let ahead: Double = Self.loadedAheadSeconds(
            item: item, from: target)
        let likelyToKeepUp: Bool = item.isPlaybackLikelyToKeepUp
        guard likelyToKeepUp || ahead >= 4 else { return }
        // seek 完成回调队列未定，抢播与
        // @Published 回主线程发
        DispatchQueue.main.async { [weak self] in
            guard let self, self.intentToPlay,
                  self.avSeekSerial == serial,
                  self.player.currentItem === item else { return }
            self.player.playImmediately(
                atRate: self.playbackRate
            )
            self.isPlaying = true
        }
    }

    /// 软件内核 seek 入口（优化轮 ㉔）：一串 seek 只
    /// 保留最新目标——在飞时只更新目标不新发，等在
    /// 飞的落地后直接追最新目标
    private func requestSoftwareSeek(_ target: Double) {
        if !softwareSeekInFlight {
            softwareSeekOrigin = currentTime
        }
        currentTime = target
        softwareSeekLatestTarget = target
        resetStallLedger(position: target)
        if softwareSeekInFlight { return }
        issueSoftwareSeek(target)
    }

    private func issueSoftwareSeek(_ target: Double) {
        softwareSeekInFlight = true
        softwareSeekIssuedTarget = target
        softwareSeekSerial += 1
        let serial = softwareSeekSerial
        softwareControl?.kernelSeek(to: target)
        // seek 硬超时 6 秒（优化轮 ㉔）：内核 seek 挂
        // 死（代理按新偏移取流不回）时放弃本次、回
        // seek 前的位置续播，绝不挂死界面
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.softwareSeekInFlight,
                  self.softwareSeekSerial == serial else { return }
            DiaryStore.shared.add(
                "软件内核 seek 超时 6 秒，放弃并回原位 "
                    + "\(safeSecondsInt(self.softwareSeekOrigin)) 秒续播"
            )
            self.softwareSeekInFlight = false
            self.softwareSeekSerial += 1
            self.currentTime = self.softwareSeekOrigin
            self.softwareControl?.kernelSeek(to: self.softwareSeekOrigin)
        }
    }

    /// 软件内核 seek 落地（coordinator 的 seek 完成
    /// 回调与进度探测共用）：有更新的目标在等就直
    /// 接追过去，没有就收尾
    func noteSoftwareSeekFinished() {
        guard softwareSeekInFlight else { return }
        softwareSeekInFlight = false
        softwareSeekSerial += 1
        if abs(softwareSeekLatestTarget - softwareSeekIssuedTarget) > 0.5 {
            issueSoftwareSeek(softwareSeekLatestTarget)
        }
    }

    /// 长按倍速的临时速率：只改当前内核的实际速率，
    /// 不动 playbackRate（松手后由调用方恢复为常速值）
    func applyTransientRate(_ rate: Float) {
        applyRateToKernel(rate, realign: false)
    }

    /// 速率下发单口（2.4.0 音画同步）：双内核统一经此，
    /// 系统内核直接设 rate（AVPlayer 内部音视频同钟），
    /// 软件内核由协调器切速后重对齐时钟
    private func applyRateToKernel(_ rate: Float, realign: Bool = true) {
        if activeKernel == .software {
            softwareControl?.kernelSetRate(rate, realign: realign)
        } else if intentToPlay {
            player.rate = rate
        }
    }

    func togglePlayPause() {
        // 统一按播放意图分流，与图标口径一致
        // （isPaused = !intentToPlay）：旧版软件内核
        // 按 isPlaying、系统内核按 timeControlStatus，
        // 加载/缓冲中意图在播但实际未播时图标显暂停
        // 键、点按却走 play() 空转，假活点不动。现
        // 意图在播点按即 pause()（意图落假、图标翻
        // 播放键），意图暂停点按即 play()，双内核同路
        // 终局态特判（核验修复）：播完/失败时意图多半
        // 还在播，旧路第一下只 pause() 翻意图、画面毫
        // 无动作，第二下 play() 又落在片尾/死会话上空
        // 转。失败态直接走手动重试（先立意图，retry
        // 的 load 才带 autoplay；play() 对死会话本就
        // 空转，见 play 的 .failed 守卫）；播完态回片
        // 头重播（seek 清 playbackEnded，onEnded 已在
        // 播完当刻触发过、连播路径不受影响）。缓冲中
        // 不进特判，仍是意图在播点按即暂停
        if phase == .failed {
            intentToPlay = true
            retryFromUI(fromStart: false)
            return
        }
        if playbackEnded {
            seek(to: 0)
            play()
            return
        }
        if intentToPlay { pause() } else { playFromUserCommand() }
    }

    var isPaused: Bool { !intentToPlay }

    // MARK: 恢复（对齐 Flutter PlaybackRecovery）

    private func handleFailure(
        reason: String, raw: String, formatFatal: Bool = false,
        generation: Int? = nil
    ) {
        // 代次绑定（代次绑定修复）：带代次的失败只许
        // 作用于同代次的装载。旧代次的看门狗/内核回调
        // 迟到时在此静默收手——不咨询恢复链时钟（旧
        // 链的 75 秒总时限曾把正在正常播放的新装载
        // 打落失败页）、不触发整段重载、不写当前装载
        // 的失败记账。不带代次的调用是引擎自身当前状
        // 态路径（周期 tick 卡死判定等），按当前代次
        // 处理、语义不变
        if let generation, generation != loadGeneration {
            DiaryStore.shared.add(
                "恢复链：过期代次（\(generation)，当前 \(loadGeneration)）的失败已忽略"
            )
            return
        }
        // 后台恢复租约（2.3.7，R1）：后台进恢复链
        // 时开始——首帧超时/加载超时类失败不走
        // handleSoftwareStall，此处是唯一入口
        if UIApplication.shared.applicationState != .active,
           intentToPlay {
            beginPlaybackBackgroundLeaseIfNeeded()
        }
        // 装载已随释放作废（2.2.9）：已释放装载的迟
        // 到失败（看门狗漏网/内核回调/周期卡死判定）
        // 不许再进恢复链——链的「无剩余变体→重装同
        // 一计划」会给已丢弃的引擎重新装载并武装新
        // 看门狗，链就此自持。整链在此静默终止；正
        // 常装载从不置此标记，当前代次失败语义不变
        if loadRetired {
            DiaryStore.shared.add(
                "恢复链：装载已随释放作废，失败不再处理"
            )
            return
        }
        // 引擎已关停（2.2.11）：退出播放页后迟到的
        // 内核失败（在途打开的 FFmpeg 报错、加载超
        // 时、看门狗漏网）不许再进恢复链——#25/#27
        // 实证：关停后 0.1 秒到的失败照旧排恢复、
        // 6 秒后重装同一死计划，链在已退出的引擎
        // 上复活、走到失败页。shutdown() 已取消在
        // 途任务，但取消拦不住「关停后新到」的失败
        // 回调，这里是唯一关口。正常装载从不关停，
        // 当前代次失败语义不变
        if didShutdown {
            DiaryStore.shared.add(
                "恢复链：引擎已关停，失败不再处理"
            )
            return
        }
        lastRawError = raw
        // 链级 403 见证（2.2.17）：任一次失败带严格
        // 403 口径即落账，供 failNow 落页文案区分
        // 「节点 403 拒绝」（终局原始错误常已换成内
        // 核笼统错误，403 定性会丢，见 #54）
        if Self.failureLooksLikeHTTP403Strict(raw) {
            chainSawHTTP403 = true
            // 403 主机记忆（跨链 1 小时）：实播严格
            // 403 的主机落盘，后续起播/预解析优先
            // 备用其他主机（见 Host403MemoryStore）
            Host403MemoryStore.record(
                host: currentRequest?.url?.host
            )
        }
        guard !recovering, phase != .failed else { return }
        // IP 线代理分片 -12881 中心拦截（日记 #373）：
        // 播放列表 ready 后分片才失败走 FailedToPlayToEnd，
        // 绕过打开失败的直连/换核档进恢复链换线循环。
        // 此处一处覆盖全部入口：记失败记忆（下集直连
        // 优先），本集立刻换软件内核，不烧恢复预算
        if activeKernel == .avplayer,
           !triedSoftwareThisChain,
           let request = currentRequest, request.url != nil,
           !request.isLocal,
           IPLiteralTLS.isIPLiteralHTTPS(request.url),
           raw.contains("-12881")
               || raw.contains("custom url not redirect") {
            // 不论代理/直连：IP 线 -12881 且未试软件即换
            // 核；代理失败记忆只在真走代理时记
            if currentLoadUsedProxy {
                ProxyFailureMemoryStore.record(for: request)
            }
            DiaryStore.shared.add(
                "路由：IP 线 -12881（\(currentLoadUsedProxy ? "代理" : "直连")），换软件内核"
            )
            var routed = request
            if currentTime > 1 {
                routed.startPosition = currentTime
            }
            startSoftwareKernel(routed, generation: loadGeneration)
            return
        }
        // 本地流静默挂死与钉核终局（日记 #555/
        // #557）：两支都排在变体排除记账之前——挂
        // 死的地址没罪（探针活着），记进排除集只会
        // 让终局询问拿回的新线计划被轮换改选；钉核
        // 终局同理不记账、不轮换。非本地流两支都在
        // 标记守卫处落空，红果等原生源分毫不动
        // 涓流直接回网页（227）：226 让涓流走传
        // 输阶梯（AVPlayer 直连对照 → FFmpeg 自
        // 有 http），真机连验下来每级都只是再白
        // 等一轮，主人凌晨陪试同一集。定速坐实、
        // 原因没查实，就不拿主人时间赌形态修
        // 法——涓流命中先记一小时记忆、取消旧代
        // 理任务、后台跑干净探针取证，终局询问
        // 交会话层；记忆在场时会话层取到同形态
        // 流直接回网页，不会原样重播。阶梯从此
        // 只留静默挂死（无字节/无回调，那是传输
        // 换得动的形态）
        if finishTrickleLocalStreamFailure(
            reason: reason, raw: raw) {
            return
        }
        if swapToSoftwareAfterLocalStreamSilentHang(
            raw: raw, generation: generation ?? loadGeneration
        ) {
            return
        }
        if finishPinnedLocalStreamFailure(
            reason: reason, raw: raw
        ) {
            return
        }
        // 变体轮换记账（2.2.5 线 A）：本次打开在出首
        // 帧前失败（首帧看门狗/加载兜底/内核报错都
        // 汇到这里），把实际打开的所选变体地址记入
        // 链级排除集，后续链内重取址跳过它改选。出
        // 首帧后的失败（中途卡死、提前结束）与变体
        // 本身无关，不记
        if !firstFrameEvidenceSeen, let failedURL = currentRequest?.url {
            chainExcludedVariantURLs.insert(failedURL.absoluteString)
            // 主机级记账（2.2.5 线 A 补充）：按主机
            // 累计失败变体；实播 403 的主机单独标记，
            // 供轮换时整台排除。内核报错一落到这里
            // 即同步记账，下一轮重取址立即改选，不
            // 等任何超时。403 判死整台主机的代价大，
            // 标记用严格口径（带 HTTP 语境，2.2.5
            // 审查修复），防字节数文案误杀
            if let host = failedURL.host, !host.isEmpty {
                chainFailedVariantURLsByHost[host, default: []]
                    .insert(failedURL.absoluteString)
                if Self.failureLooksLikeHTTP403Strict(raw) {
                    chainHTTP403Hosts.insert(host)
                }
            }
        }
        // 带密钥系统解密尝试失败回软件（红果优先
        // 系统播放器）：首帧超时/加载超时/停滞/播
        // 到尾失败等汇到恢复链入口的系统侧失败，
        // 先回软件内核带钥同计划再试，不烧恢复预
        // 算换变体——变体同为加密流，换档救不了系
        // 统解密本身。变体排除记账已在上方落账，
        // 软件再败时恢复轮换仍跳过本变体。403 与
        // 已试软件的情形 helper 内放行回既有链
        if fallbackToSoftwareAfterCENCSystemFailure(
            raw: raw,
            formatFatal: formatFatal || failureIsFormatFatal,
            generation: generation ?? loadGeneration
        ) {
            return
        }
        // 回环打开失败豁免（2.2.7 修复 3）：本次打开
        // 走本机回环代理、失败又是打开类（连不上、
        // 打不开）时，本质是代理端口死亡这类瞬时
        // 传输故障——链内重开会重新注册代理、天然
        // 换新端口即可恢复，不许被先前误置的
        // chainFormatFatal 钉进下面「同计划确认 1
        // 次、不许轮换」的格式死局。豁免口径刻意收
        // 窄（判定见 isLoopbackOpenFailure：回环打开
        // + 打开类特征 + 无格式类特征 + 探针未判不
        // 支持，四条全中才豁免）；真损坏文件与探针
        // .unsupported 的既有定性原样不动
        let loopbackOpenFailure = Self.isLoopbackOpenFailure(
            openedURL: activeKernel == .software
                ? softwareRequest?.url : nil,
            raw: raw,
            probeUnsupported: probeVerdict?.support == .unsupported
        )
        if loopbackOpenFailure {
            DiaryStore.shared.add(
                "恢复链：回环代理打开失败，按网络故障换路重试（不进格式定性）"
            )
        }
        if !loopbackOpenFailure, formatFatal || failureIsFormatFatal {
            // 确定性失败（媒体损坏/格式不受支持）：同一
            // 计划最多再重取 1 次确认，不进 6 次恢复阶梯。
            // 1.3 build 3 真机实测：同一计划被整体重试
            // 十余次、每次错误完全相同，纯属风暴重试。
            // 确认重试保持同计划口径：置一次性标记，
            // scheduleRecovery 本轮跳过变体轮换（排除
            // 记账照常），不把「确认」悄悄变成「换一
            // 个变体再试」（2.2.5 审查修复）
            chainFormatFatal = true
            guard formatFailureRetries < 1, onRecover != nil else {
                failNow(reason: reason, raw: raw)
                return
            }
            formatFailureRetries += 1
            recoveryAttempts += 1
            if recoveryRefreshes < 3 { recoveryRefreshes += 1 }
            chainSkipRotationOnce = true
            loadingMessage = "正在重新获取播放地址确认"
            phase = .loading
            scheduleRecovery(reason: reason, raw: raw, attempt: recoveryAttempts)
            return
        }
        // 切后台硬解失效拦截（日记 310/311）：会话跨
        // 后台且硬解错误已爆发时，失败（首帧超时/
        // 加载兜底/内核报错汇到这里）根源已定性为
        // VT 会话被作废——后台只标记待消费，不记变
        // 体排除之外的任何阶梯步数、不落失败页；回
        // 前台直接软解，不先重建硬解。403/回环打开
        // 失败是数据面证据，照旧进链
        if activeKernel == .software,
           backgroundHardwareDecodeFailed,
           !loopbackOpenFailure,
           !Self.failureLooksLikeHTTP403Strict(raw) {
            if UIApplication.shared.applicationState != .active
                || !intentToPlay
                || softwarePipActuallyBlocking {
                markBackgroundHardwareDecodeInvalidated(
                    source: "恢复链入口"
                )
                return
            }
            if consumeBackgroundHardwareDecodeFailure(
                source: "回前台恢复链入口"
            ) {
                return
            }
        }
        // 解码定性阶梯拦截（#108）：本链已定性解码停
        // 滞时，后续失败（首帧超时/加载兜底/内核报
        // 错）不再进变体轮换——各变体同编码同解码
        // 器，换画质档/同主机节点救不了硬解会话失效
        // （#108 定性后仍轮换同主机 #5→#1→#2→#3→
        // #4，首帧超时 6 次无失败页）。阶梯在此收
        // 口：重建未满先重建、软解未试先软解、都试
        // 过直接落失败页。例外：403 严格口径与回环
        // 打开失败是数据面证据，照旧进轮换/重取址，
        // 不被旧解码定性钉死
        if activeKernel == .software,
           let decodeEvidence = chainDecodeStallEvidence,
           !loopbackOpenFailure,
           !Self.failureLooksLikeHTTP403Strict(raw),
           let current = currentRequest {
            if decodeRebuildsThisChain < 2 {
                decodeRebuildsThisChain += 1
                chainRecoverySteps += 1
                DiaryStore.shared.add(
                    "恢复链解码阶梯：已定性解码停滞"
                        + "（\(decodeEvidence)），不轮换同编码变体，"
                        + "重建解码会话（第 \(decodeRebuildsThisChain) 次，"
                        + "同计划同位置重开）"
                )
                var reopen = current
                if currentTime > 1 {
                    reopen.startPosition = currentTime
                }
                lastProgressAt = Date()
                startSoftwareKernel(reopen, generation: loadGeneration)
                logDecodeRebuildRearmed()
                return
            }
            if !chainForceSoftwareDecode {
                // 与 75 秒收口补问同口径：已超总时限
                // 时软解最后一搏顺延 20 秒预算
                if chainActiveElapsed > 75 {
                    chainStartedAt = chainStartedAt
                        .addingTimeInterval(20)
                }
                escalateToSoftwareDecode(
                    reason: "解码定性后恢复拦截", current: current
                )
                return
            }
            DiaryStore.shared.add(
                "恢复链解码阶梯：重建与软解均已试过仍失败"
                    + "（\(decodeEvidence)），不轮换同编码变体，落失败页"
            )
            failNow(reason: reason, raw: raw)
            return
        }
        // 恢复链总时限（优化轮 ⑮）：单次用户播放从
        // 发起到落失败页最多 75 秒——旧版阶梯 6 次尝
        // 试叠加每次最长 30 秒加载超时与无超时的重新
        // 取址，能转好几分钟，观感就是无限转圈。
        // 2.2.5 线 A：时限改按前台活跃时长计
        // （chainActiveElapsed，退后台挂起段扣除），
        // 不再按墙钟一回来就判死
        // 软解兜底收口补问（2.3.0，症状 5 H2；2.3.7
        // 放宽，R3）：75 秒收口原本不经过兜底评估——
        // 重建 #2 与收口同秒落地时兜底永无机会（#76/
        // #81：重建 2/2 用满后本窗无软解兜底行）。收口
        // 前先问一次：软解未试过、且链已卡死（解码停
        // 滞重建已用满，或首帧超时 ≥2 次）时，改软解
        // 重开并把总时限顺延 20 秒（链时钟前移 20 秒），
        // 而不是直接终局；链内只兜一次
        // （chainForceSoftwareDecode 置位后本支不再命
        // 中）。2.3.7 放宽的理由：#101 影子链首帧超时
        // 撞 75 秒终局时全程无兜底行——首帧超时不一
        // 定能定性为解码停滞（证据不指向解码面），旧
        // 门槛把它挡在门外；收口已是最后一搏，软解重
        // 开一次的代价远小于直接终局
        if chainActiveElapsed > 75,
           activeKernel == .software,
           !chainForceSoftwareDecode,
           let current = currentRequest,
           (chainDecodeStallEvidence != nil
            && decodeRebuildsThisChain >= 2)
           || firstFrameTimeoutsThisChain >= 2 {
            chainStartedAt = chainStartedAt.addingTimeInterval(20)
            DiaryStore.shared.add(
                "恢复链 75 秒收口前补问软解兜底：链已卡死（"
                    + "解码停滞重建 \(decodeRebuildsThisChain)/2"
                    + " · 首帧超时 \(firstFrameTimeoutsThisChain) 次）"
                    + "，改软解重开并顺延预算 20 秒"
            )
            escalateToSoftwareDecode(
                reason: "75 秒收口前补问", current: current
            )
            return
        }
        if chainActiveElapsed > 75 {
            if beginLocalFinalAsk(
                reason: reason, raw: raw,
                cap: "75 秒总时限") { return }
            DiaryStore.shared.add(
                "恢复链已达总时限 75 秒，停止重试"
            )
            failNow(reason: reason, raw: raw)
            return
        }
        // 恢复链总步数封顶（#108）：75 秒按前台活跃
        // 时长计，后台挂起扣除后链龄迟迟不到限；重
        // 建/软解又不计 recoveryAttempts——两类手
        // 段交替时整链无总上限（#108 首帧超时 6 次、
        // 轮换 4 个变体仍不落页，用户手动退出）。步
        // 数（重建+软解+取址重装）封顶 8：到顶先补
        // 问一次软解（未试过且链已卡死时），否则落
        // 失败页，不再无限转圈
        if chainRecoverySteps >= 8 {
            if activeKernel == .software,
               !chainForceSoftwareDecode,
               let current = currentRequest,
               chainDecodeStallEvidence != nil
                || firstFrameTimeoutsThisChain >= 2 {
                DiaryStore.shared.add(
                    "恢复链步数已达上限 8 步，收口前补问软解兜底"
                )
                escalateToSoftwareDecode(
                    reason: "恢复链步数上限收口前补问",
                    current: current
                )
                return
            }
            if beginLocalFinalAsk(
                reason: reason, raw: raw,
                cap: "8 步上限") { return }
            DiaryStore.shared.add(
                "恢复链已达总步数上限 8 步，停止重试，落失败页"
            )
            failNow(reason: reason, raw: raw)
            return
        }
        guard recoveryAttempts < 6, onRecover != nil else {
            // 恢复预算耗尽仍没打开、软件内核还没试过：
            // 先换软件内核同计划再试一次。
            // 直链类地址系统内核打不开时，旧版
            // Flutter 靠 FFmpeg 系播放器打开，原生这边
            // 对应的就是软件内核；此前只有格式类失败
            // 才换内核，普通打开失败把 6 次刷新全花在
            // 同一个注定打不开的内核上。双内核都败才
            // 落失败页，与软件内核侧的闭环口径一致。
            // 本地文件不走此路（失败与内核无关）。
            // 本地流确定性传输失败也不走：软件内
            // 核经回环代理还是 URLSession 拉同一批
            // 死地址，ATS/404 原样重演，全线死了
            // 就交会话层回网页，不再多转一轮
            if activeKernel == .avplayer, !triedSoftwareThisChain,
               localStreamDeterministicLabel(raw) == nil,
               let current = currentRequest, current.url != nil,
               !current.isLocal {
                DiaryStore.shared.add("路由：系统内核多次打开失败，换软件内核再试")
                var routed = current
                if currentTime > 1 {
                    routed.startPosition = currentTime
                }
                startSoftwareKernel(routed, generation: loadGeneration)
                return
            }
            if beginLocalFinalAsk(
                reason: reason, raw: raw,
                cap: "6 次尝试上限") { return }
            failNow(reason: reason, raw: raw)
            return
        }
        recoveryAttempts += 1
        let attempt = recoveryAttempts
        let isRefresh = recoveryRefreshes < 3
        if isRefresh { recoveryRefreshes += 1 }
        // 文案与轮换对齐（2.2.5 审查修复）：「正在
        // 切换备用线路」只在刷新额度用满、且最近一
        // 轮恢复真的改选过变体时显示；没换过显示
        // 中性文案，不再按次数机械声称在切换线路
        loadingMessage = !isRefresh && chainLastRecoveryRotated
            ? "正在切换备用线路" : "正在重新获取播放地址"
        phase = .loading
        scheduleRecovery(reason: reason, raw: raw, attempt: attempt)
    }

    private final class TimeoutOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if resumed { return false }
            resumed = true
            return true
        }
    }

    /// 带硬超时的异步执行（优化轮 ⑮）：超时返回 nil，
    /// 原任务随任务组取消
    private func withTimeout<T>(
        seconds: Double, _ operation: @escaping () async -> T?
    ) async -> T? {
        // continuation 竞速硬超时：task group 取消后仍
        // 等不响应取消的取址收尾，超时不硬；先到者
        // resume、迟到结果丢弃
        return await withCheckedContinuation { continuation in
            let once = TimeoutOnce()
            Task {
                let value = await operation()
                if once.claim() {
                    continuation.resume(returning: value)
                }
            }
            Task {
                try? await Task.sleep(
                    nanoseconds: UInt64(seconds * 1_000_000_000)
                )
                if once.claim() {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// 播放后台恢复租约实例（2.3.7，R1）：退后台
    /// 有播放意图时开始，回前台/链终局/用户暂停时
    /// 结束；后台检出恢复时也开始（覆盖退后台后
    /// 一段时间才出现的停滞）
    private var playbackBackgroundLease: PlaybackBackgroundLease?

    /// 开始播放后台恢复租约（2.3.7，R1）：幂等
    private func beginPlaybackBackgroundLeaseIfNeeded() {
        if playbackBackgroundLease == nil {
            playbackBackgroundLease = PlaybackBackgroundLease()
        }
        playbackBackgroundLease?.start(
            named: "lvguo-playback-recovery"
        )
    }

    /// 结束播放后台恢复租约（2.3.7，R1）：幂等
    private func endPlaybackBackgroundLease() {
        playbackBackgroundLease?.finish()
        playbackBackgroundLease = nil
    }

    /// app 退后台（2.2.5 线 A）：恢复链计时进入挂
    /// 起段；重复进入不叠加（以首个时刻为准）
    func noteAppBackgrounded() {
        if chainSuspendedSince == nil {
            chainSuspendedSince = Date()
        }
        // 切后台硬解快照（日记 310/311）：软件内核
        // 硬解会话跨后台可能被系统作废，先记下硬解
        // 错误计数基线，回前台凭增量定性。播放页在
        // 本函数之后才按后台播放开关 pause()，故此
        // 处不以 intentToPlay 为门槛——后台暂停的会
        // 话同样会失效，点播时凭快照直接软解。已有
        // 快照（上轮回前台尚未证明健康）保留最早基
        // 线，增量累计不清零
        if activeKernel == .software,
           !chainForceSoftwareDecode,
           !(currentRequest?.forceSoftwareDecode ?? false),
           !(softwareRequest?.forceSoftwareDecode ?? false),
           phase == .ready || phase == .loading,
           backgroundHardwareDecodeErrorSnapshot == nil {
            backgroundHardwareDecodeErrorSnapshot =
                FFmpegDiaryLogHandler.shared.decodeErrorCount
            foregroundReturnPosition = nil
        }
        // 后台恢复租约（2.3.7，R1）：有播放意图时
        // 开始——音频在退后台瞬间/之后短暂断掉时，
        // 系统会挂起 App，恢复链跑不起来；租约给
        // 恢复留约 30 秒执行窗口。用户已暂停时不开始
        if intentToPlay {
            beginPlaybackBackgroundLeaseIfNeeded()
        }
    }

    /// app 回前台（2.2.5 线 A）：结算刚结束的挂起
    /// 段并入累计；链还在恢复中时记一行扣除留痕
    func noteAppForegrounded() {
        // 回前台即结束租约（2.3.7，R1）与重置自暂
        // 停自愈额度（2.3.7，R2）：放守卫之前——
        // 挂起段为空时本函数提前返回，租约与自愈
        // 额度仍须复位
        endPlaybackBackgroundLease()
        softwareControl?.resetSelfPauseHeal()
        // 挂起段可能已被后台健康推进的进度回调结算
        // 掉（chainSuspendedSince 置空），此时 suspended
        // 记 0 继续往下走——切后台硬解快照的回前台
        // 判定不能被这个提前返回吞掉（日记 310/311）
        let suspended: TimeInterval
        if let since = chainSuspendedSince {
            chainSuspendedSince = nil
            suspended = Date().timeIntervalSince(since)
            chainSuspendedTotal += suspended
        } else {
            suspended = 0
        }
        // 停滞基线同步扣除后台时长（2.2.16）：卡顿/
        // 停滞看门狗（软件内核进度回调内判定 + 独立
        // 看门狗 + 系统内核 tick，三处同吃
        // lastProgressAt）旧版不冻结这条基线——后台
        // 停留超过 10 秒且期间位置没推进（挂起/小窗
        // 没起/音频被系统停），回前台第一拍就以「位
        // 置 10 秒没推进」误判停滞：软件侧可能定性
        // 解码停滞同计划重建解码会话（画面再进一轮
        // loading）、系统侧直接落 position_stalled
        // 失败。把基线按挂起时长整体后移，等于停滞
        // 计时只算前台活跃时长，与恢复链时钟同一口
        // 径；后台期间位置真有推进时进度回调本就刷
        // 新了基线（且会先把挂起段结算掉），后移量与
        // 实际停滞严格对应，不给真卡顿发豁免
        if suspended > 0 {
            lastProgressAt = lastProgressAt
                .addingTimeInterval(suspended)
            // 起播计时同步扣除后台时长（2.2.21，B1）：
            // 起播耗时各段是墙钟差，链时钟/停滞基线
            // 早已只算前台活跃时长——#76 的 537819ms
            // 首帧就是内核打开后横跨后台挂起、首帧在
            // 回前台后才渲染，墙钟段把挂起时间全算成
            // 起播耗时；回前台时把各阶段点与停滞基线
            // 同一口径后移，未落行的汇总此后只量前台时长
            if !startupTimingLogged {
                loadStartedAt = loadStartedAt
                    .addingTimeInterval(suspended)
                stageGateDecidedAt = stageGateDecidedAt?
                    .addingTimeInterval(suspended)
                stageKernelOpenAt = stageKernelOpenAt?
                    .addingTimeInterval(suspended)
            }
            if suspended >= 10 {
                DiaryStore.shared.add(
                    "停滞判定基线：已扣除后台挂起 \(Int(suspended.rounded())) 秒"
                        + "（回前台不按后台时长误判卡顿）"
                )
            }
        }
        if suspended >= 1, recovering || recoveryAttempts > 0 {
            DiaryStore.shared.add(
                "恢复链计时：已扣除后台挂起 \(Int(suspended.rounded())) 秒"
            )
        }
        // 切后台硬解失效回前台处置（日记 310/311）：
        // 快照在场先记健康判定锚点；增量已实证失效
        // 时，有播放意图且不在小窗托管中就直接软解
        // 重开（播放页随后的 recoverAfterBackground
        // 见 phase 已转 loading，不会再补 play/重装
        // 抢同一引擎）；暂停（后台播放关）或小窗中
        // 只标记待消费，分别由 play() 与小窗关闭消
        // 费，不擅自出声、不与小窗交接打架。增量未
        // 爆发（App 被挂起、错误还没来得及打）时快
        // 照保留：恢复后爆发由爆发监测/停滞入口凭
        // 快照直接软解，健康推进则清快照
        if backgroundHardwareDecodeErrorSnapshot != nil {
            foregroundReturnPosition = currentTime
            if backgroundHardwareDecodeFailed {
                if intentToPlay, !softwarePipActuallyBlocking {
                    consumeBackgroundHardwareDecodeFailure(
                        source: "回前台"
                    )
                } else {
                    markBackgroundHardwareDecodeInvalidated(
                        source: "回前台"
                    )
                    DiaryStore.shared.add(
                        "回前台硬解已失效："
                            + (intentToPlay
                                ? "小窗托管中，待小窗关闭直接软解"
                                : "保持暂停，点播时直接软解")
                    )
                }
            }
        }
    }

    /// 恢复链已消耗的前台活跃时长：墙钟链龄减去
    /// 全部挂起段（含正在进行的这一段）
    private var chainActiveElapsed: TimeInterval {
        var suspended = chainSuspendedTotal
        if let since = chainSuspendedSince {
            suspended += Date().timeIntervalSince(since)
        }
        return Date().timeIntervalSince(chainStartedAt) - suspended
    }

    /// 链级主机排除集（2.2.5 线 A 补充）：同主机
    /// 累计 2 个变体首帧前失败、或任一变体实播
    /// 403 的主机整台入选——403 按主机拒绝（签名/
    /// 防盗链），同主机其余变体门控探针多半同样
    /// 403 判不出、实播必然同墙，不必逐个再试
    private var chainExcludedHosts: Set<String> {
        var hosts = chainHTTP403Hosts
        for (host, urls) in chainFailedVariantURLsByHost
        where urls.count >= 2 {
            hosts.insert(host)
        }
        return hosts
    }

    /// 失败原文是否为 HTTP 403 类明确拒绝（2.2.5
    /// 线 A 补充）：FFmpeg/代理原文形如 "HTTP
    /// error 403 Forbidden"；只认两侧非数字的独
    /// 立 403，避免字节数等数字误命中
    private static func failureLooksLikeHTTP403(_ raw: String) -> Bool {
        let chars = Array(raw)
        guard chars.count >= 3 else { return false }
        for index in 0...(chars.count - 3) {
            guard chars[index] == "4", chars[index + 1] == "0",
                  chars[index + 2] == "3" else { continue }
            let beforeOK = index == 0 || !chars[index - 1].isNumber
            let afterOK = index + 3 >= chars.count
                || !chars[index + 3].isNumber
            if beforeOK && afterOK { return true }
        }
        return false
    }

    /// 带 HTTP 语境的 403 判定（2.2.5 审查修复）：
    /// 主机判死专用严格口径。宽松版只认独立 403，
    /// "received 403 bytes" 这类字节数文案也会命
    /// 中——误判只跳一轮退避代价小，但整台主机判
    /// 死代价大，故主机标记要求语境：原文含 HTTP
    /// 且含独立 403（如 FFmpeg "HTTP error 403
    /// Forbidden"）、或含代理原文的 "→ 403"、或
    /// 含 "403 Forbidden/forbidden"。退避跳过仍
    /// 用宽松版，不动
    private static func failureLooksLikeHTTP403Strict(
        _ raw: String
    ) -> Bool {
        if raw.contains("→ 403") { return true }
        if raw.contains("403 Forbidden")
            || raw.contains("403 forbidden") { return true }
        return raw.contains("HTTP")
            && failureLooksLikeHTTP403(raw)
    }

    /// 本地流的确定性传输失败分类：这类错误同址
    /// 再试、换内核、等退避结果都一样——ATS 拦
    /// 明文（-1022）、TLS 握手/证书（-1200…
    /// -1206）、主机不存在/连接被拒（-1003/
    /// -1004）、服务器明确回绝（401/403/404/
    /// 410/451，须带 HTTP/errorLog/代理原文语
    /// 境，防字节数误命中）。超时类（-1001、首
    /// 帧看门狗、加载超时）不在此列：节点慢和
    /// 节点死是两回事，照旧退避等待。只供本地
    /// 流（isLocalStreamAttempt）快切线用，命中
    /// 回日记用的短定性，没命中回 nil
    private static func deterministicLocalStreamFailure(
        _ raw: String
    ) -> String? {
        for (code, label) in [
            ("-1022", "ATS拦明文-1022"),
            ("-1200", "TLS失败-1200"),
            ("-1201", "证书日期-1201"),
            ("-1202", "证书不受信-1202"),
            ("-1203", "证书根未知-1203"),
            ("-1204", "证书未生效-1204"),
            ("-1205", "客户端证书被拒-1205"),
            ("-1206", "需客户端证书-1206"),
            ("-1003", "找不到主机-1003"),
            ("-1004", "连接被拒-1004"),
        ] where raw.contains(code) {
            return label
        }
        for status in [401, 403, 404, 410, 451] {
            let text = "\(status)"
            if raw.contains("HTTP \(text)")
                || raw.contains("HTTP error \(text)")
                || raw.contains("errorLog \(text)")
                || raw.contains("→ \(text)")
                || raw.contains("LvguoPlayback \(text)")
                || raw.contains("code \(text)")
                || raw.contains("returned \(text)")
                || raw.contains("\(text) Forbidden")
                || raw.contains("\(text) Not Found") {
                return "HTTP \(status)明确回绝"
            }
        }
        return nil
    }

    /// 当前请求是本地流且失败属确定性传输错误
    /// 时回定性串，其余回 nil（调用方照旧节奏）
    private func localStreamDeterministicLabel(
        _ raw: String
    ) -> String? {
        guard currentRequest?.isLocalStreamAttempt
            == true else { return nil }
        return Self.deterministicLocalStreamFailure(raw)
    }

    /// 本地流系统内核的字节存活（看门狗/加载兜底/
    /// 挂死定性共用）：只在系统内核经资源代理打开
    /// 本地流时有信号，直连（无凭据头/代理失败记
    /// 忆）与非本地流回 nil，调用方维持原判
    private func localStreamByteLiveness()
        -> PlaybackResourceLoader.LocalStreamByteLiveness? {
        guard activeKernel == .avplayer,
              currentLoadUsedProxy,
              currentRequest?.isLocalStreamAttempt == true,
              let loaderKey else { return nil }
        return resourceLoader.localStreamLiveness(for: loaderKey)
    }

    /// 本地流吞吐判据（日记 #562）：旧判据只看
    /// 「最近 5 秒有没有字节」，腾讯 CDN 把资源
    /// 代理的开放尾 Range 定速成恒定 1024 B/s
    /// （两次实测每 4-5 秒恰好多 4096/5120 字
    /// 节）时字节永远新鲜，首帧看门狗延长三次、
    /// 30 秒加载兜底再顺延，静默挂死定性没机会
    /// 命中，FFmpeg 一次没上场。计数点在
    /// didReceive 入口、嗅探与 respond 之前，本
    /// 层转发无攒批无定时（本地仿真同形态跑
    /// 几百 MB/s、块 16KB），所以均速与块尺寸
    /// 量的是上游交付节奏。判据：首字节后已满
    /// 4 秒、累计仍不足 512KB、且均速不足
    /// 32KB/s（256kbps，低于任何可播画质的码
    /// 率一个数量级，健康慢线 8 秒也早过
    /// 512KB）即涓流挂死——以首字节为零点，慢
    /// 响应/慢建连不吃这个判据，首字节迟到但
    /// 随后涌入的流累计一过线就不再命中。命中
    /// 回定性串（带时间线证据），其余回 nil；
    /// 非本地流/直连/无字节一律 nil，红果等原
    /// 生源与直连对照都碰不到
    private func localStreamTrickleVerdict() -> String? {
        guard !firstFrameEvidenceSeen,
              let liveness = localStreamByteLiveness(),
              liveness.receivedBytes > 0,
              liveness.receivedBytes < 512 * 1024,
              let firstByteAt = liveness.firstByteAt
        else { return nil }
        let elapsed = Date().timeIntervalSince(firstByteAt)
        guard elapsed >= 4 else { return nil }
        let rate = Double(liveness.receivedBytes) / elapsed
        guard rate < 32 * 1024 else { return nil }
        return "本地流涓流挂死（吞吐判据命中：首字节后 "
            + "\(String(format: "%.1f", elapsed)) 秒累计 "
            + "\(liveness.receivedBytes) 字节 · 均速 "
            + "\(Int(rate)) B/s · didReceive "
            + "\(liveness.chunkCount) 块，最大 "
            + "\(liveness.maxChunkBytes) · 最近 "
            + "\(liveness.lastChunkBytes) · 在途 "
            + "\(liveness.activeRequests) 个请求 · "
            + "传输=资源代理URLSession；字节新鲜但速率"
            + "远不够播，不再延长等待）"
    }

    /// 直连条目的上游字节账（#562 对照证据）：
    /// AVPlayer 直连没有资源代理的 didReceive
    /// 可数，accessLog 的已传字节/观测码率是唯
    /// 一的传输证据——直连也涓流时它能分清
    /// 「CDN 对一切请求形态都定速」和「直连其
    /// 实涌入了、卡在解码」。无日志回占位串
    private func localStreamDirectAccessText() -> String {
        guard let event = player.currentItem?
            .accessLog()?.events.last else {
            return "accessLog 无事件"
        }
        return "accessLog 已传 \(event.numberOfBytesTransferred) 字节"
            + " · 观测码率 \(Int(event.observedBitrate)) bps"
            + " · 传输 \(String(format: "%.1f", event.transferDuration)) 秒"
    }

    /// 涓流终局（227）：记记忆、停旧任务、探
    /// 针取证、交会话层回网页，四步同刻做完，
    /// 主人只等首字节后约 4 秒。只认吞吐判据
    /// 原文，静默挂死与明确错误不经这里
    private func finishTrickleLocalStreamFailure(
        reason: String, raw: String
    ) -> Bool {
        guard raw.hasPrefix("本地流涓流挂死"),
              let request = currentRequest,
              request.isLocalStreamAttempt,
              !firstFrameEvidenceSeen
        else { return false }
        LocalStreamTrickleMemory.record(for: request)
        if let loaderKey {
            resourceLoader.cancelStreamTasks(
                for: loaderKey)
        }
        DiaryStore.shared.add(
            "恢复链：涓流定性，跳过传输阶梯直接回网页"
                + "（同平台同形态记一小时，期间点集"
                + "直接网页、手动重试才再试本地；"
                + "形态="
                + LocalStreamTrickleMemory.shapeKey(
                    platform: request.platformId,
                    url: request.url)
                + "）")
        // 旧任务全取消后才探，探针与回网页并行，
        // 不挡主人看网页
        LocalStreamCleanProbe.runIfDue(request: request)
        if beginLocalFinalAsk(
            reason: reason, raw: raw,
            cap: "涓流直接回网页的终局",
            allowRepeat: true
        ) {
            return true
        }
        failNow(reason: reason, raw: raw)
        return true
    }

    /// 本地流静默挂死换核（日记 #555/#557）：探针
    /// 实证当前地址活着（格式探针 200/206，或资源
    /// 代理真收过字节——腾讯探路那 2 字节也算），
    /// 系统内核却首帧超时/加载超时、期间无任何失
    /// 败回调，就是 AVPlayer 打开这条流本身挂死，
    /// 不是节点死。旧版换核只认明确拒收（格式类/
    /// -12881）与带密钥，挂死进恢复链把四条同档
    /// CDN 逐条白等 8 秒，FFmpeg 始终没上场。现在
    /// 同地址直接换软件内核并钉住本链（见
    /// chainLocalStreamSoftwarePinned），不记变体
    /// 排除——地址没罪，记了只会让后面的新线计划
    /// 被轮换改选。明确错误（403/ATS/格式拒收）不
    /// 经这里：那是数据面证据，照旧快切线/换核档；
    /// 小窗切直连后的超时也不经这里（已播过的条目
    /// 有自己的回退口径）。返回是否已接管
    private func swapToSoftwareAfterLocalStreamSilentHang(
        raw: String, generation: Int
    ) -> Bool {
        // 传输阶梯（#562）：代理涓流/静默挂死后先
        // AVPlayer 直连对照，直连首帧前再败（超时
        // 或明确报错都算——本链已实证流活着，直连
        // 报错只证明这条传输不通）才钉 FFmpeg。
        // 首次失败仍只认超时/涓流类：明确 403/ATS
        // 是数据面证据，照旧快切线，不经这里
        // 227：涓流不再进阶梯（handleFailure
        // 涓流支先接走直接回网页），这里只剩静
        // 默挂死——首帧超时/加载超时且无定速证据
        let hangClass = raw.hasPrefix("起播首帧超时")
            || raw == "加载超时（30 秒没有开始播放）"
        let directRetryFailed = chainLocalStreamHangSeen
            && chainLocalStreamAVDirectTried
            && !currentLoadUsedProxy
        guard activeKernel == .avplayer,
              !chainLocalStreamSoftwarePinned,
              !firstFrameEvidenceSeen,
              !pipDirectSwapDone,
              let request = currentRequest,
              request.isLocalStreamAttempt,
              !request.isLocal,
              let url = request.url,
              hangClass || directRetryFailed,
              directRetryFailed
                || localStreamDeterministicLabel(raw) == nil
        else { return false }
        let evidence: String
        if chainLocalStreamHangSeen {
            evidence = "本链资源代理已实证涓流/静默挂死"
        } else if let verdict = probeVerdict,
           probeVerdictURL == url.absoluteString,
           verdict.status == 200 || verdict.status == 206 {
            evidence = "格式探针 \(verdict.status) 活着"
                + "（\(verdict.container)）"
        } else if let liveness = localStreamByteLiveness(),
                  liveness.receivedBytes > 0 {
            evidence = "资源代理已收 "
                + "\(liveness.receivedBytes) 字节"
        } else {
            // 没证据证明流活着：可能是节点真死/极慢，
            // 照旧进恢复链切备用线路，不钉核
            return false
        }
        chainLocalStreamHangSeen = true
        // 第一级：同核换传输。ATS 已全放行、地址
        // 自带签名、凭据头经 AVURLAssetHTTPHeader
        // FieldsKey 下发（installDirectFallback 现
        // 成通道），AVFoundation 自己的 Range/UA/
        // 连接形态与 URLSession 代理完全不同——
        // CDN 若认请求形态定速，这一级就绕开了，
        // 且直连保住硬解与小窗。播放列表文本无直
        // 链可直连，跳过本级直接钉核
        if currentLoadUsedProxy,
           !chainLocalStreamAVDirectTried,
           request.playlistText == nil,
           url.scheme == "http" || url.scheme == "https" {
            chainLocalStreamAVDirectTried = true
            triedDirectFallback = true
            let snapshot = localStreamByteLiveness().map {
                "资源代理累计 \($0.receivedBytes) 字节 · "
                    + "在途 \($0.activeRequests) 个请求"
            } ?? "无代理字节账"
            let headerNames = request.headers.keys
                .sorted().joined(separator: "/")
            DiaryStore.shared.add(
                "路由：本地流挂死定性（\(evidence)；\(raw)；"
                    + "\(snapshot)），同地址先换传输对照："
                    + "传输=AVPlayer直连（\(url.scheme ?? "?")"
                    + " · AVFoundation自有http · 头="
                    + (headerNames.isEmpty ? "无" : headerNames)
                    + "），不轮换同档线"
            )
            installDirectFallback(generation: generation)
            return true
        }
        // 第二级：换核同时换传输。startSoftwareKernel
        // 见钉核+本地流会跳过回环代理，FFmpeg 自己
        // http 带头直连（回环上游还是 URLSession 同
        // 一批头，涓流形态原样重演）
        chainLocalStreamSoftwarePinned = true
        let snapshot = currentLoadUsedProxy
            ? (localStreamByteLiveness().map {
                "资源代理累计 \($0.receivedBytes) 字节 · "
                    + "在途 \($0.activeRequests) 个请求"
            } ?? "无代理字节账")
            : "AVPlayer直连也无首帧（"
                + localStreamDirectAccessText() + "）"
        DiaryStore.shared.add(
            "路由：本地流静默挂死定性（\(evidence)，"
                + "系统内核首帧超时且无失败回调；\(snapshot)），"
                + "同地址换 FFmpeg 软件内核并换传输"
                + "（FFmpeg自有http带头直连，不走回环代理），"
                + "本链钉住软件内核、不轮换同档线"
        )
        var routed = request
        if currentTime > 1 {
            routed.startPosition = currentTime
        }
        startSoftwareKernel(routed, generation: generation)
        return true
    }

    /// 钉核链的软件内核首帧前失败终局（日记 #555/
    /// #557）：系统内核挂死、FFmpeg 也打不开这条
    /// 流（看门狗内的解码重建/软解阶梯已先行试
    /// 过，汇到 handleFailure 的多半是明确打开失
    /// 败或阶梯耗尽），不再轮换同档线/换变体烧预
    /// 算，直接问会话层终局——同集只重取一次的契
    /// 约下，要么拿回新线（仍钉着软件内核开），要
    /// 么会话层呈现网页线。已出首帧的失败不经这
    /// 里（播得动的流中途出事照旧恢复链）；切后台
    /// 硬解失效也放行回既有阶梯（后台不烧终局，
    /// 回前台软解）。返回是否已接管
    private func finishPinnedLocalStreamFailure(
        reason: String, raw: String
    ) -> Bool {
        guard chainLocalStreamSoftwarePinned,
              activeKernel == .software,
              !firstFrameEvidenceSeen,
              currentRequest?.isLocalStreamAttempt == true
        else { return false }
        // 系统内核那只 30 秒加载兜底与软件会话同代
        // 次，换核后到点仍会落锤（phase 还在
        // loading、主播放器已无条目）——那是旧内核
        // 的迟到账，软件内核有自己的 30 秒兜底，不
        // 许它把正在打开的 FFmpeg 打进终局
        if raw == "加载超时（30 秒没有开始播放）" {
            DiaryStore.shared.add(
                "恢复链：本地流已换软件内核，系统内核的"
                    + " 30 秒加载兜底迟到落锤已忽略"
            )
            return true
        }
        if backgroundHardwareDecodeFailed,
           !Self.failureLooksLikeHTTP403Strict(raw) {
            return false
        }
        DiaryStore.shared.add(
            "恢复链：本地流双内核首帧前全败"
                + "（系统内核静默挂死，软件内核：\(raw)；"
                + FFmpegDiaryLogHandler.shared
                    .httpLogSummary
                + "），不轮换同档线，终局先问会话层回网页"
        )
        if beginLocalFinalAsk(
            reason: reason, raw: raw,
            cap: "双内核首帧前全败的终局",
            allowRepeat: true
        ) {
            return true
        }
        // 终局询问额度已尽/无会话 handler：落失败
        // 页（失败页还有「回网页播放」钮），不回恢复
        // 链轮换同档线
        failNow(reason: reason, raw: raw)
        return true
    }

    /// 本地流撞恢复上限时的终局询问：还没问过会
    /// 话层就跳过剩余备用直接问一次（会话层重取
    /// 一次新线，或按契约呈现网页线），回真表示
    /// 本轮已接管、别落失败页。非本地流/已问过/
    /// 无会话 handler 回假，上限口径原样不动。
    /// allowRepeat 只给钉核终局：第一次询问可能拿
    /// 回新线，新线软件内核再败时还得问第二次，
    /// 会话层同集重取额度已尽、这次必呈现网页；
    /// 总次数封顶 2（chainLocalStreamFinalAsks）
    private func beginLocalFinalAsk(
        reason: String, raw: String, cap: String,
        allowRepeat: Bool = false
    ) -> Bool {
        guard currentRequest?.isLocalStreamAttempt
                == true,
              allowRepeat || !chainLocalFinalAskDone,
              chainLocalStreamFinalAsks < 2,
              onRecover != nil else { return false }
        chainLocalFinalAskDone = true
        chainLocalStreamFinalAsks += 1
        DiaryStore.shared.add(
            "恢复链：本地流撞\(cap)，落页前先问会话层"
                + "（第 \(chainLocalStreamFinalAsks) 次终局询问，"
                + "重取新线或回网页）")
        loadingMessage = "正在切换播放线路"
        phase = .loading
        // 取址序号恒 1：播放页 onRecover 在序号 >3
        // 时先换画质变体、根本不问会话层——终局询
        // 问要的正是会话层的重取/回网页，旧版传
        // recoveryAttempts，撞 6 次上限进来的询问
        // 会被换档截胡，网页线永远轮不到
        scheduleRecovery(
            reason: reason, raw: raw,
            attempt: 1,
            finalLocalAsk: true)
        return true
    }

    /// 恢复链变体轮换（2.2.5 线 A）：链内重取址拿
    /// 回的计划若仍选了已失败变体（选流是确定性
    /// 的，坏节点必然原样重选），在此改选——跳过
    /// 排除集，优先与已失败者不同 CDN 主机的最高
    /// 画质，其次同主机下一画质。主机级排除（补
    /// 充）：已判死主机（chainExcludedHosts）的变
    /// 体整台剔除、只在其他主机里挑，剔完无可选
    /// 时退回变体级轮换。改选后的计划仍
    /// 走 load() 既有门控裁决（加密改选规则照旧
    /// 生效）。变体与主机排除集皆未命中所选、或
    /// 无可改选变体时原样返回（两集皆空时初始选
    /// 流行为与旧版逐字一致；全变体皆排除后回到
    /// 既有终局行为，不无限轮换）。返回值带
    /// rotated：本轮是否真的改选了变体——供
    /// scheduleRecovery 记 chainLastRecoveryRotated
    /// 驱动「正在切换备用线路」文案（2.2.5 审查
    /// 修复）。返回值带 exhausted（2.2.10）：本轮是
    /// 否真的走到了「无剩余变体可换」的终局（守卫
    /// 未触发/所选不在审计表中不算）——供
    /// scheduleRecovery 的重取址档位判触发，只认
    /// 这一口径，不许调用方拿 rotated=false 代替
    private func applyRecoveryVariantRotation(
        to request: PlaybackRequest
    ) -> (request: PlaybackRequest, rotated: Bool, exhausted: Bool) {
        // 触发口径（2.2.5 线 A 补充）：所选变体地址
        // 命中变体排除集，或所选变体所在主机已整
        // 台判死——后者覆盖模块重取址换了新签名地
        // 址（URL 变了、主机没变）的情况，主机排除
        // 否则永远落不了地
        guard let selectedURL = request.url,
              chainExcludedVariantURLs.contains(selectedURL.absoluteString)
                || chainExcludedHosts.contains(selectedURL.host ?? "")
        else { return (request, false, false) }
        let targets = Self.variantAuditTargets(for: request)
        guard let selected = targets.first(where: { $0.isSelected })
        else { return (request, false, false) }
        let failedHost = selectedURL.host ?? ""
        let variantCandidates = targets.filter { target in
            guard target.variant != nil, let url = target.url
            else { return false }
            return !target.isSelected
                && !chainExcludedVariantURLs.contains(url.absoluteString)
        }
        // 解码定性后不轮换同主机变体（#108）：同主
        // 机各画质档同编码同解码器，硬解会话失效时
        // 换档注定重演（#108 同主机连换 4 档全灭）。
        // 只保留异主机候选（节点/编码可能不同）；
        // 无异主机可换即报耗尽，由 handleFailure 的
        // 解码阶梯拦截收口落页，不在此原样重装
        let decodeClassified = chainDecodeStallEvidence != nil
        let poolCandidates = decodeClassified
            ? variantCandidates.filter {
                ($0.url?.host ?? "") != failedHost
            }
            : variantCandidates
        guard !poolCandidates.isEmpty else {
            DiaryStore.shared.add(
                decodeClassified
                    ? "恢复链换变体：已定性解码停滞，不轮换同主机同编码变体，无异主机变体可换"
                    : "恢复链换变体：无剩余变体可换"
            )
            return (request, false, true)
        }
        // 主机级排除（2.2.5 线 A 补充）：候选先剔除
        // 已判死的主机；剔完仍有可选才启用，全在
        // 死主机上时退回变体级轮换（仅单主机可用
        // 不启用主机排除，避免无路可走）
        let excludedHosts = chainExcludedHosts
        let liveHostCandidates = poolCandidates.filter {
            !excludedHosts.contains($0.url?.host ?? "")
        }
        let hostExclusionApplied = excludedHosts.contains(failedHost)
            && !liveHostCandidates.isEmpty
        // 403 判死主机不空转同主机变体（日记 #222）：
        // 剩余变体全在已 403 判死（或 403 记忆内）
        // 的主机上时直接报耗尽——备用线路已在
        // scheduleRecovery 先行切过，这里再逐档试
        // 同主机只是每档吃一遍 403 + 首帧超时；报
        // 耗尽后走重取址档位/死路等待。仅累计变体
        // 失败判死（非 403）维持旧口径退回同主机
        // 轮换，不误伤节点抖动场景
        if liveHostCandidates.isEmpty,
           chainHTTP403Hosts.contains(failedHost)
            || Host403MemoryStore.isBlocked(host: failedHost) {
            DiaryStore.shared.add(
                "恢复链换变体：剩余变体全在 403 主机 "
                    + "\(failedHost) 上，不空转同主机换档"
            )
            return (request, false, true)
        }
        let pool = liveHostCandidates.isEmpty
            ? poolCandidates : liveHostCandidates
        // 线路编码源（build255 网飞猫 siteId）：
        // 按 variants 源序（健康排行）改选，
        // 不按 quality 编码重排、不跳同主机下
        // 一线；普通源画质降序+异主机优先原样
        let lineCoded = request.variants.contains {
            !$0.siteId.isEmpty
        }
        let ordered = lineCoded
            ? pool.sorted { $0.number < $1.number }
            : pool.sorted { a, b in
                let qa = a.variant?.quality ?? 0
                let qb = b.variant?.quality ?? 0
                return qa != qb ? qa > qb : a.number < b.number
            }
        let pick = lineCoded
            ? ordered.first
            : ordered.first(where: {
                ($0.url?.host ?? "") != failedHost
            }) ?? ordered.first
        guard let pick, let variant = pick.variant else {
            DiaryStore.shared.add("恢复链换变体：无剩余变体可换")
            return (request, false, true)
        }
        if hostExclusionApplied, let pickHost = pick.url?.host,
           pickHost != failedHost {
            // 判死原因入日记（2.2.5 审查修复）：主
            // 机若仅因一次实播 403 被判死，旧文案写
            // 「1 个变体失败」会把排查带偏，这里区
            // 分 403 判死与累计变体失败（计数口径
            // 不变）
            let deathReason = chainHTTP403Hosts.contains(failedHost)
                ? "403 判死"
                : "累计 \(chainFailedVariantURLsByHost[failedHost]?.count ?? 0) 个变体失败"
            DiaryStore.shared.add(
                "恢复链换主机：排除主机 \(failedHost)（\(deathReason)），改选主机 \(pickHost)"
            )
        } else {
            DiaryStore.shared.add(
                "恢复链换变体：排除 #\(selected.number)（主机 \(failedHost)），改选 #\(pick.number)（主机 \(pick.url?.host ?? "")）"
            )
        }
        var rotatedRequest = request.withVariant(variant)
        // 软解标记跨变体保留（#108）：fresh 计划自带
        // 标记恒假，withVariant 复制的也是假——链已
        // 切软解时盖到改选请求上，不靠打开口二次注
        // 入才成立
        if chainForceSoftwareDecode {
            rotatedRequest.forceSoftwareDecode = true
            DiaryStore.shared.add(
                "恢复链换变体：软解标记跨变体保留（改选变体仍走软解）"
            )
        }
        return (rotatedRequest, true, false)
    }

    /// 恢复链切备用线路（backupUrls）：当前请求
    /// 的同画质备用里挑一条没试过、未被链级排除、
    /// 主机不在 403 记忆内的，不同主机优先（403
    /// 是主机级拒绝，同主机备用大概率同墙，只在
    /// 无异主机可选时才排队尾）。挑中即记入已试
    /// 集防回环并返回切换后的请求；无可选返回
    /// nil，调用方照旧走变体轮换/重新取址。
    /// requireCurrentDead 为真时（重取址拿回的
    /// fresh 计划）只在所选地址已被链级排除或
    /// 主机已判死/在 403 记忆内才切——新签名主
    /// 地址还没失败过，不抢先切走
    private func backupSwitchRequest(
        from current: PlaybackRequest, attempt: Int,
        requireCurrentDead: Bool = false
    ) -> PlaybackRequest? {
        let currentHost = current.url?.host ?? ""
        if requireCurrentDead {
            let selectedDead = current.url.map {
                chainExcludedVariantURLs.contains(
                    $0.absoluteString
                )
            } ?? false
            guard selectedDead
                || chainExcludedHosts.contains(currentHost)
                || Host403MemoryStore.isBlocked(host: currentHost)
            else { return nil }
        }
        let usable = current.backupCandidates.filter { url in
            let host = url.host ?? ""
            return !chainTriedBackupURLs.contains(
                url.absoluteString
            )
                && !chainExcludedVariantURLs.contains(
                    url.absoluteString
                )
                && !chainExcludedHosts.contains(host)
                && !Host403MemoryStore.isBlocked(host: host)
        }
        // 线路编码源（build255 网飞猫 siteId）：
        // 备用顺序即 variants 健康排行，严格按
        // 序切线，同主机下一线（超清2）不被异
        // 主机后线插队；普通源异主机优先原口径
        let lineCoded = current.variants.contains {
            !$0.siteId.isEmpty
        }
        let ordered = lineCoded
            ? usable
            : usable.filter { ($0.host ?? "") != currentHost }
                + usable.filter {
                    ($0.host ?? "") == currentHost
                }
        guard let backup = ordered.first else { return nil }
        chainTriedBackupURLs.insert(backup.absoluteString)
        // 切走的当前线记入已试（build255）：
        // switchedToBackup 把原地址排到备用队
        // 尾，出首帧后卡顿的坏线不在排除集里，
        // 旧版备线切完一圈会把坏线再选回来；
        // 本链内不反复选（新播放链重置清空）
        if let currentURL = current.url {
            chainTriedBackupURLs.insert(
                currentURL.absoluteString)
        }
        let backupHost = backup.host ?? ""
        DiaryStore.shared.add(
            "恢复链：切同画质备用线路（\(current.quality)P，"
                + "主机 \(currentHost) → \(backupHost)，"
                + "第 \(attempt) 次恢复）"
        )
        return current.switchedToBackup(backup)
    }

    /// 恢复阶梯的一次取址调度（普通失败与格式类确认
    /// 共用）：退避后问 onRecover 要新计划，拿到就重开
    /// （标记恢复链，load 不重置格式失败计数）；拿不到
    /// 时普通失败继续阶梯、格式类直接报错。
    private func scheduleRecovery(
        reason: String, raw: String, attempt: Int,
        finalLocalAsk: Bool = false
    ) {
        recovering = true
        chainRecoverySteps += 1
        // 恢复链先取消旧代理任务（227）：换线/
        // 重取址之前旧连接还占着节点定速额度、
        // 还会往已作废条目回填字节。只动本地流
        // 条目，红果等原生源的恢复节奏分毫不动
        if currentRequest?.isLocalStreamAttempt == true,
           let loaderKey {
            resourceLoader.cancelStreamTasks(
                for: loaderKey)
        }
        // 代次校验（修复轮 14，H6）：任务捕获当前
        // loadGeneration，退避醒来与取址回来后各校验
        // 一次——代次已变（用户切了集、新 load 已复位
        // recovering 并 cancel 本任务）就直接收手，
        // 不许把用户已切走的新集顶掉
        let generation = loadGeneration
        let backoff: [Double] = [0.8, 1.5, 2.5, 4.0, 6.0, 6.0]
        // 403 类明确拒绝（2.2.5 线 A 补充）：服务器
        // 已明确回绝，退避纯属烧 75 秒预算——跳过
        // 退避、立即重取址换变体/换主机
        let forbidden = Self.failureLooksLikeHTTP403(raw)
        // 本地流确定性传输失败同口径跳退避：线
        // 已判死，退避只是让用户多转几秒圈，立
        // 刻切备用线路/回网页。超时类不在此列，
        // 照旧按阶梯等节点
        let localDeterministic =
            localStreamDeterministicLabel(raw)
        let delay = forbidden || localDeterministic != nil
            || finalLocalAsk
            ? 0 : backoff[min(attempt - 1, backoff.count - 1)]
        if let localDeterministic {
            DiaryStore.shared.add(
                "恢复链：本地流确定性失败（\(localDeterministic)），本线判死，跳过退避立即切备用线路或回网页")
        } else if forbidden {
            DiaryStore.shared.add("恢复链：上轮为 403 明确拒绝，跳过退避立即重取址")
        }
        let keepPosition = currentTime
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            // 取消显式复核（2.2.11）：failNow 与
            // shutdown() 都 cancel 本任务，但 try? 把
            // sleep 的 CancellationError 吞掉、任务会
            // 照旧往下取址重装——#25 实证：失败页落
            // 后 1.9 秒链又重装，走到第二个失败页。
            // 睡眠醒来先查取消，取消即收手；代次守
            // 卫不变
            guard !Task.isCancelled else { return }
            guard let self, generation == self.loadGeneration else { return }
            // 备用线路先行（引擎层统一，推荐流/详情
            // 页共用）：打开失败/403/首帧超时先切
            // backupUrls 的其他主机（同清晰度、不用
            // 问模块、切过去最快），切完才轮到重新
            // 取址与变体轮换——旧版只有播放页
            // onRecover 会切，推荐流 onRecover 只重
            // 取址，红果 v26 主机全变体 403 时同主机
            // 换档空转到首帧超时（日记 #222），详情
            // 页切 v13 备用 345ms 首帧。格式类确认
            // 重试不切（同计划确认语义，见
            // chainSkipRotationOnce）；装载已作废不切
            if !finalLocalAsk,
               !self.chainLocalStreamSoftwarePinned,
               !self.chainSkipRotationOnce,
               !self.chainFormatFatal,
               !self.loadRetired,
               let current = self.currentRequest,
               var switched = self.backupSwitchRequest(
                   from: current, attempt: attempt
               ) {
                if keepPosition > 1 {
                    switched.startPosition = keepPosition
                }
                if self.chainForceSoftwareDecode {
                    switched.forceSoftwareDecode = true
                }
                self.recovering = false
                self.inRecoveryChain = true
                self.load(switched, autoplay: self.intentToPlay, isSwitch: false)
                return
            }
            let recover = self.onRecover
            // 重新取址也要有硬超时（优化轮 ⑮）：模块
            // 取址挂死时旧版无限 await，整条恢复链永
            // 远停在转圈；20 秒不回按取不到处理
            let fresh: PlaybackRequest?
            if let recover {
                // 取址发起时刻（2.2.2 线 C）：拿到新
                // 计划进 load 时据它结算「取址」段耗时
                self.recoveryResolveStartedAt = Date()
                fresh = await self.withTimeout(seconds: 20) {
                    await recover(reason, attempt)
                }
            } else {
                fresh = nil
            }
            guard generation == self.loadGeneration,
                  !Task.isCancelled,
                  self.phase != .failed,
                  !self.didShutdown else { return }
            self.recovering = false
            // 装载已随释放作废（2.2.9）：退避/取址期
            // 间装载被释放时（retire 已取消本任务，但
            // 已在 await 取址的任务取消不保证拦得住），
            // 拿到新计划也不许重装——重装会给已丢弃
            // 的引擎武装新看门狗，链就此自持。整链
            // 静默终止
            if self.loadRetired {
                DiaryStore.shared.add(
                    "恢复链：装载已随释放作废，放弃重装"
                )
                return
            }
            if var fresh {
                if keepPosition > 1 {
                    fresh.startPosition = keepPosition
                }
                // 死路等待标记（2.2.13，缺陷 1）：轮换耗
                // 尽且重取址档位没拿到新路线时置位，重装
                // 前先等节点恢复（见下方等待块）
                var deadEndWait = false
                // 变体轮换（2.2.5 线 A）：新计划仍选
                // 已失败变体时在此改选，随后 load 走
                // 既有门控裁决。formatFatal 确认重试
                // 例外（审查修复）：其一次性标记在则
                // 本轮跳过轮换、保持同计划确认，并消
                // 费标记。轮换结果记入
                // chainLastRecoveryRotated 驱动加载
                // 文案（审查修复）
                if self.chainLocalStreamSoftwarePinned {
                    // 钉核链不轮换（日记 #555/#557）：终
                    // 局询问拿回的新线按会话层选定的样子
                    // 原样装载（仍直走软件内核），不切同
                    // 档备用、不换变体——同档 CDN 在挂死
                    // 定性里已被判为同一堵墙
                    self.chainSkipRotationOnce = false
                    self.chainLastRecoveryRotated = false
                    DiaryStore.shared.add(
                        "恢复链：本地流钉核链拿回新线，原样"
                            + "装载（不切同档备用、不轮换变体）"
                    )
                } else if self.chainSkipRotationOnce {
                    self.chainSkipRotationOnce = false
                    self.chainLastRecoveryRotated = false
                } else if let switched = self.backupSwitchRequest(
                    from: fresh, attempt: attempt,
                    requireCurrentDead: true
                ) {
                    // 重取址的新计划所选仍落在已判死/
                    // 403 记忆主机、但自带其他主机备
                    // 用：先切备用，不进同主机变体轮
                    // 换空转
                    fresh = switched
                    self.chainLastRecoveryRotated = true
                } else {
                    let rotation = self.applyRecoveryVariantRotation(
                        to: fresh
                    )
                    fresh = rotation.request
                    self.chainLastRecoveryRotated = rotation.rotated
                    // 重取址档位（2.2.10）：轮换已无变
                    // 体可换时，旧行为把同一套计划原样
                    // 重装——对 403 死主机就是整轮探针+
                    // 打开全白烧（2.2.9 真机 #21：10 秒
                    // 三轮同墙、黑屏 24 秒）。改走专用
                    // 档位经模块重新取址换新计划；档位
                    // 不适用/没拿到更好计划时返回 nil，
                    // 照旧以手头计划收尾，语义不变
                    var renewedPlan: PlaybackRequest?
                    if rotation.exhausted {
                        renewedPlan = await self.reResolveForChain(
                            reason: reason, raw: raw, failed: fresh,
                            generation: generation,
                            keepPosition: keepPosition
                        )
                    }
                    if let renewedPlan {
                        fresh = renewedPlan
                    } else if rotation.exhausted,
                              self.chainReResolveQualifies(raw: raw) {
                        // 档位没拿到新路线且失败属 403/回
                        // 环打开类：手头计划是唯一路线，
                        // 重装前走死路等待（见下方）
                        deadEndWait = true
                    }
                    // 档位内可能已耗尽代次/装载被释放：
                    // 与取址回来同一口径复核，过期不装。
                    // 2.2.11：档位等待期间也可能已落失败
                    // 页（看门狗/预算在另一路落锤）或引
                    // 擎已关停——同样不许重装
                    guard generation == self.loadGeneration,
                          !self.loadRetired,
                          self.phase != .failed,
                          !self.didShutdown else { return }
                }
                // 死路等待（2.2.13，缺陷 1）：轮换无变体
                // 可换、重取址只回同一死地址（或额度已
                // 尽）时，手头计划是唯一路线——立即重装
                // 只会快速失败、白烧尝试次数：#38 实证
                // 403 零退避下 6 次尝试 12 秒烧完落页，
                // 而同一 v6 地址在 #25 里约 105 秒后能自
                // 愈回 206（403 是按签名掷骰子的 CDN 行
                // 为，死地址不等于永久死）。改为按剩余
                // 预算与剩余次数摊一份等待（3–15 秒），
                // 等节点恢复再装；等待后按取址回来同一
                // 口径复核，预算在等待中耗尽的回
                // handleFailure 走它的总时限分支正式落
                // 页。75 秒总时限与 6 次尝试上限均不动：
                // 等待只花预算内的时间，尝试计数照常
                if deadEndWait {
                    let remainingBudget = max(
                        0, 75 - self.chainActiveElapsed
                    )
                    // 等待节奏（2.2.17）：单变体死路改
                    // 固定递增阶梯 10→15→20→25 秒——
                    // 旧公式按「剩余预算 ÷ 剩余次数」
                    // 摊、单轮封顶 15 秒，#54 实证两轮
                    // 13/15 秒后尝试次数先耗尽、57 秒
                    // 落页，75 秒预算没吃满（403 节点
                    // 的恢复尺度是几十秒级，等得不够
                    // 久等于白等）。阶梯总和 70 秒贴
                    // 满预算：等待后照旧复核总时限、耗
                    // 尽即落页，75 秒/6 次总上限不动。
                    // 多变体链的死路收尾维持旧公式分毫
                    // 不动（其节奏不在本轮范围）
                    let waitSeconds: Double
                    if (self.currentRequest?.variants.count ?? 0)
                        <= 1 {
                        let ladder: [Double] = [10, 15, 20, 25]
                        let rung = ladder[min(
                            self.chainSameAddressWaits,
                            ladder.count - 1
                        )]
                        waitSeconds = min(rung, remainingBudget)
                    } else {
                        let remainingLoads = max(
                            1, 6 - self.recoveryAttempts + 1
                        )
                        waitSeconds = min(
                            15, max(3, remainingBudget
                                / Double(remainingLoads))
                        )
                    }
                    self.chainSameAddressWaits += 1
                    DiaryStore.shared.add(
                        "恢复链：无新路线可换，同地址等待节点恢复"
                            + "（第 \(self.chainSameAddressWaits) 次，"
                            + "等待 \(Int(waitSeconds.rounded())) 秒，"
                            + "预算剩余约 \(Int(remainingBudget.rounded())) 秒）"
                    )
                    try? await Task.sleep(
                        nanoseconds: UInt64(
                            waitSeconds * 1_000_000_000
                        )
                    )
                    guard !Task.isCancelled,
                          generation == self.loadGeneration,
                          !self.loadRetired,
                          self.phase != .failed,
                          !self.didShutdown else { return }
                    if self.chainActiveElapsed > 75 {
                        self.recovering = false
                        self.handleFailure(
                            reason: reason, raw: raw,
                            generation: generation
                        )
                        return
                    }
                }
                // 本地流终局询问真拿回了新线：给新线
                // 一轮完整预算（旧账是死线烧的），不
                // 然刚装上就又撞上限、网页线永远轮不
                // 到。终局询问本身仍只许一次，新线再
                // 全灭时 onRefresh 由会话层呈现网页
                if finalLocalAsk {
                    self.recoveryAttempts = 0
                    self.chainRecoverySteps = 0
                    self.chainStartedAt = Date()
                    self.chainSuspendedTotal = 0
                    self.chainSuspendedSince = nil
                }
                // 软解标记跨重取址保留（#108）：模块回
                // 的 fresh 计划标记恒假，链已切软解时
                // 装载前盖上（轮换/重取址/原样重装三
                // 路共用此落点）
                if self.chainForceSoftwareDecode {
                    fresh.forceSoftwareDecode = true
                }
                self.inRecoveryChain = true
                self.load(fresh, autoplay: self.intentToPlay, isSwitch: false)
            } else if self.chainFormatFatal {
                self.failNow(reason: reason, raw: raw)
            } else if localDeterministic != nil
                || finalLocalAsk {
                // 本地流备用线路切完、会话层也没给
                // 新计划（多半已按契约回网页线，或
                // 取址真失败）：就此收口。零退避下
                // 再回 handleFailure 只会在网页页
                // 呈现前的空档里把尝试次数烧满、甚
                // 至在已撤的播放页上复活软件内核
                DiaryStore.shared.add(
                    "恢复链：本地流全线失败且无新计划，收口交会话层回网页")
                self.failNow(reason: reason, raw: raw)
            } else if self.recoveryAttempts < 6 {
                self.handleFailure(
                    reason: reason, raw: raw, generation: generation
                )
            } else {
                // 预算已满：回 handleFailure 走它的耗尽
                // 分支（可能先换软件内核再试），而不是
                // 在这里直接落失败页绕过换内核的机会
                self.handleFailure(
                    reason: reason, raw: raw, generation: generation
                )
            }
        }
    }

    /// 重取址档位的触发分类（2.2.10 立，2.2.13 抽出
    /// 共用）：失败属 403 严格口径或回环打开失败类。
    /// reResolveForChain 与 scheduleRecovery 的死路
    /// 等待（缺陷 1）共用同一口径，保证「会走重取址
    /// 档位的失败」与「会进死路等待的失败」是同一批
    private func chainReResolveQualifies(raw: String) -> Bool {
        Self.failureLooksLikeHTTP403Strict(raw)
            || Self.isLoopbackOpenFailure(
                openedURL: activeKernel == .software
                    ? softwareRequest?.url : nil,
                raw: raw,
                probeUnsupported: probeVerdict?.support == .unsupported
            )
    }

    /// 恢复链重取址档位（2.2.10）：轮换走到「无剩余
    /// 变体可换」且失败属 403/回环打开失败类时，
    /// scheduleRecovery 在原样重装死计划之前调这里。
    /// 定位：排在变体轮换之后、整链放弃之前——轮换
    /// 只能在手头计划的变体表里挑，表里没路时唯一
    /// 还没试的是问模块要一套全新计划（新签名地址
    /// 大概率落到别的 CDN 节点，403 在本仓是按集/
    /// 按签名掷骰子的 CDN 行为，宿主换路靠的就是
    /// 新地址）。边界：每链最多 2 次（chainReResolves，
    /// 链重置清零）；每次发起前复核代次、装载作废
    /// 标记与 75 秒前台预算（chainActiveElapsed，与
    /// handleFailure 总时限同口径），任一不过即停；
    /// 取址沿用既有 20 秒硬超时；模块报错/超时、
    /// 或对新计划轮换仍无变体时消耗额度继续取下一
    /// 次；所选与死地址相同时本轮停档、剩余额度留
    /// 待下一轮（2.2.11：同轮内立即再取只会拿到同
    /// 一地址）；额度用完返回 nil，调用方以手头计划
    /// 按既有语义收尾——不新设失败终局、不无限循环。
    /// 取址序号传本档位自己的次数（1/2）：onRecover
    /// 的既有阶梯口径里小序号恒走「重新取地址」而
    /// 非「同计划换变体」，档位要的正是前者
    private func reResolveForChain(
        reason: String, raw: String, failed: PlaybackRequest,
        generation: Int, keepPosition: Double
    ) async -> PlaybackRequest? {
        // 触发分类（2.2.13 抽为共用 helper，口径不变）：
        // 403 用主机判死的严格口径（防字节数文案误
        // 触发整档）；回环打开失败与 handleFailure
        // 的豁免判定同口径
        guard chainReResolveQualifies(raw: raw),
              let recover = onRecover else { return nil }
        let deadHost = failed.url?.host ?? ""
        while chainReResolves < 2 {
            guard generation == loadGeneration, !loadRetired
            else { return nil }
            guard chainActiveElapsed <= 75 else {
                DiaryStore.shared.add(
                    "恢复链重取址：75 秒预算已尽，不再重取址"
                )
                return nil
            }
            chainReResolves += 1
            let ordinal = chainReResolves
            DiaryStore.shared.add(
                "恢复链重取址：第 \(ordinal) 次"
                    + "（轮换无变体可换，经模块重新取址换新计划）"
            )
            recoveryResolveStartedAt = Date()
            // 取址耗时取证（2.2.11）：#27 两次重取址同
            // 秒回包且地址完全相同——记耗时以便下轮
            // 排查区分「模块侧缓存/确定性签名」（毫秒
            // 级回包）与「真重新签名」（网络级耗时）
            let resolveStarted = Date()
            let fresh: PlaybackRequest? = await withTimeout(
                seconds: 20
            ) {
                await recover(reason, ordinal)
            }
            let resolveMs = Int(
                Date().timeIntervalSince(resolveStarted) * 1000
            )
            guard generation == loadGeneration, !loadRetired
            else { return nil }
            guard var fresh else {
                DiaryStore.shared.add(
                    "恢复链重取址：第 \(ordinal) 次未取到新计划"
                        + "（模块报错/超时），按既有语义收尾"
                )
                return nil
            }
            if keepPosition > 1 {
                fresh.startPosition = keepPosition
            }
            let newHost = fresh.url?.host ?? ""
            let sameAddress = fresh.url?.absoluteString
                == failed.url?.absoluteString
            let hostChangeText = newHost == deadHost
                ? "同主机" : "已换主机"
            let addressChangeText = sameAddress
                ? "与死地址相同" : "为新地址"
            var resolveDiary =
                "恢复链重取址：第 \(ordinal) 次拿到新计划：主机 "
            resolveDiary += "\(deadHost) → \(newHost)"
            resolveDiary += "（\(hostChangeText)），"
            resolveDiary += "所选地址\(addressChangeText)"
            resolveDiary += "（取址耗时 \(resolveMs) 毫秒）"
            DiaryStore.shared.add(resolveDiary)
            // 模块原样回了同一条死地址：2.2.10 的
            // 「本次作废、额度内再取」假定下一次取址
            // 会不同——#27 实证不成立：同轮内连续两
            // 次取址同秒回包、地址完全相同（模块侧
            // 短窗内回同一签名地址，宿主侧三次取址
            // 全同）。立即再取只是白烧额度，改成本
            // 轮停档、额度留待下一轮：链的正常轮次
            // 本就每轮重新取址一次，间隔由轮次退避
            // +打开耗时自然拉开，模块轮换签名才有
            // 机会落到新地址。档位触发分类、次数上
            // 限、预算口径均不动
            if sameAddress {
                DiaryStore.shared.add(
                    "恢复链重取址：第 \(ordinal) 次同地址，"
                        + "模块本轮无新路，本次不再立即再取，"
                        + "剩余额度留待下一轮"
                )
                return nil
            }
            // 对新计划再走一次轮换：新地址未失败过
            // 时轮换不触发、原样返回；所选仍落在已
            // 判死主机/已排除地址时改选其余变体
            let rotation = applyRecoveryVariantRotation(to: fresh)
            if rotation.rotated {
                chainLastRecoveryRotated = true
                return rotation.request
            }
            if rotation.exhausted {
                // 新计划仍无路：额度内继续取下一次
                continue
            }
            return fresh
        }
        DiaryStore.shared.add(
            "恢复链重取址：2 次额度已用完，仍无可换路线，按既有语义收尾"
        )
        return nil
    }

    /// 恢复链是否仍在预算内活跃（2.2.7 修复 1）：
    /// 已有恢复尝试在进行（恢复任务退避中，或链内
    /// 重开已至少试过一次），且链活跃时长未超 75
    /// 秒总时限——与 handleFailure 的总时限判定同
    /// 口径（chainActiveElapsed，退后台挂起段扣
    /// 除）。播放页加载看门狗与 failInitialLoad 据
    /// 此让路：链还活着时不许页级计时抢先落失败页
    var recoveryChainActiveWithinBudget: Bool {
        guard recovering || recoveryAttempts > 0 else { return false }
        return chainActiveElapsed <= 75
    }

    /// 播放页 30 秒加载看门狗的本地流接管（#562）：
    /// 上面的预算判据要 recovering/已有恢复尝试才
    /// 算链活跃，首开就涓流挂死的本地流一次失败都
    /// 还没记、链账面「没启动」，06:08:03.8 引擎
    /// 兜底一边顺延、播放页同秒强制落失败页，恢
    /// 复链/换传输/自动回网页全被绕过。本地流从
    /// 此不许页级计时落页：到点交这里转成一次普
    /// 通加载失败进 handleFailure——涓流带吞吐定
    /// 性、系统内核走传输阶梯、钉核的 FFmpeg 走
    /// 终局询问回网页、其余走既有恢复预算；链的
    /// 6 次/8 步/75 秒上限与终局询问封顶保证必
    /// 收口，失败页只作终局。恢复取址在途
    /// （recovering）时续等，不打断在途取址。回
    /// 真 = 已接管（播放页续等/重武装），非本地
    /// 流/已落定/已释放回假，播放页照旧原判，红
    /// 果等原生源的 30 秒口径分毫不动
    func routePageLoadingWatchdogToRecovery() -> Bool {
        guard phase == .loading, !loadRetired, !didShutdown,
              currentRequest?.isLocalStreamAttempt == true
        else { return false }
        if recovering {
            DiaryStore.shared.add(
                "播放页加载看门狗：本地流恢复取址在途，续等恢复链结论"
            )
            return true
        }
        let transport = activeKernel == .software
            ? (softwareProxyToken == nil
                ? "FFmpeg自有http直连" : "FFmpeg回环代理")
            : (currentLoadUsedProxy
                ? "资源代理URLSession" : "AVPlayer直连")
        DiaryStore.shared.add(
            "播放页加载看门狗：本地流卡在「\(loadingMessage)」"
                + "已 30 秒，不落失败页，交引擎恢复链"
                + "（内核 \(activeKernel.displayName)"
                + " · 传输=\(transport)"
                + " · 链龄 \(Int(chainActiveElapsed)) 秒"
                + " · 已恢复 \(recoveryAttempts) 次；"
                + "失败页只作终局）"
        )
        // 钉核链认「加载超时（30 秒…）」为系统内
        // 核迟到兜底会忽略，软件内核必须换原文才
        // 进得了终局询问
        let raw = localStreamTrickleVerdict()
            ?? (activeKernel == .software
                ? "软件内核加载超时（播放页 30 秒看门狗转交恢复链）"
                : "加载超时（30 秒没有开始播放）")
        handleFailure(
            reason: loadWasSwitch
                ? "swap_no_start" : "open_exception",
            raw: raw,
            generation: loadGeneration
        )
        return true
    }

    /// 入口延迟取址失败（修复轮 26）：播放页先进页再
    /// 取址，取不到地址时把失败呈现在失败页（带返回
    /// 出口），不再让入口页原地卡住或只弹一句错
    func failInitialLoad(message: String, locked: LockedEpisodeInfo? = nil) {
        if let locked {
            lockedEpisode = locked
            DiaryStore.shared.add(
                "锁集透传：《\(locked.title)》第 \(locked.episode)/\(locked.total) 集"
                    + " · 解锁 \(locked.unlockType)/\(locked.unlockBtnText)"
                    + " · 官方页 \(locked.officialPageUrl.isEmpty ? "无" : "有")"
            )
        }
        // 双保险（2.2.7 修复 1）：恢复链仍在预算内
        // 活跃时不落页——页级看门狗落锤前已先判一
        // 次，这里再拦一道，防任何入口绕过看门狗
        // 的续等直接把链杀掉。链未启动的取址失败
        // （本判据为假）照旧落页
        guard !recoveryChainActiveWithinBudget else {
            DiaryStore.shared.add(
                "失败页请求被拦：恢复链进行中，续等恢复链结论"
            )
            return
        }
        failNow(reason: "open_exception", raw: message)
    }

    /// 终局停播双路停（2.3.0，症状 1 H1）：旧版 failNow
    /// 只停 AVPlayer（player.pause()），软件内核的死会
    /// 话不停、isPlaying 也冻住——回前台恢复链与出声
    /// 仲裁都失真。软件内核走 kernelPause（只停播不拆
    /// 层：kernelStop 会把 layer 置空且 tornDown 永不
    /// 复位，重试的 layer.set 再也进不来，表面永久黑
    /// 屏），isPlaying 如实落假
    private func stopKernelsForTerminalFailure() {
        player.pause()
        if activeKernel == .software {
            softwareControl?.kernelPause()
            isPlaying = false
        }
    }

    private func failNow(reason: String, raw: String) {
        // 串行到主线程（227 崩溃修，226 回网页收口
        // 后 SIGTRAP 两次：libdispatch←Pegasus←
        // 应用，队列断言）。时序实证：presentWeb
        // AfterPlayer 先同步撤页，引擎随后在后台恢
        // 复任务里跑到这里（本类无 @MainActor，恢
        // 复/看门狗 Task 全在全局执行器），主线程
        // onDisappear 同时拆小窗桥、关引擎——后台
        // 线程直摸 AVPictureInPictureController
        // 与拆除并发，系统队列断言直接杀进程。
        // 非主线程投主队列重跑整函数，主线程调用
        // 方保持同步（失败页时序不漂移）
        if !Thread.isMainThread {
            DiaryStore.shared.add(
                "failNow 入口：线程=后台 · 页在场="
                    + "\(playerPageAttached) · 已关停="
                    + "\(didShutdown) · \(reason)，"
                    + "投主线程重跑（227 崩溃修）")
            DispatchQueue.main.async { [weak self] in
                self?.failNow(reason: reason, raw: raw)
            }
            return
        }
        DiaryStore.shared.add(
            "failNow 入口：线程=主 · 页在场="
                + "\(playerPageAttached) · 已关停="
                + "\(didShutdown) · 小窗续播="
                + "\(softwarePipActive) · \(reason)")
        // 已关停直接落空（227）：shutdown() 已推进
        // 代次、取消任务、拆内核，迟到的恢复结论
        // 再跑终局只会摸已拆除的桥与条目。旧版这
        // 里无守卫，页已退出守卫又排在
        // onTerminalFailure 后面——守卫还没轮到，
        // 桥先被后台线程 stop 了
        guard !didShutdown else {
            DiaryStore.shared.add(
                "failNow 落空：引擎已关停，迟到终局"
                    + "不摸已拆除的桥与条目（\(reason)）")
            return
        }
        // 链终局即结束租约（2.3.7，R1）：不再恢复，
        // 后台时间不必再留
        endPlaybackBackgroundLease()
        // 后台链分流（2.2.17）：本链是后台装载发起
        //（推荐流预热/影子链）且未被前台接管时，终
        // 局失败只记日记+释放自身，绝不落失败页——
        // 旧版后台链与前台链同走本函数：置 .failed、
        // 写 failureText、记「播放失败」行（还连带
        // 触发失败自动上报），前台在播集全程正常却
        // 被后台链的失败页盖住（#43/#52/#56 实
        // 证）。与下方 2.2.13 页在场守卫分工不同：
        // 那条防「页已退出」，本条防「链不是前台
        // 链」。phase 仍置 .failed——盒子的影子看
        // 门（watchShadowFirstFrame）正是以 .failed
        // 为「打开失败」信号释放影子，口径不变；不
        // 写 failureText、不记「播放失败」行（该行
        // 是失败上报的触发键，见 Diary.swift 的落
        // 页检出）。播放页引擎的装载一律前台发起、
        // 其下一集预开不经 load()/failNow，本分流
        // 碰不到它
        if chainIsBackground {
            recoveryTask?.cancel()
            recoveryTask = nil
            retryTask?.cancel()
            retryTask = nil
            firstFrameWatchdogTask?.cancel()
            firstFrameWatchdogTask = nil
            recovering = false
            intentToPlay = false
            stopKernelsForTerminalFailure()
            phase = .failed
            DiaryStore.shared.add(
                "后台装载链终局失败：仅记日记并释放自身，"
                    + "不呈现失败页（\(reason)：\(raw)）"
            )
            return
        }
        // 落页前置守卫（2.2.13，缺陷 2）：播放页已退
        // 出、且不在小窗续播、也不在播放中时，不许把
        // 失败页落在一个没人看的引擎上——#36 实证：
        // 用户在 loading 阶段退页后（该次关停未生效、
        // 链被残留），恢复链在后台继续计时，75 秒到
        // 点 failNow，失败页凭空出现。此时整链作废：
        // 取消全部挂起任务、复位恢复标记、停播，记
        // 一行收手。页面在场、软件小窗续播中、或系
        // 统内核正在播放（小窗/后台音频续播）都不走
        // 此守卫，《后台播放标准》的正当路径不变
        if !playerPageAttached, !softwarePipActive, !isPlaying {
            recoveryTask?.cancel()
            recoveryTask = nil
            retryTask?.cancel()
            retryTask = nil
            firstFrameWatchdogTask?.cancel()
            firstFrameWatchdogTask = nil
            recovering = false
            intentToPlay = false
            stopKernelsForTerminalFailure()
            DiaryStore.shared.add(
                "恢复链：播放页已退出且未在续播，整链作废，不呈现失败页"
            )
            return
        }
        // 终局失败通知（2.3.0，症状 4 H1；227 挪
        // 位）：页面侧据此关小窗/把灵动岛置暂停
        // 态。旧版在函数头、排在页已退出守卫前
        // 面，页已撤、桥正在拆时后台恢复结论一到
        // 就先 stop 两桥，正是 226 两次 SIGTRAP 的
        // 时序。现只在真落失败页之前发：页已退出
        // 的整链作废、后台装载链都不碰小窗（后台
        // 链本来就不该关前台的窗）
        onTerminalFailure?()
        // 落失败页即终局（优化轮 ⑮）：取消未醒的恢
        // 复任务，防失败页出现后恢复链又把播放拉回
        // 转圈（无限转圈的另一半根源）
        recoveryTask?.cancel()
        recoveryTask = nil
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = nil
        recovering = false
        intentToPlay = false
        stopKernelsForTerminalFailure()
        phase = .failed
        if let item = player.currentItem, item.error == nil {
            // 超时/卡死类失败没有 item.error，补记错误日志事件，
            // 否则日记里同样只剩一句症状文案
            logItemDiagnostics(item, stage: "未打开")
        }
        let symptom: String
        switch reason {
        case "position_stalled_20s": symptom = "画面长时间没有进度"
        case "early_completion": symptom = "视频提前结束"
        case "open_exception": symptom = "视频打开失败"
        case "swap_no_start": symptom = "切集后没有开始播放"
        default: symptom = "播放器报错"
        }
        let isLocal = currentRequest?.isLocal ?? false
        var text: String
        if allVariantsEncrypted, !isLocal {
            // 变体审计定性（修复轮 9）：该集全部直链
            // 变体都是 CENC 加密流（encv/enca），没有
            // 密钥的通用播放器解不开——如实写明，不用
            // 笼统的「打开失败」掩盖定性
            text = "该集所有变体均为加密流（encv/enca），通用播放器无密钥不可解。"
        } else if (chainSawHTTP403
            || Self.failureLooksLikeHTTP403Strict(raw)), !isLocal {
            // HTTP 403 优先于格式定性：节点拒绝不报格式损坏
            text = "视频打开失败：播放节点拒绝访问（403），"
                + "已等待节点恢复并多次重试仍未成功。"
                + "可稍后重试、换一集或选择其他清晰度。"
        } else if let verdict = probeVerdict, verdict.support == .unsupported, !isLocal {
            // 容器已定性为系统播放器不支持：直接写明
            // 格式，不再用笼统的「视频打开失败」掩盖定性
            text = "该视频是 \(verdict.container) 格式，系统播放器不支持此格式。"
        } else if chainDecodeStallEvidence != nil {
            // 解码停滞定性沿用（2.2.17）：本链判过解
            // 码停滞，终局文案就按解码类写——旧版终
            // 局若由加载超时收口，文案只剩笼统的「视
            // 频打开失败」加一句加载超时原始错误，解
            // 码定性全丢（#57 实证）
            text = "视频解码停滞（硬件解码会话失效），"
                + "自动恢复未成功。可重试、换一集或选择其他清晰度。"
        } else if chainSawHTTP403, !isLocal {
            // 节点 403 拒绝（2.2.17）：本链见过严格
            // 403 口径的失败，文案写明节点拒绝——旧
            // 版终局原始错误常已换成内核笼统错误
            // （如 KSPlayer code 2），用户与巡查都看
            // 不出是节点在拒（#54 实证）
            text = "视频打开失败：播放节点拒绝访问（403），"
                + "已等待节点恢复并多次重试仍未成功。"
                + "可稍后重试、换一集或选择其他清晰度。"
        } else if failureIsFormatFatal, reason == "open_exception", !isLocal {
            text = "视频打开失败（文件格式不受支持或文件头损坏），"
                + "自动恢复未成功。重复获取地址不会改变结果，可换一集或选择其他清晰度。"
        } else {
            text = symptom + (isLocal
                ? "，本地视频没能播放。可重试或重新下载，也可以改为在线播放。"
                : "，自动恢复未成功。可重试、换一集或选择其他清晰度。")
        }
        if let verdict = probeVerdict {
            text += "\n\(verdict.pageLine)"
        }
        if !raw.isEmpty {
            text += "\n原始错误：\(raw)"
        }
        failureText = text
        DiaryStore.shared.add("播放失败：\(text)")
    }

    /// 用户退出播放页（播放页 onDisappear 调用）：
    /// 把「没等完就退出」与「真失败」在日记里区分开
    /// （修复轮 6：1.4 真机三集无成功无失败行，事后
    /// 无法判断是挂起还是用户提前退出）
    func notePlayerPageExited() {
        playerPageAttached = false
        let phaseText: String
        switch phase {
        case .idle: phaseText = "idle"
        case .loading: phaseText = "loading"
        case .ready: phaseText = "ready"
        case .failed: phaseText = "failed"
        }
        let kernelName: String = activeKernel.displayName
        let positionSeconds: Int = safeSecondsInt(currentTime)
        let durationSeconds: Int = safeSecondsInt(duration)
        var exitLine = "用户退出播放页（当时状态："
        exitLine += kernelName
        exitLine += " · 阶段 "
        exitLine += phaseText
        exitLine += " · 位置 "
        exitLine += String(positionSeconds)
        exitLine += " / 总长 "
        exitLine += String(durationSeconds)
        exitLine += "）"
        DiaryStore.shared.add(exitLine)
    }

    /// 播放页出现（播放页 onAppear 调用，2.2.13）：
    /// 与 notePlayerPageExited 成对，置回在场标记——
    /// 小窗托管的引擎被重新带回页面时靠它恢复落页
    /// 资格
    func notePlayerPageEntered() {
        playerPageAttached = true
    }

    /// 手动重试：清恢复预算，重新走取址（没有取址器时重开当前请求）
    func retryFromUI(fromStart: Bool) {
        // 手动重试即播放意图（failNow 已清意图，
        // 不立则重试装载成暂停态还要再点播放）
        intentToPlay = true
        // 227：手动重试是涓流记忆的唯一放行口
        // ——主人亲手点重试就再试一次本地，自动
        // 路径拿不到令牌
        if let request = currentRequest,
           request.isLocalStreamAttempt {
            LocalStreamTrickleMemory.allowManualRetry(
                platform: request.platformId)
            DiaryStore.shared.add(
                "手动重试：涓流记忆放行一次，"
                    + "本轮再试本地流")
        }
        recoveryAttempts = 0
        recoveryRefreshes = 0
        recovering = false
        let position = fromStart ? 0 : currentTime
        if let onRecover {
            recovering = true
            loadingMessage = "正在重新获取播放地址"
            phase = .loading
            // 代次校验（修复轮 14，H6）：句柄存下供
            // load() cancel；取址期间用户切集，旧重试
            // 结果回来发现代次已变就收手，不顶掉新集
            let generation = loadGeneration
            retryTask = Task { [weak self] in
                // 手动重试取址 20 秒硬超时：超时回落当前
                // 请求重开，不无限转圈等取址
                let fresh = await self?.withTimeout(seconds: 20) {
                    await onRecover("manual_retry", 0)
                } ?? nil
                // 2.2.11：与恢复链同类口子——关停/取消
                // 后取址回来不许重装（retryTask 的取消
                // 同样只 cancel 任务，不拦取址回来后的
                // load）
                guard let self, generation == self.loadGeneration,
                      !Task.isCancelled, !self.didShutdown else { return }
                self.recovering = false
                if var fresh {
                    fresh.startPosition = position
                    self.load(fresh, autoplay: self.intentToPlay)
                } else if var current = self.currentRequest {
                    current.startPosition = position
                    self.load(current, autoplay: self.intentToPlay)
                }
            }
        } else if var current = currentRequest {
            current.startPosition = position
            load(current, autoplay: intentToPlay)
        }
    }

    // MARK: 周期 tick（进度 / 缓冲 / 网速 / 卡顿看门狗 / 片尾 / A-B）

    private func tick(_ time: CMTime) {
        // 软件内核模式下系统内核无 item，周期观察者
        // 仍会以 0 时刻回调：直接返回，避免覆盖软件
        // 内核写回的进度（其进度走 noteSoftwareProgress）
        guard activeKernel == .avplayer else { return }
        let position = time.seconds.isFinite ? time.seconds : 0
        // seek 在飞守卫（日记 311）：远离目标的实
        // 报是 seek 前旧位置，不采纳、不写历史、
        // 不触发片尾/A-B/停滞判定，位置钉在目标位
        if let seekTarget = avSeekTarget,
           abs(position - seekTarget) > 2 {
            if abs(currentTime - seekTarget) > 0.01 {
                currentTime = seekTarget
            }
            if let item = player.currentItem {
                let itemDuration = item.duration.seconds
                if itemDuration.isFinite, itemDuration > 0,
                   abs(duration - sanitizedSeconds(itemDuration)) > 0.01 {
                    duration = sanitizedSeconds(itemDuration)
                }
            }
            return
        }
        if abs(currentTime - position) >= 0.25
            || position < currentTime {
            currentTime = position
        }
        if let item = player.currentItem {
            let itemDuration = item.duration.seconds
            if itemDuration.isFinite, itemDuration > 0,
               abs(duration - sanitizedSeconds(itemDuration)) > 0.01 {
                duration = sanitizedSeconds(itemDuration)
            }
            // 缓冲取包含当前位的那段（181）：旧版取
            // loadedTimeRanges.last，seek 缓存/预取
            // 的远端区间会让缓冲条高估到片尾。无包含
            // 段时缓冲只到当前位置，不假报
            let containingEnds = item.loadedTimeRanges
                .map { $0.timeRangeValue }
                .filter {
                    $0.start.seconds <= position + 0.5
                        && $0.end.seconds > position
                }
                .map { sanitizedSeconds($0.end.seconds) }
            let buffered = containingEnds.max() ?? position
            if abs(bufferedPosition - buffered) >= 0.5 {
                bufferedPosition = buffered
            }
        }
        progressTick += 1
        if progressTick % 10 == 0 {
            onProgress?(currentTime, duration)
        }
        speedTick += 1
        if speedTick % 2 == 0 {
            updateNetworkSpeed()
        }
        // 位置推进监测：意图播放且已就绪时，位置 10 秒不动 = 卡死
        // （修复轮 38 由 20 秒收紧；失败原因码沿用旧名不改）
        if position > lastPosition + 0.25 {
            lastPosition = position
            lastProgressAt = Date()
            // 链时钟随健康播放续命（2.2.12）：与软件
            // 内核同口径，75 秒预算只计失败/恢复耗时
            if phase == .ready {
                chainStartedAt = Date()
                chainSuspendedTotal = 0
                chainSuspendedSince = nil
            }
        }
        recordChainSuccessIfNeeded(kernel: .avplayer, position: position)
        // 通用停滞判定（243）：旧版位置冻结满 10
        // 秒一刀切进恢复链、此前只有裸圈。现由
        // StallPolicy 结合冻结/缓冲领先/供给/近窗
        // 缓冲占比定性：3 秒出提示、解码停滞 6 秒
        // 提前、反复缓冲窗口定性、无供给 10 秒、
        // 还在供数延长到 20 秒封顶。恢复动作仍走
        // handleFailure 既有阶梯，reason 名不变
        if evaluateStall(
            position: position,
            buffering: isStalled).isRecovery {
            lastProgressAt = Date()
            handleFailure(reason: "position_stalled_20s", raw: lastRawError)
        }
        Self.refreshFullWarmGate()
        if outroThreshold > 0, !outroFired,
           duration > 0, duration - position <= outroThreshold, position > 0 {
            outroFired = true
            onOutroReached?()
        }
        if let a = abA, let b = abB, position >= b {
            seek(to: a)
        }
    }

    private func updateNetworkSpeed() {
        var text = ""
        if let event = player.currentItem?.accessLog()?.events.last {
            let bytesPerSecond = event.observedBitrate / 8
            if bytesPerSecond >= 1024 * 1024 {
                text = String(
                    format: "%.1f MB/s",
                    bytesPerSecond / 1024 / 1024
                )
            } else if bytesPerSecond > 0 {
                text = String(
                    format: "%.0f KB/s", bytesPerSecond / 1024
                )
            }
        }
        // 同值不发布：网速文本挂在引擎对象上，每秒同值
        // 重写会失效整个播放页/推荐流格子
        if networkSpeedText != text { networkSpeedText = text }
    }

    // MARK: 音轨 / 字幕

    /// 字幕设置已应用的条目（改动14）：每个新条目
    /// 只在首次 refreshTracks 时套用字幕偏好，之后
    /// 播放器内手动选轨（selectSubtitle 也走
    /// refreshTracks）不被偏好覆盖回去
    private weak var subtitlePreferenceItem: AVPlayerItem?

    /// 字幕偏好（改动14，字幕设置页写 UserDefaults）：
    /// 开关默认开、字号倍率默认 1。系统内核：关 =
    /// 取消 legible 选轨；字号经 textStyleRules 的
    /// RelativeFontSize（默认字号百分比）生效，
    /// 标准档不挂规则、保持系统默认渲染
    private func applySubtitlePreference(_ item: AVPlayerItem) {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(
            forKey: "lvguo.subtitle.enabled"
        ) as? Bool ?? true
        let storedScale = defaults.double(
            forKey: "lvguo.subtitle.fontScale"
        )
        let scale = storedScale > 0 ? storedScale : 1.0
        if scale == 1.0 {
            item.textStyleRules = nil
        } else {
            item.textStyleRules = [
                AVTextStyleRule(textMarkupAttributes: [
                    kCMTextMarkupAttribute_RelativeFontSize
                        as String: scale * 100,
                ]),
            ].compactMap { $0 }
        }
        if !enabled,
           let group = item.asset.mediaSelectionGroup(
               forMediaCharacteristic: .legible
           ) {
            item.select(nil, in: group)
        }
    }

    private func refreshTracks(_ item: AVPlayerItem) {
        if subtitlePreferenceItem !== item {
            subtitlePreferenceItem = item
            applySubtitlePreference(item)
        }
        let asset = item.asset
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            let current = item.currentMediaSelection.selectedMediaOption(in: group)
            audioOptions = group.options.map { option in
                TrackOption(
                    id: "audio-\(group.options.firstIndex(of: option) ?? 0)",
                    title: option.displayName,
                    selected: option == current
                )
            }
        } else {
            audioOptions = []
        }
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            let current = item.currentMediaSelection.selectedMediaOption(in: group)
            var options = [TrackOption(id: "sub-off", title: "关闭", selected: current == nil)]
            for (index, option) in group.options.enumerated() {
                options.append(TrackOption(
                    id: "sub-\(index)",
                    title: option.displayName,
                    selected: option == current
                ))
            }
            subtitleOptions = options
        } else {
            subtitleOptions = []
        }
    }

    func selectAudioTrack(id: String) {
        // 软件内核（2.3.5，Q3）：id 带 ks- 前缀，分发
        // 给协调器走 player.select(track:)；AVPlayer
        // 的 audio-N 解析见下，ks- id 绝不能落进去
        if activeKernel == .software {
            softwareControl?.kernelSelectTrack(id: id)
            return
        }
        guard let item = player.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible),
              let index = Int(id.dropFirst("audio-".count)),
              group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
        refreshTracks(item)
    }

    func selectSubtitle(id: String) {
        // 软件内核（2.3.5，Q2）：同 selectAudioTrack，
        // ks-sub-off 由协调器关全部字幕轨
        if activeKernel == .software {
            softwareControl?.kernelSelectTrack(id: id)
            return
        }
        guard let item = player.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) else { return }
        if id == "sub-off" {
            item.select(nil, in: group)
        } else if let index = Int(id.dropFirst("sub-".count)),
                  group.options.indices.contains(index) {
            item.select(group.options[index], in: group)
        }
        refreshTracks(item)
    }

    // MARK: 画面调节（CIColorControls 视频合成）

    func setVideoEQ(brightness: Int, contrast: Int, saturation: Int) {
        eqBrightness = brightness
        eqContrast = contrast
        eqSaturation = saturation
        // 软件内核（2.3.5，Q1）：旧版只对 AVPlayerItem
        // 挂合成，软件下 currentItem 恒 nil、值存了永
        // 不应用；现分发给协调器走 KSPlayer 滤镜面
        if activeKernel == .software {
            softwareControl?.kernelSetVideoEQ(
                brightness: brightness, contrast: contrast,
                saturation: saturation
            )
            return
        }
        if let item = player.currentItem {
            applyVideoEQ(to: item)
        }
    }

    private func applyVideoEQ(to item: AVPlayerItem) {
        if eqBrightness == 0, eqContrast == 0, eqSaturation == 0 {
            item.videoComposition = nil
            return
        }
        let brightness = eqBrightness
        let contrast = eqContrast
        let saturation = eqSaturation
        item.videoComposition = AVMutableVideoComposition(
            asset: item.asset, applyingCIFiltersWithHandler: { request in
                guard let filter = CIFilter(name: "CIColorControls") else {
                    request.finish(with: request.sourceImage, context: nil)
                    return
                }
                filter.setValue(request.sourceImage, forKey: kCIInputImageKey)
                filter.setValue(Double(brightness) / 200.0, forKey: kCIInputBrightnessKey)
                filter.setValue(1.0 + Double(contrast) / 100.0, forKey: kCIInputContrastKey)
                filter.setValue(1.0 + Double(saturation) / 100.0, forKey: kCIInputSaturationKey)
                request.finish(with: filter.outputImage ?? request.sourceImage, context: nil)
            }
        )
    }

    // MARK: A-B 循环

    func setPointA() { abA = currentTime; if let b = abB, b <= currentTime { abB = nil } }
    func setPointB() { if abA != nil { abB = currentTime } }
    func clearAB() { abA = nil; abB = nil }

    // MARK: 截图

    /// 当前帧图（推荐流切条末帧交接用）：双内核统一
    /// 出口，取不到回 nil 不抛错
    func currentFrameImage() async -> UIImage? {
        if activeKernel == .software {
            guard let image = await softwareControl?.kernelSnapshot()
            else { return nil }
            return UIImage(cgImage: image)
        }
        guard let item = player.currentItem else { return nil }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        guard let result = try? await generator.image(
            at: CMTime(seconds: currentTime, preferredTimescale: 600)
        ) else { return nil }
        return UIImage(cgImage: result.image)
    }

    /// 保存当前帧到应用文件（对齐 Flutter 截图：成功回路径，失败抛错）
    func captureScreenshot() async throws -> String {
        guard let image = await currentFrameImage() else {
            throw NSError(domain: "LvguoPlayback", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "当前没有在播的画面"])
        }
        return try Self.saveScreenshotPNG(image)
    }

    private static func saveScreenshotPNG(_ image: UIImage) throws -> String {
        guard let data = image.pngData() else {
            throw NSError(domain: "LvguoPlayback", code: -4,
                          userInfo: [NSLocalizedDescriptionKey: "截图编码失败"])
        }
        let directory = AppData.directory.appendingPathComponent("screenshots")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let file = directory.appendingPathComponent(
            "shot-\(Int(Date().timeIntervalSince1970)).png"
        )
        try data.write(to: file)
        return file.path
    }

    // MARK: 通知（结束 / 卡顿即时自愈 / 音频中断）

    /// 条目通知观察（代次绑定修复）：观察者随条目注
    /// 册、只在下一次 installItem 时才被替换——切到
    /// 软件内核后旧条目的迟到通知（播完/播中失败）
    /// 曾能打进新装载。处理器一律先验代次，过期静
    /// 默丢弃
    private func observeItemNotifications(_ item: AVPlayerItem, generation: Int) {
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        notificationObservers.removeAll()
        let center = NotificationCenter.default

        notificationObservers.append(center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            guard let self, generation == self.loadGeneration,
                  !self.didShutdown, !self.loadRetired,
                  self.player.currentItem === item else { return }
            if self.duration > 0 {
                self.onProgress?(self.duration, self.duration)
            }
            // 提前结束：计划时长明显长于实际播完位置 → 走恢复而不是连播
            let expected = self.currentRequest?.expectedDuration ?? 0
            if expected > 0, self.duration > 0, expected - self.currentTime > 30,
               self.phase != .failed {
                self.handleFailure(
                    reason: "early_completion", raw: self.lastRawError,
                    generation: generation
                )
                return
            }
            // 播完即终局（2.2.12）：与软件内核同口径，
            // 位置不再推进是正常状态，停滞判定跳过
            self.playbackEnded = true
            self.onEnded?()
        })

        notificationObservers.append(center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] note in
            guard let self, generation == self.loadGeneration,
                  !self.didShutdown, !self.loadRetired,
                  self.player.currentItem === item else { return }
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let formatFatal = Self.isFormatFatalError(
                error.map { $0 as NSError }
            ) || self.failureIsFormatFatal
            if formatFatal {
                self.chainFormatFatal = true
            }
            self.handleFailure(
                reason: "open_exception",
                raw: Self.rawErrorText(item)
                    + " " + (error?.localizedDescription ?? ""),
                formatFatal: formatFatal,
                generation: generation
            )
        })

        // 播放卡顿：等 1 秒让缓冲恢复，再自动续播（即时自愈，
        // 真卡死由 20 秒位置看门狗升级到恢复预算）
        // 187 拆表达式：观察者先落显式类型局部量、回调
        // 只转发小函数（本体见 handlePlaybackStalled），
        // 不再 append 套 addObserver 套嵌套闭包一整段
        let stallName: Notification.Name = .AVPlayerItemPlaybackStalled
        let stallObserver: NSObjectProtocol = center.addObserver(
            forName: stallName, object: item, queue: .main
        ) { [weak self] _ in
            self?.handlePlaybackStalled(
                item: item, generation: generation)
        }
        notificationObservers.append(stallObserver)

        // 音频中断观察已上移引擎级常驻（181，
        // observeAudioSession）：挂条目观察里时纯
        // 软件内核没有观察者、且每换条目重复注册
    }

    /// stall 通知本体（187 从观察者闭包抽出单独
    /// type-check，逻辑逐字不变）：加深前向缓冲，
    /// 1 秒后抢恢复
    /// 卡顿自动降一档（1.0.2）：当前档以下最
    /// 高一档的可播变体（同源优先，源序即健康
    /// 排行），同位置重开；磁力/本地流/无更低
    /// 档不降回 false。手动选过的档同样降——
    /// 流畅优先是老板定口径
    private func downgradeQualityForStall() -> Bool {
        guard let request = currentRequest,
              !request.isMagnetStream,
              !request.isLocal,
              request.variants.count > 1
        else { return false }
        let currentTier = request.currentVariant?
            .displayQuality
            ?? request.quality
        let lower = request.variants
            .filter {
                $0.isPlayable
                    && $0.displayQuality < currentTier
                    && $0.displayQuality > 0
            }
            .sorted {
                $0.displayQuality > $1.displayQuality
            }
        guard let target = lower.first else {
            return false
        }
        DiaryStore.shared.add(
            "卡顿自动降档：60 秒内多次卡顿，"
                + "\(currentTier)P → "
                + "\(target.displayQuality)P 同位置重开"
        )
        var reopen = request.withVariant(target)
        if currentTime > 1 {
            reopen.startPosition = currentTime
        }
        load(reopen, autoplay: true, isSwitch: true)
        return true
    }

    private func handlePlaybackStalled(
        item: AVPlayerItem, generation: Int
    ) {
        guard intentToPlay, !didShutdown, !loadRetired,
              generation == loadGeneration,
              player.currentItem === item else { return }
        // 卡顿记账（1.0.2）：60 秒内满 3 次降一
        // 档（见 downgradeQualityForStall），先记
        // 账再走既有加深缓冲自愈；降档成功则不
        // 再抢恢复旧条目
        let now = Date()
        stallTimestamps = stallTimestamps.filter {
            now.timeIntervalSince($0) <= 60
        } + [now]
        if stallTimestamps.count >= 3,
           downgradeQualityForStall() {
            stallTimestamps = []
            return
        }
        // 卡顿自适应：加深前向缓冲兜抖动
        let deepened: TimeInterval = min(
            30, item.preferredForwardBufferDuration + 5)
        item.preferredForwardBufferDuration = deepened
        let deepenedSeconds: Int = Int(
            item.preferredForwardBufferDuration)
        let message: String =
            "系统内核播放卡顿（stall）：前向缓冲目标加深至"
            + " \(deepenedSeconds) 秒，"
            + "1 秒后抢恢复"
        DiaryStore.shared.add(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            [weak self] in
            self?.recoverFromStall(item: item, generation: generation)
        }
    }

    /// stall 后 1 秒抢恢复（187 同上抽出）：缓冲够
    /// 播一截就 playImmediately，不等系统攒够阈值
    /// 慢慢回血；缓冲还空走普通 play 等它攒，
    /// 不硬抢反复 stall
    private func recoverFromStall(
        item: AVPlayerItem, generation: Int
    ) {
        guard intentToPlay, !recovering,
              !didShutdown, !loadRetired,
              generation == loadGeneration,
              player.currentItem === item else { return }
        let ahead: Double = Self.loadedAheadSeconds(
            item: item, from: currentTime)
        let likelyToKeepUp: Bool = item.isPlaybackLikelyToKeepUp
        if likelyToKeepUp || ahead > 2 {
            player.playImmediately(atRate: playbackRate)
            isPlaying = true
        } else {
            play()
        }
    }
}
