import Foundation
import Combine
import CommonCrypto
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
/// 话密文随之作废、需重新登录爱优腾。export 记录整体 JSON 用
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

    /// 已缓存的平台 cookie 域名（退出清 cookie 共用）
    func cachedCookieDomains(
        moduleId: String, slotId: String
    ) -> [String] {
        let cache = (UserDefaults.standard
            .dictionary(forKey: "sessionSyncCookieDomains")
            ?? [:]).compactMapValues { $0 as? [String] }
        return cache[moduleId + ":" + slotId] ?? []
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
        }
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
        provider: ModuleProvider, force: Bool = false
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
        guard envelopeReady() else {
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
            let records = dict["records"] as? [[String: Any]],
            !records.isEmpty else {
            // 导出失败也记 outbox（181）：墓碑在这
            // 一步丢了，其他端会把已退出会话复活
            markDirty(manifest.id)
            DiaryStore.shared.add(
                "会话同步导出：模块 \(manifest.id) 无可导出记录，已记待补推")
            return false
        }
        var pushed = 0
        var stale = 0
        var failed = 0
        let username = OwnAccountStore.shared.state.username
        guard !username.isEmpty else {
            markDirty(manifest.id)
            return false
        }
        for record in records {
            let platform = JSON.dictString(record["platform"])
            guard !platform.isEmpty else { continue }
            // 同一记录（内容指纹一致）不重复 PUT：
            // 刷新后的 cookie 会让记录变化、指纹随之
            // 变，最新会话照常同步；没变化不打服务端、
            // 不复活其他端已墓碑的会话。密钥更换后
            // reexportAll 走 force 绕过
            let printKey = username + ":" + manifest.id
                + ":" + platform
            let fingerprint = Self.recordFingerprint(record)
            if !force, !fingerprint.isEmpty,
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
                seen["v2:" + username + ":" + manifest.id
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
            } else {
                failed += 1
                markDirty(manifest.id)
                if status == 401 {
                    syncNotice = "绿果登录已过期，爱优腾免登同步暂停，请重新登录"
                    OwnAccountStore.shared
                        .markSessionExpired()
                } else if status == 0 {
                    syncNotice = "连不上绿果同步服务，爱优腾免登稍后自动重试"
                }
            }
        }
        DiaryStore.shared.add(
            "会话同步推送：模块 \(manifest.id) 记录 \(records.count) 条，成功 \(pushed) 条，服务端已有更新 \(stale) 条")
        if stale > 0 {
            await pullNow(force: true)
        }
        if failed == 0 { syncNotice = nil }
        return failed == 0
    }

    // MARK: - 拉取导入（启动/回前台/绿果登录后）

    nonisolated func pullAll(force: Bool = false) {
        Task { @MainActor in
            await self.flushDirty()
            await self.pullNow(force: force)
            await self.restoreLocalSessions(force: force)
        }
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
        force: Bool
    ) async {
        if !force,
           Date().timeIntervalSince(lastRestoreAt) < 60 {
            return
        }
        guard let moduleStore else { return }
        lastRestoreAt = Date()
        for module in moduleStore.modules
        where module.enabled
            && module.manifest?.hasSessionSync == true {
            guard let provider = moduleStore.provider(
                for: module.id),
                let raw = await provider.accountEntry(
                    action: provider.manifest
                        .sessionSyncExportAction,
                    timeout: 20),
                let dict = Self.unwrap(raw),
                let records = dict["records"]
                    as? [[String: Any]] else { continue }
            for record in records
            where JSON.dictString(record["state"])
                == "active" {
                let platform = JSON.dictString(
                    record["platform"])
                let domains = await cookieDomains(
                    provider: provider, platform: platform,
                    extra: JSON.dictStringArray(
                        record["cookieDomains"]))
                guard !platform.isEmpty,
                      !domains.isEmpty,
                      !(await hasCookies(
                          domains: domains,
                          moduleId: module.id,
                          header: JSON.dictString(
                              record["cookie"])))
                else { continue }
                await injectCookies(
                    header: JSON.dictString(
                        record["cookie"]),
                    domains: domains,
                    expiresMs: JSON.dictInt64(
                        record["cookieExpiresAt"]),
                    moduleId: module.id,
                    structured: record["cookies"]
                        as? [[String: Any]])
                DiaryStore.shared.add(
                    "会话恢复：模块 \(module.id) 平台 \(platform) 网页库无 cookie，已用源存档会话恢复注入")
            }
        }
    }

    private func hasCookies(
        domains: [String], moduleId: String,
        header: String = ""
    ) async -> Bool {
        // 按待注入 cookie 名核对（180）：任意游客
        // cookie 不冒充会话在位
        let names = Set(header.split(separator: ";")
            .compactMap { pair -> String? in
                let name = pair.split(
                    separator: "=", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces)
                return (name?.isEmpty == false) ? name : nil
            })
        if !names.isEmpty {
            let store = ModuleWebDataStore.store(
                for: moduleId).httpCookieStore
            let normalizedDomains = domains.map {
                $0.lowercased().trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            }
            let existing = Set(await store.allCookies()
                .filter { cookie in
                    guard !cookie.value.isEmpty else {
                        return false
                    }
                    let domain = cookie.domain.lowercased()
                        .trimmingCharacters(
                            in: CharacterSet(
                                charactersIn: "."))
                    return normalizedDomains.contains {
                        domain == $0
                            || domain.hasSuffix("." + $0)
                    }
                }
                .map(\.name))
            return names.isSubset(of: existing)
        }
        let normalized = domains.map {
            $0.lowercased().trimmingCharacters(
                in: CharacterSet(charactersIn: "."))
        }
        let store = ModuleWebDataStore.store(
            for: moduleId).httpCookieStore
        return await store.allCookies().contains { cookie in
            let domain = cookie.domain.lowercased()
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            return normalized.contains {
                domain == $0 || domain.hasSuffix("." + $0)
            }
        }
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
            syncNotice = "绿果登录已过期，爱优腾免登同步暂停，请重新登录"
            OwnAccountStore.shared.markSessionExpired()
            return
        }
        guard listResult.status == 200,
              let metas = listResult.dict["sessions"]
                  as? [[String: Any]] else {
            syncNotice = "连不上绿果同步服务，爱优腾免登稍后自动重试"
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
        if metas.isEmpty {
            // 无远端会话但信封未对齐：仍提示对齐，
            // 否则本机登录爱优腾后推送被门控静默挡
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
                guard let blob = await get(
                    path: "sessions/\(platform)"),
                    let record = decrypt(
                        blob: blob,
                        moduleId: provider.manifest.id,
                        platform: platform) else {
                    // 解密失败：保留本地会话，不记账、
                    // 不清登录。待对齐卡只在真没对齐
                    // 时出现，对齐了还解不开不拿卡糊弄
                    decryptFailures += 1
                    if !envelopeReady() {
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
        return records.contains {
            JSON.dictString($0["platform"]) == platform
                && JSON.dictInt64($0["updatedAt"]) >= updatedAt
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
            })
        else { return false }
        let applied = JSON.dictBool(result["applied"])
        if !applied {
            // 源裁决不采纳（本地同版/更新）但网页库
            // 已无该平台 cookie（被清理/重装后源存
            // 档还在）：仍注入恢复免登，不重复登录；
            // 网页库有 cookie 则尊重裁决不动
            let state = JSON.dictString(record["state"])
            let domains = await cookieDomains(
                provider: provider, platform: platform,
                extra: JSON.dictStringArray(
                    record["cookieDomains"]))
            // 按待注入 cookie 名核对（181）：游客
            // cookie 在位不算会话在位，不烧免登机会
            if state == "active", !domains.isEmpty,
               !(await hasCookies(
                   domains: domains,
                   moduleId: manifest.id,
                   header: JSON.dictString(
                       record["cookie"]))) {
                let injected = await injectCookies(
                    header: JSON.dictString(record["cookie"]),
                    domains: domains,
                    expiresMs: JSON.dictInt64(
                        record["cookieExpiresAt"]),
                    moduleId: manifest.id,
                    structured: record["cookies"]
                        as? [[String: Any]])
                guard injected > 0 else {
                    DiaryStore.shared.add(
                        "会话同步导入：模块 \(manifest.id) 平台 \(platform) 未采纳且 cookie 未注入，未记账待重试")
                    return false
                }
                ModuleProvider.invalidateAccountProfileCache(
                    moduleId: manifest.id)
                importRevision += 1
                DiaryStore.shared.add(
                    "会话同步导入：模块 \(manifest.id) 平台 \(platform) 未采纳但网页库为空，已注入恢复")
                return true
            }
            // 未采纳且没注入（域名拿不到等）：不记账，
            // 下次拉取重试，不把免登机会一次烧掉；
            // 本地已有更新会话时源裁决不采纳属正常，
            // 网页库有 cookie 也算已处理
            if state != "active" {
                guard !domains.isEmpty else { return false }
                await clearCookies(
                    domains: domains, moduleId: manifest.id)
                let cleared = !(await hasCookies(
                    domains: domains, moduleId: manifest.id))
                if cleared { importRevision += 1 }
                return cleared
            }
            return !domains.isEmpty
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
                structured: record["cookies"]
                    as? [[String: Any]])
            guard injected > 0,
                  await hasCookies(
                      domains: domains,
                      moduleId: manifest.id,
                      header: JSON.dictString(
                          record["cookie"]))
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
            await clearCookies(
                domains: domains, moduleId: manifest.id)
            guard !(await hasCookies(
                domains: domains, moduleId: manifest.id))
            else { return false }
            ModuleProvider.clearSlotSnapshot(
                moduleId: manifest.id, slotId: platform)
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
        let name = firstText(
            ["nickname", "accountName", "userName",
             "displayName", "name"])
        let avatar = firstText(
            ["avatar", "avatarUrl", "avatar_url",
             "headImg", "headUrl"])
        guard !name.isEmpty || !avatar.isEmpty else { return }
        var slot = ModuleAccountSlot()
        slot.id = platform
        slot.name = platform
        slot.accountName = name
        slot.loggedIn = true
        slot.known = true
        if let url = URL(string: avatar),
           url.scheme == "https" || url.scheme == "http" {
            slot.avatarURL = url
        }
        ModuleProvider.saveSlotSnapshot(
            moduleId: moduleId, slot: slot)
    }

    /// 平台 cookie 域名只认源声明：manifest 槽位
    /// 优先；爱优腾 manifest/status 都没带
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
        func allowed(_ domains: [String]) -> [String] {
            // 域名白名单（180）：必须命中 manifest
            // hosts 或其子域，防会话种到外域
            // 只捕获 Sendable 的 hosts（183 编译修复）：
            // 闭包里再摸 provider（非 Sendable）报捕获
            // 错误；allowsHost 本就只看 hosts，内联同
            // 口径判定（精确匹配或 *. 通配后缀）
            let hosts = provider.manifest.hosts
            guard !hosts.isEmpty else { return domains }
            return domains.filter { domain in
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
        // 记录自带域名最贴这份会话，优先认（181）
        let fromRecord = allowed(normalized(extra))
        if !fromRecord.isEmpty { return fromRecord }
        let slot = allowed(normalized(
            provider.manifest.accountSlots
                .first(where: { $0.id == platform })?
                .cookieDomains ?? []))
        if !slot.isEmpty { return slot }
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
               accountId: platform),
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

    @discardableResult
    private func injectCookies(
        header: String, domains: [String],
        expiresMs: Int64, moduleId: String,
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
        // 遮蔽新值，官方页读到旧会话判失效）
        let newNames = Set(header.split(separator: ";")
            .compactMap { pair -> String? in
                let name = pair.split(
                    separator: "=", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces)
                return (name?.isEmpty == false) ? name : nil
            })
        let normalized = domains.map {
            $0.lowercased().trimmingCharacters(
                in: CharacterSet(charactersIn: "."))
        }
        for cookie in await store.allCookies()
        where newNames.contains(cookie.name) {
            let cookieDomain = cookie.domain.lowercased()
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            if normalized.contains(where: {
                cookieDomain == $0
                    || cookieDomain.hasSuffix("." + $0)
            }) {
                await store.deleteCookie(cookie)
            }
        }
        var count = 0
        // 结构化 cookie 保域保路径（181）：记录带
        // cookies 数组时逐条按原 domain/path 注入
        // （域名须在声明白名单内），不再全压首父域
        if let structured, !structured.isEmpty {
            for item in structured {
                let name = JSON.dictString(item["name"])
                let value = JSON.dictString(item["value"])
                let rawDomain = JSON.dictString(item["domain"])
                    .lowercased().trimmingCharacters(
                        in: CharacterSet(charactersIn: "."))
                guard !name.isEmpty, !value.isEmpty,
                      normalized.contains(where: {
                          rawDomain == $0
                              || rawDomain.hasSuffix("." + $0)
                      }) else { continue }
                let path = JSON.dictString(item["path"])
                let itemExpiryMs = JSON.dictInt64(
                    item["expiresMs"])
                let itemExpiry = itemExpiryMs > 0
                    ? max(expiry, Date(
                        timeIntervalSince1970:
                            Double(itemExpiryMs) / 1000))
                    : expiry
                var properties: [HTTPCookiePropertyKey: Any] = [
                    .name: name,
                    .value: value,
                    .domain: "." + rawDomain,
                    .path: path.hasPrefix("/") ? path : "/",
                    .expires: itemExpiry,
                ]
                if JSON.dictBool(item["secure"]) {
                    properties[.secure] = "TRUE"
                }
                if let cookie = HTTPCookie(
                    properties: properties) {
                    await store.setCookie(cookie)
                    count += 1
                }
            }
            if count > 0 {
                DiaryStore.shared.add(
                    "会话同步注入：模块 \(moduleId) 已按原域路径注入 cookie \(count) 条到网页库")
                return count
            }
        }
        // 只有 header 串时域/路径已丢：种到每个根
        // 域（非其他声明域子域的域），跨域平台的
        // cookie 不再全压到第一个父域上失效
        let roots = normalized.filter { domain in
            !normalized.contains {
                $0 != domain && domain.hasSuffix("." + $0)
            }
        }
        for pair in header.split(separator: ";") {
            let parts = pair.split(
                separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(
                in: .whitespaces)
            let value = parts[1].trimmingCharacters(
                in: .whitespaces)
            guard !name.isEmpty else { continue }
            for domain in roots {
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
                }
            }
        }
        DiaryStore.shared.add(
            "会话同步注入：模块 \(moduleId) 已注入 cookie \(count) 条到网页库")
        return count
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
    /// 覆盖，旧会话密文作废、需重新登录爱优腾。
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
                    syncNotice = "免登密钥信封解不开，未覆盖服务端；如忘记旧密码可在下方重置（需重新登录爱优腾）"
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
        Self.keyFingerprint(
            data: key.withUnsafeBytes { Data($0) })
    }

    private nonisolated static func keyFingerprint(
        data: Data
    ) -> String {
        SHA256.hash(data: data).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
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
