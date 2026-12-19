import Foundation

/// 加密封面契约（216）：有些源的官方图床只下发
/// AES-128-CBC 密文，官方网页靠自己公开下发的
/// 脚本在浏览器里解密才显示；宿主封面加载器把
/// 密文字节直接喂图片解码器只会整片灰格。源在
/// manifest.coverCrypto 里声明官方公开协议
/// （algorithm/padding/key/iv/hosts，协议值不是
/// 账号凭证），宿主按图片域注册，CoverLoader
/// 下载后先试原数据解码、失败再按协议解密。
/// 通用机制，宿主不写任何源专属逻辑
struct CoverCryptoProtocol: Equatable {
    var algorithm: String = ""
    var padding: String = ""
    var key: String = ""
    var iv: String = ""
    var hosts: [String] = []

    /// 只认宿主真支持的组合；声明了别的算法就
    /// 当没声明，封面走原有失败处理，不硬解
    var isSupported: Bool {
        algorithm.lowercased() == "aes-128-cbc"
            && padding.lowercased() == "pkcs7"
            && key.utf8.count == 16
            && iv.utf8.count == 16
            && !hosts.isEmpty
    }

    static func parse(_ value: Any?) -> CoverCryptoProtocol? {
        guard let dict = value as? [String: Any] else {
            return nil
        }
        var proto = CoverCryptoProtocol()
        proto.algorithm = JSON.dictString(dict["algorithm"])
        proto.padding = JSON.dictString(dict["padding"])
        proto.key = JSON.dictString(dict["key"])
        proto.iv = JSON.dictString(dict["iv"])
        proto.hosts = Array(
            JSON.dictStringArray(dict["hosts"]).prefix(32)
        ).map {
            $0.lowercased().trimmingCharacters(
                in: CharacterSet(charactersIn: "."))
        }.filter { !$0.isEmpty }
        return proto.isSupported ? proto : nil
    }

    /// AES-128-CBC 解密并剥 PKCS7 填充：底层复用
    /// 模块桥的无填充 CBC，填充校验在这里做——
    /// 最后一字节是填充长且整段填充同值才认，
    /// 明文图误入这条路多半在这里被拒，不会把
    /// 好图解成垃圾还落盘
    func decrypt(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count % 16 == 0 else {
            return nil
        }
        guard let plain = try? CryptoUtils.aesCbc(
            key: Data(key.utf8), iv: Data(iv.utf8),
            data: data, encrypt: false
        ), let pad = plain.last else {
            return nil
        }
        let padCount = Int(pad)
        guard padCount >= 1, padCount <= 16,
              plain.count > padCount,
              plain.suffix(padCount)
                .allSatisfy({ $0 == pad }) else {
            return nil
        }
        return plain.dropLast(padCount)
    }
}

/// 加密封面注册表：图片域→协议（ModuleStore
/// reload 后以启用中模块整表刷新，更新/卸载/
/// 停用都经 reload，注册表不会留旧协议），外加
/// 条目级封面回退登记（DramaItem.parse 时记
/// 候选地址→原图地址，CoverLoader 拉不到候选
/// 时回退一次，不必把回退字段穿过十几处视图）
enum CoverCryptoRegistry {
    private static let lock = NSLock()
    private static var byHost: [String: CoverCryptoProtocol] = [:]
    /// 回退登记有界：列表翻页会源源不断登记，
    /// 超限整表清空重记（当前页条目随后会重新
    /// parse 登记），不无界涨内存
    private static var fallbacks: [String: String] = [:]
    private static let fallbackLimit = 2048

    static func refresh(_ protocols: [CoverCryptoProtocol]) {
        var table: [String: CoverCryptoProtocol] = [:]
        for proto in protocols {
            for host in proto.hosts where table[host] == nil {
                table[host] = proto
            }
        }
        lock.lock()
        byHost = table
        lock.unlock()
    }

    /// parse 时的兜底登记（商店未就绪先解析到
    /// 清单时封面也能解）；reload 整表刷新为准
    static func register(_ proto: CoverCryptoProtocol) {
        lock.lock()
        for host in proto.hosts {
            byHost[host] = proto
        }
        lock.unlock()
    }

    static func protocolFor(host: String?) -> CoverCryptoProtocol? {
        guard let host = host?.lowercased(), !host.isEmpty
        else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let exact = byHost[host] { return exact }
        // 声明父域时子域同认（图床常分片子域）
        for (declared, proto) in byHost
        where host.hasSuffix("." + declared) {
            return proto
        }
        return nil
    }

    static func registerFallback(cover: String, fallback: String) {
        let cover = cover.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let fallback = fallback.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !cover.isEmpty, !fallback.isEmpty,
              cover != fallback else { return }
        // 键用规整后地址：CoverLoader 拿到的是
        // CoverURL.make 的结果（http 升 https 等）
        let cover = CoverURL.make(cover)?.absoluteString
            ?? cover
        lock.lock()
        if fallbacks.count >= fallbackLimit,
           fallbacks[cover] == nil {
            fallbacks.removeAll()
        }
        fallbacks[cover] = fallback
        lock.unlock()
    }

    static func fallback(for url: URL) -> URL? {
        lock.lock()
        let text = fallbacks[url.absoluteString]
        lock.unlock()
        guard let text else { return nil }
        return CoverURL.make(text)
    }
}

/// 封面失败低频日记（216）：以前 CoverLoader
/// 压根不记日志，整片灰格只能靠猜。按 host
/// 聚合计数，首败立刻记一条，之后同一 host
/// 五分钟最多再记一条并带上期间累计失败数——
/// 一页 28 张封面全挂也只占一两行
enum CoverFailureDiary {
    private static let lock = NSLock()
    private static var lastLoggedAt: [String: Date] = [:]
    private static var pendingCounts: [String: Int] = [:]

    static func note(
        host: String, status: Int?, bytes: Int,
        decrypted: Bool
    ) {
        let host = host.isEmpty ? "?" : host
        lock.lock()
        let now = Date()
        let count = (pendingCounts[host] ?? 0) + 1
        let last = lastLoggedAt[host]
        let shouldLog = last == nil
            || now.timeIntervalSince(last ?? .distantPast) > 300
        if shouldLog {
            lastLoggedAt[host] = now
            pendingCounts[host] = 0
        } else {
            pendingCounts[host] = count
        }
        lock.unlock()
        guard shouldLog else { return }
        let statusText = status.map(String.init) ?? "无响应"
        DiaryStore.shared.add(
            "封面加载失败：\(host) 状态 \(statusText)"
                + " 字节 \(bytes)"
                + " 解密尝试 \(decrypted ? "有" : "无")"
                + " 累计 \(count) 张")
    }
}
