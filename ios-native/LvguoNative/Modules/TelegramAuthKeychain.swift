import Foundation
import Security

/// Telegram api_id / api_hash 与 TDLib 数据库加密 key 的
/// Keychain 存取（2.3.0 Phase 0+1）：新开服务名
/// com.lvguo.video.telegram，不复用日记上传那个服务
/// （com.lvguo.video.diary-upload）。
///
/// 纪律：api_id / api_hash 只进 Keychain，绝不进
/// UserDefaults / 设置 JSON / 日记 / 任何文件；验证码、
/// 二次验证密码不存，只在内存里过一下就丢；不硬编码
/// 进仓库（公开仓 GPLv3，硬编码等于公开）。
enum TelegramAuthKeychain {
    private static let service = "com.lvguo.video.telegram"
    private static let apiIdAccount = "api-id"
    private static let apiHashAccount = "api-hash"
    private static let encryptionKeyAccount = "db-encryption-key"

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func readData(account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return data
    }

    private static func readString(account: String) -> String {
        guard let data = readData(account: account),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    /// 先删后加（覆盖写）：SecItemAdd 在条目已存在
    /// 时报 errSecDuplicateItem，必须先清掉旧条目
    @discardableResult
    private static func write(account: String, data: Data) -> Bool {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
        var attributes = baseQuery(account: account)
        attributes[kSecValueData as String] = data
        // 锁屏后台也可读（与日记令牌同口径）：TDLib
        // 会话恢复可能发生在后台唤醒时
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    private static func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    // MARK: - api_id / api_hash

    static func readApiId() -> Int? {
        let text = readString(account: apiIdAccount)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return Int(text)
    }

    static func readApiHash() -> String {
        readString(account: apiHashAccount)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func hasCredentials() -> Bool {
        readApiId() != nil && !readApiHash().isEmpty
    }

    @discardableResult
    static func write(apiId: Int, apiHash: String) -> Bool {
        let hash = apiHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hash.isEmpty,
              let idData = "\(apiId)".data(using: .utf8),
              let hashData = hash.data(using: .utf8) else {
            return false
        }
        return write(account: apiIdAccount, data: idData)
            && write(account: apiHashAccount, data: hashData)
    }

    // MARK: - TDLib 数据库加密 key

    /// 读不到时返回 nil，调用方生成随机 key 后写回
    static func readEncryptionKey() -> Data? {
        readData(account: encryptionKeyAccount)
    }

    @discardableResult
    static func writeEncryptionKey(_ key: Data) -> Bool {
        write(account: encryptionKeyAccount, data: key)
    }

    /// 全量清除（本轮 UI 未调用：logOut 只清 TDLib
    /// 会话，api 凭据保留在钥匙串，下次登录不用重填；
    /// 本方法供将来「清除 Telegram 全部数据」入口用）
    static func clearAll() {
        delete(account: apiIdAccount)
        delete(account: apiHashAccount)
        delete(account: encryptionKeyAccount)
    }
}
