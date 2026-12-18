import Foundation
import Security

/// 绿果自有同步本机层（185 删无用代码）：正式
/// 客户端在 OwnAccount.swift（记录式 /auth +
/// /sync/push|pull）。本文件只留仍在用的三件：
/// 删除墓碑表（OwnSyncTombstone/OwnSyncState）、
/// 令牌 Keychain（OwnSyncKeychain）、删历史记
/// 墓碑入口（OwnSyncCoordinator.noteDeleted）。
/// 旧快照式传输契约（/snapshot）与定版服务不
/// 兼容且从未接线，已整层删除，防误改错层。
/// 墓碑只含 dramaId/时间/归属账号，不含源
/// cookie/令牌；令牌只进 Keychain。

/// 删除墓碑：本机删历史/清源时记一条，同步到其他
/// 设备后按时间判定删除——没有墓碑，删除会被另一台
/// 设备的旧条目“复活”。收藏取消不走墓碑：收藏标记
/// 在条目内，setFavorite 已更新 updatedAt，LWW 自然
/// 覆盖。
struct OwnSyncTombstone: Equatable {
    var dramaId: String
    var deletedAt: Date
    /// 归属绿果账号（182 换号隔离）：删除时
    /// 的账号（含退出后保留的用户名）；空=
    /// 从未登录，首次登录归入。只推给归属
    /// 账号，上个账号的删除不串到新账号
    var account: String = ""

    func toJSON() -> [String: Any] {
        [
            "dramaId": dramaId,
            "deletedAt": AppData.isoString(deletedAt),
            "account": account,
        ]
    }

    static func fromJSON(_ dict: [String: Any]) -> OwnSyncTombstone? {
        let dramaId = JSON.dictString(dict["dramaId"])
        guard !dramaId.isEmpty,
              let deletedAt = AppData.parseISODate(dict["deletedAt"])
        else { return nil }
        return OwnSyncTombstone(
            // 墓碑键归一（193）：旧 triple 墓碑
            // 与新源条目同键，删除不复活不误杀
            dramaId: ModuleManifest
                .canonicalDramaId(dramaId),
            deletedAt: deletedAt,
            account: JSON.dictString(dict["account"]))
    }
}

// MARK: - 本机状态（own-sync.json）

/// 自有同步本机状态：固定 deviceId + 删除墓碑。
/// deviceId 首次生成后固定不轮换。
struct OwnSyncState {
    static let maxTombstones = 3000
    static let tombstoneRetention: TimeInterval =
        180 * 24 * 3600
    var deviceId: String = UUID().uuidString
    var tombstones: [OwnSyncTombstone] = []

    static let fileName = "own-sync.json"

    static func load(dataDirectory: URL) -> OwnSyncState {
        let file = dataDirectory.appendingPathComponent(fileName)
        guard let dict = AppData.readJSONDictionary(file) else {
            return OwnSyncState()
        }
        var state = OwnSyncState()
        let deviceId = JSON.dictString(dict["deviceId"])
        if !deviceId.isEmpty { state.deviceId = deviceId }
        let rows = dict["tombstones"] as? [Any] ?? []
        state.tombstones = rows.compactMap {
            ($0 as? [String: Any]).flatMap(OwnSyncTombstone.fromJSON)
        }
        return state
    }

    func save(dataDirectory: URL) {
        let dict: [String: Any] = [
            "deviceId": deviceId,
            "tombstones": tombstones.map { $0.toJSON() },
        ]
        AppData.writeJSON(
            dict,
            to: dataDirectory.appendingPathComponent(Self.fileName)
        )
    }

    /// 批量记墓碑：字典合并一次完成（按源清空
    /// 可一次删上千条，逐条 removeAll 是 O(n²)），
    /// 调用方一次落盘
    mutating func recordTombstones(
        dramaIds: [String], at date: Date = Date(),
        account: String = ""
    ) {
        let ids = Set(dramaIds.filter { !$0.isEmpty }
            .map { ModuleManifest.canonicalDramaId($0) })
        guard !ids.isEmpty else { return }
        var byId = Dictionary(
            tombstones.map {
                (ModuleManifest.canonicalDramaId(
                    $0.dramaId), $0)
            },
            uniquingKeysWith: { first, _ in first })
        for dramaId in ids {
            if let old = byId[dramaId],
               old.deletedAt >= date { continue }
            byId[dramaId] = OwnSyncTombstone(
                dramaId: dramaId, deletedAt: date,
                account: account)
        }
        // 墓碑 180 天回收（182）：过期墓碑不再
        // 全量重推，表只涨不缩问题封口
        let cutoff = date.addingTimeInterval(
            -Self.tombstoneRetention)
        tombstones = byId.values
            .filter { $0.deletedAt >= cutoff }
            .sorted { $0.deletedAt > $1.deletedAt }
            .prefix(Self.maxTombstones)
            .map { $0 }
    }
}


// MARK: - 令牌（Keychain，独立 service）

/// 自有同步令牌存取：与日记令牌分开 service，互不
/// 影响。最小实现同 DiaryUploadKeychain 口径（写后
/// 回读校验由调用方做，AfterFirstUnlock 供后台同步）。
enum OwnSyncKeychain {
    private static let service = "com.lvguo.video.own-sync"
    private static let account = "sync-token"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func readToken() -> String {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    @discardableResult
    static func writeToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        // 清空必须确认真删掉（删失败还报成功，退出
        // 登录后 reload 会把登录状态“复活”）
        guard !trimmed.isEmpty else {
            let deleteStatus = SecItemDelete(
                baseQuery as CFDictionary)
            return deleteStatus == errSecSuccess
                || deleteStatus == errSecItemNotFound
        }
        guard let data = trimmed.data(using: .utf8) else { return false }
        // 原子更新（181）：先删后加时加失败令牌就
        // 没了；ThisDeviceOnly 不进 iCloud 同步
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String:
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return readToken() == trimmed
        }
        guard updateStatus == errSecItemNotFound else {
            return false
        }
        var insert = baseQuery
        for (key, value) in attributes { insert[key] = value }
        guard SecItemAdd(
            insert as CFDictionary, nil) == errSecSuccess
        else { return false }
        return readToken() == trimmed
    }
}


// MARK: - 记墓碑入口

/// 本机删除历史时记墓碑：只落本机 own-sync.json，
/// 不联网；推送由 OwnAccount 总账本同步带走。
@MainActor
final class OwnSyncCoordinator {
    static let shared = OwnSyncCoordinator()
    private init() {}

    func noteDeleted(
        dramaIds: [String],
        dataDirectory: URL? = nil
    ) {
        guard !dramaIds.isEmpty else { return }
        let directory = dataDirectory ?? AppData.directory
        var state = OwnSyncState.load(
            dataDirectory: directory)
        state.recordTombstones(
            dramaIds: dramaIds,
            account: OwnAccountStore.shared.state.username)
        state.save(dataDirectory: directory)
    }
}
