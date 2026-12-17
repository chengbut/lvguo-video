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
    static let shared = SessionSyncCoordinator()
    private init() {}

    /// 模块枚举入口（App 启动时登记弱引用）：拉取
    /// 时找声明了 sessionSync 能力的已装模块
    private nonisolated(unsafe) weak var moduleStore: ModuleStore?
    private var inFlight = false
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
            guard OwnAccountStore.shared.isLoggedIn
            else { return }
            await self.exportAndPushNow(provider: provider)
        }
    }

    private func exportAndPushNow(
        provider: ModuleProvider, force: Bool = false
    ) async {
        // 密钥信封没同步到位（旧版升级后还没重新
        // 登录绿果账号/服务端还没上 /session-key）
        // 时不推送：本机密钥可能与三端共用密钥不
        // 同，推上去会用解不开的密文覆盖好会话。
        // 本地登录不受影响，下次密码登录后自动补
        guard envelopeReady() else {
            DiaryStore.shared.add(
                "会话同步推送：密钥信封未同步（需重新登录绿果账号），本次不推送")
            return
        }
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
        let username = OwnAccountStore.shared.state.username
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
                      platform: platform) else { continue }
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
            await self.restoreLocalSessions(force: force)
            await self.pullNow(force: force)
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
                    provider: provider, platform: platform)
                guard !platform.isEmpty,
                      !domains.isEmpty,
                      !(await hasCookies(
                          domains: domains,
                          moduleId: module.id))
                else { continue }
                await injectCookies(
                    header: JSON.dictString(
                        record["cookie"]),
                    domains: domains,
                    expiresMs: JSON.dictInt64(
                        record["cookieExpiresAt"]),
                    moduleId: module.id)
                DiaryStore.shared.add(
                    "会话恢复：模块 \(module.id) 平台 \(platform) 网页库无 cookie，已用源存档会话恢复注入")
            }
        }
    }

    private func hasCookies(
        domains: [String], moduleId: String
    ) async -> Bool {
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
        guard let list = await get(path: "sessions"),
              let metas = list["sessions"] as? [[String: Any]],
              !metas.isEmpty else {
            if envelopeReady() { needsKeyAlignment = false }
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
                let seenKey = "v2:" + OwnAccountStore.shared
                    .state.username + ":"
                    + provider.manifest.id + ":" + platform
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
                            if await serverKeyMismatch() {
                                keyMismatch = true
                                needsKeyAlignment = true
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

    /// 服务端信封 keyId 与本机同步密钥指纹是否不
    /// 一致（其他端重置密码换了密钥等）：不一致才
    /// 是真需要重新对齐
    private func serverKeyMismatch() async -> Bool {
        let fetched = await request(
            path: "session-key", method: "GET", body: nil)
        guard fetched.status == 200 else { return false }
        let serverKeyId = JSON.dictString(fetched.dict["keyId"])
        guard !serverKeyId.isEmpty,
              let keyData = localKeyData(create: false)
        else { return false }
        return Self.keyFingerprint(data: keyData) != serverKeyId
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
            }) ?? results.first
        else { return false }
        let applied = JSON.dictBool(result["applied"])
        if !applied {
            // 源裁决不采纳（本地同版/更新）但网页库
            // 已无该平台 cookie（被清理/重装后源存
            // 档还在）：仍注入恢复免登，不重复登录；
            // 网页库有 cookie 则尊重裁决不动
            let state = JSON.dictString(record["state"])
            let domains = await cookieDomains(
                provider: provider, platform: platform)
            if state == "active", !domains.isEmpty,
               !(await hasCookies(
                   domains: domains,
                   moduleId: manifest.id)) {
                let injected = await injectCookies(
                    header: JSON.dictString(record["cookie"]),
                    domains: domains,
                    expiresMs: JSON.dictInt64(
                        record["cookieExpiresAt"]),
                    moduleId: manifest.id)
                guard injected > 0 else {
                    DiaryStore.shared.add(
                        "会话同步导入：模块 \(manifest.id) 平台 \(platform) 未采纳且 cookie 未注入，未记账待重试")
                    return false
                }
                ModuleProvider.invalidateAccountProfileCache(
                    moduleId: manifest.id)
                DiaryStore.shared.add(
                    "会话同步导入：模块 \(manifest.id) 平台 \(platform) 未采纳但网页库为空，已注入恢复")
                return true
            }
            // 未采纳且没注入（域名拿不到等）：不记账，
            // 下次拉取重试，不把免登机会一次烧掉；
            // 本地已有更新会话时源裁决不采纳属正常，
            // 网页库有 cookie 也算已处理
            return state != "active" || !domains.isEmpty
        }
        ModuleProvider.invalidateAccountProfileCache(
            moduleId: manifest.id)
        let state = JSON.dictString(record["state"])
        let domains = await cookieDomains(
            provider: provider, platform: platform)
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
                moduleId: manifest.id)
            guard injected > 0,
                  await hasCookies(
                      domains: domains,
                      moduleId: manifest.id)
            else {
                // 采纳了但 cookie 没真进网页库：不记
                // 账，下次拉取重试，不把免登一次烧掉
                DiaryStore.shared.add(
                    "会话同步导入：模块 \(manifest.id) 平台 \(platform) 已采纳但 cookie 未注入网页库，未记账待重试")
                return false
            }
        } else {
            await clearCookies(
                domains: domains, moduleId: manifest.id)
        }
        DiaryStore.shared.add(
            "会话同步导入：模块 \(manifest.id) 平台 \(platform) 已采纳（\(state)）")
        return true
    }

    /// 平台 cookie 域名只认源声明：manifest 槽位
    /// 优先；爱优腾 manifest/status 都没带
    /// cookieDomains（只有 loginPage 带），旧版据
    /// 此永远拿不到域名、采纳了也不注入网页库，
    /// 免登打开官方页仍是未登录。槽位没给时调源
    /// loginPage 取其声明并缓存（零平台请求，源
    /// 本地返回），宿主不写平台域名表
    private func cookieDomains(
        provider: ModuleProvider, platform: String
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
        let slot = normalized(provider.manifest.accountSlots
            .first(where: { $0.id == platform })?
            .cookieDomains ?? [])
        if !slot.isEmpty { return slot }
        let cacheKey = provider.manifest.id + ":" + platform
        var cache = (UserDefaults.standard
            .dictionary(forKey: "sessionSyncCookieDomains")
            ?? [:]).compactMapValues { $0 as? [String] }
        if let cached = cache[cacheKey], !cached.isEmpty {
            return normalized(cached)
        }
        guard provider.manifest.hasLoginEntry,
              let raw = try? await provider.login(
                  accountId: platform),
              let dict = Self.unwrap(raw)
        else { return [] }
        let domains = normalized(
            JSON.dictStringArray(dict["cookieDomains"]))
        if !domains.isEmpty {
            cache[cacheKey] = domains
            UserDefaults.standard.set(
                cache, forKey: "sessionSyncCookieDomains")
            DiaryStore.shared.add(
                "会话同步：模块 \(provider.manifest.id) 平台 \(platform) cookie 域名已从源 loginPage 声明取得并缓存")
        }
        return domains
    }

    @discardableResult
    private func injectCookies(
        header: String, domains: [String],
        expiresMs: Int64, moduleId: String
    ) async -> Int {
        guard !header.isEmpty, let domain = domains.first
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
        for pair in header.split(separator: ";") {
            let parts = pair.split(
                separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(
                in: .whitespaces)
            let value = parts[1].trimmingCharacters(
                in: .whitespaces)
            guard !name.isEmpty else { continue }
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
        if !envelopeReady() {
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
        await pullNow(force: true)
        return envelopeReady() && !needsKeyAlignment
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
                // 解不开 = 管理员重置过密码/信封损坏。
                // 密码刚在服务端验过是对的：本机还有
                // 密钥就用新密码重新包裹同一把（会话
                // 密文继续可用），没有才生成新密钥
                guard let keyData = localKeyData(create: true)
                else { return false }
                let status = await uploadKeyEnvelope(
                    keyData: keyData, password: password,
                    username: username, baseUpdatedAt: base)
                if status == 200 {
                    markEnvelopeSynced(
                        username: username, keyData: keyData)
                    DiaryStore.shared.add(
                        "会话同步：旧密钥信封已用当前密码重新包裹上传")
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
                    markEnvelopeSynced(
                        username: username, keyData: keyData)
                    DiaryStore.shared.add(
                        "会话同步：已上传密钥信封，其他端登录绿果账号即同密钥")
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
        localKeyData(create: true).map {
            SymmetricKey(data: $0)
        }
    }

    private func localKeyData(create: Bool) -> Data? {
        let username = OwnAccountStore.shared.state.username
        guard !username.isEmpty else { return nil }
        let account = "sync-key-v1:\(username)"
        if let data = KeychainData.read(account: account),
           data.count == 32 {
            return data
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
