import Foundation
import Security
import SwiftUI
import TDLibKit
import UIKit

/// Telegram 直连接入（2.3.0 Phase 0+1）：TDLib 登录与
/// 会话管理。只读自己的收藏（后续 Phase）；本轮只做
/// 登录/退出 + 资源页入口，不拉收藏、不下载、不播。
///
/// 登录状态机（TDLib 原语，见
/// telegram-tdlib-research.md §2.1）：
/// WaitTdlibParameters → 手机号 → 验证码 → 二次验证
/// 密码（开了才有）→ Ready。会话由 TDLib 自己的数据
/// 库目录持久化，App 不另存 session。
///
/// 纪律：api_id / api_hash、验证码、二次验证密码绝不
/// 写进日记、日志、任何文件；日记只记状态变化（登录
/// 成功/退出/数据库重建），不记手机号、名字、标题。
///
/// Swift 5.0 说明：工程 SWIFT_VERSION = 5.0，但代码
/// 库早已在该模式下大量使用 Task / async（DiaryUploader、
/// ModuleProvider 全是 async），Xcode 的 "5.0" 是 Swift 5
/// 语言模式（含并发），故本文件直接用 TDLibKit 的
/// async/await 接口；只有 close 用 README 写明的
/// completion 形式（README 没给 close 的 async 形式）。
/// TDLibKit 接口核对（2026-12-07，按 tdlib/td master
/// 版 td_api.tl + TDLibKit README 逐项核过，见
/// telegram-phase0-report.md §6）：setTdlibParameters
/// 是 14 个平铺参数（无 TdlibParameters 结构体，无
/// enable_storage_optimizer / ignore_file_names；1.8
/// 起也没有 WaitEncryptionKey / checkDatabaseEncryptionKey，
/// 密钥只进 setTdlibParameters）；downloadFile 全 int32；
/// AuthorizationState 用裸 case 匹配（不绑 payload，
/// 不怕字段增减）。未决（等 CI 编译 verdict）：
/// databaseEncryptionKey 的 Bytes 类型（本文件按 Data
/// 传；若是 [UInt8]，改 Array(encryptionKey())）、
/// setAuthenticationPhoneNumber 的 settings: nil
///（若不接受 nil，改传 7 字段显式结构体）。
@MainActor
final class TelegramService: ObservableObject {
    static let shared = TelegramService()

    /// UI 侧登录状态（与 TDLib 状态机一一对应，见
    /// statusText 的中文文案）
    enum AuthState: Equatable {
        case unconfigured // 未填 api_id / api_hash
        case starting // 正在初始化 TDLib
        case waitingPhone // 等手机号
        case waitingCode // 等验证码
        case waitingPassword // 等二次验证密码
        case ready // 已登录
        case loggingOut // 正在退出
        case closed // 已退出（会话已清）
        case unsupported(String) // 本轮不支持的分支（邮箱/注册/扫码确认等）
    }

    @Published private(set) var authState: AuthState = .unconfigured
    /// 登录失败/校验失败时的人话（TDLib 原文映射后），
    /// 只在页面上显示，不进日记
    @Published private(set) var errorMessage: String?
    /// 按钮在途标记（发码/验证/退出进行中时禁用按钮）
    @Published private(set) var isBusy = false
    /// 已登录账号的展示名（getMe 取回；进界面，不进日记）
    @Published private(set) var accountName = ""
    /// 已登录账号的手机号（getMe 取回；进界面，不进日记）
    @Published private(set) var accountPhone = ""

    /// 状态行文案（不含任何敏感信息）
    var statusText: String {
        switch authState {
        case .unconfigured:
            return "未登录：填入 api_id / api_hash 与手机号后登录"
        case .starting:
            return "正在连接 Telegram…"
        case .waitingPhone:
            return "请输入手机号，验证码会发到 Telegram App 内"
        case .waitingCode:
            return "验证码已发送，请查看 Telegram App 内消息后输入"
        case .waitingPassword:
            return "该账号开了二次验证，请输入密码"
        case .ready:
            return "已登录"
        case .loggingOut:
            return "正在退出登录…"
        case .closed:
            return "已退出登录"
        case .unsupported(let text):
            return text
        }
    }

    private var manager: TDLibClientManager?
    private var client: TDLibClient?
    /// 内存里的 api 凭据（登录成功后也只放内存，
    /// 落盘只走 Keychain）
    private var apiId: Int?
    private var apiHash: String?
    /// beginLogin 时用户填的手机号：等 TDLib 走到
    /// WaitPhoneNumber 时自动提交（用户不用再输一次）
    private var pendingPhoneNumber: String?
    /// setTdlibParameters 只发一次（状态更新可能重放）
    private var parametersSent = false
    /// 401 密钥重建只重试一次（防死循环）
    private var parametersRetryDone = false
    private var didRegisterTerminateObserver = false
    private var terminateObserver: NSObjectProtocol?

    private init() {}

    // MARK: - 目录与版本

    private static var supportDirectory: URL {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
    }

    /// TDLib 数据库目录（Application Support/tdlib）：
    /// 固定不变，下次启动直接回到 Ready，不用重新登录
    private static var databaseDirectory: String {
        let dir = supportDirectory.appendingPathComponent(
            "tdlib", isDirectory: true
        )
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir.path
    }

    private static var filesDirectory: String {
        let dir = supportDirectory.appendingPathComponent(
            "tdlib_files", isDirectory: true
        )
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir.path
    }

    private static var applicationVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    // MARK: - 启动恢复

    /// App 启动时调用（LvguoNativeApp.init）：钥匙串
    /// 里有 api 凭据就建 TDLib 客户端、让状态机自己
    /// 走——会话还在就直接回到 Ready，不用重新登录；
    /// 没凭据时什么都不做，等用户去资源页填
    func startIfConfigured() {
        guard authState == .unconfigured,
              let apiId = TelegramAuthKeychain.readApiId(),
              !TelegramAuthKeychain.readApiHash().isEmpty else {
            return
        }
        self.apiId = apiId
        self.apiHash = TelegramAuthKeychain.readApiHash()
        authState = .starting
        isBusy = true
        ensureClient()
    }

    /// 资源页「登录 Telegram 账号」：校验 → 存钥匙串
    /// → 建客户端走状态机。api_id / api_hash 只存
    /// 钥匙串，手机号只放内存
    func beginLogin(apiId: Int, apiHash: String, phoneNumber: String) {
        let hash = apiHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard apiId > 0 else {
            errorMessage = "api_id 应为数字"
            return
        }
        guard Self.isValidApiHash(hash) else {
            errorMessage = "api_hash 应为 32 位十六进制（去 my.telegram.org 查看）"
            return
        }
        let phone = Self.normalizePhoneNumber(phoneNumber)
        guard phone.count >= 7 else {
            errorMessage = "手机号不对"
            return
        }
        guard TelegramAuthKeychain.write(apiId: apiId, apiHash: hash) else {
            errorMessage = "api_id / api_hash 未能存入钥匙串，请重试"
            return
        }
        self.apiId = apiId
        self.apiHash = hash
        pendingPhoneNumber = phone
        parametersSent = false
        parametersRetryDone = false
        errorMessage = nil
        authState = .starting
        isBusy = true
        ensureClient()
    }

    // MARK: - 状态机步骤（资源页调用）

    /// 提交手机号（等手机号态 / 重新发送验证码时用；
    /// TDLib 允许在 WaitCode 态重发 setAuthenticationPhoneNumber
    /// 触发重新发码，故 waitingCode 也放行）
    func submitPhoneNumber(_ rawNumber: String) {
        guard let client,
              authState == .waitingPhone || authState == .waitingCode else { return }
        let phone = Self.normalizePhoneNumber(rawNumber)
        guard phone.count >= 7 else {
            errorMessage = "手机号不对"
            return
        }
        pendingPhoneNumber = nil
        errorMessage = nil
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                _ = try await client.setAuthenticationPhoneNumber(
                    phoneNumber: phone, settings: nil
                )
            } catch {
                errorMessage = Self.friendlyError(error)
            }
        }
    }

    /// 提交验证码（等验证码态用；错了留在本态重试，
    /// TDLib 仍停在 WaitCode）
    func submitCode(_ code: String) {
        guard let client, authState == .waitingCode else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请输入验证码"
            return
        }
        errorMessage = nil
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                _ = try await client.checkAuthenticationCode(code: trimmed)
            } catch {
                errorMessage = Self.friendlyError(error)
            }
        }
    }

    /// 提交二次验证密码（等密码态用）
    func submitPassword(_ password: String) {
        guard let client, authState == .waitingPassword else { return }
        guard !password.isEmpty else {
            errorMessage = "请输入二次验证密码"
            return
        }
        errorMessage = nil
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                _ = try await client.checkAuthenticationPassword(
                    password: password
                )
            } catch {
                errorMessage = Self.friendlyError(error)
            }
        }
    }

    /// 退出登录：调 TDLib logOut（清会话、清本地数据），
    /// 状态经 LoggingOut → Closed 回来；api 凭据保留
    /// 在钥匙串，下次登录不用重填
    func logOut() {
        guard let client else { return }
        errorMessage = nil
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                _ = try await client.logOut()
            } catch {
                errorMessage = Self.friendlyError(error)
            }
        }
    }

    /// 放弃本次登录（命中不支持分支时的「重新开始」）：
    /// 关掉当前客户端，回未登录态；会话未建立，无
    /// 数据可清。close 只用 README 写明的 completion
    /// 形式（try? client.close(completion:)），不用
    /// await——README 没给 close 的 async 形式
    func abandonLogin() {
        guard let client else {
            resetLocalState()
            return
        }
        do {
            try client.close { [weak self] _ in
                Task { @MainActor in self?.resetLocalState() }
            }
        } catch {
            resetLocalState()
        }
    }

    // MARK: - 下载扩展点（Phase 3 用，本轮无调用方）

    enum TelegramServiceError: Error {
        case notConnected
    }

    /// 分段下载原语（Phase 3 多线下载用）：offset /
    /// limit 分段拉取，TDLib 只维持一个连续下载窗口，
    /// 多线并行时由调用方按段排队（见调研报告 §3.4）。
    /// synchronous 固定 false：只启动下载、不阻塞等下完
    /// int32 口径：TDLib 的 file_id / offset / limit /
    /// priority 全是 int32（td_api.tl 的 downloadFile），
    /// 传 Int64 会编不过
    func downloadFileRange(
        fileId: Int32,
        offset: Int32,
        limit: Int32,
        priority: Int32 = 32
    ) async throws -> TDLibKit.File {
        guard let client else { throw TelegramServiceError.notConnected }
        return try await client.downloadFile(
            fileId: fileId,
            limit: limit,
            offset: offset,
            priority: priority,
            synchronous: false
        )
    }

    // MARK: - TDLib 接线

    /// 只建一个 manager（TDLibKit 要求：td_receive
    /// 只能单线程调）与一个 client；退出登录后 Closed
    /// 更新会把 client 置空，下次登录重建
    private func ensureClient() {
        if manager == nil {
            manager = TDLibClientManager()
        }
        guard let manager, client == nil else { return }
        client = manager.createClient { [weak self] data, client in
            Task { @MainActor in
                self?.handleUpdate(data, client: client)
            }
        }
        registerTerminateObserverIfNeeded()
    }

    /// manager 只分发真正的 update（带 @extra 的请求
    /// 回复走 completion，不进这里），解 Update 失败
    /// 直接忽略
    private func handleUpdate(_ data: Data, client: TDLibClient) {
        guard let update = try? client.decoder.decode(
            Update.self, from: data
        ) else {
            return
        }
        if case .updateAuthorizationState(let state) = update {
            applyAuthorizationState(state.authorizationState)
        }
        // 其他 update（新消息、文件进度等）本轮忽略，
        // 收藏列表与下载在后续 Phase 处理
    }

    private func applyAuthorizationState(_ state: AuthorizationState) {
        switch state {
        case .authorizationStateWaitTdlibParameters:
            if !parametersSent {
                parametersSent = true
                Task { await sendParameters() }
            }
        case .authorizationStateWaitPhoneNumber:
            authState = .waitingPhone
            isBusy = false
            if let phone = pendingPhoneNumber {
                pendingPhoneNumber = nil
                submitPhoneNumber(phone)
            }
        case .authorizationStateWaitCode:
            authState = .waitingCode
            isBusy = false
        case .authorizationStateWaitPassword:
            authState = .waitingPassword
            isBusy = false
        case .authorizationStateReady:
            authState = .ready
            isBusy = false
            Task { await fetchMe() }
        case .authorizationStateLoggingOut:
            authState = .loggingOut
        case .authorizationStateClosing:
            // 正在关闭：等 Closed 更新到来再复位，
            // 这里不改状态，避免界面闪回未登录态
            break
        case .authorizationStateClosed:
            resetLocalState()
            DiaryStore.shared.add("Telegram：已退出登录")
        case .authorizationStateWaitEmailAddress:
            authState = .unsupported("该登录方式需要邮箱验证，本版本暂不支持，请用手机号登录")
            isBusy = false
        case .authorizationStateWaitEmailCode:
            authState = .unsupported("邮箱验证码登录本版本暂不支持，请用手机号登录")
            isBusy = false
        case .authorizationStateWaitOtherDeviceConfirmation:
            authState = .unsupported("请在已登录的 Telegram 设备上确认，本版本暂不支持扫码确认")
            isBusy = false
        case .authorizationStateWaitPremiumPurchase:
            authState = .unsupported("该账号需要先完成 Premium 购买，本版本暂不支持")
            isBusy = false
        case .authorizationStateWaitRegistration:
            authState = .unsupported("该手机号未注册 Telegram，请先在 Telegram App 里注册")
            isBusy = false
        }
    }

    /// 发 setTdlibParameters。401 只一种可能：钥匙串
    /// 里的数据库加密 key 对不上已有数据库（key 丢了
    /// 或换了设备恢复），清库、换新 key、只重试一次
    private func sendParameters() async {
        guard let client, let apiId, let apiHash else { return }
        do {
            _ = try await client.setTdlibParameters(
                apiHash: apiHash,
                apiId: Int32(apiId),
                applicationVersion: Self.applicationVersion,
                databaseDirectory: Self.databaseDirectory,
                databaseEncryptionKey: encryptionKey(),
                deviceModel: UIDevice.current.model,
                filesDirectory: Self.filesDirectory,
                systemLanguageCode: Locale.preferredLanguages.first ?? "en",
                systemVersion: UIDevice.current.systemVersion,
                useChatInfoDatabase: true,
                useFileDatabase: true,
                useMessageDatabase: true,
                useSecretChats: false,
                useTestDc: false
            )
        } catch {
            if let tdError = error as? TDLibKit.Error,
               tdError.code == 401, !parametersRetryDone {
                parametersRetryDone = true
                DiaryStore.shared.add("Telegram：数据库加密 key 失效，已清理旧库重建")
                removeDatabaseDirectory()
                _ = TelegramAuthKeychain.writeEncryptionKey(Self.randomKey())
                parametersSent = false
                await sendParameters()
                return
            }
            parametersSent = false
            errorMessage = Self.friendlyError(error)
            authState = .unconfigured
            isBusy = false
        }
    }

    /// Ready 后取账号展示信息（只进界面，不进日记）；
    /// 取不到也不算登录失败，账号行用空名兜底
    private func fetchMe() async {
        guard let client else { return }
        do {
            let user = try await client.getMe()
            let name = [user.firstName, user.lastName]
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            accountName = name
            accountPhone = user.phoneNumber
            DiaryStore.shared.add("Telegram：登录成功")
        } catch {
            DiaryStore.shared.add("Telegram：登录成功（账号信息读取失败）")
        }
    }

    /// 本地状态复位（Closed 更新 / 放弃登录时用）：
    /// client 置空后下次登录重建；api 凭据不动
    /// （仍在钥匙串里，下次不用重填）
    private func resetLocalState() {
        client = nil
        parametersSent = false
        parametersRetryDone = false
        pendingPhoneNumber = nil
        accountName = ""
        accountPhone = ""
        isBusy = false
        authState = .closed
    }

    // MARK: - 加密 key 与目录

    /// 数据库加密 key：钥匙串有就用，没有就生成随机
    /// 32 字节存进去；存不进去时用临时 key（本次登录
    /// 可用，下次启动因 key 对不上走 401 重建路径）
    private func encryptionKey() -> Data {
        if let stored = TelegramAuthKeychain.readEncryptionKey(),
           stored.count == 32 {
            return stored
        }
        let fresh = Self.randomKey()
        if !TelegramAuthKeychain.writeEncryptionKey(fresh) {
            DiaryStore.shared.add("Telegram：数据库加密 key 未能存入钥匙串，本次使用临时 key")
        }
        return fresh
    }

    private static func randomKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    private func removeDatabaseDirectory() {
        let dir = Self.databaseDirectory
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true
        )
    }

    /// App 退出时尽力正常关闭 TDLib 客户端（官方要
    /// 求，保数据完整性）；iOS 很少真的派发
    /// willTerminate，数据库是 SQLite/WAL，硬杀一般
    /// 也不丢数据，本处理只是 best-effort
    private func registerTerminateObserverIfNeeded() {
        guard !didRegisterTerminateObserver, let manager else { return }
        didRegisterTerminateObserver = true
        terminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak manager] _ in
            guard let manager else { return }
            DispatchQueue.global(qos: .background).async {
                manager.closeClients()
            }
        }
    }

    // MARK: - 输入处理与错误文案

    /// 手机号归一化：去空格/横杠；没 + 号的，11 位
    /// 1 开头补 +86，其他补 +
    static func normalizePhoneNumber(_ raw: String) -> String {
        let cleaned = raw.filter { $0.isNumber || $0 == "+" }
        if cleaned.hasPrefix("+") { return cleaned }
        if cleaned.count == 11, cleaned.hasPrefix("1") {
            return "+86" + cleaned
        }
        return "+" + cleaned
    }

    /// api_hash 是 32 位十六进制（my.telegram.org 原样）
    private static func isValidApiHash(_ hash: String) -> Bool {
        guard hash.count == 32 else { return false }
        let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        return hash.unicodeScalars.allSatisfy(hex.contains)
    }

    /// TDLib 错误 → 人话。只按 code / 固定错误串映射，
    /// 原文不进日记（页面上显示的是映射后文案）
    static func friendlyError(_ error: Error) -> String {
        guard let tdError = error as? TDLibKit.Error else {
            return error.localizedDescription
        }
        let message = tdError.message
        if tdError.code == 420 || message.contains("FLOOD_WAIT") {
            return "请求太频繁，请稍后再试"
        }
        switch message {
        case "PHONE_NUMBER_INVALID":
            return "手机号格式不对，请检查后重试"
        case "PHONE_NUMBER_UNOCCUPIED":
            return "该手机号未注册 Telegram"
        case "PHONE_CODE_INVALID":
            return "验证码不对，请重新输入"
        case "PHONE_CODE_EXPIRED":
            return "验证码已过期，请重新发送"
        case "PHONE_CODE_EMPTY":
            return "请输入验证码"
        case "PASSWORD_HASH_INVALID":
            return "二次验证密码不对"
        case "SESSION_PASSWORD_NEEDED":
            return "该账号开了二次验证，请输入密码"
        case "API_ID_INVALID":
            return "api_id 无效，请检查"
        case "API_HASH_INVALID":
            return "api_hash 无效，请检查"
        default:
            if message.isEmpty {
                return "Telegram 返回错误（\(tdError.code)）"
            }
            return message
        }
    }
}
