import Foundation
import Combine
import CommonCrypto
import CryptoKit
import Security

/// 三端会话同步宿主通用层（源契约 HOST-SESSION-
/// SYNC，旧多账号源 1.1.0 起）：宿主只提供通用接口——
/// 独立随机同步密钥的加密存取、跟着绿果账号走的
/// 密文同步通道、import 采纳后注入 cookie。不写
/// 任何源/平台专属逻辑：登录证据、冲突裁决、墓
/// 碑、失效、身份采纳全在源里（exportSession/
/// importSession），宿主不判断谁新谁旧、不解析
/// cookie 业务含义、不决定是否已登录。
///
/// 安全口径：同步密钥为独立随机 32 字节，只进
/// Keychain（按绿果账号分开存），不进源、不进服
/// 务端明文。跨端分发走服务端密钥信封（168，
/// 用户拍板）：绿果登录/注册时密码只在本机经
/// PBKDF2-HMAC-SHA256（60 万轮、随机盐）派生包
/// 裹密钥，把同步密钥 AES-256-GCM 加密后存服务
/// 端 /session-key，密码与同步密钥明文都不上送；
/// 其他端登录同一绿果账号拉信封本地解包即同密
/// 钥。管理员重置密码后旧信封解不开：本机还有
/// 同步密钥就用新密码重新包裹覆盖（会话密文不
/// 受影响），本机也没有就生成新密钥覆盖，旧会
/// 话密文随之作废、需重新登录多账号源。export 记录整体 JSON 用
/// AES-256-GCM 加密进信封 ciphertext，信封外只露
/// version/updatedAt 供服务端防旧覆盖。cookie 只
/// 存在于内存与密文里，绝不进日记/日志/明文文
/// 件；日记只记模块/平台/条数/结果。退出/失效
/// 走 PUT 墓碑密文，绝不 DELETE（真删无墓碑，旧
/// 端会把已退出会话重新 PUT 复活）。未登录绿果
/// 账号时不推不拉。同步失败保留本地会话，不清登
/// 录、不重试轰炸，下次启动/回前台再拉。
@MainActor
final class SessionSyncCoordinator: ObservableObject {
    /// 远端已有会话密文但本机密钥未与信封对齐
    /// （旧版已登录绿果账号、没用密码重新登录过）：
    /// UI 据此提示输入绿果密码对齐一次，之后自动免登
    @Published private(set) var needsKeyAlignment = false
    /// 导入成功递增（180）：界面据此刷新槽位
    @Published private(set) var importRevision = 0
    /// 同步异常提示（181）：401/连不上/信封不一致
    /// 不再只进日记，账号页/我的页据此明说
    @Published private(set) var syncNotice: String?
    /// 信封服务端核验缓存（181）：本机标记只是
    /// 自证，alignAndPull/拉取须定期向服务端核
    /// keyId；核过 10 分钟内不重复打
    private var serverVerifiedAt: [String: Date] = [:]
    /// 自动对齐核验节流（190）：本机有密钥但
    /// 对齐标记丢失时向服务端核 keyId，30 秒
    /// 内不重复打
    private var lastAutoAlignCheckAt: Date = .distantPast
    /// 导出推送节流（190）：#484 实证状态刷新
    /// 反复触发 export、409 又强制拉取，几秒
    /// 一循环刷服务端/日记。全 active 记录
    /// 20 秒内合并一轮，墓碑不节流
    private var lastExportAttemptAt: [String: Date] = [:]
    private var exportTrailingScheduled: Set<String> = []
    /// 409 触发拉取节流（190）：服务端已有更新
    /// 时 60 秒内只强制拉一次，不成环
    private var lastStalePullAt: Date = .distantPast

    /// 绿果账号切换/退出（181）：清节流与提示，
    /// 新账号立刻能拉，不被旧账号 60 秒节流挡，
    /// 待对齐态不串到新账号
    func noteAccountChanged() {
        lastPullAt = .distantPast
        needsKeyAlignment = false
        syncNotice = nil
        serverVerifiedAt = [:]
    }
    static let shared = SessionSyncCoordinator()
    private init() {}

    /// 模块枚举入口（App 启动时登记弱引用）：拉取
    /// 时找声明了 sessionSync 能力的已装模块
    private nonisolated(unsafe) weak var moduleStore: ModuleStore?
    private var inFlight = false
    /// 导出单飞（185）：同模块并发 export 只跑
    /// 一轮，后到记 dirty 待补推不重复 PUT
    private var exportInFlight: Set<String> = []
    /// 拉取进行中又来强制拉取（对齐完成/推送撞
    /// 409）：排队在本轮结束后立刻重拉，不丢弃。
    /// 旧版直接丢弃：对齐前启动的那轮拉取用旧密
    /// 钥解不开并置待对齐，对齐后排的拉取被
    /// inFlight 挡掉，卡不消失、会话不导入
    private var pullQueued = false
    /// 密钥信封同步单飞：登录自动对齐与账号页手
    /// 动对齐共用同一轮，不并发拉/传信封
    private var envelopeTask: Task<Bool, Never>?
    private var envelopeGeneration = 0
    private var lastPullAt: Date = .distantPast
    private var lastRestoreAt: Date = .distantPast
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

    /// 已推送记录指纹（绿果账号:模块:平台 → 哈希）：
    /// 只存哈希不存 cookie，换账号不串
    private var pushedFingerprints: [String: String] {
        get {
            (UserDefaults.standard
                .dictionary(forKey: "sessionSyncPushed")
                ?? [:]).compactMapValues { $0 as? String }
        }
        set {
            UserDefaults.standard.set(
                newValue, forKey: "sessionSyncPushed")
        }
    }

    /// 推送失败 outbox（180）：墓碑/登录推送失败
    /// 记 dirty，回前台/对齐后补推，防退出复活
    private var dirtyModules: [String] {
        get {
            UserDefaults.standard.stringArray(
                forKey: "sessionSyncDirty") ?? []
        }
        set {
            UserDefaults.standard.set(
                newValue, forKey: "sessionSyncDirty")
        }
    }

    /// dirty 按绿果账号记账（181）：条目形如
    /// "username|moduleId"，换账号不把上个账号
    /// 的墓碑推到新账号名下；旧版纯 moduleId
    /// 条目按当前账号补推一次（防墓碑丢失）
    private func markDirty(
        _ moduleId: String, username: String? = nil
    ) {
        let username = username
            ?? OwnAccountStore.shared.state.username
        let entry = username.isEmpty
            ? moduleId : username + "|" + moduleId
        if !dirtyModules.contains(entry) {
            dirtyModules = dirtyModules + [entry]
        }
    }

    private func clearDirty(_ moduleId: String) {
        let username = OwnAccountStore.shared.state.username
        dirtyModules = dirtyModules.filter {
            $0 != moduleId
                && $0 != username + "|" + moduleId
        }
    }

    private func flushDirty() async {
        guard OwnAccountStore.shared.isLoggedIn,
              envelopeReady(), let moduleStore,
              !dirtyModules.isEmpty else { return }
        let username = OwnAccountStore.shared.state.username
        // 只补推当前账号的 dirty；成功才清账，
        // 导出失败/模块停用保留待下次（181 旧版
        // 先整表清空，导出一失败墓碑就丢了）
        let pending = dirtyModules.compactMap {
            entry -> String? in
            if let bar = entry.firstIndex(of: "|") {
                return String(entry[..<bar]) == username
                    ? String(entry[entry.index(after: bar)...])
                    : nil
            }
            return entry
        }
        for module in moduleStore.modules
        where pending.contains(module.id)
            && module.enabled
            && module.manifest?.hasSessionSync == true {
            if let provider = moduleStore.provider(
                for: module.id),
               await exportAndPushNow(provider: provider) {
                clearDirty(module.id)
            }
        }
    }

    /// 尾随补推（190）：节流合并的导出到点
    /// flushDirty 一次，同模块只排一轮
    private func scheduleTrailingExport(moduleId: String) {
        guard !exportTrailingScheduled.contains(moduleId)
        else { return }
        exportTrailingScheduled.insert(moduleId)
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 21_000_000_000)
            self.exportTrailingScheduled.remove(moduleId)
            await self.flushDirty()
        }
    }

    /// 自动对齐（190）：本机已有同步密钥且与
    /// 服务端信封 keyId 一致，说明就是三端共
    /// 用那把，只是对齐标记丢失——直接补标记
    /// 恢复免登，不用输密码。密钥不一致/服务
    /// 端无信封/连不上不自动动，等密码对齐。
    /// 30 秒节流，防拉取/推送连环打服务端
    private func autoAlignIfServerKeyMatches() async -> Bool {
        if envelopeReady() { return true }
        guard OwnAccountStore.shared.isLoggedIn,
              let keyData = localKeyData(create: false)
        else { return false }
        guard Date().timeIntervalSince(
            lastAutoAlignCheckAt) >= 30 else { return false }
        lastAutoAlignCheckAt = Date()
        guard await serverKeyState() == .match else {
            return false
        }
        let username = OwnAccountStore.shared.state.username
        guard !username.isEmpty,
              localKeyData(create: false) == keyData
        else { return false }
        markEnvelopeSynced(
            username: username, keyData: keyData)
        DiaryStore.shared.add(
            "会话同步：本机密钥与服务端信封一致，已自动对齐恢复免登")
        return true
    }

    /// 已缓存的平台 cookie 域名（退出清 cookie 共用；
    /// 只读 UserDefaults，nonisolated 供 provider
    /// 退出路径同步取用）
    nonisolated func cachedCookieDomains(
        moduleId: String, slotId: String
    ) -> [String] {
        let cache = (UserDefaults.standard
            .dictionary(forKey: "sessionSyncCookieDomains")
            ?? [:]).compactMapValues { $0 as? [String] }
        return cache[moduleId + ":" + slotId] ?? []
    }

    /// 域名归一（小写、去首尾点/空白）
    private nonisolated static func normalizedDomain(
        _ raw: String
    ) -> String {
        raw.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(
                in: CharacterSet(charactersIn: "."))
    }

    /// 域名是否在本平台声明域树内：精确、子域、
    /// 或声明域的父域（.官方域 的 cookie 对
    /// 官方站 同样生效，退出不清父域就残
    /// 留；注入目标为父域同理）。兄弟域/外域不
    /// 命中，防串平台；父域须带点，防 .com 类
    /// 泛域被误删/误种
    private nonisolated static func domainInTree(
        _ domain: String, declared: [String]
    ) -> Bool {
        let value = normalizedDomain(domain)
        guard !value.isEmpty else { return false }
        return declared.contains { raw in
            let base = normalizedDomain(raw)
            guard !base.isEmpty else { return false }
            return value == base
                || value.hasSuffix("." + base)
                || (value.contains(".")
                    && base.hasSuffix("." + value))
        }
    }

    /// 待清 cookie 账本（墓碑/退出清失败重试）：
    /// module:slot → 本平台域名表，只存域名不存
    /// cookie 值；回前台拉取前重试，成功才销账
    private var pendingCookieClears: [String: [String]] {
        get {
            (UserDefaults.standard.dictionary(
                forKey: "sessionSyncPendingCookieClears")
                ?? [:]).compactMapValues {
                    $0 as? [String]
                }
        }
        set {
            UserDefaults.standard.set(
                newValue,
                forKey: "sessionSyncPendingCookieClears")
        }
    }

    private func notePendingCookieClear(
        moduleId: String, slotId: String,
        domains: [String]
    ) {
        guard !domains.isEmpty else { return }
        var pending = pendingCookieClears
        pending[moduleId + ":" + slotId] = domains
        pendingCookieClears = pending
    }

    private func dropPendingCookieClear(
        moduleId: String, slotId: String
    ) {
        var pending = pendingCookieClears
        if pending.removeValue(
            forKey: moduleId + ":" + slotId) != nil {
            pendingCookieClears = pending
        }
    }

    /// 退出/墓碑清本平台 cookie（provider 退出与
    /// 导入共用）：只删声明域树内 cookie，失败
    /// 记待重试账本并回 false，调用方不假报清净
    @discardableResult
    func clearPlatformCookies(
        moduleId: String, slotId: String,
        domains: [String]
    ) async -> Bool {
        var seen = Set<String>()
        let normalized = domains
            .map(Self.normalizedDomain)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !normalized.isEmpty else {
            DiaryStore.shared.add(
                "会话同步清 cookie：模块 \(moduleId) 平台 \(slotId) 无声明域名，未清网页 cookie")
            return false
        }
        let cleared = await clearCookies(
            domains: normalized, moduleId: moduleId)
        if cleared {
            dropPendingCookieClear(
                moduleId: moduleId, slotId: slotId)
        } else {
            notePendingCookieClear(
                moduleId: moduleId, slotId: slotId,
                domains: normalized)
            DiaryStore.shared.add(
                "会话同步清 cookie：模块 \(moduleId) 平台 \(slotId) 清理未净，已记待重试")
        }
        return cleared
    }

    /// 回前台/拉取前重试待清 cookie：本机源已是
    /// active（清失败后用户重新登录）则销账绝不
    /// 误删新会话；导出核不到状态时保留账本下
    /// 次再试，不盲清。必须在拉取 import 之前
    /// 跑，拉到的新 active 注入在其后不受影响
    private func flushPendingCookieClears() async {
        let pending = pendingCookieClears
        guard !pending.isEmpty, let moduleStore
        else { return }
        for (key, domains) in pending {
            let parts = key.split(
                separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let moduleId = String(parts[0])
            let slotId = String(parts[1])
            guard let provider = moduleStore.provider(
                for: moduleId),
                provider.manifest.hasSessionSync,
                let raw = await provider.accountEntry(
                    action: provider.manifest
                        .sessionSyncExportAction,
                    timeout: 20),
                let dict = Self.unwrap(raw),
                let records = dict["records"]
                    as? [[String: Any]]
            else { continue }
            let localActive = records.contains {
                JSON.dictString($0["platform"]) == slotId
                    && JSON.dictString($0["state"])
                        == "active"
            }
            if localActive {
                dropPendingCookieClear(
                    moduleId: moduleId, slotId: slotId)
                continue
            }
            _ = await clearPlatformCookies(
                moduleId: moduleId, slotId: slotId,
                domains: domains)
        }
    }

    /// 登录页声明的 cookie 域名落盘（180）
    nonisolated func rememberCookieDomains(
        moduleId: String, slotId: String, domains: [String]
    ) {
        guard !slotId.isEmpty, !domains.isEmpty else { return }
        Task { @MainActor in
            var cache = (UserDefaults.standard
                .dictionary(forKey: "sessionSyncCookieDomains")
                ?? [:]).compactMapValues { $0 as? [String] }
            cache[moduleId + ":" + slotId] = domains
            UserDefaults.standard.set(
                cache, forKey: "sessionSyncCookieDomains")
        }
    }

    /// 卸载清同步状态（180）：防重装被 seen 挡死
    nonisolated func clearModuleState(moduleId: String) {
        Task { @MainActor in
            let defaults = UserDefaults.standard
            for key in ["sessionSyncSeen",
                        "sessionSyncPushed"] {
                var dict = (defaults.dictionary(forKey: key)
                    ?? [:])
                dict = dict.filter {
                    !$0.key.contains(":" + moduleId + ":")
                }
                defaults.set(dict, forKey: key)
            }
            var cache = (defaults.dictionary(
                forKey: "sessionSyncCookieDomains") ?? [:])
            cache = cache.filter {
                !$0.key.hasPrefix(moduleId + ":")
            }
            defaults.set(
                cache, forKey: "sessionSyncCookieDomains")
            dirtyModules = dirtyModules.filter {
                $0 != moduleId
                    && !$0.hasSuffix("|" + moduleId)
            }
            pendingCookieClears = pendingCookieClears
                .filter {
                    !$0.key.hasPrefix(moduleId + ":")
                }
        }
    }

    /// 记录透传归一（旧多账号源 1.1.6）：export 记录
    /// 整条加密、import 整条交源，vip/member 等
    /// 字段一律不剥；只有一边字段时双写另一边
    /// （旧端只带 vip 或只带 member 时，另端按
    /// 哪个键读都拿到同一会员信号）。不合成、
    /// 不改档位/checkedAt，源裁决口径不变
    private nonisolated static func normalizedRecord(
        _ record: [String: Any]
    ) -> [String: Any] {
        var out = record
        func present(_ key: String) -> Bool {
            guard let value = out[key],
                  !(value is NSNull) else { return false }
            if let dict = value as? [String: Any] {
                return !dict.isEmpty
            }
            if let text = value as? String {
                return !text.isEmpty
            }
            return true
        }
        if present("vip"), !present("member") {
            out["member"] = out["vip"]
        } else if present("member"), !present("vip") {
            out["vip"] = out["member"]
        }
        return out
    }

    private nonisolated static func recordFingerprint(
        _ record: [String: Any]
    ) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: record, options: [.sortedKeys])
        else { return "" }
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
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
            // 未登录绿果也记 outbox（181）：退出墓碑
            // 在绿果未登录时发生也不能丢，登录后补推
            guard OwnAccountStore.shared.isLoggedIn
            else {
                self.markDirty(provider.manifest.id)
                return
            }
            await self.exportAndPushNow(provider: provider)
        }
    }

    /// 返回是否全部记录已确认（推送成功/指纹未变
    /// 跳过/服务端已有更新）：false 时调用方保留
    /// dirty 待补推，墓碑不丢
    @discardableResult
    private func exportAndPushNow(
        provider: ModuleProvider, force: Bool = false,
        bypassFingerprintPlatforms: Set<String> = []
    ) async -> Bool {
        // 密钥信封没同步到位（旧版升级后还没重新
        // 登录绿果账号/服务端还没上 /session-key）
        // 时不推送：本机密钥可能与三端共用密钥不
        // 同，推上去会用解不开的密文覆盖好会话。
        // 本地登录不受影响，下次密码登录后自动补
        let manifest = provider.manifest
        guard !exportInFlight.contains(manifest.id) else {
            markDirty(manifest.id)
            return false
        }
        exportInFlight.insert(manifest.id)
        defer { exportInFlight.remove(manifest.id) }
        // 自动对齐（190）：本机钥匙串里已有三端
        // 共用密钥、只是对齐标记丢失（重装/清
        // 数据）时，向服务端核 keyId 一致即自动
        // 对齐推送，不再卡等输密码；核不上才停
        if !envelopeReady(),
           !(await autoAlignIfServerKeyMatches()) {
            markDirty(manifest.id)
            DiaryStore.shared.add(
                "会话同步推送：密钥信封未同步（需重新登录绿果账号），本次不推送")
            needsKeyAlignment = true
            return false
        }
        guard let raw = await provider.accountEntry(
            action: manifest.sessionSyncExportAction,
            timeout: 20),
            let dict = Self.unwrap(raw),
            let rawRecords = dict["records"]
                as? [[String: Any]],
            !rawRecords.isEmpty else {
            // 导出失败也记 outbox（181）：墓碑在这
            // 一步丢了，其他端会把已退出会话复活
            markDirty(manifest.id)
            DiaryStore.shared.add(
                "会话同步导出：模块 \(manifest.id) 无可导出记录，已记待补推")
            return false
        }
        // vip/member 透传双写后再指纹/加密，整条
        // 记录不剥字段；active 记录顺手落头像/
        // 昵称/VIP 快照，墓碑/失效清快照防残显
        let records = rawRecords.map(Self.normalizedRecord)
        for record in records {
            let platform = JSON.dictString(
                record["platform"])
            guard !platform.isEmpty else { continue }
            if JSON.dictString(record["state"])
                == "active" {
                saveRecordSnapshot(
                    record, moduleId: manifest.id,
                    platform: platform)
            } else {
                ModuleProvider.clearSlotSnapshot(
                    moduleId: manifest.id,
                    slotId: platform)
            }
        }
        // 重新登录暂扣 + 死会话复活安全网（222）：
        // 两类记录这一轮不 PUT，但 dirty 保留、
        // 返回不算全部确认。暂扣见 beginReloginHold
        //（一条龙中间墓碑不推，只推最终结果）；
        // 死会话是页面观察已判失效的那组关键
        // cookie 又以 active 冒出来——关页
        // pullSession 带回同一组 cookie 时源会把
        // expired 覆盖回 active（pullSessionFor
        // 证据齐全即落 active），不拦就是三端
        // 刚标失效又被自己复活。拦下并排队重标
        // 失效；关键 cookie 换过值（真重登）的
        // active 不受影响，判定见 deadSessionKeyHashes
        var withheld = 0
        let pushable = records.filter { record in
            let platform = JSON.dictString(
                record["platform"])
            guard !platform.isEmpty else { return true }
            let state = JSON.dictString(record["state"])
            if state == "active" {
                // 暂扣期间出现 active = 新登录已
                // 落地（或别路采纳了更新会话），
                // 暂扣使命完成，立刻放行推新会话
                if reloginHoldActive(
                    moduleId: manifest.id,
                    platform: platform) {
                    clearReloginHold(
                        moduleId: manifest.id,
                        platform: platform)
                    DiaryStore.shared.add(
                        "重新登录暂扣释放：模块 \(manifest.id) 平台 \(platform) 已有新会话，中间墓碑没推过，只推最终会话")
                }
                return true
            }
            if reloginHoldActive(
                moduleId: manifest.id,
                platform: platform) {
                withheld += 1
                let holdKey = manifest.id + ":" + platform
                if reloginHoldLogged.insert(holdKey)
                    .inserted {
                    DiaryStore.shared.add(
                        "重新登录暂扣：模块 \(manifest.id) 平台 \(platform) 退出墓碑先不推，等登录结果只推最终会话")
                }
                return false
            }
            return true
        }
        if withheld > 0 { markDirty(manifest.id) }
        // 推送节流（190）：全 active 且 20 秒内
        // 刚推过就合并到尾随一轮（dirty 记账、
        // 到点补推），状态刷新连环触发不再几秒
        // 一 PUT；含墓碑/失效立刻推，防复活优先
        let allActive = pushable.allSatisfy {
            JSON.dictString($0["state"]) == "active"
        }
        if !force, allActive,
           let last = lastExportAttemptAt[manifest.id],
           Date().timeIntervalSince(last) < 20 {
            markDirty(manifest.id)
            scheduleTrailingExport(moduleId: manifest.id)
            return false
        }
        lastExportAttemptAt[manifest.id] = Date()
        var pushed = 0
        var stale = 0
        var failed = 0
        let username = OwnAccountStore.shared.state.username
        guard !username.isEmpty else {
            markDirty(manifest.id)
            return false
        }
        for record in pushable {
            let platform = JSON.dictString(record["platform"])
            guard !platform.isEmpty else { continue }
            // 同一记录（内容指纹一致）不重复 PUT：
            // 刷新后的 cookie 会让记录变化、指纹随之
            // 变，最新会话照常同步；没变化不打服务端、
            // 不复活其他端已墓碑的会话。密钥更换后
            // reexportAll 走 force 绕过
            // 指纹键按归属归一（193 共存防重复）：
            // 旧多账号源 与单源导出同一平台会话时
            // 共用指纹账，谁先推谁记账，另一份
            // 内容一致不再重复 PUT
            let canonicalId = ModuleManifest
                .canonicalModuleId(
                    source: manifest.id, platform: platform)
            let printKey = username + ":" + canonicalId
                + ":" + platform
            let fingerprint = Self.recordFingerprint(record)
            // 失效观察单独绕指纹（222）：cookie
            // 没变、变的只是状态时，记录指纹理论上
            // 也变，但源回包不带 shouldExport、
            // 409 又记过指纹这类边角不能让失效
            // 标记被去重吞掉；只绕这一个平台，
            // 不连带把另几家也强推一遍
            if !force,
               !bypassFingerprintPlatforms
                   .contains(platform),
               !fingerprint.isEmpty,
               pushedFingerprints[printKey] == fingerprint {
                continue
            }
            guard let envelope = encrypt(
                      record: record, moduleId: manifest.id,
                      platform: platform) else {
                failed += 1
                markDirty(manifest.id)
                continue
            }
            // 导出途中换了绿果账号：旧账号记录绝不
            // 推到新账号名下（181 防串号）
            guard OwnAccountStore.shared.state.username
                    == username else {
                markDirty(manifest.id, username: username)
                return false
            }
            let status = await put(
                platform: platform, envelope: envelope)
            if status == 200 {
                pushed += 1
                var seen = seenUpdatedAt
                seen["v2:" + username + ":" + canonicalId
                    + ":" + platform] =
                    JSON.dictInt64(record["updatedAt"])
                seenUpdatedAt = seen
                if !fingerprint.isEmpty {
                    var prints = pushedFingerprints
                    prints[printKey] = fingerprint
                    pushedFingerprints = prints
                }
            } else if status == 409 {
                stale += 1
                // 409 记指纹（190）：服务端已有更新，
                // 这条本地记录原样不再重复 PUT 成环；
                // 记录真变化（新登录/cookie 刷新）指
                // 纹变了照常再推
                if !fingerprint.isEmpty {
                    var prints = pushedFingerprints
                    prints[printKey] = fingerprint
                    pushedFingerprints = prints
                }
            } else {
                failed += 1
                markDirty(manifest.id)
                if status == 401 {
                    syncNotice = "绿果登录已过期，多账号源免登同步暂停，请重新登录"
                    OwnAccountStore.shared
                        .markSessionExpired()
                } else if status == 0 {
                    syncNotice = "连不上绿果同步服务，多账号源免登稍后自动重试"
                }
            }
        }
        DiaryStore.shared.add(
            "会话同步推送：模块 \(manifest.id) 记录 \(records.count) 条，成功 \(pushed) 条，服务端已有更新 \(stale) 条"
                + (withheld > 0
                    ? "，暂扣/拦截 \(withheld) 条待最终结果" : ""))
        if stale > 0,
           Date().timeIntervalSince(lastStalePullAt) >= 60 {
            lastStalePullAt = Date()
            await pullNow(force: true)
        }
        if failed == 0 { syncNotice = nil }
        // 暂扣/拦截的记录不算已确认：dirty 留着，
        // 暂扣释放或重标失效后补推最终状态
        return failed == 0 && withheld == 0
    }

    // MARK: - 重新登录暂扣（222，一条龙只推最终会话）

    /// 暂扣中的平台（模块:平台 → 暂扣开始时刻，
    /// 只存内存）：重新登录要先退出，退出在
    /// provider 里就自动推墓碑，MineView 拦不住；
    /// 暂扣设在 export 这一层，中间墓碑不 PUT，
    /// 另两端不会先被踢下线再等新会话。15 分钟
    /// 自动过期（扫码绰绰有余），过期/取消/失败
    /// 都补推墓碑，墓碑只是迟到、不会丢——dirty
    /// 全程留着，进程被杀下次回前台 flushDirty
    /// 也会补上
    private var reloginHolds: [String: Date] = [:]
    private var reloginHoldLogged: Set<String> = []

    func beginReloginHold(
        moduleId: String, platform: String
    ) {
        let key = moduleId + ":" + platform
        let started = Date()
        reloginHolds[key] = started
        reloginHoldLogged.remove(key)
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 900_000_000_000)
            // 还是同一轮暂扣才收尾：期间重开过
            // 暂扣的话旧计时器不许提前释放新的
            guard self.reloginHolds[key] == started
            else { return }
            self.clearReloginHold(
                moduleId: moduleId, platform: platform)
            DiaryStore.shared.add(
                "重新登录暂扣到期：模块 \(moduleId) 平台 \(platform) 15分钟没等到登录结果，补推当前状态")
            if let provider = self.moduleStore?
                .provider(for: moduleId) {
                self.exportAndPush(provider: provider)
            }
        }
    }

    private func reloginHoldActive(
        moduleId: String, platform: String
    ) -> Bool {
        let key = moduleId + ":" + platform
        guard let started = reloginHolds[key]
        else { return false }
        if Date().timeIntervalSince(started) >= 900 {
            clearReloginHold(
                moduleId: moduleId, platform: platform)
            return false
        }
        return true
    }

    private func clearReloginHold(
        moduleId: String, platform: String
    ) {
        reloginHolds.removeValue(
            forKey: moduleId + ":" + platform)
        reloginHoldLogged.remove(
            moduleId + ":" + platform)
    }

    /// 登录关页/流程没开成时收尾暂扣：有暂扣
    /// 才动作，释放后推当前最终状态——登上了
    /// 推新会话（export 见 active 本也会自动
    /// 释放），没登上补推墓碑，另两端该退还得退
    func endReloginHold(
        moduleId: String, platform: String,
        provider: ModuleProvider?
    ) {
        guard !platform.isEmpty,
              reloginHolds[moduleId + ":" + platform]
                  != nil else { return }
        clearReloginHold(
            moduleId: moduleId, platform: platform)
        DiaryStore.shared.add(
            "重新登录暂扣结束：模块 \(moduleId) 平台 \(platform) 推最终状态")
        if let provider {
            exportAndPush(provider: provider)
        } else {
            markDirty(moduleId)
        }
    }

    // MARK: - 拉取导入（启动/回前台/绿果登录后）

    nonisolated func pullAll(force: Bool = false) {
        Task { @MainActor in
            // 待清 cookie 先重试（墓碑残留），再
            // 补推/拉取：拉到的新 active 注入在
            // 清理之后，不会被待清账本误删
            await self.flushPendingCookieClears()
            await self.flushDirty()
            await self.pullNow(force: force)
            await self.restoreLocalSessions(force: force)
        }
    }

    /// 打开 loginPage 前先拉取 import（193）：
    /// 服务端已有会话先采纳旧 deviceId 再开
    /// 登录页，绝不先生成新身份占新设备位
    /// （每家一个设备位）。封顶等待 12 秒，
    /// 拉取失败/超时不卡死登录（后台拉取
    /// 继续，关页 pullSession 再对账）。
    /// 返回 true=本轮拉取已完成，调用方可
    /// 复查是否已免登
    func importBeforeLogin(
        provider: ModuleProvider
    ) async -> Bool {
        guard provider.manifest.hasSessionSync,
              OwnAccountStore.shared.isLoggedIn
        else { return false }
        let deadline = Date().addingTimeInterval(12)
        // 已有拉取在途先等它落地（不与之并发
        // import 同一平台），超时直接放行登录
        while inFlight, Date() < deadline {
            try? await Task.sleep(
                nanoseconds: 100_000_000)
        }
        if inFlight {
            DiaryStore.shared.add(
                "会话同步：登录前拉取等待超时，先打开登录页（后台拉取继续）")
            return false
        }
        let completed = await withTaskGroup(
            of: Bool.self
        ) { group in
            group.addTask { @MainActor in
                let coordinator =
                    SessionSyncCoordinator.shared
                await coordinator
                    .flushPendingCookieClears()
                await coordinator.flushDirty()
                await coordinator.pullNow(force: true)
                return true
            }
            group.addTask {
                try? await Task.sleep(
                    nanoseconds: 12_000_000_000)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if !completed {
            DiaryStore.shared.add(
                "会话同步：登录前拉取超时，先打开登录页（后台拉取继续）")
        }
        return completed
    }

    /// 本地会话恢复注入（171 长久登录）：启动/回
    /// 前台把源已存档的 active 会话 cookie 重新注
    /// 入模块持久化网页库。网页库被系统清理、会话
    /// cookie（无过期时间）重启丢失时，靠源存档的
    /// 最新会话恢复免登，不用重新登录；只读源本地
    /// exportSession，不向平台发请求、不探活。网
    /// 页库已有该平台 cookie 时不覆盖（页内刷新过
    /// 的更新），60 秒节流
    private func restoreLocalSessions(
        force: Bool,
        onlyModuleId: String? = nil,
        onlyPlatform: String? = nil
    ) async {
        if !force,
           Date().timeIntervalSince(lastRestoreAt) < 60 {
            return
        }
        guard let moduleStore else { return }
        lastRestoreAt = Date()
        for module in moduleStore.modules
        where module.enabled
            && module.manifest?.hasSessionSync == true
            && (onlyModuleId == nil
                || module.id == onlyModuleId) {
            guard let provider = moduleStore.provider(
                for: module.id),
                let raw = await provider.accountEntry(
                    action: provider.manifest
                        .sessionSyncExportAction,
                    timeout: 20),
                let dict = Self.unwrap(raw),
                let rawRecords = dict["records"]
                    as? [[String: Any]] else { continue }
            for record in rawRecords
                .map(Self.normalizedRecord)
            where JSON.dictString(record["state"])
                == "active" {
                let platform = JSON.dictString(
                    record["platform"])
                guard !platform.isEmpty,
                      onlyPlatform == nil
                        || platform == onlyPlatform
                else { continue }
                // 头像/昵称/VIP 快照随恢复落盘，
                // cookie 已在位时也补（status 没给
                // 时我的页有得显，unknown 不覆盖）
                saveRecordSnapshot(
                    record, moduleId: module.id,
                    platform: platform)
                let domains = await cookieDomains(
                    provider: provider, platform: platform,
                    extra: JSON.dictStringArray(
                        record["cookieDomains"]))
                // 228 本轮结果记账：prepare 收尾的
                // 注入核对日记要分得清真注入、已在
                // 位跳过（几成）还是域名拿不到，旧版
                // 三条路在日记里长一个样
                let outcomeKey = module.id + "|" + platform
                if !domains.isEmpty {
                    lastRestoreDomains[outcomeKey] = domains
                }
                guard !domains.isEmpty else {
                    lastRestoreOutcomes[outcomeKey] =
                        "域名拿不到没注入"
                    continue
                }
                let presence = await cookiePresence(
                    domains: domains,
                    moduleId: module.id,
                    header: JSON.dictString(
                        record["cookie"]),
                    structuredNames: Self
                        .structuredCookieNames(
                            record["cookies"]
                                as? [[String: Any]]))
                if presence.inPlace {
                    lastRestoreOutcomes[outcomeKey] =
                        presence.total > 0
                        ? "已在位跳过注入（记录名在位"
                            + "\(presence.present)/"
                            + "\(presence.total)，"
                            + "\(presence.present * 100 / max(1, presence.total))%）"
                        : "已在位跳过注入（无名核对，域内有cookie）"
                    continue
                }
                let injected = await injectCookies(
                    header: JSON.dictString(
                        record["cookie"]),
                    domains: domains,
                    expiresMs: JSON.dictInt64(
                        record["cookieExpiresAt"]),
                    moduleId: module.id,
                    platform: platform,
                    structured: record["cookies"]
                        as? [[String: Any]])
                lastRestoreOutcomes[outcomeKey] =
                    injected > 0
                    ? "真注入\(injected)条（注入前记录名在位"
                        + "\(presence.present)/\(presence.total)）"
                    : "注入0条（记录空或条目全在域外，注入前在位"
                        + "\(presence.present)/\(presence.total)）"
                if injected > 0 {
                    DiaryStore.shared.add(
                        "会话恢复：模块 \(module.id) 平台 \(platform) 网页库无 cookie，已用源存档会话恢复注入")
                }
            }
        }
    }

    /// 播放前会话注入（189）：embed 加载前等源
    /// 存档会话恢复进网页库，官方播放器首帧就
    /// 认 VIP，不再匿名开播只给试看 720P。只读
    /// 源本地 exportSession、不向平台发请求；
    /// 网页库已有该平台 cookie 时 restore 内按
    /// 名核对跳过，不覆盖页内刷新过的新会话。
    /// 同模块 20 秒内不重复跑（连切集不反复
    /// export），调用方另有超时封顶不卡黑屏
    private var lastPrepareAt: [String: Date] = [:]
    /// 本轮恢复结果/域名记账（228，键 模块|平台）：
    /// restore 逐记录写，prepare 收尾核对日记读。
    /// 只存结果文案与域名，不存 cookie 名单和值
    private var lastRestoreOutcomes: [String: String] = [:]
    private var lastRestoreDomains: [String: [String]] = [:]
    func preparePlaybackSession(
        moduleId: String, platform: String
    ) async {
        let key = moduleId + "|" + platform
        let startedAt = Date()
        var outcome: String
        if let last = lastPrepareAt[key],
           Date().timeIntervalSince(last) < 20 {
            // 228 节流跳过也枚举：连切集时日记里
            // 要分得清是跳过还是注入没跑，枚举本
            // 地库便宜，贵的是 export 不是数 cookie
            outcome = "20秒内跑过本轮跳过恢复"
                + (lastRestoreOutcomes[key].map {
                    "（上轮：\($0)）"
                } ?? "")
        } else {
            lastPrepareAt[key] = Date()
            lastRestoreOutcomes.removeValue(forKey: key)
            // 231 只恢复目标模块/平台：旧版串行遍历
            // 全部 sessionSync 模块逐个 export，播放
            // 前 6 秒封顶常在官方源注入前过期，页面先
            // 匿名加载只给 480P。目标单跑注入先落地
            await restoreLocalSessions(
                force: true, onlyModuleId: moduleId,
                onlyPlatform: platform)
            outcome = lastRestoreOutcomes[key]
                ?? "源存档无本平台active记录（没注入也没跳过）"
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        // 调用方 6 秒封顶后照常加载：prepare 自己
        // 跑过头或被取消都写明，加载那一拍库到底
        // 备没备好不能靠猜
        if Task.isCancelled {
            outcome += "，被调用方超时取消"
            // 231 超时取消不占节流：下次点集立刻重
            // 跑注入，不被 20 秒节流挡成匿名开播
            lastPrepareAt.removeValue(forKey: key)
        } else if elapsed >= 6 {
            outcome += "，历时\(String(format: "%.1f", elapsed))秒"
                + "超过调用方6秒封顶（超时，页面可能已先加载）"
        }
        await logPlaybackCookieCheck(
            moduleId: moduleId, platform: platform,
            timing: "播放前注入收尾", outcome: outcome,
            light: false)
    }

    /// 注入核对日记（228）：只记名和域，值绝不进
    /// 日记。旧日记只有条数，官方源库里上百条残留
    /// 时分不清关键身份在不在、挂在哪个域、有没
    /// 有同名不同值的旧身份和新身份一起发给官方
    /// ——官方收到两份 旧身份_vusession 认哪份全看
    /// 顺序，这嫌疑以前没证据排除。全版带：本轮
    /// 结果、域内总条数、关键名逐个在/缺+域+path、
    /// 同名多域的名、同名不同值的名、受保护显式
    /// 名单外的 旧身份_ 残留名（官方源专属项，isProtected
    /// 的 旧身份_ 前缀兜底不算名单，否则恒空）。关键
    /// 名走 keyCookieNames 现有宿主名单泛化：官方源
    /// 五名、官方源 P00001/2/3，官方源宿主没验过名
    /// 单就如实写无，不硬编。轻量版一行给切 lite/m
    /// 线前用：总数+关键名在/缺+同名计数，证明切
    /// 线那一拍库没变（同 WebView 同库，变了就是
    /// 官方页自己种/清的）。名过清洗：长数字串抹
    /// 掉、截 48，个别站把标识拼进 cookie 名也不
    /// 漏进日记
    func logPlaybackCookieCheck(
        moduleId: String, platform: String,
        timing: String, outcome: String = "",
        light: Bool
    ) async {
        func safeName(_ raw: String) -> String {
            let cleaned = raw.replacingOccurrences(
                of: "[0-9]{6,}", with: "#",
                options: .regularExpression)
            let filtered = String(cleaned.filter {
                $0.isLetter || $0.isNumber
                    || "_-.#".contains($0)
            })
            return String(filtered.prefix(48))
        }
        let key = moduleId + "|" + platform
        var domains = lastRestoreDomains[key] ?? []
        if domains.isEmpty,
           let provider = moduleStore?.provider(
               for: moduleId) {
            domains = await cookieDomains(
                provider: provider, platform: platform)
        }
        guard !domains.isEmpty else {
            DiaryStore.shared.add(
                "注入核对(\(timing))：平台=\(platform)"
                    + " 域名拿不到，没法划域枚举"
                    + (outcome.isEmpty
                       ? "" : " 结果=" + outcome))
            return
        }
        let store = ModuleWebDataStore.store(
            for: moduleId).httpCookieStore
        let scoped = await store.allCookies().filter {
            Self.domainInTree($0.domain, declared: domains)
        }
        let live = scoped.filter { cookie in
            guard !cookie.value.isEmpty else { return false }
            if let expires = cookie.expiresDate,
               expires <= Date() { return false }
            return true
        }
        let byName = Dictionary(grouping: live, by: \.name)
        let multiDomain: [String] = byName.compactMap {
            name, group in
            let doms = Set(group.map {
                Self.normalizedDomain($0.domain)
            })
            return doms.count > 1
                ? safeName(name) + "×\(doms.count)域" : nil
        }.sorted()
        let conflicted: [String] = byName.compactMap {
            name, group in
            Set(group.map(\.value)).count > 1
                ? safeName(name) : nil
        }.sorted()
        func namesText(_ names: [String]) -> String {
            if names.isEmpty { return "无" }
            let shown = names.prefix(24)
                .joined(separator: ",")
            return names.count > 24
                ? shown + "…共\(names.count)名" : shown
        }
        var line: String = "注入核对(\(timing))："
        line += "平台=" + platform
        if !outcome.isEmpty {
            line += " 结果=" + outcome
        }
        line += " 域=\(domains.joined(separator: ","))"
        line += " 域内=\(scoped.count)条"
        line += "（活\(live.count)）"
        if light {
            line += " 同名多域=\(multiDomain.count)名"
            line += " 同名不同值=\(conflicted.count)名"
            line += "（只记名和域）"
            DiaryStore.shared.add(line)
            return
        }
        line += " 同名多域=" + namesText(multiDomain)
        line += " 同名不同值=" + namesText(conflicted)
        line += "（只记名和域，值不进日记）"
        DiaryStore.shared.add(line)
    }

    /// 结构化 cookie 名集合（核对注入是否真进
    /// 网页库；只有结构化、header 为空的记录
    /// 也能按名核对，不拿游客 cookie 冒充）
    private nonisolated static func structuredCookieNames(
        _ structured: [[String: Any]]?
    ) -> Set<String> {
        Set((structured ?? []).compactMap { item in
            let name = JSON.dictString(item["name"])
                .trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        })
    }

    private func hasCookies(
        domains: [String], moduleId: String,
        header: String = "",
        structuredNames: Set<String> = []
    ) async -> Bool {
        await cookiePresence(
            domains: domains, moduleId: moduleId,
            header: header,
            structuredNames: structuredNames).inPlace
    }

    /// hasCookies 带账版（228）：判定口径逐字不
    /// 变，只把在位名数/记录名总数一并回出来，
    /// 注入核对日记写「在位几成」靠它
    private func cookiePresence(
        domains: [String], moduleId: String,
        header: String = "",
        structuredNames: Set<String> = []
    ) async -> (inPlace: Bool, present: Int, total: Int) {
        // 按待注入 cookie 名核对（180）：任意游客
        // cookie 不冒充会话在位；父域 cookie 对
        // 子域声明同样算在位（清后核残留同口径）
        var names = Set(header.split(separator: ";")
            .compactMap { pair -> String? in
                let name = pair.split(
                    separator: "=", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces)
                return (name?.isEmpty == false) ? name : nil
            })
        names.formUnion(structuredNames)
        let store = ModuleWebDataStore.store(
            for: moduleId).httpCookieStore
        if !names.isEmpty {
            let existing = Set(await store.allCookies()
                .filter { cookie in
                    guard !cookie.value.isEmpty else {
                        return false
                    }
                    if let expires = cookie.expiresDate,
                       expires <= Date() {
                        return false
                    }
                    return Self.domainInTree(
                        cookie.domain, declared: domains)
                }
                .map(\.name))
            // 比例判定（192）：源记录含上百 cookie
            // 名，注入时域外/空值条目本就进不了库，
            // 旧版要求全名齐全恒假，每次启动/回前
            // 台整组删了重注（日记 525/120/156 条
            // 反复注入），官方看着像新会话招风控。
            // 缺失 ≤2 个或在位 ≥80% 即会话在位不
            // 重注；真被清库在位接近 0 照常恢复
            let present = names.intersection(existing).count
            let missing = names.count - present
            return (missing <= 2
                || Double(present)
                    >= Double(names.count) * 0.8,
                present, names.count)
        }
        // 无名核对（墓碑清后验残留）：域树内任一
        // cookie（含空值/过期）都算没清净
        let any = await store.allCookies().contains { cookie in
            Self.domainInTree(
                cookie.domain, declared: domains)
        }
        return (any, 0, 0)
    }

    private func pullNow(force: Bool) async {
        if inFlight {
            if force { pullQueued = true }
            return
        }
        inFlight = true
        defer { inFlight = false }
        var nextForce = force
        repeat {
            pullQueued = false
            await pullOnce(force: nextForce)
            nextForce = true
        } while pullQueued
    }

    private func pullOnce(force: Bool) async {
        guard OwnAccountStore.shared.isLoggedIn else { return }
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
        lastPullAt = Date()
        let username = OwnAccountStore.shared.state.username
        let listResult = await request(
            path: "sessions", method: "GET", body: nil)
        // 401/连不上明说（181）：旧版与空列表同路
        // 静默返回，用户只看到免登没生效
        if listResult.status == 401 {
            syncNotice = "绿果登录已过期，多账号源免登同步暂停，请重新登录"
            OwnAccountStore.shared.markSessionExpired()
            return
        }
        guard listResult.status == 200,
              let metas = listResult.dict["sessions"]
                  as? [[String: Any]] else {
            syncNotice = "连不上绿果同步服务，多账号源免登稍后自动重试"
            DiaryStore.shared.add(
                "会话同步拉取失败：状态 \(listResult.status)，下次回前台重试")
            return
        }
        syncNotice = nil
        // 指纹自愈（181）：服务端已无某平台记录
        // （数据丢失/被清）但本机指纹还在，旧版
        // 永远跳过推送、服务端永远空。清指纹并
        // 记 dirty 补推；服务端记录比 seen 旧
        // （回滚）同理清账重拉重推
        let remotePlatforms = Set(metas.map {
            JSON.dictString($0["platform"])
        })
        var prints = pushedFingerprints
        var healed = false
        for key in Array(prints.keys)
        where key.hasPrefix(username + ":") {
            let parts = key.split(separator: ":")
            guard parts.count >= 3 else { continue }
            let moduleId = String(parts[parts.count - 2])
            let platform = String(parts[parts.count - 1])
            if !remotePlatforms.contains(platform) {
                prints.removeValue(forKey: key)
                markDirty(moduleId, username: username)
                healed = true
            }
        }
        if healed {
            pushedFingerprints = prints
            DiaryStore.shared.add(
                "会话同步自愈：服务端缺失已推送会话，已清指纹待补推")
        }
        // 自动对齐（190）：拉取前先核本机密钥与
        // 服务端信封 keyId，一致即补标记，本轮
        // 直接解密采纳恢复免登，不等输密码
        if !envelopeReady() {
            _ = await autoAlignIfServerKeyMatches()
        }
        if metas.isEmpty {
            // 无远端会话但信封未对齐：仍提示对齐，
            // 否则本机登录多账号源后推送被门控静默挡
            needsKeyAlignment = !envelopeReady()
            if healed { await flushDirty() }
            return
        }
        let readyAtStart = envelopeReady()
        var decryptFailures = 0
        var serverKeyChecked = false
        var keyMismatch = false
        if !readyAtStart {
            // 日记证据（170 真机）：本机新生成密钥、
            // 从未走密码登录对齐信封，三家密文全解
            // 不开。明说并让 UI 提示输密码对齐一次，
            // 不再静默反复拉取失败
            needsKeyAlignment = true
            DiaryStore.shared.add(
                "会话同步拉取：密钥信封未对齐（需在绿果账号页输入密码对齐一次），远端会话暂不能免登")
        }
        var appliedTotal = 0
        for meta in metas {
            let platform = JSON.dictString(meta["platform"])
            let updatedAt = JSON.dictInt64(meta["updatedAt"])
            guard !platform.isEmpty else { continue }
            for provider in providers {
                // 拉取只交声明了该平台槽位的模块
                // （181）：服务端按 platform 存，宿主
                // 再按模块过滤，不让无关模块试解/误导入
                let slots = provider.manifest.accountSlots
                if !slots.isEmpty,
                   !slots.contains(where: { $0.id == platform }) {
                    continue
                }
                if OwnAccountStore.shared.state.username
                    != username { return }
                let seenKey = "v2:" + username + ":"
                    + provider.manifest.id + ":" + platform
                if updatedAt > 0,
                   updatedAt <= (seenUpdatedAt[seenKey] ?? 0) {
                    // seen 记账后源状态丢失无法重拉
                    // （181）：核本机 export 是否还有
                    // 该平台同版记录，没有就不跳过
                    if await localRecordCurrent(
                        provider: provider,
                        platform: platform,
                        updatedAt: updatedAt) {
                        continue
                    }
                    DiaryStore.shared.add(
                        "会话同步拉取：模块 \(provider.manifest.id) 平台 \(platform) 本机状态已丢失，绕过 seen 重拉")
                }
                let blob = await get(
                    path: "sessions/\(platform)")
                let record = blob.flatMap {
                    decrypt(
                        blob: $0,
                        moduleId: provider.manifest.id,
                        platform: platform)
                }
                guard let record else {
                    // 解密失败：保留本地会话，不记账、
                    // 不清登录。待对齐卡只在真没对齐
                    // 时出现，对齐了还解不开不拿卡糊弄。
                    // 密文 alg 带加密密钥指纹（190 分
                    // 类）：指纹与本机不同=其他端旧密
                    // 钥密文，指纹相同还解不开=密文损
                    // 坏，都不误报未对齐、不清标记
                    decryptFailures += 1
                    let blobKey = Self.blobKeyFingerprint(blob)
                    let localKey = localKeyData(create: false)
                        .map(Self.keyFingerprint(data:)) ?? ""
                    if envelopeReady(), !blobKey.isEmpty,
                       blobKey != localKey {
                        syncNotice =
                            "远端多账号源会话为旧密钥密文，已保留本地登录；已登录端刷新后自动恢复"
                        DiaryStore.shared.add(
                            "会话同步拉取：模块 \(provider.manifest.id) 平台 \(platform) 密文为其他端旧密钥所加密，已保留本地会话")
                    } else if envelopeReady(),
                              !blobKey.isEmpty,
                              blobKey == localKey {
                        DiaryStore.shared.add(
                            "会话同步拉取：模块 \(provider.manifest.id) 平台 \(platform) 密文密钥一致但解不开（疑密文损坏），已保留本地会话")
                    } else if !envelopeReady() {
                        needsKeyAlignment = true
                        DiaryStore.shared.add(
                            "会话同步拉取：模块 \(provider.manifest.id) 平台 \(platform) 密文解不开（密钥未对齐），已保留本地会话")
                    } else if !readyAtStart {
                        // 本轮拉取途中刚对齐：这条是旧
                        // 密钥解的，排队用新密钥重拉
                        pullQueued = true
                        DiaryStore.shared.add(
                            "会话同步拉取：模块 \(provider.manifest.id) 平台 \(platform) 拉取途中密钥已对齐，排队重拉")
                    } else {
                        DiaryStore.shared.add(
                            "会话同步拉取：模块 \(provider.manifest.id) 平台 \(platform) 密文解不开（信封已对齐，疑其他端旧密钥密文），已保留本地会话")
                        if !serverKeyChecked {
                            serverKeyChecked = true
                            if await serverKeyState()
                                == .mismatch {
                                keyMismatch = true
                                needsKeyAlignment = true
                                // 清本机自证标记：推送门控
                                // 随之关闭，不用旧密钥覆盖
                                clearEnvelopeMark()
                                DiaryStore.shared.add(
                                    "会话同步拉取：服务端密钥信封与本机密钥不一致，需重新对齐")
                            }
                        }
                    }
                    continue
                }
                let handled = await importRecord(
                    record, provider: provider,
                    platform: platform)
                if handled {
                    appliedTotal += 1
                    var seen = seenUpdatedAt
                    seen[seenKey] = max(
                        updatedAt,
                        JSON.dictInt64(record["updatedAt"]))
                    seenUpdatedAt = seen
                }
            }
        }
        if appliedTotal > 0 {
            DiaryStore.shared.add(
                "会话同步拉取：采纳 \(appliedTotal) 条")
        }
        // 信封已对齐且服务端信封密钥与本机一致：
        // 待对齐卡必须消失（采纳/已导入跳过都算
        // 同步到位），不再出现「已对齐绿字 + 待对
        // 齐卡还在」
        if envelopeReady(), !keyMismatch {
            needsKeyAlignment = false
        }
        _ = decryptFailures
    }

    /// 本机源存档是否还有该平台同版/更新记录：
    /// seen 跳过前核实，状态丢失（重装/清状态）
    /// 时返回 false 触发重拉。导出失败按未知处理
    /// 返回 true，避免每轮拉取都重复 import
    private var localRecordsCache:
        [String: (at: Date, records: [[String: Any]])] = [:]
    private func localRecordCurrent(
        provider: ModuleProvider, platform: String,
        updatedAt: Int64
    ) async -> Bool {
        // 每模块 60 秒缓存一份导出，三平台共用
        let moduleId = provider.manifest.id
        let records: [[String: Any]]
        if let cached = localRecordsCache[moduleId],
           Date().timeIntervalSince(cached.at) < 60 {
            records = cached.records
        } else {
            guard let raw = await provider.accountEntry(
                action: provider.manifest
                    .sessionSyncExportAction,
                timeout: 20),
                let dict = Self.unwrap(raw),
                let fresh = dict["records"]
                    as? [[String: Any]] else { return true }
            records = fresh
            localRecordsCache[moduleId] = (Date(), fresh)
        }
        // 本地有该平台记录即算状态在（190）：
        // #484 实证本地记录 updatedAt 旧于服务
        // 端信封、源 import 未采纳（裁决已定），
        // 旧判据按 updatedAt 比对恒假，seen 被
        // 绕过几秒重拉一次成环。真状态丢失是本
        // 地无该平台记录，那时才绕过 seen 重拉
        _ = updatedAt
        return records.contains {
            JSON.dictString($0["platform"]) == platform
                && JSON.dictString($0["state"]) != "none"
                && !JSON.dictString($0["state"]).isEmpty
        }
    }

    enum ServerKeyState { case match, mismatch, unknown }

    /// 服务端信封 keyId 与本机密钥核对（181）：
    /// 本机 envelopeReady 只是自证标记，服务端
    /// 信封被其他端换掉/删掉时必须查出来。404=
    /// 信封没了也算不一致；网络失败=未知不误判
    private func serverKeyState() async -> ServerKeyState {
        let fetched = await request(
            path: "session-key", method: "GET", body: nil)
        if fetched.status == 404 { return .mismatch }
        guard fetched.status == 200 else { return .unknown }
        let serverKeyId = JSON.dictString(fetched.dict["keyId"])
        guard !serverKeyId.isEmpty,
              let keyData = localKeyData(create: false)
        else { return .unknown }
        if Self.keyFingerprint(data: keyData) == serverKeyId {
            serverVerifiedAt[
                OwnAccountStore.shared.state.username] = Date()
            return .match
        }
        return .mismatch
    }

    private func clearEnvelopeMark() {
        var all = UserDefaults.standard
            .dictionary(forKey: "sessionSyncKeyEnvelope") ?? [:]
        all.removeValue(
            forKey: OwnAccountStore.shared.state.username)
        UserDefaults.standard.set(
            all, forKey: "sessionSyncKeyEnvelope")
        serverVerifiedAt.removeValue(
            forKey: OwnAccountStore.shared.state.username)
    }

    /// 本机源存档该平台记录（只读 export，不探
    /// 活）：未采纳裁决后判断本地是 active 还是
    /// 墓碑，防旧墓碑清掉新登录、旧 active 复活
    /// 已退出会话。核不到回 nil，调用方不记账重试
    private func localSessionRecord(
        provider: ModuleProvider, platform: String
    ) async -> [String: Any]? {
        guard let raw = await provider.accountEntry(
            action: provider.manifest
                .sessionSyncExportAction,
            timeout: 20),
            let dict = Self.unwrap(raw),
            let records = dict["records"]
                as? [[String: Any]] else { return nil }
        // 导出成功但无该平台记录=本地无会话
        // （state none），与导出失败 nil 区分，
        // 防无记录时每轮拉取反复重试不记账
        return records.map(Self.normalizedRecord).first {
            JSON.dictString($0["platform"]) == platform
        } ?? ["platform": platform, "state": "none"]
    }

    /// 解密后原样交源 importSession，裁决全在源；
    /// 采纳后宿主只做通用动作：active 注入 cookie
    /// 到模块网页库，墓碑/失效清该平台域名 cookie
    private func importRecord(
        _ incoming: [String: Any],
        provider: ModuleProvider, platform: String
    ) async -> Bool {
        // vip/member 透传双写后整条交源裁决，
        // 宿主不剥字段、不判断新旧
        let record = Self.normalizedRecord(incoming)
        let manifest = provider.manifest
        guard let raw = await provider.accountEntry(
            action: manifest.sessionSyncImportAction,
            payload: ["records": [record]], timeout: 20),
            let dict = Self.unwrap(raw),
            let results = dict["results"] as? [[String: Any]],
            let result = results.first(where: {
                JSON.dictString($0["platform"]) == platform
            })
        else { return false }
        let applied = JSON.dictBool(result["applied"])
        if !applied {
            // 未采纳先核本地状态再动 cookie：旧墓
            // 碑不得清掉本地更新的 active 登录，旧
            // active 不得复活本地已退出会话。本地
            // active 且网页库空时注入的是本地存档
            // （更新版），不是被裁决掉的旧记录
            let state = JSON.dictString(record["state"])
            guard let local = await localSessionRecord(
                provider: provider, platform: platform)
            else { return false }
            let localState = JSON.dictString(local["state"])
            if localState == "active" {
                let domains = await cookieDomains(
                    provider: provider, platform: platform,
                    extra: JSON.dictStringArray(
                        local["cookieDomains"]))
                guard !domains.isEmpty else {
                    return false
                }
                // 按待注入 cookie 名核对（181）：游客
                // cookie 在位不算会话在位
                if await hasCookies(
                    domains: domains,
                    moduleId: manifest.id,
                    header: JSON.dictString(
                        local["cookie"]),
                    structuredNames: Self
                        .structuredCookieNames(
                            local["cookies"]
                                as? [[String: Any]])) {
                    return true
                }
                let injected = await injectCookies(
                    header: JSON.dictString(local["cookie"]),
                    domains: domains,
                    expiresMs: JSON.dictInt64(
                        local["cookieExpiresAt"]),
                    moduleId: manifest.id,
                    platform: platform,
                    structured: local["cookies"]
                        as? [[String: Any]])
                guard injected > 0 else {
                    DiaryStore.shared.add(
                        "会话同步导入：模块 \(manifest.id) 平台 \(platform) 未采纳且 cookie 未注入，未记账待重试")
                    return false
                }
                saveRecordSnapshot(
                    local, moduleId: manifest.id,
                    platform: platform)
                ModuleProvider.invalidateAccountProfileCache(
                    moduleId: manifest.id)
                importRevision += 1
                DiaryStore.shared.add(
                    "会话同步导入：模块 \(manifest.id) 平台 \(platform) 未采纳但网页库为空，已注入本地存档恢复")
                return true
            }
            // 本地非 active（墓碑/失效/无会话）：
            // 入站 active 是旧记录，不注入不复活；
            // 入站墓碑与本地一致，只清本平台残留
            if state == "active" {
                return true
            }
            let domains = await cookieDomains(
                provider: provider, platform: platform,
                extra: JSON.dictStringArray(
                    record["cookieDomains"]))
            guard !domains.isEmpty else { return false }
            ModuleProvider.clearSlotSnapshot(
                moduleId: manifest.id, slotId: platform)
            let cleared = await clearPlatformCookies(
                moduleId: manifest.id, slotId: platform,
                domains: domains)
            if cleared { importRevision += 1 }
            return cleared
        }
        ModuleProvider.invalidateAccountProfileCache(
            moduleId: manifest.id)
        let state = JSON.dictString(record["state"])
        let domains = await cookieDomains(
            provider: provider, platform: platform,
            extra: JSON.dictStringArray(
                record["cookieDomains"]))
        if state == "active" {
            guard !domains.isEmpty else {
                DiaryStore.shared.add(
                    "会话同步导入：模块 \(manifest.id) 平台 \(platform) 已采纳但拿不到 cookie 域名，未注入、不记账待重试")
                return false
            }
            let injected = await injectCookies(
                header: JSON.dictString(record["cookie"]),
                domains: domains,
                expiresMs: JSON.dictInt64(
                    record["cookieExpiresAt"]),
                moduleId: manifest.id,
                platform: platform,
                structured: record["cookies"]
                    as? [[String: Any]])
            guard injected > 0,
                  await hasCookies(
                      domains: domains,
                      moduleId: manifest.id,
                      header: JSON.dictString(
                          record["cookie"]),
                      structuredNames: Self
                          .structuredCookieNames(
                              record["cookies"]
                                  as? [[String: Any]]))
            else {
                // 采纳了但 cookie 没真进网页库：不记
                // 账，下次拉取重试，不把免登一次烧掉
                DiaryStore.shared.add(
                    "会话同步导入：模块 \(manifest.id) 平台 \(platform) 已采纳但 cookie 未注入网页库，未记账待重试")
                return false
            }
        } else {
            guard !domains.isEmpty else {
                DiaryStore.shared.add(
                    "会话同步导入：模块 \(manifest.id) 平台 \(platform) 墓碑拿不到 cookie 域名，未清、不记账待重试")
                return false
            }
            // 快照先清（墓碑已采纳，头像/VIP 不残
            // 显）；cookie 清失败记待重试账本且不
            // 记 seen，下轮拉取+回前台双路重试，
            // 只删本平台域树不连带另两家
            ModuleProvider.clearSlotSnapshot(
                moduleId: manifest.id, slotId: platform)
            let cleared = await clearPlatformCookies(
                moduleId: manifest.id, slotId: platform,
                domains: domains)
            guard cleared else { return false }
        }
        if state == "active" {
            // 头像昵称兜底（181）：记录带了就落槽位
            // 快照，status 没给时我的页也有得显
            saveRecordSnapshot(
                record, moduleId: manifest.id,
                platform: platform)
        }
        importRevision += 1
        DiaryStore.shared.add(
            "会话同步导入：模块 \(manifest.id) 平台 \(platform) 已采纳（\(state)）")
        return true
    }

    private func saveRecordSnapshot(
        _ record: [String: Any], moduleId: String,
        platform: String
    ) {
        func firstText(_ keys: [String]) -> String {
            for key in keys {
                let text = JSON.dictString(record[key])
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
            }
            return ""
        }
        // 只认 active 记录（墓碑/失效不落快照）；
        // name 可能是模块/平台名，不当昵称
        let state = JSON.dictString(record["state"])
        guard state.isEmpty || state == "active"
        else { return }
        let name = firstText(
            ["nickname", "accountName", "userName",
             "nickName", "displayName"])
        let avatar = firstText(
            ["avatar", "avatarUrl", "avatar_url",
             "headImg", "headUrl", "headimgurl"])
        let signal = ModuleProvider.vipSignal(
            from: record)
        let existing = ModuleProvider.slotSnapshot(
            moduleId: moduleId, slotId: platform)
        guard !name.isEmpty || !avatar.isEmpty
            || signal?.known == true
            || existing != nil else { return }
        // 与旧快照合并：记录缺昵称/头像不冲掉旧
        // 值，VIP unknown/无字段不覆盖已知，
        // known 非会员/过期才清旧 VIP
        var slot = ModuleAccountSlot()
        slot.id = platform
        slot.name = existing?.name.isEmpty == false
            ? existing!.name : platform
        slot.accountName = name.isEmpty
            ? (existing?.accountName ?? "") : name
        slot.loggedIn = true
        slot.known = true
        if let url = URL(string: avatar),
           url.scheme == "https" || url.scheme == "http" {
            slot.avatarURL = url
        } else {
            slot.avatarURL = existing?.avatarURL
        }
        if let signal, signal.known {
            slot.vip = signal.isVip
            slot.vipLabel = signal.isVip
                ? signal.label : ""
            slot.vipTier = signal.tier
            slot.vipKnown = true
            slot.vipExpiresAt = signal.expiresAt
        } else if let existing, existing.vipKnown {
            slot.vip = existing.vip
            slot.vipLabel = existing.vipLabel
            slot.vipTier = existing.vipTier
            slot.vipKnown = true
            slot.vipExpiresAt = existing.vipExpiresAt
        }
        ModuleProvider.saveSlotSnapshot(
            moduleId: moduleId, slot: slot)
    }

    /// 平台 cookie 域名只认源声明：manifest 槽位
    /// 优先；多账号源 manifest/status 都没带
    /// cookieDomains（只有 loginPage 带），旧版据
    /// 此永远拿不到域名、采纳了也不注入网页库，
    /// 免登打开官方页仍是未登录。槽位没给时调源
    /// loginPage 取其声明并缓存（零平台请求，源
    /// 本地返回），宿主不写平台域名表
    private func cookieDomains(
        provider: ModuleProvider, platform: String,
        extra: [String] = []
    ) async -> [String] {
        func normalized(_ raw: [String]) -> [String] {
            var seen = Set<String>()
            return raw.map {
                $0.lowercased().trimmingCharacters(
                    in: .whitespacesAndNewlines)
                    .trimmingCharacters(
                        in: CharacterSet(charactersIn: "."))
            }.filter {
                !$0.isEmpty && seen.insert($0).inserted
            }.sorted {
                // 父域优先（注入挂 .父域 全站可用），
                // www./account. 等子域排后面
                ($0.filter { $0 == "." }.count, $0.count)
                    < ($1.filter { $0 == "." }.count, $1.count)
            }
        }
        // 本平台域根（manifest 槽位声明）：记录/
        // 缓存/status/login 声明的域名必须落在本
        // 平台域根内。manifest hosts 含三家全部
        // 域名，只靠 hosts 白名单挡不住串平台
        // （官方源记录带官方源域名也能过），槽位
        // 域根才是隔离边界；同根兄弟子域放行
        let slotDomains = normalized(
            provider.manifest.accountSlots
                .first(where: { $0.id == platform })?
                .cookieDomains ?? [])
        let platformRoots = Set(slotDomains.compactMap {
            domain -> String? in
            let labels = domain.split(separator: ".")
            guard labels.count >= 2 else { return nil }
            return labels.suffix(2).joined(separator: ".")
        })
        func allowed(_ domains: [String]) -> [String] {
            // 域名白名单（180）：必须命中 manifest
            // hosts 或其子域，防会话种到外域
            // 只捕获 Sendable 的 hosts（183 编译修复）：
            // 闭包里再摸 provider（非 Sendable）报捕获
            // 错误；allowsHost 本就只看 hosts，内联同
            // 口径判定（精确匹配或 *. 通配后缀）
            let hosts = provider.manifest.hosts
            // 平台隔离先行：槽位声明了域根时，域外
            // （含另两家）一律滤掉，hosts 为空也滤
            let inPlatform = domains.filter { domain in
                platformRoots.isEmpty
                    || platformRoots.contains {
                        domain == $0
                            || domain.hasSuffix("." + $0)
                    }
            }
            guard !hosts.isEmpty else { return inPlatform }
            return inPlatform.filter { domain in
                guard domain.contains(".") else {
                    return false
                }
                // 184 编译修复：闭包含 guard 语句后不再
                // 隐式返回，表达式前必须显式 return
                return hosts.contains { rawPattern in
                    let pattern = rawPattern
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        .lowercased()
                    if pattern.hasPrefix("*.") {
                        return domain.lowercased()
                            .hasSuffix(String(pattern.dropFirst(1)))
                    }
                    return !pattern.isEmpty
                        && pattern == domain.lowercased()
                }
                    || hosts.contains {
                        let host = $0.lowercased()
                            .replacingOccurrences(
                                of: "*.", with: "")
                        return host == domain
                            || host.hasSuffix("." + domain)
                            || domain.hasSuffix("." + host)
                    }
            }
        }
        // 记录自带域名最贴这份会话，与槽位声明
        // 取并集（181）：记录只带子集时注入/清
        // 理仍覆盖本平台全表，不漏父域残留
        let slot = allowed(slotDomains)
        let fromRecord = allowed(normalized(extra))
        if !fromRecord.isEmpty || !slot.isEmpty {
            return normalized(fromRecord + slot)
        }
        let cacheKey = provider.manifest.id + ":" + platform
        var cache = (UserDefaults.standard
            .dictionary(forKey: "sessionSyncCookieDomains")
            ?? [:]).compactMapValues { $0 as? [String] }
        if let cached = cache[cacheKey], !cached.isEmpty {
            let hit = allowed(normalized(cached))
            if !hit.isEmpty { return hit }
        }
        // 新设备兜底（181）：manifest/缓存都没有时
        // 先读 status 槽位域名，再调源 loginPage
        // 声明。旧版两条都不走，新设备域名为空、
        // 采纳了也注入不了、免登永远不生效。
        // loginPage 是源本地声明返回（不打开页面、
        // 不向平台探活），只在域名全空时调一次并
        // 落盘缓存，之后不再调
        if let profile = await provider.accountProfile(
            force: false),
           let statusSlot = profile.accounts.first(
               where: { $0.id == platform }) {
            let fromStatus = allowed(normalized(
                statusSlot.cookieDomains))
            if !fromStatus.isEmpty {
                cache[cacheKey] = fromStatus
                UserDefaults.standard.set(
                    cache, forKey: "sessionSyncCookieDomains")
                return fromStatus
            }
        }
        if provider.manifest.hasLoginEntry,
           let raw = try? await provider.login(
               accountId: platform, importFirst: false),
           let dict = raw as? [String: Any] {
            // 登录声明带了平台标识时必须对得上，
            // 防把别平台域名拿来种本平台会话
            let declared = JSON.dictString(
                dict["accountId"] ?? dict["platform"])
            if declared.isEmpty || declared == platform {
                let fromLogin = allowed(normalized(
                    JSON.dictStringArray(
                        dict["cookieDomains"])))
                if !fromLogin.isEmpty {
                    cache[cacheKey] = fromLogin
                    UserDefaults.standard.set(
                        cache,
                        forKey: "sessionSyncCookieDomains")
                    DiaryStore.shared.add(
                        "会话同步域名：模块 \(provider.manifest.id) 平台 \(platform) 已从登录声明取得 cookie 域名并缓存")
                    return fromLogin
                }
            }
        }
        return []
    }

    /// 域名最小覆盖集（222）：去重后丢掉被集合
    /// 里另一个域覆盖的子域。注入一律带前导点，
    /// 父域 cookie 对全部子域生效，被丢的子域
    /// 一份覆盖都不损失；兄弟根域互不覆盖，各
    /// 留一份
    private nonisolated static func minimalDomains(
        _ domains: [String]
    ) -> [String] {
        var seen = Set<String>()
        let unique = domains.filter {
            !$0.isEmpty && seen.insert($0).inserted
        }
        return unique.filter { domain in
            !unique.contains {
                $0 != domain
                    && domain.hasSuffix("." + $0)
            }
        }
    }

    @discardableResult
    private func injectCookies(
        header: String, domains: [String],
        expiresMs: Int64, moduleId: String,
        platform: String = "",
        structured: [[String: Any]]? = nil
    ) async -> Int {
        guard !domains.isEmpty,
              !header.isEmpty || !(structured?.isEmpty ?? true)
        else {
            DiaryStore.shared.add(
                "会话同步注入：模块 \(moduleId) 无 cookie 或未声明域名，未注入网页库")
            return 0
        }
        let store = ModuleWebDataStore.store(
            for: moduleId).httpCookieStore
        // 长久登录：注入 cookie 一律带长效过期（至
        // 少 180 天）。源记录无过期/已临近过期时若
        // 按原样注入会成会话 cookie，重启即丢、要
        // 重新登录；客户端过期只是本地保留期限，服
        // 务端令牌有效性由平台刷新决定，保留住才有
        // 机会被页内刷新续命
        let floor = Date().addingTimeInterval(
            180 * 24 * 3600)
        let recorded = expiresMs > 0
            ? Date(timeIntervalSince1970:
                Double(expiresMs) / 1000) : floor
        let expiry = max(recorded, floor)
        // 先清同名旧 cookie（不同域/路径的残留会
        // 遮蔽新值，官方页读到旧会话判失效）：
        // 名单含结构化 cookie，清理范围只限本平
        // 台域树（含父域 cookie），不碰另两家
        var newNames = Set(header.split(separator: ";")
            .compactMap { pair -> String? in
                let name = pair.split(
                    separator: "=", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces)
                return (name?.isEmpty == false) ? name : nil
            })
        newNames.formUnion(
            Self.structuredCookieNames(structured))
        var seenDomains = Set<String>()
        let normalized = domains
            .map(Self.normalizedDomain)
            .filter {
                !$0.isEmpty && seenDomains.insert($0).inserted
            }
        guard !normalized.isEmpty else { return 0 }
        for cookie in await store.allCookies()
        where newNames.contains(cookie.name)
            && Self.domainInTree(
                cookie.domain, declared: normalized) {
            await store.deleteCookie(cookie)
        }
        var count = 0
        var collapsed = 0
        var injectedNames = Set<String>()
        var injectedTuples = Set<String>()
        // 结构化 cookie 保路径、域收敛到最小覆盖
        // 集（222）：旧版把 domains 当注入目标逐个
        // 种，源旧版 domains 又是 9 域全表，113 名
        // ×6 域=678 条就是这么来的，400 超长头源
        // 头在这。源 1.1.10 起 domains 只留
        // primary，但宿主不能只靠源守规矩——旧
        // 存档、别端旧源导出的记录还会带全表。
        // 规矩在宿主这层定死：目标域里被另一个
        // 目标域覆盖的子域一律不种（种的时候全
        // 带前导点，父域 cookie 子域本来就拿得到，
        // 丢子域不丢任何覆盖），兄弟根域各留一
        // 份。条目之间再对一次账：同名同路径同值
        // 已经种在父域了，后面的子域条目跳过。
        // harvestDomains 是回收清单，宿主从来不
        // 读它当注入目标，这次核过全文件只有这一
        // 处读 domains。域外条目整条丢弃不串平台
        if let structured, !structured.isEmpty {
            struct Pending {
                var name: String
                var value: String
                var domain: String
                var path: String
                var expiry: Date
                var secure: Bool
            }
            var pending: [Pending] = []
            for item in structured {
                let name = JSON.dictString(item["name"])
                    .trimmingCharacters(in: .whitespaces)
                let value = JSON.dictString(item["value"])
                let rawDomain = Self.normalizedDomain(
                    JSON.dictString(item["domain"]))
                guard !name.isEmpty, !value.isEmpty,
                      rawDomain.isEmpty
                        || Self.domainInTree(
                            rawDomain, declared: normalized)
                else { continue }
                var targets = JSON.dictStringArray(
                    item["domains"])
                    .map(Self.normalizedDomain)
                    .filter {
                        Self.domainInTree(
                            $0, declared: normalized)
                    }
                if targets.isEmpty, !rawDomain.isEmpty {
                    targets = [rawDomain]
                }
                guard !targets.isEmpty else { continue }
                let minimal = Self.minimalDomains(targets)
                collapsed += targets.count - minimal.count
                let rawPath = JSON.dictString(item["path"])
                let path = rawPath.hasPrefix("/")
                    ? rawPath : "/"
                var itemExpiryMs = JSON.dictInt64(
                    item["expiresMs"]
                        ?? item["expiresAt"]
                        ?? item["expiry"])
                if itemExpiryMs > 0,
                   itemExpiryMs < 10_000_000_000 {
                    itemExpiryMs *= 1000
                }
                let itemExpiry = itemExpiryMs > 0
                    ? max(expiry, Date(
                        timeIntervalSince1970:
                            Double(itemExpiryMs) / 1000))
                    : expiry
                for target in minimal {
                    pending.append(Pending(
                        name: name, value: value,
                        domain: target, path: path,
                        expiry: itemExpiry,
                        secure: JSON.dictBool(
                            item["secure"])))
                }
            }
            // 父域先种，子域条目才认得出已被覆盖
            pending.sort {
                $0.domain.count < $1.domain.count
            }
            var planted: [Pending] = []
            for entry in pending {
                if planted.contains(where: {
                    $0.name == entry.name
                        && $0.path == entry.path
                        && $0.value == entry.value
                        && (entry.domain == $0.domain
                            || entry.domain.hasSuffix(
                                "." + $0.domain))
                }) {
                    collapsed += 1
                    continue
                }
                let tuple = entry.name + "|" + entry.domain
                    + "|" + entry.path
                guard injectedTuples.insert(tuple)
                    .inserted else { continue }
                var properties:
                    [HTTPCookiePropertyKey: Any] = [
                    .name: entry.name,
                    .value: entry.value,
                    .domain: "." + entry.domain,
                    .path: entry.path,
                    .expires: entry.expiry,
                ]
                if entry.secure {
                    properties[.secure] = "TRUE"
                }
                if let cookie = HTTPCookie(
                    properties: properties) {
                    await store.setCookie(cookie)
                    count += 1
                    injectedNames.insert(entry.name)
                    planted.append(entry)
                }
            }
        }
        // header 补齐结构化没注入到的名（结构化
        // 条目域外被滤/缺项时不丢会话）：种到本
        // 平台每个根域（声明域的最小覆盖集），
        // 不再全压第一个域名、也不逐子域种
        let roots = Self.minimalDomains(normalized)
        for pair in header.split(separator: ";") {
            let parts = pair.split(
                separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(
                in: .whitespaces)
            let value = parts[1].trimmingCharacters(
                in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty,
                  !injectedNames.contains(name)
            else { continue }
            for domain in roots {
                let tuple = name + "|" + domain + "|/"
                guard injectedTuples.insert(tuple)
                    .inserted else { continue }
                let properties: [HTTPCookiePropertyKey: Any] = [
                    .name: name,
                    .value: value,
                    .domain: "." + domain,
                    .path: "/",
                    .secure: "TRUE",
                    .expires: expiry,
                ]
                if let cookie = HTTPCookie(
                    properties: properties) {
                    await store.setCookie(cookie)
                    count += 1
                    injectedNames.insert(name)
                }
            }
        }
        DiaryStore.shared.add(
            "会话同步注入：模块 \(moduleId)"
                + (platform.isEmpty ? "" : " 平台 \(platform)")
                + " 已注入 cookie \(count) 条（\(injectedNames.count) 名"
                + (collapsed > 0
                    ? "，domains 全表收敛省 \(collapsed) 条逐域重复"
                    : "")
                + "）到网页库")
        return count
    }

    /// 清本平台域树 cookie（含父域 cookie）：
    /// 多轮重列重试，验净才回 true；只删声明
    /// 域树内，另两家 cookie 不受影响
    @discardableResult
    private func clearCookies(
        domains: [String], moduleId: String
    ) async -> Bool {
        var seen = Set<String>()
        let normalized = domains
            .map(Self.normalizedDomain)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !normalized.isEmpty else { return false }
        let store = ModuleWebDataStore.store(
            for: moduleId).httpCookieStore
        for attempt in 0..<3 {
            let residual = await store.allCookies()
                .filter {
                    Self.domainInTree(
                        $0.domain, declared: normalized)
                }
            if residual.isEmpty { return true }
            for cookie in residual {
                await store.deleteCookie(cookie)
            }
            if attempt < 2 {
                try? await Task.sleep(
                    nanoseconds: 150_000_000)
            }
        }
        return await store.allCookies().allSatisfy {
            !Self.domainInTree(
                $0.domain, declared: normalized)
        }
    }


    // MARK: - 服务端密钥信封（三端自动同密钥）

    /// 绿果登录/注册成功后调用（密码只在本机派生
    /// 包裹密钥，绝不落盘/进日记/明文上送信封接
    /// 口）：拉信封解包采纳，或首台设备把本机密钥
    /// 包裹上传。完成后拉会话。服务端还没上
    /// /session-key 时静默保留本机密钥、推送暂停
    /// （见 exportAndPushNow 门控），不影响登录
    nonisolated func syncKeyEnvelopeAndPull(password: String) {
        Task { @MainActor in
            _ = await self.alignAndPull(password: password)
        }
    }

    /// 对齐信封并拉会话，返回真结果（账号页据此
    /// 报已对齐/未完成，不再登录成功就先报已对
    /// 齐）。与登录自动对齐共用单飞信封任务；拉
    /// 取排队不丢弃，对齐后必有一次新密钥拉取
    func alignAndPull(password: String) async -> Bool {
        if let existing = envelopeTask {
            _ = await existing.value
        }
        // 信封已对齐是本机自证（181）：10 分钟内
        // 没向服务端核过 keyId 就真跑一轮信封同
        // 步，服务端信封被换/被删能查出来，不再
        // 自证通过就假报已对齐
        let username = OwnAccountStore.shared.state.username
        let recentlyVerified = serverVerifiedAt[username]
            .map { Date().timeIntervalSince($0) < 600 }
            ?? false
        if !envelopeReady() || !recentlyVerified {
            envelopeGeneration += 1
            let generation = envelopeGeneration
            let task = Task { @MainActor in
                await self.syncKeyEnvelope(password: password)
            }
            envelopeTask = task
            let ok = await task.value
            if envelopeGeneration == generation {
                envelopeTask = nil
            }
            if !ok { return false }
        }
        await flushPendingCookieClears()
        await flushDirty()
        await pullNow(force: true)
        // 对齐后立刻恢复注入并刷新槽位（181）：
        // 旧版对齐完还要等下次回前台才注入/刷新，
        // 免登采纳被拖数小时
        await restoreLocalSessions(force: true)
        importRevision += 1
        return envelopeReady() && !needsKeyAlignment
    }

    /// 显式重置同步密钥（181）：信封解不开且本
    /// 机密钥与服务端 keyId 不一致时，自动流程
    /// 绝不覆盖（防毁三端密钥假报成功）；用户在
    /// 账号页确认后才走这里——用本机密钥重包裹
    /// 覆盖，旧会话密文作废、需重新登录多账号源。
    /// 调用方须先经服务端验密码
    func resetKeyEnvelope(password: String) async -> Bool {
        let username = OwnAccountStore.shared.state.username
        guard OwnAccountStore.shared.isLoggedIn,
              !username.isEmpty, !password.isEmpty,
              let keyData = localKeyData(create: true)
        else { return false }
        let fetched = await request(
            path: "session-key", method: "GET", body: nil)
        let base = fetched.status == 200
            ? JSON.dictInt64(fetched.dict["updatedAt"]) : 0
        let status = await uploadKeyEnvelope(
            keyData: keyData, password: password,
            username: username, baseUpdatedAt: base)
        guard status == 200,
              await verifyUploadedEnvelope(keyData: keyData)
        else {
            syncNotice = "重置免登密钥失败，请检查网络后重试"
            return false
        }
        markEnvelopeSynced(
            username: username, keyData: keyData)
        // 旧密钥密文作废：清 seen/指纹，本机记录
        // 用新密钥全量重推
        var seen = seenUpdatedAt
        seen = seen.filter {
            !$0.key.hasPrefix("v2:" + username + ":")
        }
        seenUpdatedAt = seen
        var prints = pushedFingerprints
        prints = prints.filter {
            !$0.key.hasPrefix(username + ":")
        }
        pushedFingerprints = prints
        DiaryStore.shared.add(
            "会话同步：用户确认重置同步密钥，旧会话密文作废")
        await reexportAll()
        await pullNow(force: true)
        importRevision += 1
        return true
    }

    /// 上传后回读核验（181）：PUT 200 不算数，
    /// 服务端存的 keyId 与本机一致才报成功
    private func verifyUploadedEnvelope(
        keyData: Data
    ) async -> Bool {
        let fetched = await request(
            path: "session-key", method: "GET", body: nil)
        guard fetched.status == 200,
              JSON.dictString(fetched.dict["keyId"])
                  == Self.keyFingerprint(data: keyData)
        else { return false }
        serverVerifiedAt[
            OwnAccountStore.shared.state.username] = Date()
        return true
    }

    private func syncKeyEnvelope(password: String) async -> Bool {
        let username = OwnAccountStore.shared.state.username
        guard OwnAccountStore.shared.isLoggedIn,
              !username.isEmpty, !password.isEmpty else {
            return false
        }
        // 最多两轮：PUT 撞 409（另一端刚上传）就
        // 重新拉取采纳，不强覆盖
        for _ in 0..<2 {
            let fetched = await request(
                path: "session-key", method: "GET", body: nil)
            if fetched.status == 200 {
                let base = JSON.dictInt64(
                    fetched.dict["updatedAt"])
                if let adopted = await Self.unwrapKeyEnvelope(
                    fetched.dict, password: password,
                    username: username) {
                    let changed = localKeyData(create: false)
                        != adopted
                    guard KeychainData.write(
                        adopted,
                        account: "sync-key-v1:\(username)")
                    else { return false }
                    guard OwnAccountStore.shared.state
                            .username == username else {
                        return false
                    }
                    serverVerifiedAt[username] = Date()
                    markEnvelopeSynced(
                        username: username, keyData: adopted)
                    DiaryStore.shared.add(changed
                        ? "会话同步：已拉取密钥信封并采纳三端共用密钥"
                        : "会话同步：密钥信封已确认，三端共用密钥一致")
                    if changed {
                        // 本机旧密钥推过的会话密文其他端
                        // 解不开，用新密钥把本地记录重推
                        // 一遍（updatedAt 旧于服务端会被
                        // 409 挡下，不覆盖更新的会话）
                        await reexportAll()
                    }
                    return true
                }
                // 解不开（181 防覆盖假报成功）：只有
                // 本机密钥指纹与服务端 keyId 一致
                // （确是同一把、只是密码换了）才用
                // 当前密码重新包裹；不一致说明本机
                // 密钥不是三端共用那把，覆盖信封会
                // 毁掉其他端密钥——停下明说，等用户
                // 在账号页确认重置
                guard let keyData = localKeyData(create: false),
                      Self.keyFingerprint(data: keyData)
                          == JSON.dictString(
                              fetched.dict["keyId"]) else {
                    needsKeyAlignment = true
                    syncNotice = "免登密钥信封解不开，未覆盖服务端；如忘记旧密码可在下方重置（需重新登录多账号源）"
                    DiaryStore.shared.add(
                        "会话同步：信封解不开且本机密钥与服务端不一致，未覆盖，待用户确认重置")
                    return false
                }
                let status = await uploadKeyEnvelope(
                    keyData: keyData, password: password,
                    username: username, baseUpdatedAt: base)
                if status == 200 {
                    guard await verifyUploadedEnvelope(
                        keyData: keyData) else { return false }
                    markEnvelopeSynced(
                        username: username, keyData: keyData)
                    DiaryStore.shared.add(
                        "会话同步：旧密钥信封已用当前密码重新包裹上传并回读核验")
                    return true
                }
                if status != 409 { return false }
                continue
            }
            if fetched.status == 404 {
                // 无信封（或服务端还没上端点）：首台
                // 设备上传本机密钥；端点不存在时 PUT
                // 同样 404，保留本机密钥不报错
                guard let keyData = localKeyData(create: true)
                else { return false }
                let status = await uploadKeyEnvelope(
                    keyData: keyData, password: password,
                    username: username, baseUpdatedAt: 0)
                if status == 200 {
                    guard await verifyUploadedEnvelope(
                        keyData: keyData) else { return false }
                    markEnvelopeSynced(
                        username: username, keyData: keyData)
                    DiaryStore.shared.add(
                        "会话同步：已上传密钥信封并回读核验，其他端登录绿果账号即同密钥")
                    return true
                }
                if status == 404 || status == 405 {
                    DiaryStore.shared.add(
                        "会话同步：服务端尚无密钥信封端点，推送暂停待服务端升级")
                    return false
                }
                if status != 409 { return false }
                continue
            }
            syncNotice = fetched.status == 401
                ? "绿果登录已过期，请重新登录后对齐免登"
                : "连不上绿果同步服务，免登对齐稍后自动重试"
            if fetched.status == 401 {
                OwnAccountStore.shared.markSessionExpired()
            }
            DiaryStore.shared.add(
                "会话同步：密钥信封拉取失败（状态 \(fetched.status)），保留本机密钥")
            return false
        }
        return false
    }

    private func reexportAll() async {
        guard let moduleStore else { return }
        for module in moduleStore.modules
        where module.enabled
            && module.manifest?.hasSessionSync == true {
            if let provider = moduleStore.provider(
                for: module.id) {
                await exportAndPushNow(
                    provider: provider, force: true)
            }
        }
    }

    private func uploadKeyEnvelope(
        keyData: Data, password: String,
        username: String, baseUpdatedAt: Int64
    ) async -> Int {
        guard let body = await Self.wrapKeyEnvelope(
            keyData: keyData, password: password,
            username: username, baseUpdatedAt: baseUpdatedAt)
        else { return 0 }
        return await request(
            path: "session-key", method: "PUT", body: body
        ).status
    }

    /// 信封是否已与服务端对齐（本机密钥指纹与上次
    /// 信封同步记录一致）。换账号/密钥被换掉即失效
    private func envelopeReady() -> Bool {
        let username = OwnAccountStore.shared.state.username
        guard !username.isEmpty,
              let keyData = localKeyData(create: false),
              let synced = (UserDefaults.standard
                  .dictionary(forKey: "sessionSyncKeyEnvelope")
                  ?? [:])[username] as? String
        else { return false }
        return synced == Self.keyFingerprint(data: keyData)
    }

    private func markEnvelopeSynced(
        username: String, keyData: Data
    ) {
        var all = UserDefaults.standard
            .dictionary(forKey: "sessionSyncKeyEnvelope") ?? [:]
        all[username] = Self.keyFingerprint(data: keyData)
        UserDefaults.standard.set(
            all, forKey: "sessionSyncKeyEnvelope")
        needsKeyAlignment = false
    }

    // 信封格式（三端统一，安卓/TV 同口径实现）：
    // PBKDF2-HMAC-SHA256(password, salt16, 600000)
    // 派生包裹密钥，AES-256-GCM 加密原始 32 字节
    // 同步密钥，AAD=lvguo-session-key-envelope|v1|
    // {username}，ciphertext=密文+tag、nonce/salt
    // 均标准 base64，keyId=SHA256(同步密钥) 前 8
    // 字节 hex。密码只参与本地派生。
    private nonisolated static func wrapKeyEnvelope(
        keyData: Data, password: String,
        username: String, baseUpdatedAt: Int64
    ) async -> [String: Any]? {
        guard keyData.count == 32,
              let salt = randomData(count: 16) else { return nil }
        let iterations = 600_000
        guard let wrapKey = await deriveWrapKey(
            password: password, salt: salt,
            iterations: iterations),
            let sealed = try? AES.GCM.seal(
                keyData, using: SymmetricKey(data: wrapKey),
                authenticating: envelopeAAD(username: username))
        else { return nil }
        return [
            "ciphertext": (sealed.ciphertext + sealed.tag)
                .base64EncodedString(),
            "nonce": sealed.nonce.withUnsafeBytes {
                Data($0)
            }.base64EncodedString(),
            "salt": salt.base64EncodedString(),
            "alg": "PBKDF2-HMAC-SHA256+AES-256-GCM",
            "iterations": iterations,
            "version": 1,
            "keyId": keyFingerprint(data: keyData),
            "updatedAt": Int64(
                Date().timeIntervalSince1970 * 1000),
            "baseUpdatedAt": baseUpdatedAt,
        ]
    }

    private nonisolated static func unwrapKeyEnvelope(
        _ envelope: [String: Any], password: String,
        username: String
    ) async -> Data? {
        let iterations = JSON.dictInt(envelope["iterations"])
        guard JSON.dictInt(envelope["version"]) == 1,
              JSON.dictString(envelope["alg"])
                  == "PBKDF2-HMAC-SHA256+AES-256-GCM",
              (100_000...2_000_000).contains(iterations),
              let salt = Data(base64Encoded:
                  JSON.dictString(envelope["salt"])),
              (16...32).contains(salt.count),
              let nonceData = Data(base64Encoded:
                  JSON.dictString(envelope["nonce"])),
              nonceData.count == 12,
              let sealedData = Data(base64Encoded:
                  JSON.dictString(envelope["ciphertext"])),
              sealedData.count == 48,
              let nonce = try? AES.GCM.Nonce(data: nonceData),
              let wrapKey = await deriveWrapKey(
                  password: password, salt: salt,
                  iterations: iterations),
              let box = try? AES.GCM.SealedBox(
                  nonce: nonce,
                  ciphertext: sealedData.dropLast(16),
                  tag: sealedData.suffix(16)),
              let keyData = try? AES.GCM.open(
                  box, using: SymmetricKey(data: wrapKey),
                  authenticating: envelopeAAD(
                      username: username)),
              keyData.count == 32,
              keyFingerprint(data: keyData)
                  == JSON.dictString(envelope["keyId"])
        else { return nil }
        return keyData
    }

    private nonisolated static func envelopeAAD(
        username: String
    ) -> Data {
        Data("lvguo-session-key-envelope|v1|\(username)".utf8)
    }

    /// PBKDF2 放后台线程跑（60 万轮不卡登录界面）
    private nonisolated static func deriveWrapKey(
        password passphrase: String, salt: Data, iterations: Int
    ) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            var derived = [UInt8](repeating: 0, count: 32)
            let passphraseBytes: [Int8] =
                Array(passphrase.utf8).map { Int8(bitPattern: $0) }
            let saltBytes: [UInt8] = Array(salt)
            let status: Int32 = CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                passphraseBytes, passphraseBytes.count,
                saltBytes, saltBytes.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                UInt32(iterations),
                &derived, derived.count)
            return status == kCCSuccess ? Data(derived) : nil
        }.value
    }

    private nonisolated static func randomData(
        count: Int
    ) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(
            kSecRandomDefault, count, &bytes)
            == errSecSuccess else { return nil }
        return Data(bytes)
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
        guard let box else { return nil }
        // 先试过渡统一 AAD，再试本模块 AAD
        // （过渡期个别端先行写出的信封也能解）
        let candidates = [
            aad(moduleId: moduleId, platform: platform),
            Data(("lvguo-session-sync|v1|"
                + moduleId + "|" + platform).utf8),
        ]
        for candidate in candidates {
            if let plain = try? AES.GCM.open(
                box, using: key,
                authenticating: candidate),
               let record = (try? JSONSerialization
                   .jsonObject(with: plain))
                   as? [String: Any] {
                return record
            }
        }
        return nil
    }

    private func aad(moduleId: String, platform: String) -> Data {
        Data("lvguo-session-sync|v1|\(moduleId)|\(platform)".utf8)
    }

    private func keyFingerprint(_ key: SymmetricKey) -> String {
        Self.keyFingerprint(
            data: key.withUnsafeBytes { Data($0) })
    }

    private nonisolated static func keyFingerprint(
        data: Data
    ) -> String {
        SHA256.hash(data: data).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 密文 alg 里的加密密钥指纹（encrypt 写
    /// "AES-256-GCM;key=<指纹>"）：解密失败时
    /// 据此分清旧密钥密文与未对齐，旧端密文
    /// 没带指纹回空串走原判定
    private nonisolated static func blobKeyFingerprint(
        _ blob: [String: Any]?
    ) -> String {
        guard let blob else { return "" }
        let alg = JSON.dictString(blob["alg"])
        guard let range = alg.range(of: "key=") else {
            return ""
        }
        return String(alg[range.upperBound...])
            .trimmingCharacters(in: .whitespaces)
    }

    /// 独立随机同步密钥：首次用时生成 32 字节存
    /// Keychain，按绿果账号分开（换账号不串钥）。
    /// 跨端分发走服务端密钥信封（见上），密钥本身
    /// 绝不进源/服务端明文/日记
    private func syncKey() -> SymmetricKey? {
        // 加密/解密不自动生成密钥（181）：没有就
        // 是没对齐，生成新密钥只会解不开还污染
        // 信封比对。生成只发生在信封首传/重置
        localKeyData(create: false).map {
            SymmetricKey(data: $0)
        }
    }

    private func localKeyData(create: Bool) -> Data? {
        let username = OwnAccountStore.shared.state.username
        guard !username.isEmpty else { return nil }
        let account = "sync-key-v1:\(username)"
        switch KeychainData.readResult(account: account) {
        case .found(let data) where data.count == 32:
            return data
        case .found:
            // 长度不对的残留值不覆盖生成：先报失败
            // 待对齐流程处理，不静默换钥
            return nil
        case .failed:
            // 读取失败（未解锁等）不当没有（181）：
            // 生成新密钥会覆盖真密钥、三端全解不开
            return nil
        case .notFound:
            break
        }
        guard create, let data = Self.randomData(count: 32),
              KeychainData.write(data, account: account)
        else { return nil }
        DiaryStore.shared.add(
            "会话同步：已生成独立随机同步密钥并存入钥匙串")
        return data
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
        // 代理（181 合并核验）：会话同步走全局
        // 代理设置，不再 URLSession.shared
        let session = ProxySettings.makeSession(
            ephemeral: true)
        defer { session.finishTasksAndInvalidate() }
        // 连不上自愈重试（181）：网络失败/5xx 退避
        // 重试两次，GET/PUT 均幂等；4xx 不重试
        for attempt in 0..<3 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds:
                    UInt64(attempt) * 800_000_000)
            }
            guard let (data, response) = try? await session
                .data(for: request),
                let http = response as? HTTPURLResponse
            else { continue }
            if http.statusCode >= 500, attempt < 2 {
                continue
            }
            let dict = (try? JSONSerialization.jsonObject(
                with: data)) as? [String: Any] ?? [:]
            return (http.statusCode, dict)
        }
        return (0, [:])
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
/// OwnSyncKeychain 的 token 存取同服务不同账号）。
/// 181：ThisDeviceOnly 不进 iCloud 钥匙串同步；
/// 写走 SecItemUpdate 原子更新，不先删后加
/// （删完加失败密钥就没了）；读区分不存在与
/// 读取失败，失败不当没有
enum KeychainData {
    private static let service = "com.lvguo.video.session-sync"

    enum ReadResult {
        case found(Data)
        case notFound
        case failed(OSStatus)
    }

    static func readResult(account: String) -> ReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(
            query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            return .found(data)
        }
        if status == errSecItemNotFound { return .notFound }
        return .failed(status)
    }

    static func read(account: String) -> Data? {
        if case .found(let data) = readResult(account: account) {
            return data
        }
        return nil
    }

    @discardableResult
    static func write(_ data: Data, account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String:
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(
            base as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return read(account: account) == data
        }
        guard updateStatus == errSecItemNotFound else {
            return false
        }
        var insert = base
        for (key, value) in attributes { insert[key] = value }
        guard SecItemAdd(
            insert as CFDictionary, nil) == errSecSuccess
        else { return false }
        return read(account: account) == data
    }
}
