import Foundation
import JavaScriptCore

/// 锁集结构化信息（抖音源 DOUYIN_LOCKED）：模块抛错时
/// 携带，宿主原样透传到播放失败路径呈现（解锁按钮文案/
/// 官方页入口/剧目信息），不丢字段、不替源改写。
struct LockedEpisodeInfo: Equatable {
    var locked: Bool = true
    var unlockType: String = ""
    var unlockBtnText: String = ""
    var officialPageUrl: String = ""
    var title: String = ""
    var episode: String = ""
    var total: String = ""
    var cover: String = ""
    var intro: String = ""
}

enum ModuleError: Error, CustomStringConvertible, LocalizedError {
    case js(message: String, loginRequired: Bool, locked: LockedEpisodeInfo?)
    case bridge(String)

    var description: String {
        switch self {
        case .js(let message, _, _): return message
        case .bridge(let message): return message
        }
    }

    /// 必须实现 LocalizedError：否则 localizedDescription 只剩
    /// 「The operation couldn't be completed. (…ModuleError error 0.)」，
    /// JS 异常原文到不了 UI（真机首测实证）。
    var errorDescription: String? { description }

    var loginRequired: Bool {
        if case .js(_, let required, _) = self { return required }
        return false
    }

    var lockedEpisode: LockedEpisodeInfo? {
        if case .js(_, _, let locked) = self { return locked }
        return nil
    }
}

extension Error {
    /// 任意错误里提取锁集结构（非模块锁集错误为 nil）
    var lockedEpisodeInfo: LockedEpisodeInfo? {
        (self as? ModuleError)?.lockedEpisode
    }
}

/// 模块级共享状态：同一模块的全部运行时实例共用一份
/// （对齐 Go jsProvider——cache/日志/reserve 票据/exclusive
/// 锁都是 provider 级，实例只是 JS 虚拟机的个数）。
final class ModuleSharedState {
    var cache: [String: (value: String, expires: Date?)] = [:]
    var logs: [String] = []
    var ticketCounter = 0
    var issuedTickets = Set<Int>()
    /// reserve 票据的 lane/background（185 真限速）：
    /// 票号 → (host, background)，fetch 消费时
    /// 按此过限速门，不再只发号不排队
    var ticketMeta: [Int: (host: String, background: Bool)] = [:]
    /// 宿主限速/冷却（185 防风控）：同 host 最小
    /// 间隔 + 403/429/拦截后冷却，跨实例共用
    var lastStartByHost: [String: Date] = [:]
    var cooldownUntilByHost: [String: Date] = [:]
    /// host → 上次成功的传输变体编号（ModuleHostBridge.TransportVariant），
    /// 修复轮 3：个别站源网关对某些 TLS 协商形态不响应（握手黑洞）
    /// 或边缘节点连接异常时，换变体重连成功后记住，下次直达。
    var transportVariantByHost: [String: Int] = [:]
    /// host.exclusive 的跨实例串行锁（递归锁：嵌套 exclusive
    /// 时不自锁死；Go 的 channel 信号量嵌套会死锁，此处放宽）
    let exclusiveLock = NSRecursiveLock()
    let lock = NSLock()
}

/// host.* 桥的原生实现：与 JS 上下文无关，只依赖清单与状态目录，
/// 因此可以被 block 捕获而不与 JSContext 形成引用环。
/// 约定与 Go 核心 module_script.go / module_host.go 一一对应：
/// - 模块函数同步调用（返回 Promise 会被 invoker 拒绝），桥也同步阻塞；
/// - fetch/fetchText 先校验清单 hosts 声明（allowsHost），未声明直接抛错；
/// - 出错时抛出的 JS Error 带 status/body/blocked/oversized 属性（对应 Go 的 failResponse）。
final class ModuleHostBridge {
    let manifest: ModuleManifest
    private let stateDirectory: URL
    let shared: ModuleSharedState

    init(
        manifest: ModuleManifest, stateDirectory: URL,
        shared: ModuleSharedState = ModuleSharedState()
    ) {
        self.manifest = manifest
        self.stateDirectory = stateDirectory
        self.shared = shared
    }

    // MARK: - 基础工具

    private func envelope(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"error":"内部错误"}"#
        }
        return text
    }

    private func parsePayload(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return nil
        }
        return dict
    }

    func appendLog(_ message: String) {
        // 单条日志长度上限（批次 D）：条数已限 200，
        // 但模块可写超长单条把内存与日记撑爆
        let message = String(message.prefix(2000))
        shared.lock.lock()
        shared.logs.append(message)
        if shared.logs.count > 200 {
            shared.logs.removeFirst(shared.logs.count - 200)
        }
        shared.lock.unlock()
        // 同步进播放调试日记（诊断页可见，与 Flutter DiaryService 汇流一致）
        DiaryStore.shared.add("[模块 \(manifest.id)] \(message)")
    }

    /// 限速门（185）：同 host 前台最小间隔
    /// 150ms、后台 800ms（防抖串行化突发）；
    /// 冷却期内后台直接拒、前台带会话也拒并
    /// 回 429 形状供源熔断。返回非 nil 即拒发
    func hostGateError(
        host: String, background: Bool,
        authenticated: Bool
    ) -> String? {
        let key = host.lowercased()
        while true {
            shared.lock.lock()
            let now = Date()
            if let until = shared.cooldownUntilByHost[key],
               until > now, background || authenticated {
                shared.lock.unlock()
                return envelope([
                    "error": "请求冷却中，请稍后再试",
                    "status": 429,
                    "blocked": true,
                ])
            }
            let interval: TimeInterval =
                background ? 0.8 : 0.15
            if let last = shared.lastStartByHost[key] {
                let wait = interval
                    - now.timeIntervalSince(last)
                if wait > 0 {
                    shared.lock.unlock()
                    Thread.sleep(forTimeInterval: wait)
                    continue
                }
            }
            shared.lastStartByHost[key] = now
            shared.lock.unlock()
            return nil
        }
    }

    /// 403/429/拦截记冷却（185）：429 冷却
    /// 120 秒、403/拦截 60 秒，期间不再扇出
    func noteHostRisk(host: String, status: Int, blocked: Bool) {
        guard status == 429 || status == 403 || blocked
        else { return }
        let seconds: TimeInterval =
            status == 429 ? 120 : 60
        shared.lock.lock()
        let until = Date().addingTimeInterval(seconds)
        let key = host.lowercased()
        if (shared.cooldownUntilByHost[key] ?? .distantPast)
            < until {
            shared.cooldownUntilByHost[key] = until
        }
        shared.lock.unlock()
    }

    // MARK: - 同步 HTTP（在 JS 执行线程上阻塞等待，与 goja 的同步语义一致）

    private enum FetchOutcome {
        case success(Data, HTTPURLResponse)
        /// 响应体超过调用方上限，流式接收中途已取消
        /// （批次 D：旧版整包读进内存后才比对上限，
        /// 超大响应先占满内存）
        case oversized
        /// 失败文案 + NSURLErrorDomain 错误码（非 URL 错误为 nil），
        /// 错误码既用于 UI 透出定位，也用于判断能否换变体重试。
        case failure(String, Int?)
    }

    /// 传输变体阶梯（修复轮 3）：同一请求依次换 URLSession
    /// 配置重试——标准配置 → 全新临时会话（新连接、新 DNS
    /// 选择、不复用旧连接池）→ 临时会话 + TLS 最高 1.2。
    /// 背景：实测字节系站源网关（fqnovel/snssdk）对不带 ALPN
    /// 的 ClientHello 直接黑洞（握手无响应直至超时），且其
    /// DSA CDN 边缘节点对手持协商形态的容忍度不一致，真机
    /// 表现为间歇性 NSURLErrorSecureConnectionFailed (-1200)；
    /// Go 核心靠 ALPN 恒开 + 客户端重试 + 多地址自然绕开，
    /// 原生在此做等价的连接级重试：只对「请求字节未送达
    /// 服务端」的失败换变体重试（握手失败/连不上/DNS 失败
    /// 恒可重试；超时/连接丢失只重试幂等方法），不改请求
    /// 内容、头与顺序，总时长仍受原 timeout + 10 秒约束。
    private enum TransportVariant: Int, CaseIterable {
        case standard = 0
        case fresh = 1
        case freshTLS12 = 2
    }

    private var variantSessions: [String: URLSession] = [:]
    /// 会话的 RedirectGate 实例（批次 D 流式接收要
    /// 向它登记任务；URLSession 强持有 delegate，
    /// 这里再留一份引用取用，代理变更时一并丢弃）
    private var sessionGates: [String: RedirectGate] = [:]
    private let variantSessionLock = NSLock()

    /// 代理接入（资源设置）：本模块的有效代理（单独设置优先）
    /// 写进每个会话配置；ProxySettings.generation 变化时
    /// 丢弃全部已建会话按新代理重建，改完即生效不用重启。
    private var proxyGenerationSeen = -1
    private var followSessionStorage: URLSession?
    private var sameOriginSessionStorage: URLSession?

    private func refreshProxyIfNeeded() {
        let generation = ProxySettings.generation
        variantSessionLock.lock()
        defer { variantSessionLock.unlock() }
        guard generation != proxyGenerationSeen else { return }
        proxyGenerationSeen = generation
        variantSessions.removeAll()
        sessionGates.removeAll()
        followSessionStorage = nil
        sameOriginSessionStorage = nil
    }

    private func baseSession(
        sameOriginOnly: Bool
    ) -> (URLSession, RedirectGate) {
        refreshProxyIfNeeded()
        let gateKey = "base-\(sameOriginOnly)"
        variantSessionLock.lock()
        defer { variantSessionLock.unlock() }
        if sameOriginOnly, let existing = sameOriginSessionStorage,
           let gate = sessionGates[gateKey] {
            return (existing, gate)
        }
        if !sameOriginOnly, let existing = followSessionStorage,
           let gate = sessionGates[gateKey] {
            return (existing, gate)
        }
        // 三变体统一 ephemeral + 关共享 cookie
        // 罐：cookie 只认模块显式 Cookie 头，宿主
        // 不替模块存/带 cookie，防多平台串会话；
        // 登录 cookie 走 WK 按模块隔离库，不受影响
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        ProxySettings.configure(
            configuration,
            effective: ProxySettings.effective(forModule: manifest.id)
        )
        let gate = RedirectGate(
            sameOriginOnly: sameOriginOnly,
            insecureHosts: manifest.insecureHosts)
        let created = URLSession(
            configuration: configuration,
            delegate: gate,
            delegateQueue: nil
        )
        sessionGates[gateKey] = gate
        if sameOriginOnly {
            sameOriginSessionStorage = created
        } else {
            followSessionStorage = created
        }
        return (created, gate)
    }

    private func session(
        for variant: TransportVariant, sameOriginOnly: Bool
    ) -> (URLSession, RedirectGate) {
        switch variant {
        case .standard:
            return baseSession(sameOriginOnly: sameOriginOnly)
        case .fresh, .freshTLS12:
            refreshProxyIfNeeded()
            let key = "\(variant.rawValue)-\(sameOriginOnly)"
            variantSessionLock.lock()
            defer { variantSessionLock.unlock() }
            if let existing = variantSessions[key],
               let gate = sessionGates[key] {
                return (existing, gate)
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            ProxySettings.configure(
                configuration,
                effective: ProxySettings.effective(forModule: manifest.id)
            )
            if variant == .freshTLS12 {
                configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
                configuration.tlsMaximumSupportedProtocolVersion = .TLSv12
            }
            let gate = RedirectGate(
                sameOriginOnly: sameOriginOnly,
                insecureHosts: manifest.insecureHosts)
            let created = URLSession(
                configuration: configuration,
                delegate: gate,
                delegateQueue: nil
            )
            variantSessions[key] = created
            sessionGates[key] = gate
            return (created, gate)
        }
    }

    /// 握手/连接级失败是否可换变体重试：握手失败说明请求
    /// 字节根本没送达，非幂等方法也可安全重试；超时与连接
    /// 丢失可能已送达，只重试 GET/HEAD。
    private static func isRetryable(
        code: Int?, idempotent: Bool,
        authenticated: Bool = false
    ) -> Bool {
        guard let code else { return false }
        switch code {
        case NSURLErrorSecureConnectionFailed,
             NSURLErrorCannotConnectToHost,
             NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed:
            return true
        case NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost:
            // 带会话的请求超时不换变体重打（181
            // 防封扇出）：请求可能已送达平台，
            // status/账号类 GET 换变体连打等于
            // 探活扇出；无会话的幂等请求照常
            return idempotent && !authenticated
        default:
            return false
        }
    }

    /// 重定向闸门，对齐 Go Fetch 的策略：
    /// - followRedirects=true：跟随全部跳转（URLSession 默认行为）；
    /// - false（模块没声明时的 Go 默认）：只跟同源跳转，跨源跳转
    ///   把 3xx 响应本身交回模块（Go 是直接报「重定向地址异常」，
    ///   这里交回响应让模块能读 Location 自己处理，是更宽容的近似）。
    private final class RedirectGate: NSObject,
        URLSessionDataDelegate {

    /// 证书放行：IP 字面量主机（IPLiteralTLS）
    /// 或清单 insecureHosts 精确声明的私有 NAS
    /// 主机（自签证书，build268）；其余域名照常
    /// 系统校验。
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (
            URLSession.AuthChallengeDisposition, URLCredential?
        ) -> Void
    ) {
        let space = challenge.protectionSpace
        if space.authenticationMethod
            == NSURLAuthenticationMethodServerTrust,
           insecureHosts.contains(where: {
               $0.lowercased() == space.host.lowercased()
           }),
           let trust = space.serverTrust {
            completionHandler(
                .useCredential, URLCredential(trust: trust))
            return
        }
        IPLiteralTLS.handle(challenge, completionHandler: completionHandler)
    }
        let sameOriginOnly: Bool
        let insecureHosts: [String]

        init(sameOriginOnly: Bool, insecureHosts: [String] = []) {
            self.sameOriginOnly = sameOriginOnly
            self.insecureHosts = insecureHosts
        }

        // 流式接收登记（批次 D）：performOnce 的任务
        // 在此累计响应体，超过 maxBytes 立即取消并以
        // .oversized 收尾，不再整包缓冲。同一会话可
        // 并发多个任务，按 taskIdentifier 分开登记，
        // finish 只兑现一次
        private struct PendingFetch {
            var data = Data()
            var response: HTTPURLResponse?
            var maxBytes: Int
            var finish: (FetchOutcome) -> Void
        }
        private var pendingFetches: [Int: PendingFetch] = [:]
        private let pendingLock = NSLock()

        func registerFetch(
            task: URLSessionDataTask, maxBytes: Int,
            finish: @escaping (FetchOutcome) -> Void
        ) {
            pendingLock.lock()
            pendingFetches[task.taskIdentifier] = PendingFetch(
                maxBytes: maxBytes, finish: finish
            )
            pendingLock.unlock()
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            pendingLock.lock()
            if var pending = pendingFetches[dataTask.taskIdentifier] {
                pending.response = response as? HTTPURLResponse
                pendingFetches[dataTask.taskIdentifier] = pending
            }
            pendingLock.unlock()
            completionHandler(.allow)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask,
            didReceive data: Data
        ) {
            pendingLock.lock()
            guard var pending = pendingFetches[dataTask.taskIdentifier]
            else {
                pendingLock.unlock()
                return
            }
            pending.data.append(data)
            let over = pending.data.count > pending.maxBytes
            if over {
                pendingFetches[dataTask.taskIdentifier] = nil
            } else {
                pendingFetches[dataTask.taskIdentifier] = pending
            }
            pendingLock.unlock()
            if over {
                dataTask.cancel()
                pending.finish(.oversized)
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            pendingLock.lock()
            let pending = pendingFetches.removeValue(
                forKey: task.taskIdentifier
            )
            pendingLock.unlock()
            guard let pending else { return }
            if let error {
                let nsError = error as NSError
                if nsError.domain == NSURLErrorDomain {
                    pending.finish(.failure(
                        "\(error.localizedDescription)（\(nsError.code)）",
                        nsError.code
                    ))
                } else {
                    pending.finish(
                        .failure(error.localizedDescription, nil)
                    )
                }
            } else if let http = pending.response {
                pending.finish(.success(pending.data, http))
            } else {
                pending.finish(.failure("响应无效", nil))
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard sameOriginOnly,
                  let from = task.originalRequest?.url,
                  let to = request.url,
                  !Self.sameOrigin(from, to) else {
                completionHandler(request)
                return
            }
            completionHandler(nil)
        }

        static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
            func port(_ url: URL) -> Int {
                if let port = url.port { return port }
                return url.scheme == "https" ? 443 : 80
            }
            return a.scheme == b.scheme
                && a.host == b.host
                && port(a) == port(b)
        }
    }

    /// 单次请求（指定传输变体）。wait 是这次尝试的信号量上限，
    /// 请求自身的 timeoutInterval 已由调用方按剩余预算设好。
    private func performOnce(
        _ request: URLRequest, variant: TransportVariant,
        followRedirects: Bool, wait: TimeInterval,
        maxBytes: Int
    ) -> FetchOutcome {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: FetchOutcome = .failure("请求未完成", nil)
        let (session, gate) = session(
            for: variant, sameOriginOnly: !followRedirects
        )
        let task = session.dataTask(with: request)
        // 先登记再 resume（批次 D 流式上限）：响应体
        // 累计超过 maxBytes 在接收中途就取消，不整包
        // 缓冲；错误码随文案透出的口径在 gate 里保持
        gate.registerFetch(task: task, maxBytes: maxBytes) { result in
            outcome = result
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + max(1, wait)) == .timedOut {
            task.cancel()
            return .failure("请求超时", NSURLErrorTimedOut)
        }
        return outcome
    }

    /// GET/HEAD 带 body 的日记去重：每模块每主机
    /// 只记一条，不随每次列表请求刷屏
    private static let getBodyLogLock = NSLock()
    private static var loggedGetBodyKeys: Set<String> = []

    /// 带传输变体阶梯的请求入口：fetch/fetchText/fetchPlaylist
    /// 共用。没给明确预算时总时长受 timeout + 10 秒
    /// 约束（旧行为）；模块给了 timeoutMs 预算
    /// （strictBudget）时总时长就封顶 timeout——网飞
    /// 猫 1.0.5 单请求预算 2.5 秒、接口总预算 7 秒，
    /// 宿主再 +10 秒跨变体重试，一次 fetch 就能把源
    /// 的全部预算烧穿、JS 实例同步阻塞，源收紧了
    /// 宿主照样卡。每次尝试按剩余预算收紧单次超时；
    /// 成功变体按主机记住。
    private func perform(
        _ request: URLRequest, timeout: TimeInterval,
        followRedirects: Bool = true, maxBytes: Int = 8 << 20,
        strictBudget: Bool = false, deadline: Date? = nil
    ) -> FetchOutcome {
        var request = request
        let host = request.url?.host?.lowercased() ?? ""
        let method = (request.httpMethod ?? "GET").uppercased()
        // URLSession 拒绝 GET/HEAD 带 body：任务在发出
        // 前就以 NSURLErrorDataLengthExceedsMaximum
        // (-1103) 失败、请求根本到不了服务端（网飞猫
        // 读接口全是 GET + JSON body、参数同时在
        // query 里，curl/安卓能过、iOS 全挂 -1103）。
        // GET body 本无定义语义，宿主在此剥掉 body 与
        // Content-Length 让请求正常发出；真靠 GET body
        // 传参的源在 iOS 本就发不出去，剥掉至少能试
        if method == "GET" || method == "HEAD",
           request.httpBody != nil {
            let dropped = request.httpBody?.count ?? 0
            request.httpBody = nil
            request.setValue(nil, forHTTPHeaderField: "Content-Length")
            if dropped > 0 {
                let key = manifest.id + "|" + host
                Self.getBodyLogLock.lock()
                let firstTime = Self.loggedGetBodyKeys
                    .insert(key).inserted
                Self.getBodyLogLock.unlock()
                if firstTime {
                    appendLog(
                        "host.fetch \(method) 带 \(dropped) 字节 body，"
                            + "iOS 发不出已剥掉（防 -1103），参数走 query"
                    )
                }
            }
        }
        let idempotent = method == "GET" || method == "HEAD"
        shared.lock.lock()
        let preferred = shared.transportVariantByHost[host]
        shared.lock.unlock()
        var order: [TransportVariant] = []
        if let preferred, let variant = TransportVariant(rawValue: preferred) {
            order.append(variant)
        }
        for variant in TransportVariant.allCases where !order.contains(variant) {
            order.append(variant)
        }
        // 调用方给了总 deadline（webFetch+直连共
        // 用一条）就以它为准，严格预算不被追加
        let effectiveDeadline = deadline
            ?? Date().addingTimeInterval(
                strictBudget ? timeout : timeout + 10)
        var lastOutcome: FetchOutcome = .failure("请求未完成", nil)
        for (index, variant) in order.enumerated() {
            let remaining = effectiveDeadline.timeIntervalSinceNow
            if index > 0,
               remaining < (strictBudget ? 0.8 : 3) { break }
            var attempt = request
            attempt.timeoutInterval = max(1, min(timeout, remaining))
            let outcome = performOnce(
                attempt, variant: variant,
                followRedirects: followRedirects, wait: remaining,
                maxBytes: maxBytes
            )
            switch outcome {
            case .oversized:
                // 超限与传输变体无关，换变体只会再超一遍
                return outcome
            case .success:
                if variant.rawValue != preferred {
                    shared.lock.lock()
                    shared.transportVariantByHost[host] = variant.rawValue
                    shared.lock.unlock()
                }
                return outcome
            case .failure(_, let code):
                lastOutcome = outcome
                let authenticated =
                    request.value(
                        forHTTPHeaderField: "Cookie") != nil
                    || request.value(
                        forHTTPHeaderField: "Authorization")
                        != nil
                guard index + 1 < order.count,
                      Self.isRetryable(
                          code: code, idempotent: idempotent,
                          authenticated: authenticated) else {
                    return outcome
                }
                // 诊断只记主机名与错误类型，不记 URL/参数
                appendLog("host.fetch \(host) 传输变体 \(variant.rawValue) 失败（错误码 \(code ?? 0)），换连接重试")
                // 严格预算下退避也算预算：剩余不够就
                // 不睡，把时间留给下一次尝试本身
                let backoff = strictBudget
                    ? min(0.4, max(0, effectiveDeadline.timeIntervalSinceNow - 0.8))
                    : 0.4
                if backoff > 0 {
                    Thread.sleep(forTimeInterval: backoff)
                }
            }
        }
        return lastOutcome
    }

    // MARK: - host.fetch

    func fetchEnvelope(_ json: String) -> String {
        guard let payload = parsePayload(json) else {
            return envelope(["error": "请求参数无效"])
        }
        let urlString = JSON.dictString(payload["url"])
        guard let url = URL(string: urlString), let host = url.host, !host.isEmpty else {
            return envelope(["error": "请求地址无效"])
        }
        guard manifest.allowsHost(host) else {
            return envelope(["error": "模块清单未声明访问 \(host)"])
        }
        // 带凭据不许 http（181）：cookie/授权头
        // 明文出网等于交会话；无凭据的 http
        // 目录请求保持旧行为
        if url.scheme?.lowercased() == "http",
           !manifest.allowsInsecureHost(host),
           let headers = payload["headers"]
               as? [String: Any],
           headers.keys.contains(where: {
               ["cookie", "authorization"].contains(
                   $0.lowercased())
           }) {
            return envelope([
                "error": "带登录凭据的请求不许走 http"])
        }
        var request = URLRequest(url: url)
        let method = JSON.dictString(payload["method"]).uppercased()
        request.httpMethod = method.isEmpty ? "GET" : method
        var headerDict: [String: String] = [:]
        if let headers = payload["headers"] as? [String: Any] {
            for (name, value) in headers {
                headerDict[name] = JSON.dictString(value)
                request.setValue(JSON.dictString(value), forHTTPHeaderField: name)
            }
        }
        // UA 固定身份（185）：模块没给 UA 时用
        // 与 fetchText 同一默认 UA，不走 URLSession
        // 的 CFNetwork 指纹分叉
        if !headerDict.keys.contains(where: {
            $0.lowercased() == "user-agent"
        }) {
            request.setValue(
                Self.defaultUserAgent,
                forHTTPHeaderField: "User-Agent")
        }
        if let bodyText = payload["bodyText"] as? String {
            request.httpBody = Data(bodyText.utf8)
        } else if let bodyB64 = payload["bodyB64"] as? String,
                  let body = Data(base64Encoded: bodyB64) {
            request.httpBody = body
        }
        // 带 ticket 的请求先消费名额（Go takeReservation：一次性，
        // 不存在直接报「站源请求名额已失效」）
        let ticket = JSON.dictInt(payload["ticket"])
        if ticket > 0 {
            shared.lock.lock()
            let consumed = shared.issuedTickets.remove(ticket) != nil
            shared.lock.unlock()
            if !consumed {
                return envelope(["error": "站源请求名额已失效"])
            }
        }
        // 限速门（185）：ticket 的 background
        // 优先，其次 payload.background
        var gateBackground =
            JSON.dictBool(payload["background"])
        if ticket > 0 {
            shared.lock.lock()
            if let meta = shared.ticketMeta.removeValue(
                forKey: ticket) {
                gateBackground = meta.background
            }
            shared.lock.unlock()
        }
        let gateAuthenticated = headerDict.keys.contains {
            ["cookie", "authorization"].contains(
                $0.lowercased())
        }
        if let gateError = hostGateError(
            host: host, background: gateBackground,
            authenticated: gateAuthenticated) {
            return gateError
        }
        let timeoutMs = JSON.dictInt(payload["timeoutMs"])
        // timeoutMs 钳 <=30 秒：模块给再大也不许
        // 一次 fetch 占满池守门
        request.timeoutInterval = timeoutMs > 0
            ? min(30, max(0.1, Double(timeoutMs) / 1000.0))
            : 30
        // 严格预算总 deadline：webFetch 与直连
        // perform 共用，任一阶段烧掉的时间都从
        // 同一条预算扣，不各自重开一轮
        let fetchDeadline: Date? = timeoutMs > 0
            ? Date().addingTimeInterval(
                request.timeoutInterval) : nil
        func remainingBudget() -> TimeInterval {
            fetchDeadline?.timeIntervalSinceNow
                ?? request.timeoutInterval
        }
        let limitValue = JSON.dictInt(payload["limit"])
        // 上限钳制（批次 D）：模块给的 limit 不设防时
        // 可大到让流式累计失去意义，64MB 为绝对上限
        let limit = limitValue > 0
            ? min(limitValue, 64 << 20) : 4 << 20
        let binary = JSON.dictBool(payload["binary"])
        let anyStatus = JSON.dictBool(payload["anyStatus"])
        let followRedirects = JSON.dictBool(payload["followRedirects"])
        let acceptStatus = (payload["acceptStatus"] as? [Any] ?? [])
            .map { JSON.dictInt($0) }
        let webFetchRequested = JSON.dictBool(payload["webFetch"])
        // 显式 host.webFetch：先走页面内 fetch，失败
        // 回落直连，不让新桥成为单点
        if webFetchRequested, !binary,
           manifest.capabilities.contains("webFetch")
               || isDouyinSearch(
                   url: url,
                   method: request.httpMethod ?? "GET"
               ),
           remainingBudget() > 0.5,
           let web = tryWebFetch(
               url: url, method: request.httpMethod ?? "GET",
               headers: headerDict,
               bodyText: payload["bodyText"] as? String,
               timeout: remainingBudget(), limit: limit,
               strictBudget: timeoutMs > 0
           ),
           !pageLostLogin(web, headers: headerDict) {
            return webEnvelope(
                web, host: host, anyStatus: anyStatus,
                acceptStatus: acceptStatus
            )
        }

        switch perform(
            request, timeout: request.timeoutInterval,
            followRedirects: followRedirects, maxBytes: limit,
            strictBudget: timeoutMs > 0,
            deadline: fetchDeadline
        ) {
        case .oversized:
            return envelope([
                "error": "\(manifest.name)返回的数据过大或读取失败",
                "oversized": true,
            ])
        case .failure(let message, _):
            // 抖音搜索直连失败：同请求改页面内 fetch
            // 重试一次（页面上下文与 Cookie 身份一致）
            if isDouyinSearch(url: url, method: request.httpMethod ?? "GET"),
               !binary, remainingBudget() > 1,
               let web = tryWebFetch(
                   url: url, method: request.httpMethod ?? "GET",
                   headers: headerDict,
                   bodyText: payload["bodyText"] as? String,
                   timeout: remainingBudget(), limit: limit,
                   strictBudget: timeoutMs > 0
               ), !Self.isVerifyRisk(
                   status: web.status, headers: web.headers,
                   body: web.body
               ), !pageLostLogin(web, headers: headerDict) {
                appendLog("抖音搜索直连失败，页面内 fetch 成功")
                return webEnvelope(
                    web, host: host, anyStatus: anyStatus,
                    acceptStatus: acceptStatus
                )
            }
            return envelope(["error": "\(manifest.name)连接失败：\(message)"])
        case .success(let data, let response):
            let status = response.statusCode
            var headers: [String: [String]] = [:]
            for (key, value) in response.allHeaderFields {
                headers[String(describing: key)] = ["\(value)"]
            }
            // Go：超限只回 Oversized 标记与错误，不带正文与状态码
            if data.count > limit {
                return envelope([
                    "error": "\(manifest.name)返回的数据过大或读取失败",
                    "oversized": true,
                ])
            }
            // 拦截判定（Go catalogResponseBlockReason）：命中后
            // 除非 anyStatus，否则与非 2xx 一样按失败处理，
            // 错误文案走 catalogResponseError 的格式
            let reason = Self.blockReason(
                headers: response.allHeaderFields, body: data
            )
            let blocked = !reason.isEmpty
            noteHostRisk(
                host: host, status: status, blocked: blocked)
            let acceptedByList = !blocked && acceptStatus.contains(status)
                && (try? JSONSerialization.jsonObject(with: data)) != nil
            let acceptable = anyStatus || acceptedByList
                || ((200...299).contains(status) && !blocked)
            // 抖音搜索风控（403/bdturing/verify_check/
            // 空包）：同签名请求改页面内 fetch 重试一次；
            // 页面也回风控则原样交回模块熔断，不连环重试
            if isDouyinSearch(url: url, method: request.httpMethod ?? "GET"),
               !binary, remainingBudget() > 1,
               Self.isVerifyRisk(
                   status: status, headers: headers, body: data
               ),
               let web = tryWebFetch(
                   url: url, method: request.httpMethod ?? "GET",
                   headers: headerDict,
                   bodyText: payload["bodyText"] as? String,
                   timeout: remainingBudget(), limit: limit,
                   strictBudget: timeoutMs > 0
               ), !Self.isVerifyRisk(
                   status: web.status, headers: web.headers,
                   body: web.body
               ), !pageLostLogin(web, headers: headerDict) {
                appendLog("抖音搜索直连风控，页面内 fetch 成功")
                return webEnvelope(
                    web, host: host, anyStatus: anyStatus,
                    acceptStatus: acceptStatus
                )
            }
            // 直连回未登录但请求带登录会话：直连身份
            // 被拒不等于真未登录，页面内 fetch 再试一
            // 次；页面也回未登录才交回模块报未登录
            if isDouyinSearch(url: url, method: request.httpMethod ?? "GET"),
               !binary, remainingBudget() > 1,
               Self.hasSessionCookie(headerDict),
               Self.isNeedLoginBody(data),
               let web = tryWebFetch(
                   url: url, method: request.httpMethod ?? "GET",
                   headers: headerDict,
                   bodyText: payload["bodyText"] as? String,
                   timeout: remainingBudget(), limit: limit,
                   strictBudget: timeoutMs > 0
               ), !Self.isVerifyRisk(
                   status: web.status, headers: web.headers,
                   body: web.body
               ), !Self.isNeedLoginBody(web.body) {
                appendLog("抖音搜索直连回未登录但带登录会话，页面内 fetch 成功")
                return webEnvelope(
                    web, host: host, anyStatus: anyStatus,
                    acceptStatus: acceptStatus
                )
            }
            guard acceptable else {
                return envelope([
                    "error": Self.responseErrorText(
                        host: host, status: status, reason: reason
                    ),
                    "status": status,
                    "bodyText": String(decoding: data, as: UTF8.self),
                    "blocked": blocked,
                ])
            }
            var result: [String: Any] = [
                "status": status, "headers": headers, "blocked": blocked,
            ]
            if binary {
                result["bodyB64"] = data.base64EncodedString()
            } else {
                result["bodyText"] = String(decoding: data, as: UTF8.self)
            }
            return envelope(result)
        }
    }

    /// 抖音搜索请求判定：只对搜索类 GET 做页面内
    /// fetch 回退，播放/登录/详情不走隐藏页
    private func isDouyinSearch(url: URL, method: String) -> Bool {
        manifest.id == "douyin"
            && method.uppercased() == "GET"
            && url.host?.lowercased() == "www.douyin.com"
            && url.path.contains("search")
    }

    /// 搜索风控信号：403、bdturing 头、verify_check、
    /// 空包（签名/身份不一致时抖音常回空包）
    private static func isVerifyRisk(
        status: Int, headers: [String: [String]], body: Data
    ) -> Bool {
        if status == 403 { return true }
        for (name, values) in headers
        where name.lowercased() == "x-vc-bdturing-parameters"
            && values.contains(where: { !$0.isEmpty }) {
            return true
        }
        let text = String(decoding: body.prefix(64 * 1024), as: UTF8.self)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return text.contains("verify_check")
    }

    /// 请求头 Cookie 里带非空登录会话（sessionid/
    /// sessionid_ss）：模块自认已登录的证据，只看
    /// 名字不读值、不进日记
    private static func hasSessionCookie(
        _ headers: [String: String]
    ) -> Bool {
        guard let cookie = headers.first(where: {
            $0.key.lowercased() == "cookie"
        })?.value else { return false }
        for pair in cookie.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(
                in: .whitespaces
            ).lowercased()
            let value = parts[1].trimmingCharacters(
                in: .whitespaces
            )
            if (name == "sessionid" || name == "sessionid_ss"),
               !value.isEmpty {
                return true
            }
        }
        return false
    }

    /// 抖音搜索未登录信号：status_code 2483 或
    /// search_nil_info.search_nil_type=need_login
    private static func isNeedLoginBody(_ body: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(
            with: Data(body.prefix(64 * 1024))
        ), let dict = object as? [String: Any] else {
            return false
        }
        if let code = dict["status_code"] as? NSNumber,
           code.intValue == 2483 {
            return true
        }
        if let nilInfo = dict["search_nil_info"]
            as? [String: Any],
           (nilInfo["search_nil_type"] as? String)
               == "need_login" {
            return true
        }
        return false
    }

    /// 页面 fetch 回未登录、但模块请求明明带登录
    /// 会话：页面身份丢了（cookie 种入/覆盖问题），
    /// 不能把 2483 当真未登录交回模块误报；判桥
    /// 不可用，模块回落直连带完整 Cookie 头重试，
    /// 会话真过期时直连同样 2483 再报未登录
    private func pageLostLogin(
        _ web: WebFetchResult, headers: [String: String]
    ) -> Bool {
        guard Self.hasSessionCookie(headers),
              Self.isNeedLoginBody(web.body) else {
            return false
        }
        appendLog("抖音搜索页面 fetch 回未登录但请求带登录会话，判页面身份丢失，回落直连")
        return true
    }

    private func tryWebFetch(
        url: URL, method: String, headers: [String: String],
        bodyText: String?, timeout: TimeInterval, limit: Int,
        strictBudget: Bool = false
    ) -> WebFetchResult? {
        // 严格预算：timeout 是总 deadline 的剩余
        // 量，不套 6 秒下限、不另加排队等待，总
        // 等待封顶剩余预算；非严格保持旧口径
        WebFetchBridge.perform(
            moduleId: manifest.id, url: url, method: method,
            headers: headers, bodyText: bodyText,
            timeout: strictBudget
                ? min(12, max(0.5, timeout))
                : min(12, max(6, timeout)),
            limit: limit,
            waitLimit: strictBudget
                ? max(0.5, timeout) : nil
        )
    }

    // MARK: - host.pageFetch

    /// host.pageFetch 契约（对齐 WebFetchBridge 与
    /// 抖音模块 1.0.10 的可选接入）：
    /// - 只服务 kind=search 的同源页面内 fetch，
    ///   不当通用代理；manifest 须声明 pageFetch；
    /// - 成功原样回 {status, headers, body, url}，
    ///   非 2xx/风控响应也不改写，分类归模块；
    /// - 桥未就绪（未声明能力、手动代理、页面未
    ///   加载、超时、超限、非 https）统一抛
    ///   code=page_fetch_unavailable，模块据此回
    ///   落直连，其余路径不双打；
    /// - timeoutMs 原样透传页面 AbortController
    ///   （钳 1–30 秒，缺省 12 秒），不套 webFetch
    ///   回退的 6–12 秒口径，免吃掉搜索预算。
    func pageFetchEnvelope(_ json: String) -> String {
        func unavailable() -> String {
            envelope([
                "error": "页面 fetch 未就绪",
                "code": "page_fetch_unavailable",
            ])
        }
        guard let payload = parsePayload(json),
              manifest.hasPageFetchCapability,
              JSON.dictString(payload["kind"]) == "search"
        else { return unavailable() }
        let urlString = JSON.dictString(payload["url"])
        guard let url = URL(string: urlString),
              url.scheme == "https",
              let host = url.host, !host.isEmpty,
              manifest.allowsHost(host)
        else { return unavailable() }
        // pageUrl 给了就须与目标同 origin：桥只在
        // 目标 origin 页面内 fetch，跨源不冒充
        let pageURLString = JSON.dictString(payload["pageUrl"])
        if !pageURLString.isEmpty {
            guard let pageURL = URL(string: pageURLString),
                  pageURL.scheme == url.scheme,
                  pageURL.host?.lowercased() == host.lowercased()
            else { return unavailable() }
        }
        let credentials = JSON.dictString(payload["credentials"])
        guard credentials.isEmpty || credentials == "include"
        else { return unavailable() }
        let method = JSON.dictString(payload["method"]).uppercased()
        guard method == "GET" || method == "POST"
        else { return unavailable() }
        var headerDict: [String: String] = [:]
        if let headers = payload["headers"] as? [String: Any] {
            for (name, value) in headers {
                headerDict[name] = JSON.dictString(value)
            }
        }
        let timeoutMs = JSON.dictInt(payload["timeoutMs"])
        let timeout = timeoutMs > 0
            ? min(30, max(1, Double(timeoutMs) / 1000.0)) : 12
        let limitValue = JSON.dictInt(payload["limit"])
        let limit = limitValue > 0
            ? min(limitValue, 64 << 20) : 4 << 20
        guard let web = WebFetchBridge.perform(
            moduleId: manifest.id, url: url, method: method,
            headers: headerDict,
            bodyText: payload["bodyText"] as? String,
            timeout: timeout, limit: limit,
            waitLimit: timeout + 0.5
        ) else { return unavailable() }
        // 已登录却回 2483：页面身份丢失，回不可用让
        // 模块回落直连，不误报未登录
        if pageLostLogin(web, headers: headerDict) {
            return unavailable()
        }
        return envelope([
            "status": web.status,
            "headers": web.headers,
            "body": String(decoding: web.body, as: UTF8.self),
            "url": web.finalURL,
        ])
    }

    /// 页面 fetch 结果按 host.fetch 同口径打包信封
    private func webEnvelope(
        _ web: WebFetchResult, host: String,
        anyStatus: Bool, acceptStatus: [Int]
    ) -> String {
        var headerFields: [AnyHashable: Any] = [:]
        for (name, values) in web.headers {
            headerFields[name] = values.joined(separator: ", ")
        }
        let reason = Self.blockReason(
            headers: headerFields, body: web.body
        )
        let blocked = !reason.isEmpty
        let acceptedByList = !blocked
            && acceptStatus.contains(web.status)
            && (try? JSONSerialization.jsonObject(
                with: web.body)) != nil
        let acceptable = anyStatus || acceptedByList
            || ((200...299).contains(web.status) && !blocked)
        guard acceptable else {
            return envelope([
                "error": Self.responseErrorText(
                    host: host, status: web.status, reason: reason
                ),
                "status": web.status,
                "bodyText": String(decoding: web.body, as: UTF8.self),
                "blocked": blocked,
            ])
        }
        return envelope([
            "status": web.status,
            "headers": web.headers,
            "blocked": blocked,
            "bodyText": String(decoding: web.body, as: UTF8.self),
        ])
    }

    /// 响应拦截判定，逐行对齐 Go catalogResponseBlockReason：
    /// 只看正文前 64KB（小写后子串匹配）与 Cf-Mitigated 头，
    /// 返回拦截原因（空串 = 未拦截）。
    static func blockReason(headers: [AnyHashable: Any], body: Data) -> String {
        let page = String(decoding: body.prefix(64 * 1024), as: UTF8.self)
            .lowercased()
        var cfMitigated = ""
        for (key, value) in headers
        where String(describing: key).lowercased() == "cf-mitigated" {
            cfMitigated = "\(value)"
        }
        if page.contains("cloudflare"),
           page.contains("sorry, you have been blocked")
            || page.contains("you are unable to access") {
            return "Cloudflare 拒绝了当前请求"
        }
        if cfMitigated.lowercased() == "challenge"
            || page.contains("_cf_chl_opt")
            || (page.contains("<title>just a moment") && page.contains("cloudflare")) {
            return "站点要求浏览器验证，当前请求无法通过"
        }
        return ""
    }

    /// Go catalogResponseError 的文案：host HTTP 状态[：拦截原因]
    static func responseErrorText(host: String, status: Int, reason: String) -> String {
        reason.isEmpty
            ? "\(host) HTTP \(status)"
            : "\(host) HTTP \(status)：\(reason)"
    }

    // MARK: - host.reserve（请求名额：Go 侧是限流票据，原生无限制器，
    // 只做地址校验 + 发号，fetch 时一次性消费，语义对模块等价；
    // 票据是 provider 级，同模块全部实例共用一份）

    func reserveEnvelope(_ json: String) -> String {
        guard let payload = parsePayload(json) else {
            return envelope(["error": "请求参数无效"])
        }
        let urlString = JSON.dictString(payload["url"])
        guard let url = URL(string: urlString),
              let scheme = url.scheme, scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return envelope(["error": "请求地址无效"])
        }
        guard manifest.allowsHost(host) else {
            return envelope(["error": "模块清单未声明访问 \(host)"])
        }
        shared.lock.lock()
        shared.ticketCounter += 1
        let ticket = shared.ticketCounter
        shared.issuedTickets.insert(ticket)
        shared.ticketMeta[ticket] = (
            host: host,
            background: JSON.dictBool(payload["background"]))
        // 未消费票据上限（批次 D）：只发不用时集合
        // 无上限增长；票号单调递增，淘汰最旧的一批
        if shared.issuedTickets.count > 1024 {
            shared.issuedTickets = shared.issuedTickets
                .filter { $0 > ticket - 1024 }
            shared.ticketMeta = shared.ticketMeta.filter {
                $0.key > ticket - 1024
            }
        }
        shared.lock.unlock()
        return envelope(["ticket": ticket])
    }

    /// Go 核心的默认 UA（config_defaults.go UserAgent）
    static let defaultUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.6 " +
        "Mobile/15E148 Safari/604.1"

    // MARK: - host.fetchText

    /// 逐项对齐 Go fetchProviderRequest（FetchText 的底层）：
    /// 候选 = 主地址 + mirrors（未声明 hosts 的镜像被过滤、
    /// 去重）；多候选时每个只试 1 次、单次超时 5 秒，单候选
    /// 时试 cfg.Retries 次（默认 2)、超时 ProviderTimeout
    /// 12 秒，重试前按尝试序号秒数退避；被拦截或 4xx（408
    /// 除外）立即放弃当前候选；多候选全败的错误文案带
    /// 「已尝试 N 个域名」。
    func fetchTextEnvelope(_ json: String) -> String {
        guard let payload = parsePayload(json) else {
            return envelope(["error": "请求参数无效"])
        }
        let urlString = JSON.dictString(payload["url"])
        guard let url = URL(string: urlString), let host = url.host, !host.isEmpty else {
            return envelope(["error": "请求地址无效"])
        }
        guard manifest.allowsHost(host) else {
            return envelope(["error": "模块清单未声明访问 \(host)"])
        }
        var referer = JSON.dictString(payload["referer"])
        if referer.isEmpty { referer = urlString }
        let userAgent = JSON.dictString(payload["userAgent"])
        // 模块自带 headers 透传（多账号源 httpText 的
        // 桌面 UA/Referer 靠它）：旧版整包丢弃，UA
        // 变宿主默认 iPhone、与登录指纹分叉
        var extraHeaders: [String: String] = [:]
        if let headers = payload["headers"] as? [String: Any] {
            for (name, value) in headers {
                extraHeaders[name] = JSON.dictString(value)
            }
        }
        let anyStatus = JSON.dictBool(payload["anyStatus"])
        let limitValue = JSON.dictInt(payload["limit"])
        let maxBytes = limitValue > 0
            ? min(limitValue, 64 << 20) : 8 << 20
        let cookie = JSON.dictString(payload["cookie"])
        let noCache = JSON.dictBool(payload["noCache"])
        let body = JSON.dictString(payload["body"])
        var candidates = [urlString]
        // 镜像候选上限（批次 D）：候选逐个串行尝试，
        // 不设防时模块可让一次调用拖到超时上限之外
        for mirror in (payload["mirrors"] as? [Any] ?? []).prefix(8) {
            let mirrorString = JSON.dictString(mirror)
            if let mirrorURL = URL(string: mirrorString),
               let mirrorHost = mirrorURL.host,
               manifest.allowsHost(mirrorHost),
               !candidates.contains(mirrorString) {
                candidates.append(mirrorString)
            }
        }
        let multiple = candidates.count > 1
        let attemptsPerCandidate = multiple ? 1 : 2
        let defaultTimeout: TimeInterval = multiple ? 5 : 12
        // 模块预算透传（模块仓库全适配）：模块给了
        // timeoutMs 就把它当本次 fetchText 的总预算
        // （含重试/退避/多候选），单次超时按剩余预算
        // 收紧，不再固定 12 秒×2 次把模块的线路预算
        // 烧穿；没给（0）保持旧行为。钳制 <=30 秒
        let budgetMs = JSON.dictInt(payload["timeoutMs"])
        let deadline: Date? = budgetMs > 0
            ? Date().addingTimeInterval(
                min(30, max(0.1, Double(budgetMs) / 1000.0))
            )
            : nil
        if let gateError = hostGateError(
            host: host,
            background: JSON.dictBool(payload["background"]),
            authenticated: !cookie.isEmpty) {
            return gateError
        }
        var lastError = "请求失败"
        var lastStatus = 0
        var lastBlocked = false
        var lastBody = ""
        var tried = 0
        var stopAllCandidates = false
        for candidate in candidates {
            guard let candidateURL = URL(string: candidate) else { continue }
            for attempt in 1...attemptsPerCandidate {
                // 预算耗尽就停：再试也只会超时拖慢首屏
                if let deadline, deadline.timeIntervalSinceNow < 0.5 {
                    break
                }
                tried += 1
                if attempt > 1 {
                    let backoff = Double(attempt)
                    let sleep = deadline.map {
                        min(backoff, max(0, $0.timeIntervalSinceNow - 0.5))
                    } ?? backoff
                    if sleep > 0 {
                        Thread.sleep(forTimeInterval: sleep)
                    }
                }
                let timeout = deadline.map {
                    max(0.5, min(defaultTimeout, $0.timeIntervalSinceNow))
                } ?? defaultTimeout
                var request = URLRequest(url: candidateURL)
                request.httpMethod = body.isEmpty ? "GET" : "POST"
                request.timeoutInterval = timeout
                request.setValue(
                    userAgent.isEmpty ? Self.defaultUserAgent : userAgent,
                    forHTTPHeaderField: "User-Agent"
                )
                request.setValue(referer, forHTTPHeaderField: "Referer")
                request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
                if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
                if noCache { request.setValue("no-cache", forHTTPHeaderField: "Cache-Control") }
                if !body.isEmpty {
                    request.httpBody = Data(body.utf8)
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("application/json", forHTTPHeaderField: "Accept")
                }
                // 模块 headers 最后盖：UA/Referer 以源
                // 声明为准，不被宿主默认值冲掉
                for (name, value) in extraHeaders {
                    request.setValue(value, forHTTPHeaderField: name)
                }
                var abandonCandidate = false
                switch perform(
                    request, timeout: timeout,
                    maxBytes: maxBytes,
                    strictBudget: deadline != nil
                ) {
                case .oversized:
                    lastError = "站源返回的数据过大"
                    abandonCandidate = true
                case .failure(let message, _):
                    lastError = message
                case .success(let data, let response):
                    let status = response.statusCode
                    let reason = Self.blockReason(
                        headers: response.allHeaderFields, body: data
                    )
                    let text = String(
                        decoding: data, as: UTF8.self)
                    var responseHeaders: [String: String] = [:]
                    for (key, value) in response.allHeaderFields {
                        responseHeaders[
                            String(describing: key)
                        ] = "\(value)"
                    }
                    // status/headers 必须回给源：多账号源
                    // 熔断靠它判 403/429 与成功降档，旧
                    // 版只回 body，status 恒 0、熔断只升
                    // 不降、风控也不冷却照打
                    if anyStatus
                        || (200...299).contains(status)
                            && reason.isEmpty {
                        return envelope([
                            "body": text,
                            "text": text,
                            "status": status,
                            "headers": responseHeaders,
                            "blocked": !reason.isEmpty,
                            "url": response.url?.absoluteString ?? candidate,
                        ])
                    }
                    lastStatus = status
                    lastBlocked = !reason.isEmpty
                    lastBody = text
                    lastError = Self.responseErrorText(
                        host: candidateURL.host ?? host, status: status, reason: reason
                    )
                    noteHostRisk(
                        host: candidateURL.host ?? host,
                        status: status,
                        blocked: !reason.isEmpty)
                    if !reason.isEmpty
                        || (400..<500).contains(status) && status != 408 {
                        abandonCandidate = true
                    }
                    // 风控信号停全部镜像（185）：403/
                    // 429/拦截后逐个镜像带会话连打
                    // 正是域名轮换扇出，立即停
                    if status == 403 || status == 429
                        || !reason.isEmpty {
                        stopAllCandidates = true
                    }
                }
                if abandonCandidate { break }
            }
            if stopAllCandidates { break }
        }
        // 抛错带 status/blocked/body：源 catch 里靠
        // e.status 判 403/429 熔断，裸 Error 它判不出
        if multiple {
            return envelope([
                "error": "站源请求失败：已尝试 \(tried) 个域名，最后错误：\(lastError)",
                "status": lastStatus,
                "blocked": lastBlocked,
                "body": lastBody,
            ])
        }
        return envelope([
            "error": lastError,
            "status": lastStatus,
            "blocked": lastBlocked,
            "body": lastBody,
        ])
    }

    // MARK: - host.fetchPlaylist

    func fetchPlaylistEnvelope(_ json: String) -> String {
        guard let payload = parsePayload(json) else {
            return envelope(["error": "请求参数无效"])
        }
        let urlString = JSON.dictString(payload["url"])
        guard let url = URL(string: urlString) else {
            return envelope(["error": "请求地址无效"])
        }
        var request = URLRequest(url: url)
        // timeoutMs 严格预算（钳 <=30 秒）：给了
        // 就封顶总时长，不再固定 30+10 跨变体重试
        let playlistTimeoutMs =
            JSON.dictInt(payload["timeoutMs"])
        let playlistTimeout = playlistTimeoutMs > 0
            ? min(30, max(0.1,
                Double(playlistTimeoutMs) / 1000.0))
            : 30
        request.timeoutInterval = playlistTimeout
        var referer = JSON.dictString(payload["referer"])
        if let credentials = MediaCredentials.parse(payload["credentials"]) {
            if !credentials.cookie.isEmpty {
                request.setValue(credentials.cookie, forHTTPHeaderField: "Cookie")
            }
            if !credentials.userAgent.isEmpty {
                request.setValue(credentials.userAgent, forHTTPHeaderField: "User-Agent")
            }
            if !credentials.origin.isEmpty {
                request.setValue(credentials.origin, forHTTPHeaderField: "Origin")
            }
            if referer.isEmpty {
                referer = credentials.referer
            }
        }
        if !referer.isEmpty {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        switch perform(
            request, timeout: playlistTimeout,
            maxBytes: 4 << 20,
            strictBudget: playlistTimeoutMs > 0
        ) {
        case .oversized:
            return envelope(["error": "播放列表过大或读取失败"])
        case .failure(let message, _):
            return envelope(["error": message])
        case .success(let data, let response):
            // 对齐 Go fetchMediaPlaylist：恰好 200、未被拦截、
            // 不超 4MB、正文（去 BOM/空白后）以 #EXTM3U 开头，
            // 否则分别报 catalogResponseError / PlaylistError 文案
            if data.count > 4 << 20 {
                return envelope(["error": "播放列表过大或读取失败"])
            }
            let reason = Self.blockReason(
                headers: response.allHeaderFields, body: data
            )
            guard response.statusCode == 200, reason.isEmpty else {
                return envelope(["error": Self.responseErrorText(
                    host: url.host ?? "", status: response.statusCode, reason: reason
                )])
            }
            let playlist = String(decoding: data, as: UTF8.self)
            let trimmed = playlist
                .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("#EXTM3U") else {
                return envelope(["error": "站源未返回有效的播放列表，链接可能已失效"])
            }
            // 与 Go M3u8Duration 一致：累加 #EXTINF 秒数
            var seconds = 0.0
            for line in playlist.split(separator: "\n") {
                if line.hasPrefix("#EXTINF:") {
                    let raw = line.dropFirst("#EXTINF:".count)
                        .split(separator: ",").first ?? ""
                    seconds += Double(raw) ?? 0
                }
            }
            return envelope([
                "playlist": playlist,
                "url": response.url?.absoluteString ?? urlString,
                "durationMs": Int(seconds * 1000),
            ])
        }
    }

    // MARK: - host.prepareWebMedia / finishMedia

    /// 拉播放列表原文（带凭据头），失败把具体错误带回来
    /// （对齐 Go fetchMediaPlaylist 的错误原文，不再吞成一句
    /// 「拉取失败」）。说明：Go 的 fetchMediaPlaylist 本身也是
    /// 单地址直拉（doMediaRequest 无域名轮换），多候选轮换只
    /// 存在于文本抓取 fetchProviderRequest——已在 fetchText
    /// 里对齐，故这里单地址即与 Go 等价。
    private func fetchPlaylistRaw(
        urlString: String, referer: String,
        credentials: MediaCredentials?,
        timeoutMs: Int = 0
    ) -> (playlist: String, finalURL: String, error: String?) {
        guard let url = URL(string: urlString) else {
            return ("", "", "播放列表地址无效")
        }
        var request = URLRequest(url: url)
        let playlistTimeout = timeoutMs > 0
            ? min(30, max(0.1, Double(timeoutMs) / 1000.0))
            : 30
        request.timeoutInterval = playlistTimeout
        var effectiveReferer = referer
        if let credentials {
            if !credentials.cookie.isEmpty {
                request.setValue(credentials.cookie, forHTTPHeaderField: "Cookie")
            }
            if !credentials.userAgent.isEmpty {
                request.setValue(credentials.userAgent, forHTTPHeaderField: "User-Agent")
            }
            if !credentials.origin.isEmpty {
                request.setValue(credentials.origin, forHTTPHeaderField: "Origin")
            }
            if effectiveReferer.isEmpty {
                effectiveReferer = credentials.referer
            }
        }
        if !effectiveReferer.isEmpty {
            request.setValue(effectiveReferer, forHTTPHeaderField: "Referer")
        }
        switch perform(
            request, timeout: playlistTimeout,
            maxBytes: 4 << 20,
            strictBudget: timeoutMs > 0
        ) {
        case .oversized:
            return ("", "", "播放列表过大或读取失败")
        case .failure(let message, _):
            return ("", "", message)
        case .success(let data, let response):
            if data.count > 4 << 20 {
                return ("", "", "播放列表过大或读取失败")
            }
            let reason = Self.blockReason(
                headers: response.allHeaderFields, body: data
            )
            guard response.statusCode == 200, reason.isEmpty else {
                return ("", "", Self.responseErrorText(
                    host: url.host ?? "", status: response.statusCode, reason: reason
                ))
            }
            return (
                playlist: String(decoding: data, as: UTF8.self),
                finalURL: response.url?.absoluteString ?? urlString,
                error: nil
            )
        }
    }

    /// 对齐 Go prepareWebProviderMedia / finishProviderMedia：
    /// 地址必须是 http(s) 且无 userinfo；.m3u8 时拉列表回填
    /// playlist/url/durationMs 并校验 #EXTM3U。两者的报错文案
    /// 在 Go 里不同（连空格/标点都不一样），按 finish 标志分别用。
    func webMediaEnvelope(_ json: String, sourceName: String, finish: Bool) -> String {
        guard var media = parsePayload(json) else {
            return envelope(["error": "播放信息无效"])
        }
        let urlString = JSON.dictString(media["url"])
        let parsed = URL(string: urlString)
        let isMediaURL = parsed != nil
            && (parsed!.scheme == "http" || parsed!.scheme == "https")
            && !(parsed!.host ?? "").isEmpty
            && parsed!.user == nil && parsed!.password == nil
        guard isMediaURL, let url = parsed else {
            return envelope(["error": finish
                ? "\(sourceName) 未返回有效播放地址，请刷新章节或确认站点访问权限"
                : "\(sourceName)未返回有效播放地址，请刷新详情后重试"])
        }
        if url.path.lowercased().hasSuffix(".m3u8") {
            let credentials = MediaCredentials.parse(media["credentials"])
            let fetched = fetchPlaylistRaw(
                urlString: urlString,
                referer: JSON.dictString(media["referer"]),
                credentials: credentials,
                timeoutMs: JSON.dictInt(media["timeoutMs"])
            )
            if let fetchError = fetched.error {
                return envelope(["error": finish
                    ? "获取播放列表失败: \(fetchError)"
                    : "获取\(sourceName)播放列表失败：\(fetchError)"])
            }
            let trimmed = fetched.playlist
                .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("#EXTM3U") else {
                return envelope(["error": finish
                    ? "站点未返回有效 M3U8，可能需要登录或链接已失效"
                    : "\(sourceName)播放列表无效，请重新解析播放"])
            }
            media["playlist"] = fetched.playlist
            media["url"] = fetched.finalURL
            var seconds = 0.0
            for line in fetched.playlist.split(separator: "\n") {
                if line.hasPrefix("#EXTINF:") {
                    let raw = line.dropFirst("#EXTINF:".count)
                        .split(separator: ",").first ?? ""
                    seconds += Double(raw) ?? 0
                }
            }
            if seconds > 0 {
                media["durationMs"] = Int(seconds * 1000)
            }
        }
        return envelope(["media": media])
    }

    // MARK: - host.parseUrl / resolveUrl

    func parseUrlEnvelope(_ raw: String) -> String {
        guard let components = URLComponents(string: raw),
              let url = components.url else {
            return envelope(["error": "地址无效"])
        }
        var host = components.host ?? ""
        if let port = components.port {
            host += ":\(port)"
        }
        return envelope([
            "scheme": components.scheme ?? "",
            "host": host,
            "hostname": components.host ?? "",
            "port": components.port.map { String($0) } ?? "",
            "path": components.percentEncodedPath,
            "query": components.percentEncodedQuery ?? "",
            "fragment": components.fragment ?? "",
            "userInfo": components.user != nil,
            "href": url.absoluteString,
        ])
    }

    func resolveUrl(_ base: String, _ ref: String) -> String {
        guard let baseURL = URL(string: base) else { return "" }
        return URL(string: ref, relativeTo: baseURL)?.absoluteURL.absoluteString ?? ""
    }

    // MARK: - host.loadState / saveState（落盘键与 Go 一致：module-<id>-<name>）

    private func stateFileURL(_ name: String) -> URL {
        let safeName = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        return stateDirectory.appendingPathComponent("module-\(manifest.id)-\(safeName)")
    }

    /// 同一状态文件串行锁（跨池实例共用一份）：
    /// 多实例并发 saveState 同一文件时串行落盘，
    /// 不互相截断；不同文件互不阻塞
    private static let stateLocksLock = NSLock()
    private static var stateLocks: [String: NSLock] = [:]

    private func stateLock(for file: URL) -> NSLock {
        Self.stateLocksLock.lock()
        defer { Self.stateLocksLock.unlock() }
        if let existing = Self.stateLocks[file.path] {
            return existing
        }
        let created = NSLock()
        Self.stateLocks[file.path] = created
        return created
    }

    func loadStateEnvelope(_ name: String) -> String {
        // 对齐 Go LoadState：状态文件不存在返回空串、不报错
        //（模块首次运行先读后写是常态，报错会把整条链路打断）
        let file = stateFileURL(name)
        let lock = stateLock(for: file)
        lock.lock()
        defer { lock.unlock() }
        // 状态文件大小上限（批次 D）：先查大小，
        // 超大文件不整份读入（与 saveState 同口径）
        let size = (try? FileManager.default
            .attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
        guard size <= 16 << 20,
              let data = try? Data(contentsOf: file) else {
            return envelope(["value": ""])
        }
        return envelope(["value": String(decoding: data, as: UTF8.self)])
    }

    /// 返回空串表示成功，否则是错误信息（shim 负责抛错）
    func saveState(_ name: String, _ value: String) -> String {
        let file = stateFileURL(name)
        let lock = stateLock(for: file)
        lock.lock()
        defer { lock.unlock() }
        // 对齐 Go SaveState：空值 = 删除状态文件
        if value.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return ""
        }
        guard value.utf8.count <= 16 << 20 else {
            return "状态保存失败"
        }
        do {
            // 原子写：写临时文件再改名，进程被杀/
            // 并发读都不会看到半截状态（会话/身份
            // 状态写坏会逼模块重登，防封关键）
            try Data(value.utf8).write(
                to: file, options: [.atomic])
            return ""
        } catch {
            return "状态保存失败"
        }
    }

    // MARK: - host.cacheGet / cacheSet（内存缓存，语义同 Go moduleCache）

    func cacheGetEnvelope(_ key: String) -> String {
        shared.lock.lock()
        defer { shared.lock.unlock() }
        if let entry = shared.cache[key] {
            if let expires = entry.expires, expires < Date() {
                shared.cache[key] = nil
            } else {
                return envelope(["value": entry.value])
            }
        }
        return envelope(["value": NSNull()])
    }

    func cacheSet(_ key: String, _ value: String, _ ttlMs: Double) {
        shared.lock.lock()
        defer { shared.lock.unlock() }
        // Go：空值即删键
        if value.isEmpty {
            shared.cache[key] = nil
            return
        }
        let expires = ttlMs > 0 ? Date().addingTimeInterval(ttlMs / 1000.0) : nil
        shared.cache[key] = (value: value, expires: expires)
        // 缓存上限（批次 D）：条数与总字节双限，旧版
        // 无上限，模块反复 cacheSet 大值可撑爆内存。
        // 超限先清过期条目，再按字典序确定性淘汰
        // （不淘汰刚写入的键）；正常模块用量远不及此
        let maxEntries = 512
        // 夜班精简：16MB→4MB。正常模块用量远不及
        // 此（原注释自认），四模块理论常驻从 64MB
        // 降到 16MB；超限淘汰逻辑不变
        let maxBytes = 4 << 20
        var totalBytes = shared.cache.values
            .reduce(0) { $0 + $1.value.utf8.count }
        guard shared.cache.count > maxEntries
                || totalBytes > maxBytes else { return }
        let now = Date()
        for (cacheKey, entry) in shared.cache
        where cacheKey != key
            && entry.expires.map({ $0 < now }) == true {
            totalBytes -= entry.value.utf8.count
            shared.cache[cacheKey] = nil
        }
        for cacheKey in shared.cache.keys.sorted()
        where cacheKey != key
            && (shared.cache.count > maxEntries
                || totalBytes > maxBytes) {
            if let entry = shared.cache.removeValue(forKey: cacheKey) {
                totalBytes -= entry.value.utf8.count
            }
        }
    }

    // MARK: - host 加密/摘要（入参出参均为 base64）

    func cryptoEnvelope(_ op: String, _ a: String, _ b: String, _ c: String, _ d: String) -> String {
        func bytes(_ text: String) -> Data? {
            if text.isEmpty { return Data() }
            if let data = Data(base64Encoded: text) { return data }
            var padded = text
            while padded.count % 4 != 0 { padded += "=" }
            return Data(base64Encoded: padded)
        }
        do {
            let result: Data
            switch op {
            case "md5":
                guard let data = bytes(a) else { throw CryptoUtils.CryptoError.message("Base64 内容无效") }
                result = CryptoUtils.md5(data)
            case "sha256":
                guard let data = bytes(a) else { throw CryptoUtils.CryptoError.message("Base64 内容无效") }
                result = CryptoUtils.sha256(data)
            case "sha512":
                guard let data = bytes(a) else { throw CryptoUtils.CryptoError.message("Base64 内容无效") }
                result = CryptoUtils.sha512(data)
            case "aesCbcEncrypt", "aesCbcDecrypt":
                guard let key = bytes(a), let iv = bytes(b), let data = bytes(c) else {
                    throw CryptoUtils.CryptoError.message("Base64 内容无效")
                }
                result = try CryptoUtils.aesCbc(
                    key: key, iv: iv, data: data, encrypt: op == "aesCbcEncrypt"
                )
            case "aesGcmSeal", "aesGcmOpen":
                guard let key = bytes(a), let nonce = bytes(b),
                      let data = bytes(c), let extra = bytes(d) else {
                    throw CryptoUtils.CryptoError.message("Base64 内容无效")
                }
                result = op == "aesGcmSeal"
                    ? try CryptoUtils.aesGcmSeal(key: key, nonce: nonce, plain: data, extra: extra)
                    : try CryptoUtils.aesGcmOpen(key: key, nonce: nonce, sealed: data, extra: extra)
            case "ecdhP256":
                guard let privateKey = bytes(a), let publicKey = bytes(b) else {
                    throw CryptoUtils.CryptoError.message("Base64 内容无效")
                }
                result = try CryptoUtils.ecdhP256(privateKey: privateKey, publicKey: publicKey)
            case "hkdfSha256":
                // d 是十进制长度字符串（不是 base64），与 Go 的 length 参数对应
                guard let secret = bytes(a), let salt = bytes(b), let info = bytes(c),
                      let length = Int(d) else {
                    throw CryptoUtils.CryptoError.message("Base64 内容无效")
                }
                result = try CryptoUtils.hkdfSha256(
                    secret: secret, salt: salt, info: info, length: length
                )
            default:
                throw CryptoUtils.CryptoError.message("未知的加密操作 \(op)")
            }
            return envelope(["result": result.base64EncodedString()])
        } catch {
            return envelope(["error": "\(error)"])
        }
    }

    func ecdhKeyPairEnvelope() -> String {
        do {
            let pair = try CryptoUtils.ecdhP256KeyPair()
            return envelope([
                "privateKey": pair.privateKey.base64EncodedString(),
                "publicKey": pair.publicKey.base64EncodedString(),
            ])
        } catch {
            return envelope(["error": "\(error)"])
        }
    }

    func randomBytesEnvelope(_ count: Int) -> String {
        do {
            let data = try CryptoUtils.randomBytes(count)
            return envelope(["result": data.base64EncodedString()])
        } catch {
            return envelope(["error": "\(error)"])
        }
    }
}

// MARK: - JS shim

/// 在模块代码之前求值：把 __host_* 原生函数组装成 Go 约定的 `host` 对象。
/// 字节类入参/出参（加密、编码）在 JS 侧与 base64 之间转换，
/// 原生侧只处理字符串，避免 JSValue 类型数组的逐元素桥接开销与不确定性。
private let moduleHostShim = #"""
var __b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function __b64encode(u8) {
  var out = '';
  for (var i = 0; i < u8.length; i += 3) {
    var a = u8[i];
    var b = i + 1 < u8.length ? u8[i + 1] : 0;
    var c = i + 2 < u8.length ? u8[i + 2] : 0;
    var n = (a << 16) | (b << 8) | c;
    out += __b64chars[(n >> 18) & 63] + __b64chars[(n >> 12) & 63]
      + (i + 1 < u8.length ? __b64chars[(n >> 6) & 63] : '=')
      + (i + 2 < u8.length ? __b64chars[n & 63] : '=');
  }
  return out;
}
function __b64decode(text) {
  var clean = String(text).replace(/[^A-Za-z0-9+/=]/g, '');
  var out = [];
  for (var i = 0; i < clean.length; i += 4) {
    var c0 = __b64chars.indexOf(clean[i]);
    var c1 = __b64chars.indexOf(clean[i + 1]);
    var has2 = i + 2 < clean.length && clean[i + 2] !== '=';
    var has3 = i + 3 < clean.length && clean[i + 3] !== '=';
    var c2 = has2 ? __b64chars.indexOf(clean[i + 2]) : 0;
    var c3 = has3 ? __b64chars.indexOf(clean[i + 3]) : 0;
    var n = (c0 << 18) | (c1 << 12) | (c2 << 6) | c3;
    out.push((n >> 16) & 255);
    if (has2) out.push((n >> 8) & 255);
    if (has3) out.push(n & 255);
  }
  return new Uint8Array(out);
}
function __utf8Encode(text) {
  var out = [];
  var str = String(text);
  for (var i = 0; i < str.length; i++) {
    var code = str.charCodeAt(i);
    if (code < 0x80) {
      out.push(code);
    } else if (code < 0x800) {
      out.push(0xC0 | (code >> 6), 0x80 | (code & 0x3F));
    } else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < str.length) {
      var low = str.charCodeAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        var cp = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
        out.push(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3F),
          0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F));
        i++;
      } else {
        out.push(0xEF, 0xBF, 0xBD);
      }
    } else if (code >= 0xDC00 && code <= 0xDFFF) {
      out.push(0xEF, 0xBF, 0xBD);
    } else {
      out.push(0xE0 | (code >> 12), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
    }
  }
  return new Uint8Array(out);
}
function __utf8Decode(u8) {
  var out = '';
  var i = 0;
  while (i < u8.length) {
    var b = u8[i];
    var cp;
    if (b < 0x80) { cp = b; i += 1; }
    else if (b >= 0xC2 && b <= 0xDF && i + 1 < u8.length) {
      cp = ((b & 0x1F) << 6) | (u8[i + 1] & 0x3F); i += 2;
    } else if (b >= 0xE0 && b <= 0xEF && i + 2 < u8.length) {
      cp = ((b & 0x0F) << 12) | ((u8[i + 1] & 0x3F) << 6) | (u8[i + 2] & 0x3F); i += 3;
    } else if (b >= 0xF0 && b <= 0xF4 && i + 3 < u8.length) {
      cp = ((b & 0x07) << 18) | ((u8[i + 1] & 0x3F) << 12)
        | ((u8[i + 2] & 0x3F) << 6) | (u8[i + 3] & 0x3F); i += 4;
    } else { cp = 0xFFFD; i += 1; }
    if (cp > 0xFFFF) {
      cp -= 0x10000;
      out += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
    } else {
      out += String.fromCharCode(cp);
    }
  }
  return out;
}
function __toBytes(value) {
  if (typeof value === 'string') return __utf8Encode(value);
  if (value instanceof Uint8Array) return value;
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (Array.isArray(value)) return new Uint8Array(value);
  throw new TypeError('需要字符串或字节数组');
}
function __hexEncode(u8) {
  var out = '';
  for (var i = 0; i < u8.length; i++) {
    var h = u8[i].toString(16);
    out += (h.length === 1 ? '0' : '') + h;
  }
  return out;
}
function __hexDecode(text) {
  var clean = String(text).trim();
  if (clean.length % 2 !== 0) throw new Error('十六进制内容无效');
  var out = new Uint8Array(clean.length / 2);
  for (var i = 0; i < out.length; i++) {
    var v = parseInt(clean.substr(i * 2, 2), 16);
    if (isNaN(v)) throw new Error('十六进制内容无效');
    out[i] = v;
  }
  return out;
}
function __crypto(op, a, b, c, d) {
  var env = JSON.parse(__host_crypto(op, a || '', b || '', c || '', d || ''));
  if (env.error) throw new Error(env.error);
  return __b64decode(env.result || '');
}
function __throwFetchError(env) {
  var e = new Error(env.error || '请求失败');
  e.status = env.status || 0;
  e.body = env.bodyText !== undefined ? env.bodyText : (env.body || '');
  e.blocked = !!env.blocked;
  e.oversized = !!env.oversized;
  e.code = env.code || '';
  e.backoff = false;
  throw e;
}
function __preserveIntegers(text) {
  text = String(text);
  var out = '';
  var inString = false;
  var escaped = false;
  var i = 0;
  while (i < text.length) {
    var ch = text.charAt(i);
    if (inString) {
      out += ch;
      if (escaped) { escaped = false; }
      else if (ch === '\\') { escaped = true; }
      else if (ch === '"') { inString = false; }
      i += 1;
      continue;
    }
    if (ch === '"') { inString = true; out += ch; i += 1; continue; }
    if (ch === '-' || (ch >= '0' && ch <= '9')) {
      var end = i + 1;
      while (end < text.length && '0123456789+-.eE'.indexOf(text.charAt(end)) >= 0) { end += 1; }
      var token = text.substring(i, end);
      var plain = token.indexOf('.') < 0 && token.indexOf('e') < 0
        && token.indexOf('E') < 0 && token.indexOf('+') < 0;
      if (plain) {
        var big = null;
        try { big = BigInt(token); } catch (err) { big = null; }
        if (big === null || big > 9007199254740991n || big < -9007199254740991n) {
          out += '"' + token + '"';
          i = end;
          continue;
        }
      }
      out += token;
      i = end;
      continue;
    }
    out += ch;
    i += 1;
  }
  return out;
}

var __crcTable = null;
function __crc32(data) {
  if (!__crcTable) {
    __crcTable = [];
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      __crcTable[n] = c >>> 0;
    }
  }
  var crc = 0xFFFFFFFF;
  for (var i = 0; i < data.length; i++) {
    crc = __crcTable[(crc ^ data[i]) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}
function __gzipBytes(data) {
  // stored（不压缩）deflate 块包 gzip 格式：输出是合法 gzip，
  // 只是体积不减小；对应 Go gzip 的语义（内容一致）足够模块用。
  var out = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff];
  var offset = 0;
  do {
    var chunk = Math.min(65535, data.length - offset);
    var last = offset + chunk >= data.length;
    out.push(last ? 1 : 0, chunk & 0xff, (chunk >> 8) & 0xff,
      (~chunk) & 0xff, ((~chunk) >> 8) & 0xff);
    for (var i = 0; i < chunk; i++) out.push(data[offset + i]);
    offset += chunk;
  } while (offset < data.length);
  var crc = __crc32(data);
  out.push(crc & 0xff, (crc >> 8) & 0xff, (crc >> 16) & 0xff, (crc >> 24) & 0xff);
  var size = data.length >>> 0;
  out.push(size & 0xff, (size >> 8) & 0xff, (size >> 16) & 0xff, (size >> 24) & 0xff);
  return new Uint8Array(out);
}
var __INFLATE_LIMIT = 20 * 1024 * 1024;
function __inflateTo(data, out) {
  var pos = 0;
  var bitBuffer = 0;
  var bitCount = 0;
  function readBit() {
    if (bitCount === 0) {
      if (pos >= data.length) throw new Error('gzip 内容无效');
      bitBuffer = data[pos++];
      bitCount = 8;
    }
    var bit = bitBuffer & 1;
    bitBuffer >>= 1;
    bitCount--;
    return bit;
  }
  function readBits(count) {
    var value = 0;
    for (var i = 0; i < count; i++) value |= readBit() << i;
    return value;
  }
  function buildHuffman(lengths) {
    var maxBits = 0;
    var i;
    for (i = 0; i < lengths.length; i++) {
      if (lengths[i] > maxBits) maxBits = lengths[i];
    }
    var counts = [];
    for (i = 0; i <= maxBits; i++) counts.push(0);
    for (i = 0; i < lengths.length; i++) {
      if (lengths[i]) counts[lengths[i]]++;
    }
    var offsets = [0, 0];
    for (i = 1; i <= maxBits; i++) offsets[i + 1] = offsets[i] + counts[i];
    var symbols = new Array(lengths.length);
    var next = offsets.slice();
    for (i = 0; i < lengths.length; i++) {
      if (lengths[i]) symbols[next[lengths[i]]++] = i;
    }
    return { counts: counts, symbols: symbols, maxBits: maxBits };
  }
  function decodeSymbol(huffman) {
    var code = 0;
    var first = 0;
    var index = 0;
    for (var len = 1; len <= huffman.maxBits; len++) {
      code |= readBit();
      var count = huffman.counts[len] || 0;
      if (code - first < count) return huffman.symbols[index + (code - first)];
      index += count;
      first = (first + count) << 1;
      code <<= 1;
    }
    throw new Error('gzip 内容无效');
  }
  var lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258];
  var lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
  var distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289,
    16385, 24577];
  var distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
  function inflateBlock(litHuffman, distHuffman) {
    for (;;) {
      var symbol = decodeSymbol(litHuffman);
      if (symbol < 256) {
        out.push(symbol);
      } else if (symbol === 256) {
        return;
      } else {
        var idx = symbol - 257;
        if (idx >= 29) throw new Error('gzip 内容无效');
        var length = lengthBase[idx] + readBits(lengthExtra[idx]);
        var distSymbol = decodeSymbol(distHuffman);
        if (distSymbol >= 30) throw new Error('gzip 内容无效');
        var dist = distBase[distSymbol] + readBits(distExtra[distSymbol]);
        if (dist > out.length) throw new Error('gzip 内容无效');
        var start = out.length - dist;
        for (var i = 0; i < length; i++) out.push(out[start + i]);
      }
      if (out.length > __INFLATE_LIMIT) throw new Error('解压后内容过大');
    }
  }
  for (;;) {
    var bfinal = readBits(1);
    var btype = readBits(2);
    if (btype === 0) {
      bitCount = 0;
      if (pos + 4 > data.length) throw new Error('gzip 内容无效');
      var len = data[pos] | (data[pos + 1] << 8);
      pos += 4;
      if (pos + len > data.length) throw new Error('gzip 内容无效');
      for (var i = 0; i < len; i++) out.push(data[pos + i]);
      pos += len;
      if (out.length > __INFLATE_LIMIT) throw new Error('解压后内容过大');
    } else if (btype === 1 || btype === 2) {
      var litHuffman;
      var distHuffman;
      if (btype === 1) {
        var fixedLit = [];
        var s;
        for (s = 0; s < 288; s++) {
          fixedLit.push(s < 144 ? 8 : s < 256 ? 9 : s < 280 ? 7 : 8);
        }
        var fixedDist = [];
        for (s = 0; s < 32; s++) fixedDist.push(5);
        litHuffman = buildHuffman(fixedLit);
        distHuffman = buildHuffman(fixedDist);
      } else {
        var hlit = readBits(5) + 257;
        var hdist = readBits(5) + 1;
        var hclen = readBits(4) + 4;
        var order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
        var codeLengths = [];
        var ci;
        for (ci = 0; ci < 19; ci++) codeLengths.push(0);
        for (ci = 0; ci < hclen; ci++) codeLengths[order[ci]] = readBits(3);
        var codeHuffman = buildHuffman(codeLengths);
        var lengths = [];
        while (lengths.length < hlit + hdist) {
          var sym = decodeSymbol(codeHuffman);
          if (sym < 16) {
            lengths.push(sym);
          } else if (sym === 16) {
            if (lengths.length === 0) throw new Error('gzip 内容无效');
            var prev = lengths[lengths.length - 1];
            var repeat = 3 + readBits(2);
            for (var r = 0; r < repeat; r++) lengths.push(prev);
          } else if (sym === 17) {
            var zeros = 3 + readBits(3);
            for (var z = 0; z < zeros; z++) lengths.push(0);
          } else {
            var zeros2 = 11 + readBits(7);
            for (var z2 = 0; z2 < zeros2; z2++) lengths.push(0);
          }
        }
        if (lengths.length !== hlit + hdist) throw new Error('gzip 内容无效');
        litHuffman = buildHuffman(lengths.slice(0, hlit));
        distHuffman = buildHuffman(lengths.slice(hlit));
      }
      inflateBlock(litHuffman, distHuffman);
    } else {
      throw new Error('gzip 内容无效');
    }
    if (bfinal) break;
  }
  return pos;
}
function __gunzipBytes(data) {
  var out = [];
  var p = 0;
  var members = 0;
  while (p < data.length) {
    if (p + 18 > data.length || data[p] !== 0x1f || data[p + 1] !== 0x8b
        || data[p + 2] !== 8) {
      throw new Error('gzip 内容无效');
    }
    var flags = data[p + 3];
    p += 10;
    if (flags & 4) {
      if (p + 2 > data.length) throw new Error('gzip 内容无效');
      p += 2 + (data[p] | (data[p + 1] << 8));
    }
    if (flags & 8) {
      while (p < data.length && data[p] !== 0) p++;
      p++;
    }
    if (flags & 16) {
      while (p < data.length && data[p] !== 0) p++;
      p++;
    }
    if (flags & 2) p += 2;
    if (p > data.length) throw new Error('gzip 内容无效');
    p += __inflateTo(data.subarray(p), out);
    p += 8;
    if (p > data.length) throw new Error('gzip 内容无效');
    members++;
  }
  if (members === 0) throw new Error('gzip 内容无效');
  return new Uint8Array(out);
}
var __HTML_ENTITIES = {
  amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ',
  copy: '©', reg: '®', trade: '™', hellip: '…', mdash: '—', ndash: '–',
  lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”', laquo: '«', raquo: '»',
  times: '×', divide: '÷', plusmn: '±', deg: '°', micro: 'µ', para: '¶',
  middot: '·', bull: '•', dagger: '†', permil: '‰', prime: '′', Prime: '″',
  euro: '€', pound: '£', yen: '¥', cent: '¢', curren: '¤', sect: '§',
  uml: '¨', ordf: 'ª', ordm: 'º', iexcl: '¡', iquest: '¿', szlig: 'ß',
  agrave: 'à', aacute: 'á', acirc: 'â', atilde: 'ã', auml: 'ä', aring: 'å',
  aelig: 'æ', ccedil: 'ç', egrave: 'è', eacute: 'é', ecirc: 'ê', euml: 'ë',
  igrave: 'ì', iacute: 'í', icirc: 'î', iuml: 'ï', ntilde: 'ñ', ograve: 'ò',
  oacute: 'ó', ocirc: 'ô', otilde: 'õ', ouml: 'ö', oslash: 'ø', ugrave: 'ù',
  uacute: 'ú', ucirc: 'û', uuml: 'ü', yacute: 'ý', yuml: 'ÿ'
};
function __decodeEntities(text) {
  return text.replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]+);/g, function (match, body) {
    if (body.charAt(0) === '#') {
      var code;
      if (body.charAt(1) === 'x' || body.charAt(1) === 'X') {
        code = parseInt(body.substring(2), 16);
      } else {
        code = parseInt(body.substring(1), 10);
      }
      if (isNaN(code) || code <= 0 || code > 0x10FFFF) return match;
      if (code > 0xFFFF) {
        code -= 0x10000;
        return String.fromCharCode(0xD800 + (code >> 10), 0xDC00 + (code & 0x3FF));
      }
      return String.fromCharCode(code);
    }
    var named = __HTML_ENTITIES[body] || __HTML_ENTITIES[body.toLowerCase()];
    return named === undefined ? match : named;
  });
}
function __parseHtml(text) {
  // 对齐 Go host.parseHtml：返回 golang.org/x/net/html 的树形状
  // {tag?, attrs?, text?, children?}，根是文档节点（只有 children）。
  // 树构建是 HTML5 算法的子集：处理常见标签、自动闭合与
  // html/head/body 合成，极端畸形页面与 Go 结果可能有出入。
  if (text.length > 8 * 1024 * 1024) throw new Error('网页内容过大');
  var voidTags = { area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1,
    input: 1, link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1 };
  var rawTags = { script: 1, style: 1 };
  var rcdataTags = { title: 1, textarea: 1 };
  var headTags = { base: 1, link: 1, meta: 1, noscript: 1, script: 1,
    style: 1, template: 1, title: 1 };
  var pClosers = { address: 1, article: 1, aside: 1, blockquote: 1, div: 1,
    dl: 1, fieldset: 1, footer: 1, form: 1, h1: 1, h2: 1, h3: 1, h4: 1,
    h5: 1, h6: 1, header: 1, hr: 1, main: 1, nav: 1, ol: 1, p: 1, pre: 1,
    section: 1, table: 1, ul: 1 };
  function makeElement(tag, attrs) {
    return { tag: tag, attrs: attrs || {}, children: [], text: null };
  }
  function makeText(value) {
    return { tag: null, attrs: null, children: null, text: value };
  }
  var forest = [];
  var stack = [];
  function currentChildren() {
    return stack.length ? stack[stack.length - 1].children : forest;
  }
  function appendText(value) {
    if (!value) return;
    var children = currentChildren();
    var last = children[children.length - 1];
    if (last && last.text !== null) {
      last.text += value;
    } else {
      children.push(makeText(value));
    }
  }
  function closeOpenTag(tag) {
    for (var i = stack.length - 1; i >= 0; i--) {
      if (stack[i].tag === tag) {
        stack.length = i;
        return true;
      }
    }
    return false;
  }
  var i = 0;
  var length = text.length;
  while (i < length) {
    var lt = text.indexOf('<', i);
    if (lt === -1) {
      appendText(__decodeEntities(text.substring(i)));
      break;
    }
    if (lt > i) appendText(__decodeEntities(text.substring(i, lt)));
    if (text.startsWith('<!--', lt)) {
      var commentEnd = text.indexOf('-->', lt + 4);
      i = commentEnd === -1 ? length : commentEnd + 3;
      continue;
    }
    var marker = text.charAt(lt + 1);
    if (marker === '!' || marker === '?') {
      var declEnd = text.indexOf('>', lt + 2);
      i = declEnd === -1 ? length : declEnd + 1;
      continue;
    }
    if (marker === '/') {
      var closeEnd = text.indexOf('>', lt + 2);
      if (closeEnd === -1) break;
      var closeName = text.substring(lt + 2, closeEnd)
        .trim().split(/\s+/)[0].toLowerCase();
      if (closeName && !voidTags[closeName]) closeOpenTag(closeName);
      i = closeEnd + 1;
      continue;
    }
    if (!/[a-zA-Z]/.test(marker)) {
      appendText('<');
      i = lt + 1;
      continue;
    }
    var j = lt + 1;
    var tagName = '';
    while (j < length && !/[\s/>]/.test(text.charAt(j))) {
      tagName += text.charAt(j).toLowerCase();
      j++;
    }
    var attrs = {};
    var selfClosing = false;
    while (j < length) {
      while (j < length && /\s/.test(text.charAt(j))) j++;
      if (j >= length) break;
      var ch = text.charAt(j);
      if (ch === '>') { j++; break; }
      if (ch === '/') {
        if (text.charAt(j + 1) === '>') {
          selfClosing = true;
          j += 2;
          break;
        }
        j++;
        continue;
      }
      var attrName = '';
      while (j < length && !/[\s=/>]/.test(text.charAt(j))) {
        attrName += text.charAt(j).toLowerCase();
        j++;
      }
      while (j < length && /\s/.test(text.charAt(j))) j++;
      var attrValue = '';
      if (text.charAt(j) === '=') {
        j++;
        while (j < length && /\s/.test(text.charAt(j))) j++;
        var quote = text.charAt(j);
        if (quote === '"' || quote === "'") {
          var quoteEnd = text.indexOf(quote, j + 1);
          if (quoteEnd === -1) {
            attrValue = text.substring(j + 1);
            j = length;
          } else {
            attrValue = text.substring(j + 1, quoteEnd);
            j = quoteEnd + 1;
          }
        } else {
          var valueStart = j;
          while (j < length && !/[\s>]/.test(text.charAt(j))) j++;
          attrValue = text.substring(valueStart, j);
        }
      }
      if (attrName) {
        // 重复属性后胜：对齐 Go moduleHTMLTree 把 Attr 列表
        // 顺序写进 map 的覆盖结果
        attrs[attrName] = __decodeEntities(attrValue);
      }
    }
    i = j;
    // 自动闭合：按 HTML5 的作用域规则向上查找要关的元素
    //（不只看栈顶；stoppers 是作用域边界），对齐 x/net/html
    // 对常见页面的树形状。foster parenting 等极端情形仍有
    // 出入，见 README 对齐表。
    function closeUpTo(tags, stoppers) {
      for (var s = stack.length - 1; s >= 0; s--) {
        if (tags[stack[s].tag]) { stack.length = s; return true; }
        if (stoppers[stack[s].tag]) return false;
      }
      return false;
    }
    var scopeStop = { html: 1, body: 1, table: 1, td: 1, th: 1, caption: 1 };
    if (pClosers[tagName]) {
      closeUpTo({ p: 1 }, { html: 1, body: 1, table: 1, td: 1, th: 1,
        caption: 1, button: 1 });
    }
    if (tagName === 'li') {
      closeUpTo({ li: 1 }, { ul: 1, ol: 1, html: 1, body: 1, table: 1,
        td: 1, th: 1, caption: 1 });
    } else if (tagName === 'dt' || tagName === 'dd') {
      closeUpTo({ dt: 1, dd: 1 }, { dl: 1, html: 1, body: 1 });
    } else if (tagName === 'td' || tagName === 'th') {
      closeUpTo({ td: 1, th: 1 }, { tr: 1, table: 1, html: 1, body: 1 });
    } else if (tagName === 'tr') {
      closeUpTo({ tr: 1 }, { table: 1, html: 1, body: 1 });
    } else if (tagName === 'tbody' || tagName === 'thead' || tagName === 'tfoot') {
      closeUpTo({ tbody: 1, thead: 1, tfoot: 1 }, { table: 1, html: 1, body: 1 });
    } else if (tagName === 'option') {
      closeUpTo({ option: 1 }, { select: 1, html: 1, body: 1 });
    } else if (tagName === 'optgroup') {
      closeUpTo({ option: 1 }, { select: 1, html: 1, body: 1 });
      closeUpTo({ optgroup: 1 }, { select: 1, html: 1, body: 1 });
    } else if (tagName === 'a') {
      closeUpTo({ a: 1 }, scopeStop);
    } else if (tagName === 'button') {
      closeUpTo({ button: 1 }, scopeStop);
    } else if (/^h[1-6]$/.test(tagName)) {
      var topNow = stack[stack.length - 1];
      if (topNow && /^h[1-6]$/.test(topNow.tag)) stack.pop();
    }
    // 表格隐含包装：tr 直接在 table 下要包 tbody，
    // td/th 缺行时补 tbody+tr 或 tr（x/net/html 同）
    var parentNow = stack[stack.length - 1];
    if (tagName === 'tr' && parentNow && parentNow.tag === 'table') {
      var tbodyEl = makeElement('tbody', {});
      parentNow.children.push(tbodyEl);
      stack.push(tbodyEl);
    } else if ((tagName === 'td' || tagName === 'th') && parentNow) {
      if (parentNow.tag === 'table') {
        var tbodyEl2 = makeElement('tbody', {});
        parentNow.children.push(tbodyEl2);
        stack.push(tbodyEl2);
        var trEl2 = makeElement('tr', {});
        tbodyEl2.children.push(trEl2);
        stack.push(trEl2);
      } else if (parentNow.tag === 'tbody' || parentNow.tag === 'thead'
          || parentNow.tag === 'tfoot') {
        var trEl3 = makeElement('tr', {});
        parentNow.children.push(trEl3);
        stack.push(trEl3);
      }
    }
    var element = makeElement(tagName, attrs);
    currentChildren().push(element);
    if (voidTags[tagName] || selfClosing) continue;
    if (rawTags[tagName] || rcdataTags[tagName]) {
      var closePattern = '</' + tagName;
      var closeAt = text.toLowerCase().indexOf(closePattern, i);
      var rawText = closeAt === -1 ? text.substring(i) : text.substring(i, closeAt);
      if (rawText) {
        element.children.push(makeText(
          rcdataTags[tagName] ? __decodeEntities(rawText) : rawText));
      }
      if (closeAt === -1) {
        i = length;
      } else {
        var rawCloseEnd = text.indexOf('>', closeAt + closePattern.length);
        i = rawCloseEnd === -1 ? length : rawCloseEnd + 1;
      }
      continue;
    }
    stack.push(element);
  }
  // 合成 html/head/body（Go 的解析器总是产出这三层）
  var htmlElement = null;
  for (var f = 0; f < forest.length; f++) {
    if (forest[f].tag === 'html') { htmlElement = forest[f]; break; }
  }
  if (!htmlElement) {
    htmlElement = makeElement('html', {});
    var headElement = makeElement('head', {});
    var bodyElement = makeElement('body', {});
    var inHead = true;
    for (var m = 0; m < forest.length; m++) {
      var node = forest[m];
      if (inHead && node.tag && headTags[node.tag]) {
        headElement.children.push(node);
      } else if (node.tag === 'head') {
        for (var h = 0; h < node.children.length; h++) {
          headElement.children.push(node.children[h]);
        }
      } else if (node.tag === 'body') {
        inHead = false;
        for (var b = 0; b < node.children.length; b++) {
          bodyElement.children.push(node.children[b]);
        }
      } else {
        if (node.text !== null && node.text.trim() === '') continue;
        inHead = false;
        bodyElement.children.push(node);
      }
    }
    htmlElement.children = [headElement, bodyElement];
  } else {
    var hasHead = false;
    var hasBody = false;
    for (var k = 0; k < htmlElement.children.length; k++) {
      if (htmlElement.children[k].tag === 'head') hasHead = true;
      if (htmlElement.children[k].tag === 'body') hasBody = true;
    }
    if (!hasHead) htmlElement.children.unshift(makeElement('head', {}));
    if (!hasBody) htmlElement.children.push(makeElement('body', {}));
  }
  function convert(node) {
    if (node.text !== null) return { text: node.text };
    var out = {};
    if (node.tag) out.tag = node.tag;
    if (node.attrs) {
      var keys = Object.keys(node.attrs);
      if (keys.length) out.attrs = node.attrs;
    }
    if (node.children && node.children.length) {
      out.children = node.children.map(convert);
    }
    return out;
  }
  return { children: [convert(htmlElement)] };
}

var __hostObject = {
  source: '',
  apiVersion: 2,
  supportedApiVersions: [1, 2],
  dramaId: function (sourceId) {
    return __hostObject.source + ':' + String(sourceId).trim();
  },
  chapterId: function (sourceId, key) {
    return __hostObject.source + ':' + String(sourceId).trim() + ':' + String(key).trim();
  },
  fetch: function (request) {
    request = request || {};
    var payload = {
      method: request.method || 'GET',
      url: String(request.url || ''),
      headers: request.headers || {},
      timeoutMs: request.timeoutMs || 0,
      limit: request.limit || 0,
      binary: !!request.binary,
      anyStatus: !!request.anyStatus,
      acceptStatus: request.acceptStatus || [],
      followRedirects: !!request.followRedirects,
      ticket: request.ticket || 0,
      background: !!request.background,
      direct: !!request.direct,
      webFetch: !!request.webFetch
    };
    if (request.body !== undefined && request.body !== null) {
      if (typeof request.body === 'string') { payload.bodyText = request.body; }
      else { payload.bodyB64 = __b64encode(__toBytes(request.body)); }
    }
    var env = JSON.parse(__host_fetch(JSON.stringify(payload)));
    if (env.error) { __throwFetchError(env); }
    return {
      status: env.status,
      headers: env.headers || {},
      body: payload.binary ? __b64decode(env.bodyB64 || '') : (env.bodyText || ''),
      blocked: !!env.blocked,
      oversized: !!env.oversized
    };
  },
  webFetch: function (request) {
    request = request || {};
    request.webFetch = true;
    return __hostObject.fetch(request);
  },
  pageFetch: function (request) {
    request = request || {};
    var payload = {
      kind: request.kind || 'search',
      method: request.method || 'GET',
      url: String(request.url || ''),
      headers: request.headers || {},
      timeoutMs: request.timeoutMs || 0,
      limit: request.limit || 0,
      pageUrl: request.pageUrl || '',
      credentials: request.credentials || ''
    };
    if (request.body !== undefined && request.body !== null) {
      if (typeof request.body !== 'string') {
        var unavailable = new Error('页面 fetch 未就绪');
        unavailable.code = 'page_fetch_unavailable';
        throw unavailable;
      }
      payload.bodyText = request.body;
    }
    var env = JSON.parse(__host_pageFetch(JSON.stringify(payload)));
    if (env.error) { __throwFetchError(env); }
    return {
      status: env.status,
      headers: env.headers || {},
      body: env.body || '',
      url: env.url || ''
    };
  },
  fetchText: function (request) {
    request = request || {};
    var env = JSON.parse(__host_fetchText(JSON.stringify({
      url: String(request.url || ''),
      headers: request.headers || {},
      anyStatus: !!request.anyStatus,
      limit: request.limit || 0,
      referer: request.referer || '',
      userAgent: request.userAgent || '',
      cookie: request.cookie || '',
      noCache: !!request.noCache,
      body: request.body || '',
      mirrors: request.mirrors || [],
      background: !!request.background,
      timeoutMs: request.timeoutMs || 0
    })));
    if (env.error) { __throwFetchError(env); }
    return {
      body: env.body || '', text: env.text || env.body || '',
      url: env.url || '', status: env.status || 0,
      headers: env.headers || {}, blocked: !!env.blocked
    };
  },
  fetchPlaylist: function (request) {
    request = request || {};
    var env = JSON.parse(__host_fetchPlaylist(JSON.stringify({
      url: String(request.url || ''),
      referer: request.referer || '',
      credentials: request.credentials || null,
      timeoutMs: request.timeoutMs || 0
    })));
    if (env.error) { throw new Error(env.error); }
    return {
      playlist: env.playlist || '',
      url: env.url || '',
      durationMs: env.durationMs || 0
    };
  },
  parseUrl: function (raw) {
    var env = JSON.parse(__host_parseUrl(String(raw)));
    if (env.error) { throw new Error(env.error); }
    return env;
  },
  resolveUrl: function (base, ref) {
    var resolved = __host_resolveUrl(String(base), String(ref));
    if (!resolved) { throw new Error('地址无效'); }
    return resolved;
  },
  preferredSite: function () { return ''; },
  exclusive: function (fn) {
    // 跨实例串行（Go 的 provider 级信号量）：原生锁在桥侧持有
    __host_exclusiveBegin();
    try { return fn(); } finally { __host_exclusiveEnd(); }
  },
  prepareWebMedia: function (media, sourceName) {
    var env = JSON.parse(__host_webMedia(
      JSON.stringify(media || {}), String(sourceName || ''), 'prepare'));
    if (env.error) { throw new Error(env.error); }
    return env.media;
  },
  finishMedia: function (media) {
    var env = JSON.parse(__host_webMedia(
      JSON.stringify(media || {}), __hostObject.source, 'finish'));
    if (env.error) { throw new Error(env.error); }
    return env.media;
  },
  reserve: function (request) {
    request = request || {};
    var env = JSON.parse(__host_reserve(JSON.stringify({
      url: String(request.url || ''),
      lane: request.lane || '',
      background: !!request.background
    })));
    if (env.error) { throw new Error(env.error); }
    return env.ticket;
  },
  loadState: function (name) {
    var env = JSON.parse(__host_loadState(String(name)));
    if (env.error) { throw new Error(env.error); }
    return env.value;
  },
  saveState: function (name, value) {
    var err = __host_saveState(String(name), String(value));
    if (err) { throw new Error(err); }
  },
  log: function (message) { __host_log(String(message)); },
  retries: function () { return 2; },
  maxPages: function () { return 50; },
  catalogContext: function () { return { more: false, background: false }; },
  isKnown: function () { return false; },
  reportProgress: function () {},
  cacheGet: function (key) {
    var env = JSON.parse(__host_cacheGet(String(key)));
    return env.value === undefined ? null : env.value;
  },
  cacheSet: function (key, value, ttl) {
    __host_cacheSet(
      String(key),
      value === null || value === undefined ? '' : String(value),
      ttl || 0
    );
  },
  preserveIntegers: __preserveIntegers,
  utf8Encode: function (text) { return __utf8Encode(String(text)); },
  utf8Decode: function (data) { return __utf8Decode(__toBytes(data)); },
  hexEncode: function (data) { return __hexEncode(__toBytes(data)); },
  hexDecode: function (text) { return __hexDecode(text); },
  base64Encode: function (data) { return __b64encode(__toBytes(data)); },
  base64Decode: function (text) { return __b64decode(String(text)); },
  md5: function (data) { return __crypto('md5', __b64encode(__toBytes(data))); },
  sha256: function (data) { return __crypto('sha256', __b64encode(__toBytes(data))); },
  sha512: function (data) { return __crypto('sha512', __b64encode(__toBytes(data))); },
  randomBytes: function (size) {
    var env = JSON.parse(__host_randomBytes(size));
    if (env.error) { throw new Error(env.error); }
    return __b64decode(env.result || '');
  },
  aesCbcEncrypt: function (key, iv, data) {
    return __crypto('aesCbcEncrypt',
      __b64encode(__toBytes(key)), __b64encode(__toBytes(iv)), __b64encode(__toBytes(data)));
  },
  aesCbcDecrypt: function (key, iv, data) {
    return __crypto('aesCbcDecrypt',
      __b64encode(__toBytes(key)), __b64encode(__toBytes(iv)), __b64encode(__toBytes(data)));
  },
  aesGcmSeal: function (key, nonce, plain, extra) {
    return __crypto('aesGcmSeal',
      __b64encode(__toBytes(key)), __b64encode(__toBytes(nonce)),
      __b64encode(__toBytes(plain)),
      __b64encode(extra === null || extra === undefined ? new Uint8Array(0) : __toBytes(extra)));
  },
  aesGcmOpen: function (key, nonce, sealed, extra) {
    return __crypto('aesGcmOpen',
      __b64encode(__toBytes(key)), __b64encode(__toBytes(nonce)),
      __b64encode(__toBytes(sealed)),
      __b64encode(extra === null || extra === undefined ? new Uint8Array(0) : __toBytes(extra)));
  },
  ecdhP256KeyPair: function () {
    var env = JSON.parse(__host_ecdhKeyPair());
    if (env.error) { throw new Error(env.error); }
    return {
      privateKey: __b64decode(env.privateKey || ''),
      publicKey: __b64decode(env.publicKey || '')
    };
  },
  ecdhP256: function (privateKey, publicKey) {
    return __crypto('ecdhP256',
      __b64encode(__toBytes(privateKey)), __b64encode(__toBytes(publicKey)));
  },
  hkdfSha256: function (secret, salt, info, length) {
    return __crypto('hkdfSha256',
      __b64encode(__toBytes(secret)), __b64encode(__toBytes(salt)),
      __b64encode(__toBytes(info)), String(length));
  },
  gzip: function (data) { return __gzipBytes(__toBytes(data)); },
  gunzip: function (data) { return __gunzipBytes(__toBytes(data)); },
  parseHtml: function (text) { return __parseHtml(String(text)); },
  sleep: function (milliseconds) { __host_sleep(milliseconds || 0); }
};
"""#

// MARK: - 模块运行时

/// 一个已安装模块的 JS 运行时实例：与 Go jsInstance 对应。
/// 模块代码按 Go 的方式包装：(function(module, exports, host) { <main.js> })，
/// 调用走同款 invoker（参数 JSON 编码、结果 JSON 回收、异步函数拒绝）。
/// 每个实例的 JS 执行串行化到自己的队列；桥里的网络请求同步
/// 阻塞该队列，与 goja 的同步语义一致。同模块最多 4 个实例
/// 由 ModuleRuntimePool 管理（对齐 Go moduleInstanceLimit）。
final class ModuleRuntime {
    let manifest: ModuleManifest
    private let bridge: ModuleHostBridge
    private let context: JSContext
    private var invoker: JSValue!
    private let queue = DispatchQueue(label: "lvguo.module.runtime")
    private var exceptionMessage: String?
    private var exceptionLoginRequired = false
    private var exceptionLocked: LockedEpisodeInfo?

    init(
        manifest: ModuleManifest, code: String, stateDirectory: URL,
        shared: ModuleSharedState = ModuleSharedState()
    ) throws {
        self.manifest = manifest
        let bridge = ModuleHostBridge(
            manifest: manifest, stateDirectory: stateDirectory, shared: shared
        )
        self.bridge = bridge
        guard let context = JSContext() else {
            throw ModuleError.bridge("JSContext 创建失败")
        }
        self.context = context

        context.exceptionHandler = { [weak self] _, exception in
            guard let self, let exception else { return }
            var message = exception.toString() ?? "模块异常"
            var loginRequired = false
            var lockedInfo: LockedEpisodeInfo?
            if exception.isObject {
                if let detail = exception.objectForKeyedSubscript("message"),
                   !detail.isUndefined, !detail.isNull,
                   let text = detail.toString() {
                    message = text
                }
                if let flag = exception.objectForKeyedSubscript("loginRequired"),
                   flag.isBoolean {
                    loginRequired = flag.toBool()
                }
                // 锁集结构化提取（仿 loginRequired）：模块抛
                // DOUYIN_LOCKED 带 locked/unlock/officialPageUrl
                // 等字段，全量透传不丢；locked 为真或 code/name
                // 命中即认，字段缺失留空不合成
                func text(_ key: String, of object: JSValue) -> String {
                    guard let value = object.objectForKeyedSubscript(key),
                          !value.isUndefined, !value.isNull else { return "" }
                    if value.isNumber {
                        let number = value.toDouble()
                        return number == number.rounded()
                            ? String(Int(number)) : String(number)
                    }
                    return value.toString() ?? ""
                }
                let code = text("code", of: exception)
                let name = text("name", of: exception)
                var lockedFlag = false
                if let flag = exception.objectForKeyedSubscript("locked"),
                   flag.isBoolean {
                    lockedFlag = flag.toBool()
                }
                if lockedFlag || code == "DOUYIN_LOCKED"
                    || name == "DOUYIN_LOCKED"
                    || message.contains("DOUYIN_LOCKED") {
                    var info = LockedEpisodeInfo()
                    info.locked = true
                    if let unlock = exception.objectForKeyedSubscript("unlock"),
                       unlock.isObject {
                        info.unlockType = text("type", of: unlock)
                        info.unlockBtnText = text("btnText", of: unlock)
                    }
                    info.officialPageUrl = text("officialPageUrl", of: exception)
                    info.title = text("title", of: exception)
                    info.episode = text("episode", of: exception)
                    info.total = text("total", of: exception)
                    info.cover = text("cover", of: exception)
                    info.intro = text("intro", of: exception)
                    lockedInfo = info
                }
            }
            self.exceptionMessage = message
            self.exceptionLoginRequired = loginRequired
            self.exceptionLocked = lockedInfo
        }

        // 注入 __host_* 原生函数（签名只用字符串/数值，保证桥接稳定）
        let fetchBlock: @convention(block) (String) -> String = { json in
            bridge.fetchEnvelope(json)
        }
        context.setObject(fetchBlock, forKeyedSubscript: "__host_fetch" as NSString)
        let pageFetchBlock: @convention(block) (String) -> String = { json in
            bridge.pageFetchEnvelope(json)
        }
        context.setObject(pageFetchBlock, forKeyedSubscript: "__host_pageFetch" as NSString)
        let fetchTextBlock: @convention(block) (String) -> String = { json in
            bridge.fetchTextEnvelope(json)
        }
        context.setObject(fetchTextBlock, forKeyedSubscript: "__host_fetchText" as NSString)
        let fetchPlaylistBlock: @convention(block) (String) -> String = { json in
            bridge.fetchPlaylistEnvelope(json)
        }
        context.setObject(fetchPlaylistBlock, forKeyedSubscript: "__host_fetchPlaylist" as NSString)
        let parseUrlBlock: @convention(block) (String) -> String = { raw in
            bridge.parseUrlEnvelope(raw)
        }
        context.setObject(parseUrlBlock, forKeyedSubscript: "__host_parseUrl" as NSString)
        let resolveUrlBlock: @convention(block) (String, String) -> String = { base, ref in
            bridge.resolveUrl(base, ref)
        }
        context.setObject(resolveUrlBlock, forKeyedSubscript: "__host_resolveUrl" as NSString)
        let loadStateBlock: @convention(block) (String) -> String = { name in
            bridge.loadStateEnvelope(name)
        }
        context.setObject(loadStateBlock, forKeyedSubscript: "__host_loadState" as NSString)
        let saveStateBlock: @convention(block) (String, String) -> String = { name, value in
            bridge.saveState(name, value)
        }
        context.setObject(saveStateBlock, forKeyedSubscript: "__host_saveState" as NSString)
        let cacheGetBlock: @convention(block) (String) -> String = { key in
            bridge.cacheGetEnvelope(key)
        }
        context.setObject(cacheGetBlock, forKeyedSubscript: "__host_cacheGet" as NSString)
        let cacheSetBlock: @convention(block) (String, String, Double) -> Void = { key, value, ttl in
            bridge.cacheSet(key, value, ttl)
        }
        context.setObject(cacheSetBlock, forKeyedSubscript: "__host_cacheSet" as NSString)
        let logBlock: @convention(block) (String) -> Void = { message in
            bridge.appendLog(message)
        }
        context.setObject(logBlock, forKeyedSubscript: "__host_log" as NSString)
        let sleepBlock: @convention(block) (Double) -> Void = { milliseconds in
            // 对应 Go moduleSleepLimit：单次最长 60 秒
            let clamped = min(max(milliseconds, 0), 60_000)
            Thread.sleep(forTimeInterval: clamped / 1000.0)
        }
        context.setObject(sleepBlock, forKeyedSubscript: "__host_sleep" as NSString)
        let cryptoBlock: @convention(block) (String, String, String, String, String) -> String = { op, a, b, c, d in
            bridge.cryptoEnvelope(op, a, b, c, d)
        }
        context.setObject(cryptoBlock, forKeyedSubscript: "__host_crypto" as NSString)
        let ecdhKeyPairBlock: @convention(block) () -> String = {
            bridge.ecdhKeyPairEnvelope()
        }
        context.setObject(ecdhKeyPairBlock, forKeyedSubscript: "__host_ecdhKeyPair" as NSString)
        let reserveBlock: @convention(block) (String) -> String = { json in
            bridge.reserveEnvelope(json)
        }
        context.setObject(reserveBlock, forKeyedSubscript: "__host_reserve" as NSString)
        let webMediaBlock: @convention(block) (String, String, String) -> String = { json, sourceName, kind in
            bridge.webMediaEnvelope(json, sourceName: sourceName, finish: kind == "finish")
        }
        context.setObject(webMediaBlock, forKeyedSubscript: "__host_webMedia" as NSString)
        let randomBlock: @convention(block) (Double) -> String = { count in
            bridge.randomBytesEnvelope(Int(count))
        }
        context.setObject(randomBlock, forKeyedSubscript: "__host_randomBytes" as NSString)
        let exclusiveBeginBlock: @convention(block) () -> Void = {
            shared.exclusiveLock.lock()
        }
        context.setObject(
            exclusiveBeginBlock, forKeyedSubscript: "__host_exclusiveBegin" as NSString
        )
        let exclusiveEndBlock: @convention(block) () -> Void = {
            shared.exclusiveLock.unlock()
        }
        context.setObject(
            exclusiveEndBlock, forKeyedSubscript: "__host_exclusiveEnd" as NSString
        )

        // shim 建好 host 对象并写入源标识（id 已通过清单正则校验，可安全内插）
        context.evaluateScript(moduleHostShim)
        context.evaluateScript("__hostObject.source = '\(manifest.id)';")
        if let message = exceptionMessage {
            throw ModuleError.js(message: message, loginRequired: false, locked: nil)
        }

        // 与 Go parseModule 相同的包装方式加载模块代码
        let wrapperSource = "(function(module, exports, host) {\n" + code + "\n})"
        guard let wrapper = context.evaluateScript(wrapperSource),
              !wrapper.isUndefined, !wrapper.isNull else {
            throw ModuleError.js(
                message: exceptionMessage ?? "模块代码加载失败", loginRequired: false, locked: nil
            )
        }
        guard let moduleObject = context.evaluateScript("({ exports: {} })"),
              let exports = moduleObject.objectForKeyedSubscript("exports"),
              let hostObject = context.objectForKeyedSubscript("__hostObject") else {
            throw ModuleError.bridge("模块上下文初始化失败")
        }
        exceptionMessage = nil
        _ = wrapper.call(withArguments: [moduleObject, exports, hostObject])
        if let message = exceptionMessage {
            throw ModuleError.js(message: message, loginRequired: exceptionLoginRequired, locked: exceptionLocked)
        }
        guard let liveExports = moduleObject.objectForKeyedSubscript("exports") else {
            throw ModuleError.bridge("模块 exports 丢失")
        }
        // 与 Go moduleInvoker 相同的调用器
        let invokerSource = """
        (function(exports) {
            return function(name, encoded) {
                var target = exports[name];
                if (typeof target !== 'function') throw new Error('模块未导出函数 ' + name);
                var result = target.apply(exports, JSON.parse(encoded));
                if (result instanceof Promise) throw new Error('模块函数 ' + name + ' 不能是异步函数');
                return JSON.stringify(result === undefined ? null : result);
            };
        })
        """
        guard let factory = context.evaluateScript(invokerSource),
              let bound = factory.call(withArguments: [liveExports]),
              !bound.isUndefined, !bound.isNull else {
            throw ModuleError.bridge("模块调用器绑定失败")
        }
        invoker = bound
    }

    /// 调用一个模块导出函数：参数/结果都走 JSON（同 Go call）。
    /// 在运行时串行队列上同步执行（含桥里的阻塞网络请求），故做成 async 抛出到后台。
    func call(_ function: String, arguments: [Any]) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    continuation.resume(returning: try invokeSync(function, arguments))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func invokeSync(_ function: String, _ arguments: [Any]) throws -> Any? {
        let argsData = try JSONSerialization.data(withJSONObject: arguments)
        let argsString = String(decoding: argsData, as: UTF8.self)
        exceptionMessage = nil
        exceptionLoginRequired = false
        exceptionLocked = nil
        let result = invoker.call(withArguments: [function, argsString])
        if let message = exceptionMessage {
            throw ModuleError.js(message: message, loginRequired: exceptionLoginRequired, locked: exceptionLocked)
        }
        guard let result, !result.isUndefined, !result.isNull else {
            return nil
        }
        let text = result.toString() ?? "null"
        if text == "null" {
            return nil
        }
        return try JSONSerialization.jsonObject(
            with: Data(text.utf8), options: [.allowFragments]
        )
    }
}

// MARK: - 运行时池（多实例）

/// 模块运行时池：对齐 Go jsProvider 的实例模型——同模块最多
/// 4 个实例并行（moduleInstanceLimit = 4），调用先借空闲
/// 实例、未达上限就新建、达上限则排队等待。首页与详情可以
/// 同时各占一个实例跑，不再互相排队。provider 级状态
/// （缓存/票据/日志/exclusive 锁）由 ModuleSharedState 一份
/// 共享，与 Go 的结构一致。
/// 超时兜底（修复轮 15，H2 + N1）：Go 的单次调用有 60 秒
/// 超时并可中断 goja 虚拟机（moduleCallTimeout + Interrupt）；
/// JSContext 没有公开的脚本中断 API，挂死的脚本线程无法
/// 强行回收——原生侧的兜底是调用层 60 秒竞速：超时（或
/// 调用方 Task 被取消）即把该实例报废（不再回池、腾出
/// 名额让等待者新建实例顶上）并向 UI 抛「模块响应超时」，
/// 保证界面与池里其余实例恢复可用，报废留痕进日记便于
/// 定位坏模块。等待者同样有 60 秒上限且响应 Task 取消，
/// 取消即从等待队列摘除，不再占名额。
final class ModuleRuntimePool {
    let manifest: ModuleManifest
    private let code: String
    private let stateDirectory: URL
    private let shared = ModuleSharedState()
    private let limit = 4
    /// 单次调用与排队等待的超时（与 Go moduleCallTimeout 同为 60 秒）
    private static let callTimeout: TimeInterval = 60
    /// 空闲实例带入池时刻（夜班精简）：空闲超时回收
    /// 据此判龄，只回收真闲置的，不碰在用实例
    private var idle: [(runtime: ModuleRuntime, since: Date)] = []
    private var created = 0
    /// 空闲回收定时（夜班精简）：每次回池重排，5 分
    /// 钟后把闲置超时的实例回收到只留最新 1 个
    private var idleTrimWork: DispatchWorkItem?
    private static let idleTrimDelay: TimeInterval = 300
    private var waiters: [Waiter] = []
    private let lock = NSLock()
    /// 冷启动预热在途（首条无感播放）：App 启动即
    /// 后台建 1 个实例 evaluate 整份模块代码，首
    /// 次真调用等它落地直接用，不再串行付 evaluate
    /// 耗时，也不与预热各建一份抢 CPU
    private var prewarmTask: Task<Void, Never>?

    /// 排队等待者：continuation 只经 claim 认领一次
    /// （唤醒 / 超时 / 取消三路竞争，先到者赢）；
    /// 取消可能早于 continuation 注册到达，先记
    /// pendingError，注册时立即兑现
    private final class Waiter {
        let id = UUID()
        var priority = false
        var continuation: CheckedContinuation<Void, Error>?
        var claimed = false
        var pendingError: Error?
    }

    init(manifest: ModuleManifest, code: String, stateDirectory: URL) {
        self.manifest = manifest
        self.code = code
        self.stateDirectory = stateDirectory
    }

    /// timeout（修复轮 17）：单次调用的时限覆盖，
    /// 只供首页冷启动路径缩短用（首页传 20 秒）；nil
    /// 走全局 60 秒守门（与 Go moduleCallTimeout 一致）。
    /// 时限含排队：入口定 deadline，acquire 只用
    /// 剩余时间等槽，执行竞速也只用剩余——排队
    /// 59 秒再执行 60 秒的总时长不复存在
    func call(
        _ function: String, arguments: [Any],
        timeout: TimeInterval? = nil
    ) async throws -> Any? {
        let effectiveTimeout = timeout ?? Self.callTimeout
        let deadline = Date().addingTimeInterval(
            effectiveTimeout)
        // 首播优先：detail/resolveMedia 排队时优先
        // 于 warmup/账号/首页刷新等后台调用唤醒，
        // 切源扇出占满 4 槽时取址不排最后
        // 214 localStream/refreshVip 是点集
        // 前台动作，排队优先于后台账号/同步
        // 调用，防 25 秒超时含排队误杀取流
        let accountAction = function == "accountEntry"
            ? (arguments.first as? String ?? "") : ""
        let priority = function == "detail"
            || function == "resolveMedia"
            || accountAction == "localStream"
            || accountAction == "refreshVip"
        let acquireStart = Date()
        let runtime = try await acquire(
            priority: priority, deadline: deadline)
        let queueMs = Int(
            Date().timeIntervalSince(acquireStart) * 1000
        )
        if priority, queueMs > 500 {
            DiaryStore.shared.add(
                "模块调用排队：\(function) 等槽 \(queueMs)ms"
            )
        }
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0 {
            release(runtime)
            throw ModuleError.bridge("模块响应超时，请重试")
        }
        do {
            let result = try await raceCallTimeout(seconds: remaining) {
                try await runtime.call(function, arguments: arguments)
            }
            release(runtime)
            return result
        } catch let error as ModuleCallRaceError {
            // 超时或调用方取消：实例可能还卡在 JS 里，
            // 报废不回池，腾出名额让新建实例顶上
            retire(runtime)
            if error == .cancelled {
                throw CancellationError()
            }
            DiaryStore.shared.add(
                "模块「\(manifest.id)」调用 \(function) 超过 \(Int(effectiveTimeout)) 秒无响应，实例已报废（疑似模块卡死）"
            )
            throw ModuleError.bridge("模块响应超时，请重试")
        } catch {
            release(runtime)
            throw error
        }
    }

    /// 调用竞速门：真实调用、60 秒超时、Task 取消三路
    /// 竞争，先到者经 claim 赢下 continuation，晚到的
    /// 结果直接丢弃（报废实例的迟到结果无人再用）
    private enum ModuleCallRaceError: Error, Equatable {
        case timeout
        case cancelled
    }

    private final class RaceGate {
        private let gateLock = NSLock()
        private var continuation: CheckedContinuation<Any?, Error>?
        private var claimed = false
        /// win 早于 install 到达时（如 Task 已取消）先存
        /// 结果，install 后立即兑现，避免无人 resume
        private var pendingResult: Result<Any?, Error>?
        /// 竞速决出后取消超时定时任务（批次 D）：旧版
        /// 每次调用都留一个睡满 60 秒的 detached 任务
        private var onClaim: (() -> Void)?

        func setOnClaim(_ action: @escaping () -> Void) {
            gateLock.lock()
            if claimed {
                gateLock.unlock()
                action()
                return
            }
            onClaim = action
            gateLock.unlock()
        }

        func install(_ continuation: CheckedContinuation<Any?, Error>) {
            gateLock.lock()
            if let pendingResult {
                self.pendingResult = nil
                gateLock.unlock()
                deliver(pendingResult, to: continuation)
                return
            }
            self.continuation = continuation
            gateLock.unlock()
        }

        func win(_ result: Result<Any?, Error>) {
            gateLock.lock()
            guard !claimed else {
                gateLock.unlock()
                return
            }
            claimed = true
            let claimAction = onClaim
            onClaim = nil
            guard let continuation else {
                pendingResult = result
                gateLock.unlock()
                claimAction?()
                return
            }
            self.continuation = nil
            gateLock.unlock()
            claimAction?()
            deliver(result, to: continuation)
        }

        private func deliver(
            _ result: Result<Any?, Error>,
            to continuation: CheckedContinuation<Any?, Error>
        ) {
            switch result {
            case .success(let value):
                continuation.resume(returning: value)
            case .failure(let error):
                continuation.resume(throwing: error)
            }
        }
    }

    private func raceCallTimeout(
        seconds: TimeInterval,
        _ operation: @escaping () async throws -> Any?
    ) async throws -> Any? {
        let gate = RaceGate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                Task.detached {
                    do {
                        gate.win(.success(try await operation()))
                    } catch {
                        gate.win(.failure(error))
                    }
                }
                let timer = Task.detached {
                    try? await Task.sleep(
                        nanoseconds: UInt64(seconds * 1_000_000_000)
                    )
                    if !Task.isCancelled {
                        gate.win(.failure(ModuleCallRaceError.timeout))
                    }
                }
                gate.setOnClaim { timer.cancel() }
            }
        } onCancel: {
            gate.win(.failure(ModuleCallRaceError.cancelled))
        }
    }

    /// 冷启动预热：后台建 1 个实例入池（evaluate
    /// 整份模块代码），失败静默（首次真调用照常自
    /// 建并透出错误）。已有空闲/在途预热不重复建
    func prewarm() {
        lock.lock()
        guard idle.isEmpty, prewarmTask == nil,
              created < limit else {
            lock.unlock()
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            if let runtime = try? await self.acquire(
                isPrewarm: true
            ) {
                self.release(runtime)
                DiaryStore.shared.add(
                    "模块运行时预热完成：\(self.manifest.id)"
                )
            }
            self.lock.lock()
            self.prewarmTask = nil
            self.lock.unlock()
            self.signalWaiter()
        }
        prewarmTask = task
        lock.unlock()
    }

    private func acquire(
        isPrewarm: Bool = false, priority: Bool = false,
        deadline: Date? = nil
    ) async throws -> ModuleRuntime {
        let effectiveDeadline = deadline
            ?? Date().addingTimeInterval(Self.callTimeout)
        while true {
            if Date() >= effectiveDeadline {
                throw ModuleError.bridge(
                    "模块响应超时，请重试")
            }
            lock.lock()
            // 有优先等待者时非优先调用不插队抢空闲
            if !priority,
               waiters.contains(where: { $0.priority && !$0.claimed }) {
                lock.unlock()
                try await waitForSlot(
                    priority: priority,
                    deadline: effectiveDeadline)
                continue
            }
            if let entry = idle.popLast() {
                lock.unlock()
                return entry.runtime
            }
            // 预热在途且池中无空闲：等预热实例落地
            // 直接用，避免与预热各 evaluate 一份；
            // 短睡轮询而非死等，deadline 到即超时
            if !isPrewarm, prewarmTask != nil {
                lock.unlock()
                try await Task.sleep(
                    nanoseconds: 100_000_000)
                continue
            }
            if created < limit {
                created += 1
                lock.unlock()
                do {
                    // 实例创建挪出调用线程（批次 D 主线程
                    // 阻塞）：建实例要 evaluate 整份模块
                    // 代码（上限 4MB），调用方常在主线程
                    // 发起，旧版首调会卡界面
                    let manifest = self.manifest
                    let code = self.code
                    let stateDirectory = self.stateDirectory
                    let shared = self.shared
                    return try await Task.detached(
                        priority: .userInitiated
                    ) {
                        try ModuleRuntime(
                            manifest: manifest, code: code,
                            stateDirectory: stateDirectory,
                            shared: shared
                        )
                    }.value
                } catch {
                    lock.lock()
                    created -= 1
                    lock.unlock()
                    signalWaiter()
                    throw error
                }
            }
            lock.unlock()
            try await waitForSlot(
                priority: priority,
                deadline: effectiveDeadline)
        }
    }

    /// 等一个「名额有变」的信号：被 release/retire 唤醒
    /// 后回 acquire 循环重判；到调用 deadline 仍无
    /// 人释放则超时抛错（排队计入总时限）；Task
    /// 取消即从等待队列摘除（修复轮 15，N1）
    private func waitForSlot(
        priority: Bool = false, deadline: Date
    ) async throws {
        let waiter = Waiter()
        waiter.priority = priority
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.continuation = continuation
                lock.lock()
                if let pending = waiter.pendingError {
                    // 取消早于注册到达：直接兑现
                    waiter.claimed = true
                    waiter.continuation = nil
                    lock.unlock()
                    continuation.resume(throwing: pending)
                    return
                }
                // 注册前先重判一次：信号可能在注册间隙已到
                // （非优先且有优先等待者时不抢，防空转）
                if (!idle.isEmpty || created < limit),
                   priority || !waiters.contains(
                       where: { $0.priority && !$0.claimed }
                   ) {
                    waiter.claimed = true
                    waiter.continuation = nil
                    lock.unlock()
                    continuation.resume()
                    return
                }
                waiters.append(waiter)
                lock.unlock()
                DispatchQueue.global().asyncAfter(
                    deadline: .now() + max(
                        0, deadline.timeIntervalSinceNow)
                ) { [weak self, weak waiter] in
                    guard let self, let waiter else { return }
                    self.failWaiter(
                        waiter,
                        error: ModuleError.bridge("模块响应超时，请重试")
                    )
                }
            }
        } onCancel: {
            failWaiter(waiter, error: CancellationError())
        }
    }

    private func failWaiter(_ waiter: Waiter, error: Error) {
        lock.lock()
        guard !waiter.claimed else {
            lock.unlock()
            return
        }
        guard let continuation = waiter.continuation else {
            // continuation 尚未注册：记下待兑现的错误，
            // 注册时立即抛出（见 waitForSlot）
            waiter.pendingError = error
            lock.unlock()
            return
        }
        waiter.claimed = true
        waiter.continuation = nil
        waiters.removeAll { $0 === waiter }
        lock.unlock()
        continuation.resume(throwing: error)
    }

    private func signalWaiter() {
        lock.lock()
        guard let waiter = waiters.first(
                  where: { !$0.claimed && $0.priority }
              ) ?? waiters.first(where: { !$0.claimed }),
              let continuation = waiter.continuation else {
            lock.unlock()
            return
        }
        waiter.claimed = true
        waiter.continuation = nil
        waiters.removeAll { $0 === waiter }
        lock.unlock()
        continuation.resume()
    }

    private func release(_ runtime: ModuleRuntime) {
        lock.lock()
        idle.append((runtime: runtime, since: Date()))
        lock.unlock()
        scheduleIdleTrim()
        signalWaiter()
    }

    /// 空闲超时回收排程（夜班精简）：旧版 idle 实例
    /// 永不回收，用过 4 个模块最坏 16 个 JSContext
    /// 常驻。回池后 5 分钟无新调用，把闲置超时的
    /// 实例回收、只留最新 1 个待命（下次调用免重
    /// 建）；回收只发生在空闲期，不碰切集/切条热
    /// 路径，模块状态靠 loadState 落盘不丢。每次
    /// 回池重排，持续使用时定时一直顺延、不误杀
    private func scheduleIdleTrim() {
        let work = DispatchWorkItem { [weak self] in
            self?.trimExpiredIdle()
        }
        lock.lock()
        idleTrimWork?.cancel()
        idleTrimWork = work
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + Self.idleTrimDelay, execute: work
        )
    }

    private func trimExpiredIdle() {
        let cutoff = Date().addingTimeInterval(-Self.idleTrimDelay)
        lock.lock()
        // 最新入池的 1 个恒保留待命，其余闲置超
        // 5 分钟的回收并腾出创建名额
        var kept: [(runtime: ModuleRuntime, since: Date)] = []
        var removed = 0
        for (index, entry) in idle.enumerated() {
            if index == idle.count - 1 || entry.since > cutoff {
                kept.append(entry)
            } else {
                removed += 1
            }
        }
        idle = kept
        created -= removed
        lock.unlock()
        if removed > 0 { signalWaiter() }
    }

    /// 立即回收空闲实例到只留 keep 个（内存警告让
    /// 位用，keep=0 全放）：只动 idle，在用实例不
    /// 受影响；下次调用按需重建
    func trimIdle(keep: Int) {
        lock.lock()
        let excess = idle.count - max(keep, 0)
        if excess > 0 {
            idle.removeFirst(excess)
            created -= excess
        }
        lock.unlock()
        if excess > 0 { signalWaiter() }
    }

    /// 清 host.cache（内存警告让位用）：缓存语义本
    /// 就是可丢弃的内存缓存，模块下次 cacheGet 未
    /// 命中自行重算
    func clearHostCache() {
        shared.lock.lock()
        shared.cache.removeAll()
        shared.lock.unlock()
    }

    /// 报废一个实例：不回空闲池、腾出创建名额，
    /// 唤醒一个等待者去新建实例顶上
    private func retire(_ runtime: ModuleRuntime) {
        lock.lock()
        created -= 1
        lock.unlock()
        signalWaiter()
    }
}
