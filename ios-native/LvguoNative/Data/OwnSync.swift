import CryptoKit
import Foundation
import Security

/// 绿果自有同步（预备层）：与各源账号历史同步
/// （HistorySyncRunner / 模块 pushHistory）完全独立的
/// 宿主侧跨设备同步——同步的是本机历史表本身（全源
/// 条目 + 收藏标记 + 删除墓碑），不依赖任何源的账号
/// 体系，源没登录/没历史能力也能同步。
///
/// 当前状态：后端已定版为记录式服务（/auth +
/// /sync/push|pull，见 ~/workspace/lvguo-sync），
/// 正式客户端在 OwnAccount.swift + OwnAccountView
/// （我的页「绿果账号」）。本文件的快照式传输契约
/// （/snapshot）与定版服务不兼容，不要接线
/// OwnSyncCoordinator.syncNow；仍在用的只有
/// OwnSyncKeychain（令牌存取）与 OwnSyncState 的
/// 本机删除墓碑表（noteDeleted）。
///
/// 安全口径：快照只含历史条目字段（StationHistoryEntry
/// .toJSON），绝不含源 cookie、模块状态、设置、令牌；
/// 令牌只进 Keychain；端点只认 https；日记只记条数
/// 与修订号，不记标题/端点/令牌。

// MARK: - 快照契约（三端对齐）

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
            dramaId: dramaId, deletedAt: deletedAt,
            account: JSON.dictString(dict["account"]))
    }
}

/// 一次同步的完整快照（全量式：历史上限 1000 条，
/// 全量 JSON 约几百 KB，后端未定前不做增量协议；
/// revision/etag 已预留，后端支持增量时再演进）。
struct OwnSyncSnapshot {
    static let schemaVersion = 1
    // 与 HistoryStore.limit 同口径 3000：快照
    // 上限低于历史表会把多源条目同步截掉
    static let maxEntries = 3000
    static let maxTombstones = 3000
    /// 墓碑保留期：超过即丢弃（设备半年没上线时旧删
    /// 除可能复活，可接受；无限保留会让快照只涨不缩）
    static let tombstoneRetention: TimeInterval = 180 * 24 * 3600

    var deviceId: String
    var generatedAt: Date
    var entries: [StationHistoryEntry]
    var tombstones: [OwnSyncTombstone]

    func toJSON() -> [String: Any] {
        [
            "schemaVersion": Self.schemaVersion,
            "deviceId": deviceId,
            "generatedAt": AppData.isoString(generatedAt),
            // 标题兜底临时键不进快照（见合并处说明）
            "entries": entries
                .filter { !$0.resolvedSourceId.hasPrefix("title:") }
                .prefix(Self.maxEntries).map { $0.toJSON() },
            "tombstones": tombstones.prefix(Self.maxTombstones)
                .map { $0.toJSON() },
        ]
    }

    /// 解析远端快照：schema 不认/结构坏整体拒绝（不
    /// 半应用），单条坏只跳过该条。条数封顶防异常膨
    /// 胀冲爆本机历史表（与 ModuleHistorySync 同口径）。
    static func fromJSON(_ dict: [String: Any]) -> OwnSyncSnapshot? {
        guard JSON.dictInt(dict["schemaVersion"]) == schemaVersion
        else { return nil }
        let rows = dict["entries"] as? [Any] ?? []
        let entries = rows.prefix(maxEntries).compactMap {
            ($0 as? [String: Any]).flatMap(StationHistoryEntry.fromJSON)
        }
        let tombRows = dict["tombstones"] as? [Any] ?? []
        let tombstones = tombRows.prefix(maxTombstones).compactMap {
            ($0 as? [String: Any]).flatMap(OwnSyncTombstone.fromJSON)
        }
        return OwnSyncSnapshot(
            deviceId: JSON.dictString(dict["deviceId"]),
            generatedAt: AppData.parseISODate(dict["generatedAt"]) ?? Date(),
            entries: entries,
            tombstones: tombstones
        )
    }

    /// 内容指纹：推送前与上次已推指纹比对，没变不推
    /// （generatedAt/deviceId 不进指纹，只算条目+墓碑
    /// 的规范形）。条目按 dramaId 排序后序列化，保证
    /// 顺序差异不误判变化。
    var contentFingerprint: String {
        let entryRows = entries
            .sorted { $0.dramaId < $1.dramaId }
            .map { $0.toJSON() }
        let tombRows = tombstones
            .sorted { $0.dramaId < $1.dramaId }
            .map { $0.toJSON() }
        let payload: [String: Any] = [
            "entries": entryRows,
            "tombstones": tombRows,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload, options: [.sortedKeys]
        ) else { return "" }
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 合并（纯函数，可仿真核验）

enum OwnSyncMerge {
    struct Result {
        var entries: [StationHistoryEntry]
        var tombstones: [OwnSyncTombstone]
        /// 远端条目实际改变本机的条数（新增+更新）
        var appliedEntries: Int
        /// 墓碑实际删掉本机条目的条数
        var appliedDeletions: Int
    }

    /// LWW 合并：同 dramaId 取 updatedAt 新的一份；
    /// 墓碑 deletedAt 不旧于条目 updatedAt 时删除胜
    /// 出，条目更新则复活并丢弃该墓碑。收藏标记随条
    /// 目走（新条目的 favorite 即最终值，含取消收藏，
    /// 因 setFavorite 已 bump 时间）。结果按 updatedAt
    /// 倒序、封顶 maxEntries（收藏条目优先保留，防
    /// 截断把收藏挤掉——与 HistoryStore.capped 的保
    /// 护口径一致）。
    static func merge(
        local: [StationHistoryEntry],
        localTombstones: [OwnSyncTombstone],
        remote: OwnSyncSnapshot,
        now: Date = Date()
    ) -> Result {
        var byId: [String: StationHistoryEntry] = [:]
        for entry in local where !entry.dramaId.isEmpty {
            if let old = byId[entry.dramaId],
               old.updatedAt >= entry.updatedAt { continue }
            byId[entry.dramaId] = entry
        }
        var appliedEntries = 0
        for var entry in remote.entries where !entry.dramaId.isEmpty {
            // 标题兜底键（模块id:title:<标题>）是临时
            // 键：改名即换键、同名碰撞，不进跨设备同步
            guard !entry.resolvedSourceId.hasPrefix("title:")
            else { continue }
            entry.normalizeSourceId()
            // 自有同步条目 favorite 是明确值：标
            // favoriteFromModule 让后续 mergeSynced
            // 路径也认（本合并直接定值，此标记供
            // 调用方走 HistoryStore.mergeSynced 时用）
            entry.favoriteFromModule = true
            if let old = byId[entry.dramaId] {
                guard entry.updatedAt > old.updatedAt else { continue }
                // 远端空字段不冲本机（与 mergeSynced
                // 同口径：零进度收藏条目不盖进度）
                if entry.title.isEmpty { entry.title = old.title }
                if entry.coverURL.isEmpty { entry.coverURL = old.coverURL }
                if entry.videoId.isEmpty { entry.videoId = old.videoId }
                if entry.totalEpisodes <= 0 {
                    entry.totalEpisodes = old.totalEpisodes
                }
                if entry.position <= 0 { entry.position = old.position }
                if entry.duration <= 0 { entry.duration = old.duration }
            }
            guard !entry.title.isEmpty else { continue }
            byId[entry.dramaId] = entry
            appliedEntries += 1
        }
        // 墓碑合并：同 id 取 deletedAt 最新；过期丢弃
        var tombById: [String: OwnSyncTombstone] = [:]
        for tomb in localTombstones + remote.tombstones {
            guard now.timeIntervalSince(tomb.deletedAt)
                <= OwnSyncSnapshot.tombstoneRetention else { continue }
            if let old = tombById[tomb.dramaId],
               old.deletedAt >= tomb.deletedAt { continue }
            tombById[tomb.dramaId] = tomb
        }
        var appliedDeletions = 0
        for (dramaId, tomb) in tombById {
            guard let entry = byId[dramaId] else { continue }
            if tomb.deletedAt >= entry.updatedAt {
                byId.removeValue(forKey: dramaId)
                appliedDeletions += 1
            } else {
                // 条目比删除新：复活，墓碑作废
                tombById.removeValue(forKey: dramaId)
            }
        }
        let sorted = byId.values.sorted { $0.updatedAt > $1.updatedAt }
        let capped: [StationHistoryEntry]
        if sorted.count <= OwnSyncSnapshot.maxEntries {
            capped = sorted
        } else {
            let favorites = sorted.filter { $0.favorite }
            let rest = sorted.filter { !$0.favorite }
            let keptFavorites = Array(
                favorites.prefix(OwnSyncSnapshot.maxEntries)
            )
            let keptRest = Array(rest.prefix(
                max(OwnSyncSnapshot.maxEntries - keptFavorites.count, 0)
            ))
            capped = (keptFavorites + keptRest)
                .sorted { $0.updatedAt > $1.updatedAt }
        }
        return Result(
            entries: capped,
            tombstones: tombById.values
                .sorted { $0.deletedAt > $1.deletedAt },
            appliedEntries: appliedEntries,
            appliedDeletions: appliedDeletions
        )
    }
}

// MARK: - 本机状态（own-sync.json）

/// 自有同步本机状态：设备身份、开关、端点、墓碑、
/// 上次同步修订。令牌不在此文件（Keychain）。
/// 默认 enabled=false、endpoint=""：后端未定前整层
/// 零行为。deviceId 首次生成后固定（与源身份无关，
/// 不轮换——轮换会让后端把同一台设备认成新设备）。
struct OwnSyncState {
    var deviceId: String = UUID().uuidString
    var enabled: Bool = false
    var endpoint: String = ""
    var tombstones: [OwnSyncTombstone] = []
    var lastSyncAt: Date?
    var serverRevision: Int64 = 0
    var etag: String = ""
    var lastPushedFingerprint: String = ""

    static let fileName = "own-sync.json"

    static func load(dataDirectory: URL) -> OwnSyncState {
        let file = dataDirectory.appendingPathComponent(fileName)
        guard let dict = AppData.readJSONDictionary(file) else {
            return OwnSyncState()
        }
        var state = OwnSyncState()
        let deviceId = JSON.dictString(dict["deviceId"])
        if !deviceId.isEmpty { state.deviceId = deviceId }
        state.enabled = JSON.dictBool(dict["enabled"])
        state.endpoint = JSON.dictString(dict["endpoint"])
        let rows = dict["tombstones"] as? [Any] ?? []
        state.tombstones = rows.compactMap {
            ($0 as? [String: Any]).flatMap(OwnSyncTombstone.fromJSON)
        }
        state.lastSyncAt = AppData.parseISODate(dict["lastSyncAt"])
        state.serverRevision = JSON.dictInt64(dict["serverRevision"])
        state.etag = JSON.dictString(dict["etag"])
        state.lastPushedFingerprint =
            JSON.dictString(dict["lastPushedFingerprint"])
        return state
    }

    func save(dataDirectory: URL) {
        var dict: [String: Any] = [
            "deviceId": deviceId,
            "enabled": enabled,
            "endpoint": endpoint,
            "tombstones": tombstones.map { $0.toJSON() },
            "serverRevision": serverRevision,
            "etag": etag,
            "lastPushedFingerprint": lastPushedFingerprint,
        ]
        if let lastSyncAt {
            dict["lastSyncAt"] = AppData.isoString(lastSyncAt)
        }
        AppData.writeJSON(
            dict,
            to: dataDirectory.appendingPathComponent(Self.fileName)
        )
    }

    /// 端点可用判定：开关开 + https 端点。http 明文
    /// 一律不认（快照含观看历史，防中间人）。
    var isConfigured: Bool {
        guard enabled,
              let url = URL(string: endpoint),
              url.scheme?.lowercased() == "https",
              url.host != nil else { return false }
        return true
    }

    /// 记一条删除墓碑（同 id 只留最新，封顶防膨胀）。
    mutating func recordTombstone(dramaId: String, at date: Date = Date()) {
        recordTombstones(dramaIds: [dramaId], at: date)
    }

    /// 批量记墓碑：字典合并一次完成（按源清空
    /// 可一次删上千条，逐条 removeAll 是 O(n²)），
    /// 调用方一次落盘
    mutating func recordTombstones(
        dramaIds: [String], at date: Date = Date(),
        account: String = ""
    ) {
        let ids = Set(dramaIds.filter { !$0.isEmpty })
        guard !ids.isEmpty else { return }
        var byId = Dictionary(
            tombstones.map { ($0.dramaId, $0) },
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
            -OwnSyncSnapshot.tombstoneRetention)
        tombstones = byId.values
            .filter { $0.deletedAt >= cutoff }
            .sorted { $0.deletedAt > $1.deletedAt }
            .prefix(OwnSyncSnapshot.maxTombstones)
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

// MARK: - 传输契约

struct OwnSyncPullResult {
    /// nil = 服务端无变化（304 / revision 未变）
    var snapshot: OwnSyncSnapshot?
    var revision: Int64
    var etag: String
}

struct OwnSyncPushResult {
    var revision: Int64
    var etag: String
}

/// 后端传输契约：后端形态未定（自建服务 / 对象存储
/// / GitHub 私有仓皆可），宿主只认这三件事——按
/// revision 拉、带 baseRevision 推（乐观并发，冲突
/// 由调用方重拉再合并）、令牌走 Authorization。
/// 默认 HTTP 实现见 OwnSyncHTTPTransport，约定：
///   GET  {endpoint}/snapshot?since=<revision>
///        → 200 {revision, etag, snapshot:{...}}
///        → 304 无变化
///   PUT  {endpoint}/snapshot
///        body {baseRevision, snapshot:{...}}
///        → 200 {revision, etag}
///        → 409 冲突（baseRevision 过期）
protocol OwnSyncTransport {
    func pull(
        endpoint: URL, token: String,
        sinceRevision: Int64, etag: String
    ) async throws -> OwnSyncPullResult
    func push(
        endpoint: URL, token: String,
        snapshot: OwnSyncSnapshot, baseRevision: Int64
    ) async throws -> OwnSyncPushResult
}

enum OwnSyncError: Error, LocalizedError {
    case notConfigured
    case conflict
    case http(Int)
    case badPayload

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "自有同步未配置"
        case .conflict: return "同步冲突，需重新拉取合并"
        case .http(let code): return "同步服务返回 \(code)"
        case .badPayload: return "同步数据格式异常"
        }
    }
}

struct OwnSyncHTTPTransport: OwnSyncTransport {
    // 代理（181 合并核验）：每次请求按当前全局
    // 代理新建会话，旧版 .shared 绕过手动/直连
    private func makeSession() -> URLSession {
        ProxySettings.makeSession(ephemeral: true)
    }

    func pull(
        endpoint: URL, token: String,
        sinceRevision: Int64, etag: String
    ) async throws -> OwnSyncPullResult {
        var components = URLComponents(
            url: endpoint.appendingPathComponent("snapshot"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "since", value: "\(sinceRevision)"),
        ]
        guard let url = components?.url else {
            throw OwnSyncError.badPayload
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OwnSyncError.badPayload
        }
        if http.statusCode == 304 {
            return OwnSyncPullResult(
                snapshot: nil, revision: sinceRevision, etag: etag
            )
        }
        guard http.statusCode == 200 else {
            throw OwnSyncError.http(http.statusCode)
        }
        guard let dict = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any],
              let snapshotDict = dict["snapshot"] as? [String: Any],
              let snapshot = OwnSyncSnapshot.fromJSON(snapshotDict)
        else { throw OwnSyncError.badPayload }
        return OwnSyncPullResult(
            snapshot: snapshot,
            revision: JSON.dictInt64(dict["revision"]),
            etag: JSON.dictString(dict["etag"])
        )
    }

    func push(
        endpoint: URL, token: String,
        snapshot: OwnSyncSnapshot, baseRevision: Int64
    ) async throws -> OwnSyncPushResult {
        let url = endpoint.appendingPathComponent("snapshot")
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "baseRevision": baseRevision,
            "snapshot": snapshot.toJSON(),
        ]
        request.httpBody = try JSONSerialization.data(
            withJSONObject: body, options: [.sortedKeys]
        )
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OwnSyncError.badPayload
        }
        if http.statusCode == 409 { throw OwnSyncError.conflict }
        guard http.statusCode == 200 || http.statusCode == 201 else {
            throw OwnSyncError.http(http.statusCode)
        }
        let dict = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] ?? [:]
        return OwnSyncPushResult(
            revision: JSON.dictInt64(dict["revision"]),
            etag: JSON.dictString(dict["etag"])
        )
    }
}

// MARK: - 协调器（单飞，默认零行为）

/// 自有同步协调器：拉 → 合并 → 应用到 HistoryStore
/// → 内容变了才推。未配置（开关关/无 https 端点/
/// 无令牌）时 syncNow 直接返回 .notConfigured，不
/// 联网、不记日记刷屏。应用合并结果走 HistoryStore
/// 既有入口（mergeSynced + remove），不新开落盘路
/// 径，与源历史同步共用同一张历史表、LWW 口径一致，
/// 双写靠 updatedAt 收敛。
@MainActor
final class OwnSyncCoordinator {
    static let shared = OwnSyncCoordinator()

    enum Outcome: Equatable {
        case notConfigured
        case alreadyRunning
        case backingOff(retryAfter: TimeInterval)
        case upToDate
        case synced(applied: Int, deleted: Int, pushed: Bool)
        case failed(String)
    }

    private var historyStore: HistoryStore?
    private var dataDirectory: URL = AppData.directory
    private var transport: OwnSyncTransport = OwnSyncHTTPTransport()
    private var running = false
    /// 失败退避：连续失败指数退避（1 分钟起、
    /// 封顶 30 分钟），非手动触发退避窗内不联
    /// 网；手动 syncNow(manual: true) 可绕
    private var lastFailureAt: Date?
    private var consecutiveFailures = 0

    private init() {}

    /// App 装配处调用一次（后端启用时再接线；未接线
    /// 前 syncNow 恒 .notConfigured）。
    func configure(
        historyStore: HistoryStore,
        dataDirectory: URL = AppData.directory,
        transport: OwnSyncTransport = OwnSyncHTTPTransport()
    ) {
        self.historyStore = historyStore
        self.dataDirectory = dataDirectory
        self.transport = transport
    }

    /// 本机删除历史时记墓碑（历史页删除/按源清空的
    /// 调用点将来接这里；未启用同步时也记——启用那天
    /// 之前的删除才不会被其他设备复活。墓碑只落本机
    /// own-sync.json，不联网）。
    func noteDeleted(
        dramaIds: [String],
        dataDirectory: URL? = nil
    ) {
        guard !dramaIds.isEmpty else { return }
        let directory = dataDirectory ?? self.dataDirectory
        var state = OwnSyncState.load(
            dataDirectory: directory)
        // 批量合并 + 一次落盘；归属当前/最近
        // 绿果账号（182 换号隔离）
        state.recordTombstones(
            dramaIds: dramaIds,
            account: OwnAccountStore.shared.state.username)
        state.save(dataDirectory: directory)
    }

    @discardableResult
    func syncNow(manual: Bool = false) async -> Outcome {
        guard let historyStore else { return .notConfigured }
        if !manual, let lastFailureAt {
            let delay = min(
                1800.0,
                60.0 * pow(
                    2.0, Double(consecutiveFailures - 1)))
            let elapsed = Date()
                .timeIntervalSince(lastFailureAt)
            if elapsed < delay {
                return .backingOff(
                    retryAfter: delay - elapsed)
            }
        }
        var state = OwnSyncState.load(dataDirectory: dataDirectory)
        let token = OwnSyncKeychain.readToken()
        guard state.isConfigured, !token.isEmpty,
              let endpoint = URL(string: state.endpoint)
        else { return .notConfigured }
        guard !running else { return .alreadyRunning }
        running = true
        defer { running = false }
        do {
            let pulled = try await transport.pull(
                endpoint: endpoint, token: token,
                sinceRevision: state.serverRevision, etag: state.etag
            )
            var applied = 0
            var deleted = 0
            if let remote = pulled.snapshot {
                let merged = OwnSyncMerge.merge(
                    local: historyStore.entries,
                    localTombstones: state.tombstones,
                    remote: remote
                )
                applied = merged.appliedEntries
                deleted = merged.appliedDeletions
                // 应用：先删墓碑命中的，再并入合并结果
                // 中与本机不同的条目（mergeSynced 自带
                // LWW 与空字段保护，重复应用幂等）
                let mergedIds = Set(merged.entries.map { $0.dramaId })
                // 批量删除一次落盘；不重记墓碑
                // （远端墓碑时间不刷新，防误杀新编辑）
                let removedIds = Set(
                    historyStore.entries
                        .filter {
                            !mergedIds.contains($0.dramaId)
                        }
                        .map(\.dramaId))
                historyStore.removeMany(
                    dramaIds: removedIds,
                    recordTombstone: false)
                _ = historyStore.mergeSynced(merged.entries)
                state.tombstones = merged.tombstones
            }
            state.serverRevision = pulled.revision
            state.etag = pulled.etag
            // 推送前先落 state（合并后墓碑/修订/
            // etag）：推送中途进程被杀，下次不会拿
            // 旧修订重拉重合并出重复删除
            state.save(dataDirectory: dataDirectory)
            // 推：合并后的本机全量，内容没变不推
            let snapshot = OwnSyncSnapshot(
                deviceId: state.deviceId,
                generatedAt: Date(),
                entries: historyStore.entries,
                tombstones: state.tombstones
            )
            var pushed = false
            if snapshot.contentFingerprint != state.lastPushedFingerprint {
                let result = try await transport.push(
                    endpoint: endpoint, token: token,
                    snapshot: snapshot,
                    baseRevision: state.serverRevision
                )
                state.serverRevision = result.revision
                state.etag = result.etag
                state.lastPushedFingerprint = snapshot.contentFingerprint
                pushed = true
            }
            state.lastSyncAt = Date()
            state.save(dataDirectory: dataDirectory)
            lastFailureAt = nil
            consecutiveFailures = 0
            if applied == 0, deleted == 0, !pushed {
                return .upToDate
            }
            DiaryStore.shared.add(
                "自有同步：并入 \(applied) 条、删除 \(deleted) 条"
                    + "（推送\(pushed ? "已推" : "无变化")，"
                    + "修订 \(state.serverRevision)）"
            )
            return .synced(
                applied: applied, deleted: deleted, pushed: pushed
            )
        } catch {
            // 失败记账退避（见 lastFailureAt）；只记
            // 日记不弹窗，409 冲突同理（重拉合并在
            // 下一轮自然发生）
            lastFailureAt = Date()
            consecutiveFailures += 1
            DiaryStore.shared.add(
                "自有同步失败：\(error.localizedDescription)"
            )
            return .failed(error.localizedDescription)
        }
    }
}
