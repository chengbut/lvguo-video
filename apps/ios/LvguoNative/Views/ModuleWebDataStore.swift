import Foundation
import WebKit
import CryptoKit
import Network

/// 模块网页数据存储（webPlayback 内嵌播放配套）：
/// 按模块 id 派生固定 UUID 的持久化
/// WKWebsiteDataStore，登录页与内嵌网页播放页共用
/// 同一个——登录一次 cookie 就留在该模块自己的库
/// 里，点集内嵌打开官方播放页即已登录状态、会员
/// 画质直接生效，不用跳官方 App、不用重复登录。
/// 各模块互相隔离（不同 UUID 不同库），退出登录
/// 时整库清空（ModuleLoginSessionBox.clearForLogout）
enum ModuleWebDataStore {
    /// 实例缓存（192）：同一模块恒用同一
    /// WKWebsiteDataStore 实例。旧版每次调用新建
    /// 实例，登录/注入/播放各拿各的，cookie 落盘
    /// 与回读跨实例不一致表现为「存不住」每轮
    /// 重注入；缓存后全链共用一个库对象
    private static var cache: [String: WKWebsiteDataStore] = [:]
    private static let cacheLock = NSLock()

    static func store(for moduleId: String) -> WKWebsiteDataStore {
        cacheLock.lock()
        if let hit = cache[moduleId] {
            cacheLock.unlock()
            hit.proxyConfigurations = ProxySettings
                .webProxyConfigurations(moduleId: moduleId)
            return hit
        }
        cacheLock.unlock()
        let digest = SHA256.hash(
            data: Data("lvguo-webstore-\(moduleId)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]))
        let store = WKWebsiteDataStore(
            forIdentifier: uuid)
        // WebView 代理（181 合并核验）：登录/网页
        // 播放共用本库，挂该模块生效的代理配置；
        // 无条件赋值清旧配置，manual 挂代理、
        // auto/direct 空数组跟系统（WKWebView 不吃 URLSession 代理）
        store.proxyConfigurations = ProxySettings
            .webProxyConfigurations(moduleId: moduleId)
        cacheLock.lock()
        cache[moduleId] = store
        cacheLock.unlock()
        return store
    }

    /// 退出登录整库清空（cookie/缓存/本地存储全清）。
    /// 只许单账号源/卸载用：多账号源三平台共用一个
    /// 模块库，退一家走 clear(moduleId:cookieDomains:)
    /// 只清本平台，整库清会把另两家一起踢掉
    static func clear(moduleId: String) {
        let store = store(for: moduleId)
        store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {}
    }

    /// 按平台退出只清本平台（cookie 隔离）：只删
    /// 域名命中 cookieDomains（等于/子域）的
    /// cookie 与同域网站数据记录，另两家会话不动。
    /// cookieDomains 为空不猜、不整库清（宁可留
    /// 会话也不能误踢其他平台），调用方须传本
    /// 平台声明域名
    static func clear(
        moduleId: String, cookieDomains: [String]
    ) {
        let normalized = cookieDomains.map {
            $0.lowercased().trimmingCharacters(
                in: CharacterSet(charactersIn: "."))
        }.filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return }
        func inScope(_ domain: String) -> Bool {
            let domain = domain.lowercased()
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            return normalized.contains {
                domain == $0
                    || domain.hasSuffix("." + $0)
            }
        }
        let store = store(for: moduleId)
        Task { @MainActor in
            for cookie in await store.httpCookieStore
                .allCookies()
            where inScope(cookie.domain) {
                await store.httpCookieStore
                    .deleteCookie(cookie)
            }
            let records = await store.dataRecords(
                ofTypes: WKWebsiteDataStore
                    .allWebsiteDataTypes())
            let mine = records.filter {
                inScope($0.displayName)
            }
            if !mine.isEmpty {
                await store.removeData(
                    ofTypes: WKWebsiteDataStore
                        .allWebsiteDataTypes(),
                    for: mine)
            }
        }
    }
}

/// preloadUrls 预连接：只对 origin 做 TLS 握手预热
/// （暖 DNS/路由），不发 HTTP、不带 cookie、不打
/// 业务接口；WKWebView 不复用这条连接，收益以
/// DNS 缓存为主，失败静默
enum WebPreconnect {
    private static let lock = NSLock()
    private static var active: [String: NWConnection] = [:]
    private static var warmedAt: [String: Date] = [:]

    static func warm(urls: [String]) {
        // 229 先按主机去重再截断、上限 6：旧版
        // 先砍到 3 条再在循环里去重，preloadUrls
        // 和主路线同主机时名额白白浪费，真正慢
        // 的取流/静态域排不上
        var seenHosts = Set<String>()
        let unique = urls.filter { raw in
            guard let host = URL(string: raw)?
                .host?.lowercased(),
                  !host.isEmpty else { return false }
            return seenHosts.insert(host).inserted
        }
        for raw in unique.prefix(6) {
            guard let url = URL(string: raw),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty
            else { continue }
            let key = host.lowercased()
            let connection = NWConnection(
                host: NWEndpoint.Host(host),
                port: 443, using: .tls)
            // 原子占位 + 90 秒去重：每集重做 TLS
            // 握手观感接近探活，不做
            lock.lock()
            let fresh = warmedAt[key].map {
                Date().timeIntervalSince($0) < 90
            } ?? false
            if active[key] != nil || fresh {
                lock.unlock()
                continue
            }
            active[key] = connection
            warmedAt[key] = Date()
            lock.unlock()
            let queue = DispatchQueue.global(
                qos: .utility)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready, .failed, .cancelled:
                    connection.cancel()
                    WebPreconnect.lock.lock()
                    WebPreconnect.active[key] = nil
                    WebPreconnect.lock.unlock()
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) {
                connection.cancel()
            }
        }
    }
}
