import Foundation
import CryptoKit
import Security
import WebKit

/// 三端会话同步宿主通用层（源契约 HOST-SESSION-
/// SYNC，triple 1.1.0 起）：宿主只提供通用接口——
/// 独立随机同步密钥的加密存取、跟着绿果账号走的
/// 密文同步通道、import 采纳后注入 cookie。不写
/// 任何源/平台专属逻辑：登录证据、冲突裁决、墓
/// 碑、失效、身份采纳全在源里（exportSession/
/// importSession），宿主不判断谁新谁旧、不解析
/// cookie 业务含义、不决定是否已登录。
///
/// 安全口径：同步密钥为独立随机 32 字节，只进
/// Keychain（按绿果账号分开存），绝不由绿果密码
/// 派生（管理员可重置密码，派生等于没加密）、不
/// 进源、不进服务端明文。export 记录整体 JSON 用
/// AES-256-GCM 加密进信封 ciphertext，信封外只露
/// version/updatedAt 供服务端防旧覆盖。cookie 只
/// 存在于内存与密文里，绝不进日记/日志/明文文
/// 件；日记只记模块/平台/条数/结果。退出/失效
/// 走 PUT 墓碑密文，绝不 DELETE（真删无墓碑，旧
/// 端会把已退出会话重新 PUT 复活）。未登录绿果
/// 账号时不推不拉。同步失败保留本地会话，不清登
/// 录、不重试轰炸，下次启动/回前台再拉。
@MainActor
final class SessionSyncCoordinator {
    static let shared = SessionSyncCoordinator()
    private init() {}

    /// 模块枚举入口（App 启动时登记弱引用）：拉取
    /// 时找声明了 sessionSync 能力的已装模块
    private nonisolated(unsafe) weak var moduleStore: ModuleStore?
    private var inFlight = false
    private var lastPullAt: Date = .distantPast
    /// 已处理过的远端信封 updatedAt（模块:平台）：
    /// 同一信封不反复 import；解密失败不记账，密
    /// 钥配对到位后下次还能拉
    private var seenUpdatedAt: [String: Int64] {
        get {
            let raw = UserDefaults.standard
                .dictionary(forKey: "sessionSyncSeen") ?? [:]
            return raw.compactMapValues {
                ($0 as? NSNumber)?.int64Value
            }
        }
        set {
            UserDefaults.standard.set(
                newValue.mapValues { NSNumber(value: $0) },
                forKey: "sessionSyncSeen")
        }
    }

    nonisolated func register(moduleStore: ModuleStore) {
        self.moduleStore = moduleStore
    }

    // MARK: - 导出推送（登录/退出/失效后）

    /// 源回 shouldExport 后调用：exportSession →
    /// 逐条加密 → PUT 各平台信封。409=服务端已有
    /// 更新，改走拉取 import，不强推
    nonisolated func exportAndPush(provider: ModuleProvider) {
        guard provider.manifest.hasSessionSync else { return }
        Task { @MainActor in
            guard OwnAccountStore.shared.isLoggedIn
            else { return }
            await self.exportAndPushNow(provider: provider)
        }
    }

    private func exportAndPushNow(
        provider: ModuleProvider
    ) async {
        let manifest = provider.manifest
        guard let raw = await provider.accountEntry(
            action: manifest.sessionSyncExportAction,
            timeout: 20),
            let dict = Self.unwrap(raw),
            let records = dict["records"] as? [[String: Any]],
            !records.isEmpty else {
            DiaryStore.shared.add(
                "会话同步导出：模块 \(manifest.id) 无可导出记录")
            return
        }
        var pushed = 0
        var stale = 0
        for record in records {
            let platform = JSON.dictString(record["platform"])
            guard !platform.isEmpty,
                  let envelope = encrypt(
                      record: record, moduleId: manifest.id,
                      platform: platform) else { continue }
            let status = await put(
                platform: platform, envelope: envelope)
            if status == 200 {
                pushed += 1
                var seen = seenUpdatedAt
                seen["\(manifest.id):\(platform)"] =
                    JSON.dictInt64(record["updatedAt"])
                seenUpdatedAt = seen
            } else if status == 409 {
                stale += 1
            }
        }
        DiaryStore.shared.add(
            "会话同步推送：模块 \(manifest.id) 记录 \(records.count) 条，成功 \(pushed) 条，服务端已有更新 \(stale) 条")
        if stale > 0 {
            await pullNow(force: true)
        }
    }

    // MARK: - 拉取导入（启动/回前台/绿果登录后）

    nonisolated func pullAll(force: Bool = false) {
        Task { @MainActor in
            await self.pullNow(force: force)
        }
    }

    private func pullNow(force: Bool) async {
        guard OwnAccountStore.shared.isLoggedIn,
              !inFlight else { return }
        if !force,
           Date().timeIntervalSince(lastPullAt) < 60 {
            return
        }
        guard let moduleStore else { return }
        let providers = moduleStore.modules.compactMap {
            module -> ModuleProvider? in
            guard module.enabled,
                  module.manifest?.hasSessionSync == true
            else { return nil }
            return moduleStore.provider(for: module.id)
        }
        guard !providers.isEmpty else { return }
        inFlight = true
        lastPullAt = Date()
        defer { inFlight = false }
        guard let list = await get(path: "sessions"),
              let metas = list["sessions"] as? [[String: Any]],
              !metas.isEmpty else { return }
        var appliedTotal = 0
        for meta in metas {
            let platform = JSON.dictString(meta["platform"])
            let updatedAt = JSON.dictInt64(meta["updatedAt"])
            guard !platform.isEmpty else { continue }
            for provider in providers {
                let seenKey =
                    "\(provider.manifest.id):\(platform)"
                if updatedAt > 0,
                   updatedAt <= (seenUpdatedAt[seenKey] ?? 0) {
                    continue
                }
                guard let blob = await get(
                    path: "sessions/\(platform)"),
                    let record = decrypt(
                        blob: blob,
                        moduleId: provider.manifest.id,
                        platform: platform) else {
                    // 解密失败（密钥未配对/信封损坏）：
                    // 保留本地会话，不记账、不清登录
                    DiaryStore.shared.add(
                        "会话同步拉取：模块 \(provider.manifest.id) 平台 \(platform) 密文解不开，已保留本地会话")
                    continue
                }
                let applied = await importRecord(
                    record, provider: provider,
                    platform: platform)
                if applied { appliedTotal += 1 }
                var seen = seenUpdatedAt
                seen[seenKey] = max(
                    updatedAt,
                    JSON.dictInt64(record["updatedAt"]))
                seenUpdatedAt = seen
            }
        }
        if appliedTotal > 0 {
            DiaryStore.shared.add(
                "会话同步拉取：采纳 \(appliedTotal) 条")
        }
    }

    /// 解密后原样交源 importSession，裁决全在源；
    /// 采纳后宿主只做通用动作：active 注入 cookie
    /// 到模块网页库，墓碑/失效清该平台域名 cookie
    private func importRecord(
        _ record: [String: Any],
        provider: ModuleProvider, platform: String
    ) async -> Bool {
        let manifest = provider.manifest
        guard let raw = await provider.accountEntry(
            action: manifest.sessionSyncImportAction,
            payload: ["records": [record]], timeout: 20),
            let dict = Self.unwrap(raw),
            let results = dict["results"] as? [[String: Any]],
            let result = results.first(where: {
                JSON.dictString($0["platform"]) == platform
            }) ?? results.first,
            JSON.dictBool(result["applied"]) else {
            return false
        }
        ModuleProvider.invalidateAccountProfileCache(
            moduleId: manifest.id)
        let state = JSON.dictString(record["state"])
        let domains = cookieDomains(
            provider: provider, platform: platform)
        if state == "active" {
            await injectCookies(
                header: JSON.dictString(record["cookie"]),
                domains: domains,
                expiresMs: JSON.dictInt64(
                    record["cookieExpiresAt"]),
                moduleId: manifest.id)
        } else {
            await clearCookies(
                domains: domains, moduleId: manifest.id)
        }
        DiaryStore.shared.add(
            "会话同步导入：模块 \(manifest.id) 平台 \(platform) 已采纳（\(state)）")
        return true
    }

    /// 平台 cookie 域名只认源声明（manifest 槽位）；
    /// 宿主不写平台域名表。没声明就不注入/不清，
    /// 日记明说，不借别的路探
    private func cookieDomains(
        provider: ModuleProvider, platform: String
    ) -> [String] {
        provider.manifest.accountSlots
            .first(where: { $0.id == platform })?
            .cookieDomains ?? []
    }

    private func injectCookies(
        header: String, domains: [String],
        expiresMs: Int64, moduleId: String
    ) async {
        guard !header.isEmpty, let domain = domains.first
        else {
            DiaryStore.shared.add(
                "会话同步注入：模块 \(moduleId) 无 cookie 或未声明域名，未注入网页库")
            return
        }
        let store = ModuleWebDataStore.store(
            for: moduleId).httpCookieStore
        var count = 0
        for pair in header.split(separator: ";") {
            let parts = pair.split(
                separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(
                in: .whitespaces)
            let value = parts[1].trimmingCharacters(
                in: .whitespaces)
            guard !name.isEmpty else { continue }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: "." + domain,
                .path: "/",
                .secure: "TRUE",
            ]
            if expiresMs > 0 {
                properties[.expires] = Date(
                    timeIntervalSince1970:
                        Double(expiresMs) / 1000)
            }
            if let cookie = HTTPCookie(
                properties: properties) {
                await store.setCookie(cookie)
                count += 1
            }
        }
        DiaryStore.shared.add(
            "会话同步注入：模块 \(moduleId) 已注入 cookie \(count) 条到网页库")
    }

    private func clearCookies(
        domains: [String], moduleId: String
    ) async {
        guard !domains.isEmpty else { return }
        let store = ModuleWebDataStore.store(
            for: moduleId).httpCookieStore
        let normalized = domains.map {
            $0.lowercased().trimmingCharacters(
                in: CharacterSet(charactersIn: "."))
        }
        for cookie in await store.allCookies() {
            let domain = cookie.domain.lowercased()
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            if normalized.contains(where: {
                domain == $0 || domain.hasSuffix("." + $0)
            }) {
                await store.deleteCookie(cookie)
            }
        }
    }

    // MARK: - 加密信封（独立随机同步密钥）

    private func encrypt(
        record: [String: Any], moduleId: String,
        platform: String
    ) -> [String: Any]? {
        guard let key = syncKey(),
              let plain = try? JSONSerialization.data(
                  withJSONObject: record,
                  options: [.sortedKeys]),
              let sealed = try? AES.GCM.seal(
                  plain, using: key,
                  authenticating: aad(
                      moduleId: moduleId, platform: platform))
        else { return nil }
        let ciphertext = (sealed.ciphertext + sealed.tag)
            .base64EncodedString()
        // 服务端密文上限 256KB，超了不推不截断
        guard ciphertext.utf8.count <= 262_144 else {
            DiaryStore.shared.add(
                "会话同步推送：模块 \(moduleId) 平台 \(platform) 密文超上限，未推送")
            return nil
        }
        return [
            "ciphertext": ciphertext,
            "nonce": sealed.nonce.withUnsafeBytes {
                Data($0)
            }.base64EncodedString(),
            "alg": "AES-256-GCM;key=\(keyFingerprint(key))",
            "version": JSON.dictInt64(
                record["sessionVersion"]),
            "updatedAt": JSON.dictInt64(record["updatedAt"]),
        ]
    }

    private func decrypt(
        blob: [String: Any], moduleId: String,
        platform: String
    ) -> [String: Any]? {
        guard let key = syncKey(),
              let nonceData = Data(base64Encoded:
                  JSON.dictString(blob["nonce"])),
              let sealedData = Data(base64Encoded:
                  JSON.dictString(blob["ciphertext"])),
              sealedData.count > 16,
              let nonce = try? AES.GCM.Nonce(data: nonceData)
        else { return nil }
        let box = try? AES.GCM.SealedBox(
            nonce: nonce,
            ciphertext: sealedData.dropLast(16),
            tag: sealedData.suffix(16))
        guard let box,
              let plain = try? AES.GCM.open(
                  box, using: key,
                  authenticating: aad(
                      moduleId: moduleId, platform: platform)),
              let record = (try? JSONSerialization.jsonObject(
                  with: plain)) as? [String: Any]
        else { return nil }
        return record
    }

    private func aad(moduleId: String, platform: String) -> Data {
        Data("lvguo-session-sync|v1|\(moduleId)|\(platform)"
            .utf8)
    }

    private func keyFingerprint(_ key: SymmetricKey) -> String {
        let digest = SHA256.hash(
            data: key.withUnsafeBytes { Data($0) })
        return digest.prefix(8)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 独立随机同步密钥：首次用时生成 32 字节存
    /// Keychain，按绿果账号分开（换账号不串钥）。
    /// 跨端分发走宿主通用配对（见残余说明），密钥
    /// 本身绝不进源/服务端/日记
    private func syncKey() -> SymmetricKey? {
        let username = OwnAccountStore.shared.state.username
        guard !username.isEmpty else { return nil }
        let account = "sync-key-v1:\(username)"
        if let data = KeychainData.read(account: account),
           data.count == 32 {
            return SymmetricKey(data: data)
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(
            kSecRandomDefault, bytes.count, &bytes)
            == errSecSuccess else { return nil }
        let data = Data(bytes)
        guard KeychainData.write(data, account: account)
        else { return nil }
        DiaryStore.shared.add(
            "会话同步：已生成独立随机同步密钥并存入钥匙串")
        return SymmetricKey(data: data)
    }

    // MARK: - 传输（绿果账号 token 鉴权，HTTPS）

    private func request(
        path: String, method: String,
        body: [String: Any]?
    ) async -> (status: Int, dict: [String: Any]) {
        guard let base = OwnAccountStore.shared.state
            .endpointURL else { return (0, [:]) }
        let baseText = base.absoluteString
            .trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: baseText + "/" + path)
        else { return (0, [:]) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let token = OwnSyncKeychain.readToken()
        guard !token.isEmpty else { return (401, [:]) }
        request.setValue(
            "Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue(
                "application/json",
                forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(
                withJSONObject: body, options: [.sortedKeys])
        }
        guard let (data, response) = try? await URLSession
            .shared.data(for: request),
            let http = response as? HTTPURLResponse
        else { return (0, [:]) }
        let dict = (try? JSONSerialization.jsonObject(
            with: data)) as? [String: Any] ?? [:]
        return (http.statusCode, dict)
    }

    private func put(
        platform: String, envelope: [String: Any]
    ) async -> Int {
        await request(
            path: "sessions/\(platform)", method: "PUT",
            body: envelope).status
    }

    private func get(path: String) async -> [String: Any]? {
        let result = await request(
            path: path, method: "GET", body: nil)
        return result.status == 200 ? result.dict : nil
    }

    private static func unwrap(_ raw: Any) -> [String: Any]? {
        let unwrapped = ModuleProvider
            .unwrapAccountEnvelope(raw)
        return unwrapped as? [String: Any]
    }
}

/// Keychain 通用数据存取（会话同步密钥用，与
/// OwnSyncKeychain 的 token 存取同服务不同账号）
enum KeychainData {
    private static let service = "com.lvguo.video.session-sync"

    static func read(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(
            query as CFDictionary, &item) == errSecSuccess
        else { return nil }
        return item as? Data
    }

    @discardableResult
    static func write(_ data: Data, account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var insert = base
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(
            insert as CFDictionary, nil) == errSecSuccess
    }
}
