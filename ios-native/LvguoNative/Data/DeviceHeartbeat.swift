import Foundation

/// 设备实时心跳（217）：前台每 20 秒向自有
/// lvguo-sync POST /device-heartbeat 上报一次，
/// 绿果管理空间据此实时显示在线/播放状态。
/// 口径与安卓/TV 同一契约（v:1）：
/// - deviceId 复用「我的设备」固定编号
///   （DiaryUploader.selfDeviceId），不新造身份；
/// - 已登录带绿果账号 Bearer（服务端只认鉴权
///   结果绑账号），未登录不带、报未绑定；
/// - seq 用毫秒时间戳单调递增，服务端旧 seq
///   幂等忽略，重装/换机不卡死；
/// - 切后台上报一次 background 后停报，回前台
///   立即补报；播放状态变化事件即时上报，
///   2.5 秒防抖合并（服务端单设备限流 2 秒）；
/// - 失败静默退避（20s→40s→…→5min 封顶），
///   不弹窗、不阻塞播放；只连自有服务器，
///   不增加任何官方源请求；
/// - 上报体不含密码/cookie/token/订阅链接/
///   精确位置（token 只在 Authorization 头）。
@MainActor
final class DeviceHeartbeat {
    static let shared = DeviceHeartbeat()

    /// 已装源版本提供者（App 装配注入，读
    /// ModuleStore 现值）：源 id -> 版本
    var sourceVersionsProvider: @MainActor () -> [String: String] = { [:] }

    private var loopTask: Task<Void, Never>?
    private var foreground = true
    private var failStreak = 0
    private var lastSentAt: Date = .distantPast
    private var pendingEvent = false
    private var playback: [String: Any]?

    private init() {}

    /// 启动前台心跳循环（App 装配时调一次，
    /// 重复调不叠加）
    func start() {
        guard loopTask == nil else { return }
        loopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.foreground {
                    await self.send(state: "foreground")
                }
                let base: Double = 20
                let backoff = min(
                    base * pow(2.0, Double(self.failStreak)),
                    300)
                try? await Task.sleep(
                    nanoseconds: UInt64(backoff * 1_000_000_000))
            }
        }
    }

    /// 场景阶段变化：回前台立即补报并恢复循环
    /// 节奏；进后台报一次 background 后停报
    /// （循环里 foreground=false 跳过发送）
    func setForeground(_ active: Bool) {
        let changed = foreground != active
        foreground = active
        guard changed else { return }
        if active {
            failStreak = 0
            Task { @MainActor in
                await self.send(state: "foreground")
            }
        } else {
            Task { @MainActor in
                await self.send(state: "background")
            }
        }
    }

    /// 播放状态变化（开始/暂停/切集/切源）：
    /// 防抖合并后即时上报，不等心跳周期
    func notePlayback(
        source: String, title: String, episode: String,
        positionSec: Double, playing: Bool
    ) {
        playback = [
            "source": source,
            "title": title,
            "episode": episode,
            "positionSec": positionSec,
            "playing": playing,
        ]
        guard foreground, !pendingEvent else { return }
        pendingEvent = true
        Task { @MainActor in
            let wait = 2.5 - Date()
                .timeIntervalSince(self.lastSentAt)
            if wait > 0 {
                try? await Task.sleep(
                    nanoseconds: UInt64(wait * 1_000_000_000))
            }
            self.pendingEvent = false
            if self.foreground {
                await self.send(state: "foreground")
            }
        }
    }

    private func send(state: String) async {
        guard let base = OwnAccountStore.shared
            .state.endpointURL else { return }
        let baseText = base.absoluteString
            .trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
        guard let url = URL(
            string: baseText + "/device-heartbeat")
        else { return }
        let nowMs = Int64(
            Date().timeIntervalSince1970 * 1000)
        var body: [String: Any] = [
            "v": 1,
            "deviceId": DiaryUploader.shared.selfDeviceId,
            "platform": "ios",
            "appVersion": Bundle.main
                .infoDictionary?["CFBundleShortVersionString"]
                as? String ?? "",
            "sourceVersions": sourceVersionsProvider(),
            "page": playback == nil ? "home" : "player",
            "network": "",
            "state": state,
            "clientTs": nowMs,
            "seq": nowMs,
        ]
        if let playback {
            body["playback"] = playback
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: body, options: [.sortedKeys])
        else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(
            "application/json",
            forHTTPHeaderField: "Content-Type")
        // 已登录才带绿果账号令牌（服务端据此绑
        // 账号）；未登录不带、报未绑定。令牌只进
        // 请求头，绝不进上报体/日记
        if OwnAccountStore.shared.isLoggedIn {
            let token = OwnSyncKeychain.readToken()
            if !token.isEmpty {
                request.setValue(
                    "Bearer \(token)",
                    forHTTPHeaderField: "Authorization")
            }
        }
        request.httpBody = data
        lastSentAt = Date()
        let session = ProxySettings.makeSession(
            ephemeral: true)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session
                .data(for: request)
            if let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) {
                failStreak = 0
            } else {
                failStreak = min(failStreak + 1, 4)
            }
        } catch {
            // 弱网静默退避，绝不弹窗/阻塞播放
            failStreak = min(failStreak + 1, 4)
        }
    }
}
