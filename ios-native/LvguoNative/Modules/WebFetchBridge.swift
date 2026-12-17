import Foundation
import Network
import UIKit
import WebKit

/// 页面内 fetch 的结果（与 host.fetch 的信封字段对齐）。
struct WebFetchResult {
    let status: Int
    let headers: [String: [String]]
    let body: Data
    let finalURL: String
}

/// 隐藏 WKWebView 页面内 fetch 桥。
///
/// 背景：抖音搜索接口对 URLSession 直连请求容易回
/// verify_check / bdturing（请求没有真实页面上下文，
/// 页面风控脚本没机会运行、Cookie 与页面身份不一致）。
/// 把同一条已签名请求改在 douyin.com 页面上下文里用
/// fetch 发出，请求带页面 Cookie、页面脚本环境与真实
/// Referer/Origin，风控口径与浏览器里搜一致。
///
/// 边界（刻意收紧）：
/// - 只做同源请求：先加载目标 origin 的页面，再在页面
///   内 fetch 同 origin 的 URL；跨源直接拒绝，不当通用
///   代理用；
/// - 不解验证码：页面回 verify 仍原样交回模块走熔断，
///   隐藏页不尝试过验证；
/// - Cookie 只从模块本次请求头里种入本模块独立的非
///   持久化 store，不读登录页 store、不落盘、不进日记；
/// - 手动代理时不用（WKWebView 不吃 URLSession 的代理
///   配置，出口不一致反而更可疑），调用方回落直连。
@MainActor
final class WebFetchBridge: NSObject, WKNavigationDelegate {
    static let shared = WebFetchBridge()

    /// 每模块一个隐藏 WebView（独立非持久化 store，
    /// 各源隔离）；页面加载后常驻复用，后续 fetch 不
    /// 再付页面加载成本
    private var webViews: [String: WKWebView] = [:]
    private var loadedOrigins: [String: String] = [:]
    private var loadedUserAgents: [String: String] = [:]
    private var navigationWaiters:
        [ObjectIdentifier: CheckedContinuation<Bool, Never>] = [:]
    /// 串行队列尾：同一隐藏页同一时刻只跑一个 fetch，
    /// 多模块实例并发调用在此排队，不互相踩页面状态
    private var tail: Task<WebFetchResult?, Never>?

    // MARK: - 同步入口（模块 JS 线程阻塞等待，与
    // host.fetch 的同步语义一致；主线程调用直接拒绝
    // 防死锁）

    nonisolated static func perform(
        moduleId: String,
        url: URL,
        method: String,
        headers: [String: String],
        bodyText: String?,
        timeout: TimeInterval,
        limit: Int,
        waitLimit: TimeInterval? = nil
    ) -> WebFetchResult? {
        guard !Thread.isMainThread else { return nil }
        // WKWebView 不吃手动代理配置：配了手动代理就
        // 不走页面 fetch，避免出口 IP 与直连不一致
        guard ProxySettings.effective(forModule: moduleId).mode
            != "manual" else { return nil }
        final class Box: @unchecked Sendable {
            var result: WebFetchResult?
            var cancelled = false
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            box.result = await WebFetchBridge.shared.enqueue(
                moduleId: moduleId, url: url, method: method,
                headers: headers, bodyText: bodyText,
                timeout: timeout, limit: limit,
                isCancelled: { box.cancelled }
            )
            semaphore.signal()
        }
        // 页面首载（≤8 秒）+ fetch 本身（timeout）+
        // 排队余量；超时放弃后队列仍串行收尾，不并发
        // 踩同一页面
        // waitLimit 给定（host.pageFetch）时总等待
        // 不超模块预算：页面未就绪先回不可用供回
        // 落，队列任务继续把页面备好，下次即用
        let wait = waitLimit ?? max(10, timeout + 12)
        guard semaphore.wait(timeout: .now() + wait) == .success else {
            // 超时取消排队任务（185）：调用方回落
            // 直连后页面 fetch 不许迟到重放同请求
            box.cancelled = true
            return nil
        }
        return box.result
    }

    private func enqueue(
        moduleId: String, url: URL, method: String,
        headers: [String: String], bodyText: String?,
        timeout: TimeInterval, limit: Int,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> WebFetchResult? {
        let previous = tail
        let task = Task { @MainActor () -> WebFetchResult? in
            _ = await previous?.value
            if isCancelled() { return nil }
            return await self.performOnPage(
                moduleId: moduleId, url: url, method: method,
                headers: headers, bodyText: bodyText,
                timeout: timeout, limit: limit
            )
        }
        tail = task
        return await task.value
    }

    // MARK: - 页面准备

    private func webView(for moduleId: String) -> WKWebView {
        if let existing = webViews[moduleId] {
            attachIfNeeded(existing)
            return existing
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // WebView 代理（181 合并核验）：无条件赋值清旧配置；
        // manual 已在 perform 门控回落直连不进这里
        configuration.websiteDataStore
            .proxyConfigurations = ProxySettings
                .webProxyConfigurations(moduleId: moduleId)
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 1, height: 1),
            configuration: configuration
        )
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        // 不用 isHidden：隐藏的 WebView 页面脚本与定时
        // 器会被节流，风控脚本跑不起来；1×1 + 全透明
        // 挂在窗口最底层，页面按可见口径运行
        webView.alpha = 0
        webViews[moduleId] = webView
        attachIfNeeded(webView)
        return webView
    }

    private func attachIfNeeded(_ webView: WKWebView) {
        guard webView.superview == nil else { return }
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first
        guard let window = scene?.keyWindow
            ?? scene?.windows.first,
            let root = window.rootViewController?.view
        else { return }
        root.addSubview(webView)
        root.sendSubviewToBack(webView)
    }

    /// 种入模块本次请求携带的 Cookie（登录态与身份
    /// cookie 以模块为准，页面 fetch 才能与模块签名
    /// 用同一套身份）；只种目标域名下的 cookie
    private func seedCookies(
        _ header: String, host: String, into webView: WKWebView,
        moduleId: String, clearExisting: Bool = true
    ) async {
        let store = webView.configuration.websiteDataStore
            .httpCookieStore
        // 先解析出本次要种的名字：重种（clearExisting
        // 为假）只覆盖同名 cookie，保留页面自有身份
        // cookie（__ac_signature 等），不清页面指纹
        var headerNames: Set<String> = []
        for pair in header.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(
                in: .whitespaces
            )
            if !name.isEmpty { headerNames.insert(name) }
        }
        // cookie 不分叉：先清桥内旧 cookie 再种模块
        // 本次的，页面身份只认模块一套，不留旧会话
        for old in await store.allCookies()
        where clearExisting || headerNames.contains(old.name) {
            await store.deleteCookie(old)
        }
        // 登录 cookie 原生域是父域（如 .douyin.com），
        // 种到 .www.douyin.com 会与页面/接口的域口径
        // 不一致、部分 cookie 被 WebKit 按域丢弃，页面
        // fetch 变成匿名回 2483 误报未登录。www 主机
        // 种父域，其余主机种自身域
        let seedDomain: String
        if host.lowercased().hasPrefix("www.") {
            seedDomain = "." + host.dropFirst(4)
        } else {
            seedDomain = ".\(host)"
        }
        var seeded = 0
        var dropped: [String] = []
        for pair in header.split(separator: ";") {
            let parts = pair.split(
                separator: "=", maxSplits: 1
            )
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(
                in: .whitespaces
            )
            let value = parts[1].trimmingCharacters(
                in: .whitespaces
            )
            guard !name.isEmpty, !value.isEmpty,
                  let cookie = HTTPCookie(properties: [
                      .name: name,
                      .value: value,
                      .domain: seedDomain,
                      .path: "/",
                      .secure: "TRUE",
                      // 无 expires 的 session cookie 在
                      // 非持久化 store 里可能被回收，给
                      // 明确过期（每次种入前都会清旧，
                      // 不会跨会话残留）
                      .expires: Date(
                          timeIntervalSinceNow: 30 * 86400
                      ),
                  ]) else {
                // HTTPCookie 拒绝特殊字符值时静默丢弃
                // 是排障盲区：记名字（不记值）进日记
                if !name.isEmpty { dropped.append(name) }
                continue
            }
            await store.setCookie(cookie)
            seeded += 1
        }
        // 回读核对：请求带 sessionid 却没种进去时
        // 记日记，下次误报能定点是哪一步丢的
        let wantsSession = headerNames.contains("sessionid")
            || headerNames.contains("sessionid_ss")
        if wantsSession || !dropped.isEmpty {
            let present = await store.allCookies().contains {
                ($0.name == "sessionid"
                    || $0.name == "sessionid_ss")
                    && !$0.value.isEmpty
            }
            if (wantsSession && !present) || !dropped.isEmpty {
                DiaryStore.shared.add(
                    "[模块 \(moduleId)] 页面 cookie 种入：请求 \(headerNames.count) 个，种入 \(seeded) 个，丢弃 \(dropped.prefix(8).joined(separator: ","))，session 在位：\(present ? "是" : "否")"
                )
            }
        }
    }

    /// 确保隐藏页停在目标 origin 且 UA 与模块一致；
    /// 已加载同 origin 同 UA 直接复用
    private func ensurePage(
        moduleId: String, origin: String, userAgent: String,
        webView: WKWebView
    ) async -> Bool {
        if loadedOrigins[moduleId] == origin,
           loadedUserAgents[moduleId] == userAgent,
           webView.url?.host != nil {
            return true
        }
        if !userAgent.isEmpty {
            webView.customUserAgent = userAgent
        }
        guard let pageURL = URL(string: origin + "/") else {
            return false
        }
        let loaded = await withCheckedContinuation {
            (continuation: CheckedContinuation<Bool, Never>) in
            navigationWaiters[ObjectIdentifier(webView)] =
                continuation
            webView.load(URLRequest(url: pageURL))
            Task { @MainActor in
                try? await Task.sleep(
                    nanoseconds: 8_000_000_000
                )
                if let waiter = self.navigationWaiters
                    .removeValue(
                        forKey: ObjectIdentifier(webView)
                    ) {
                    webView.stopLoading()
                    waiter.resume(returning: false)
                }
            }
        }
        guard loaded else {
            loadedOrigins[moduleId] = nil
            return false
        }
        loadedOrigins[moduleId] = origin
        loadedUserAgents[moduleId] = userAgent
        // 给页面风控/身份脚本一点运行时间再发搜索，
        // 与浏览器里打开页面后搜索的时序接近
        try? await Task.sleep(nanoseconds: 600_000_000)
        return true
    }

    // MARK: - 页面内 fetch

    private func performOnPage(
        moduleId: String, url: URL, method: String,
        headers: [String: String], bodyText: String?,
        timeout: TimeInterval, limit: Int
    ) async -> WebFetchResult? {
        guard let scheme = url.scheme, let host = url.host,
              scheme == "https" else { return nil }
        let origin = "\(scheme)://\(host)"
        let webView = webView(for: moduleId)
        let userAgent = headers.first {
            $0.key.lowercased() == "user-agent"
        }?.value ?? ""
        if let cookie = headers.first(where: {
            $0.key.lowercased() == "cookie"
        })?.value, !cookie.isEmpty {
            await seedCookies(
                cookie, host: host, into: webView,
                moduleId: moduleId
            )
        }
        guard await ensurePage(
            moduleId: moduleId, origin: origin,
            userAgent: userAgent, webView: webView
        ) else { return nil }
        // 页面加载响应/脚本可能下发匿名 cookie 覆盖
        // 种入的登录态（sessionid 被清后搜索回 2483
        // 误报未登录）：fetch 前按模块请求头重种一
        // 次（只覆盖同名，保留页面自有身份 cookie），
        // 页面身份最终只认模块一套
        if let cookie = headers.first(where: {
            $0.key.lowercased() == "cookie"
        })?.value, !cookie.isEmpty {
            await seedCookies(
                cookie, host: host, into: webView,
                moduleId: moduleId, clearExisting: false
            )
        }

        // 浏览器禁止脚本设置的头一律滤掉（Cookie/UA/
        // Referer/Origin 由页面上下文自然产生，正是
        // 页面 fetch 的价值）；业务头（uifid 等）保留
        let forbidden: Set<String> = [
            "cookie", "user-agent", "referer", "origin",
            "host", "content-length", "connection",
        ]
        var pageHeaders: [String: String] = [:]
        for (name, value) in headers
        where !forbidden.contains(name.lowercased())
            && !name.lowercased().hasPrefix("sec-") {
            pageHeaders[name] = value
        }
        guard let headersData = try? JSONSerialization.data(
            withJSONObject: pageHeaders
        ), let headersJSON = String(
            data: headersData, encoding: .utf8
        ) else { return nil }

        let script = """
        const ctrl = new AbortController();
        const timer = setTimeout(
            () => ctrl.abort(), timeoutMs);
        try {
          const init = {
            method: method,
            headers: JSON.parse(headersJSON),
            credentials: 'include',
            redirect: 'follow',
            cache: 'no-store',
            signal: ctrl.signal
          };
          if (method !== 'GET' && method !== 'HEAD'
              && bodyText) {
            init.body = bodyText;
          }
          const r = await fetch(url, init);
          const text = await r.text();
          const out = {};
          r.headers.forEach((v, k) => { out[k] = [v]; });
          return JSON.stringify({
            status: r.status, headers: out,
            bodyText: text, url: r.url
          });
        } finally {
          clearTimeout(timer);
        }
        """
        let timeoutMs = Int(max(1, timeout) * 1000)
        let raw: Any?
        do {
            raw = try await webView.callAsyncJavaScript(
            script,
            arguments: [
                "url": url.absoluteString,
                "method": method.uppercased(),
                "headersJSON": headersJSON,
                "bodyText": bodyText ?? "",
                "timeoutMs": timeoutMs,
            ],
                in: nil,
                contentWorld: .page
            )
        } catch {
            return nil
        }
        guard let text = raw as? String,
              let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                  with: data
              ) as? [String: Any],
              let status = object["status"] as? Int,
              let body = object["bodyText"] as? String
        else { return nil }
        let bodyData = Data(body.utf8)
        guard bodyData.count <= limit else { return nil }
        var responseHeaders: [String: [String]] = [:]
        if let rawHeaders = object["headers"]
            as? [String: [String]] {
            responseHeaders = rawHeaders
        }
        return WebFetchResult(
            status: status,
            headers: responseHeaders,
            body: bodyData,
            finalURL: object["url"] as? String
                ?? url.absoluteString
        )
    }

    // MARK: - WKNavigationDelegate

    private func resumeNavigation(
        _ webView: WKWebView, loaded: Bool
    ) {
        navigationWaiters.removeValue(
            forKey: ObjectIdentifier(webView)
        )?.resume(returning: loaded)
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        Task { @MainActor in
            self.resumeNavigation(webView, loaded: true)
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        Task { @MainActor in
            self.resumeNavigation(webView, loaded: false)
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        Task { @MainActor in
            self.resumeNavigation(webView, loaded: false)
        }
    }
}
