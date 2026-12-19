import Foundation
import Security
import WebKit

/// 网页 cookie 保守去重（216，腾讯原页恒 400 的
/// 头号嫌疑是库越积越多）：源契约明说 required
/// 只是校验名单、注入要全部已存 cookie，所以
/// 这里绝不按名单删唯一名，只删两类浏览器本就
/// 不该多带的东西——已过期，和同名同值挂在多个
/// 域/路径上的重复副本（保留一份）。同名不同值
/// 一概不动，宿主判不了哪份是新的，猜错就是把
/// 真实登录态清没了。删前整组进钥匙串备份并回读
/// 校验，备份失败就不删；删后逐条核对受保护
/// cookie 的名+域+路径+值，少了或变了立刻从备份
/// 恢复。cookie 值只进钥匙串和内存，日记只记条数
enum WebCookieSlim {
    /// 受保护名：腾讯源 1.1.8 txSlimCookieHeader
    /// 的会话/设备名单 + vqq_ 前缀。源还没把这份
    /// 名单声明成宿主契约字段，所以它在这里只当
    /// 「删后必须逐条核对」的保护名单用，不当删除
    /// 白名单；名单过时也只会少核对几条，不会多删
    static let tencentProtectedNames: Set<String> = [
        "main_login", "uin", "skey", "p_uin", "p_skey",
        "pt2gguin", "ptcz", "ptisp", "ptui_loginuin",
        "guid", "video_guid", "tvfe_boss_uuid",
        "pgv_pvid", "pgv_info", "pgv_si",
        "_qpsvr_localtk", "vqq_vuserid",
        "vqq_access_token", "vqq_vusession",
        "vqq_openid", "vqq_appid", "vqq_vupay",
    ]

    static func isProtected(_ name: String) -> Bool {
        tencentProtectedNames.contains(name)
            || name.hasPrefix("vqq_")
    }

    /// 一条 cookie 的可恢复快照（只进钥匙串）
    struct Snapshot: Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var expiresMs: Double?
        var secure: Bool
        var httpOnly: Bool

        init(_ cookie: HTTPCookie) {
            name = cookie.name
            value = cookie.value
            domain = cookie.domain
            path = cookie.path.isEmpty ? "/" : cookie.path
            expiresMs = cookie.expiresDate.map {
                $0.timeIntervalSince1970 * 1000
            }
            secure = cookie.isSecure
            httpOnly = cookie.isHTTPOnly
        }

        var identity: String {
            name + "\u{1}" + domain.lowercased()
                + "\u{1}" + path
        }

        func makeCookie() -> HTTPCookie? {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: domain,
                .path: path,
            ]
            if let expiresMs {
                properties[.expires] = Date(
                    timeIntervalSince1970: expiresMs / 1000)
            }
            if secure { properties[.secure] = "TRUE" }
            return HTTPCookie(properties: properties)
        }
    }

    struct Plan {
        var deletions: [HTTPCookie] = []
        var expiredCount = 0
        var duplicateCount = 0
        /// 同名不同值、故意没碰的名数（日记留痕，
        /// 说明瘦身为什么没瘦更多）
        var conflictedNames = 0
    }

    /// 只规划删除，不动手：过期全删；同名同值多份
    /// 保留一份，保留口径取域最短（父域覆盖最广）、
    /// 路径最短、过期最晚的一份，余下算重复。同名
    /// 出现过不同值时这个名整组不动——哪怕其中有
    /// 同值副本也不碰，避免在身份不明时做选择
    static func plan(
        _ cookies: [HTTPCookie], now: Date = Date()
    ) -> Plan {
        var result = Plan()
        var live: [HTTPCookie] = []
        for cookie in cookies {
            if let expires = cookie.expiresDate,
               expires <= now {
                result.deletions.append(cookie)
                result.expiredCount += 1
            } else {
                live.append(cookie)
            }
        }
        let byName = Dictionary(grouping: live, by: \.name)
        for (_, group) in byName where group.count > 1 {
            let values = Set(group.map(\.value))
            guard values.count == 1 else {
                result.conflictedNames += 1
                continue
            }
            let sorted = group.sorted { a, b in
                let aDomain = a.domain.count
                let bDomain = b.domain.count
                if aDomain != bDomain { return aDomain < bDomain }
                if a.path.count != b.path.count {
                    return a.path.count < b.path.count
                }
                let aExp = a.expiresDate ?? .distantFuture
                let bExp = b.expiresDate ?? .distantFuture
                return aExp > bExp
            }
            for extra in sorted.dropFirst() {
                result.deletions.append(extra)
                result.duplicateCount += 1
            }
        }
        return result
    }

    // MARK: - 钥匙串备份（独立 service，不碰令牌条目）

    private static let service = "com.lvguo.video.cookie-slim-backup"

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// 写备份并回读逐字核对：钥匙串写失败或读回来
    /// 不一样都算没备份，调用方必须放弃删除
    static func saveBackup(
        _ snapshots: [Snapshot], account: String
    ) -> Bool {
        guard let data = try? JSONEncoder().encode(snapshots)
        else { return false }
        SecItemDelete(query(account) as CFDictionary)
        var attributes = query(account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil)
            == errSecSuccess else { return false }
        return loadBackup(account: account)?.count
            == snapshots.count
    }

    static func loadBackup(account: String) -> [Snapshot]? {
        var item = query(account)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(
            item as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(
            [Snapshot].self, from: data)
    }

    // MARK: - 请求实际会带哪些 cookie（400 证据）

    /// 按浏览器口径挑出这个 URL 真会带上的 cookie：
    /// 域精确或子域、路径前缀、没过期，https 才带
    /// secure。拿整棵域树的条数报数会虚高，网关拒
    /// 的是这一条请求的头，不是整个库
    static func cookiesSent(
        _ cookies: [HTTPCookie], to url: URL,
        now: Date = Date()
    ) -> [HTTPCookie] {
        guard let host = url.host?.lowercased() else { return [] }
        let path = url.path.isEmpty ? "/" : url.path
        let isHTTPS = url.scheme?.lowercased() == "https"
        return cookies.filter { cookie in
            if let expires = cookie.expiresDate,
               expires <= now { return false }
            if cookie.isSecure, !isHTTPS { return false }
            var domain = cookie.domain.lowercased()
            let hostOnly = !domain.hasPrefix(".")
            if domain.hasPrefix(".") { domain.removeFirst() }
            guard !domain.isEmpty else { return false }
            if hostOnly {
                guard host == domain else { return false }
            } else {
                guard host == domain
                    || host.hasSuffix("." + domain)
                else { return false }
            }
            let cookiePath = cookie.path.isEmpty
                ? "/" : cookie.path
            if path == cookiePath { return true }
            guard path.hasPrefix(cookiePath) else { return false }
            return cookiePath.hasSuffix("/")
                || path.dropFirst(cookiePath.count)
                    .hasPrefix("/")
        }
    }

    /// Cookie 头字节估算：名=值 加分隔符的 UTF-8
    /// 长度。只出一个数字，名和值都不外泄
    static func headerBytes(_ cookies: [HTTPCookie]) -> Int {
        guard !cookies.isEmpty else { return 0 }
        let pairs = cookies.reduce(0) { sum, cookie in
            sum + cookie.name.utf8.count + 1
                + cookie.value.utf8.count
        }
        return pairs + (cookies.count - 1) * 2
    }
}
