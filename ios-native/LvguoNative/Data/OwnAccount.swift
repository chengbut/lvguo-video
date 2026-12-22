import Foundation

/// 绿果自有账号（我的页）：与各源官方账号完全
/// 独立的宿主账号，登录后同步所有源的历史/收藏/
/// 进度到自有同步服务（Altare 已部署，地址内置
/// 不展示、不用用户填；换地址改 builtinEndpoint
/// 发新版即可）。源官方登录保持原样，
/// 两边互不干扰；自有账号冲突优先级最高（合并按
/// updatedAt 新者胜，见 syncNow）。
///
/// 安全口径：密码只在登录/注册请求里用一次，绝不
/// 落盘/进日记；token 只进 Keychain（复用
/// OwnSyncKeychain）；端点只认 https（回环地址例外，
/// 供本地联调）；日记只记动作与条数，不记用户名/
/// 手机号/端点/邀请码。
///
/// 与 OwnSync.swift 的关系：那是后端未定时的快照式
/// 预备层（/snapshot 协议），与已定版的记录式服务
/// （/auth + /sync/push|pull）不兼容，不要接线；
/// 本文件是按定版契约写的正式客户端。墓碑仍复用
/// OwnSyncState 的本机墓碑表。

// MARK: - 本机状态（own-account.json，不含令牌/密码）

struct OwnAccountState {
    /// 同步服务地址内置（用户定：底层配置不展示、
    /// 不用填）。2026-12-16 Altare 部署实查
    /// /health ok
    static let builtinEndpoint =
        "https://lvguo-sync.go.altare.global"
    var endpoint: String = OwnAccountState.builtinEndpoint
    var username: String = ""
    var phone: String = ""
    /// token 签发时刻（服务端不回过期时间，本地记
    /// 签发估算 180 天到期；真过期以 401 为准）
    var tokenIssuedAt: Date?
    var lastSyncAt: Date?
    /// 服务端回过 401：token 已清，UI 提示重新登录；
    /// username 保留作登录预填，本地历史不动
    var sessionExpired: Bool = false
    /// 已知服务端存有收藏记录的复合键集合
    /// （"source:sourceId"）：本地取消收藏时靠它
    /// 发收藏墓碑，否则取消传不到其他设备
    var syncedFavoriteIds: [String] = []
    /// 增量拉水位（服务端 serverTime 毫秒）：
    /// 拉取时回退一天重叠，防离线旧记录
    /// updatedAt 小于水位被增量拉永久漏掉
    var pullWatermarkMs: Int64 = 0
    /// 自有账号追剧合并记录（kind=follow 原始行，
    /// 含墓碑）：追剧不源隔离，跨端合并显示
    var syncedFollows: [[String: Any]] = []
    /// syncedFollows 归属账号（182 换号隔离）：
    /// 空=本机离线追剧，登录时归入该账号；
    /// 非空且与当前账号不同则不显示/不推送
    var syncedFollowsOwner: String = ""
    /// 待推队列落盘（181）：username -> 记录行。
    /// 旧版只在内存，杀进程后收藏取消/删除墓碑
    /// 丢失、其他设备复活。按账号分开，换账号
    /// 不把旧账号记录推到新账号名下
    var pendingPushByUser: [String: [[String: Any]]] = [:]

    static let fileName = "own-account.json"

    static func load() -> OwnAccountState {
        let file = AppData.directory
            .appendingPathComponent(fileName)
        guard let dict = AppData.readJSONDictionary(file) else {
            return OwnAccountState()
        }
        var state = OwnAccountState()
        // 旧版没填过地址存的是空串：回落内置地址；
        // 存过自定义地址的尊重存量（联调用）
        let savedEndpoint = JSON.dictString(dict["endpoint"])
        state.endpoint = savedEndpoint.isEmpty
            ? OwnAccountState.builtinEndpoint : savedEndpoint
        state.username = JSON.dictString(dict["username"])
        state.phone = JSON.dictString(dict["phone"])
        state.tokenIssuedAt = AppData.parseISODate(dict["tokenIssuedAt"])
        state.lastSyncAt = AppData.parseISODate(dict["lastSyncAt"])
        state.sessionExpired = JSON.dictBool(dict["sessionExpired"])
        state.syncedFavoriteIds = JSON.dictStringArray(
            dict["syncedFavoriteIds"])
        state.pullWatermarkMs =
            JSON.dictInt64(dict["pullWatermarkMs"])
        state.syncedFollows =
            (dict["syncedFollows"] as? [Any] ?? [])
                .compactMap { $0 as? [String: Any] }
        state.syncedFollowsOwner =
            JSON.dictString(dict["syncedFollowsOwner"])
        if let raw = dict["pendingPushByUser"]
            as? [String: Any] {
            for (user, rows) in raw {
                state.pendingPushByUser[user] =
                    (rows as? [Any] ?? [])
                        .compactMap { $0 as? [String: Any] }
            }
        }
        return state
    }

    func save() {
        var dict: [String: Any] = [
            "endpoint": endpoint,
            "username": username,
            "phone": phone,
            "sessionExpired": sessionExpired,
            "syncedFavoriteIds": syncedFavoriteIds,
            "pullWatermarkMs": pullWatermarkMs,
            "syncedFollows": syncedFollows,
            "syncedFollowsOwner": syncedFollowsOwner,
            "pendingPushByUser": pendingPushByUser,
        ]
        if let tokenIssuedAt {
            dict["tokenIssuedAt"] = AppData.isoString(tokenIssuedAt)
        }
        if let lastSyncAt {
            dict["lastSyncAt"] = AppData.isoString(lastSyncAt)
        }
        AppData.writeJSON(
            dict,
            to: AppData.directory.appendingPathComponent(Self.fileName)
        )
    }

    /// 端点可用判定：https 任意主机；http 只认回环
    /// （本地联调），明文公网一律不认（密码/token
    /// 不能走明文）。
    var endpointURL: URL? {
        let trimmed = endpoint.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let host = url.host, !host.isEmpty else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "https" { return url }
        if scheme == "http",
           host == "localhost" || host == "127.0.0.1" || host == "::1" {
            return url
        }
        return nil
    }
}

// MARK: - 错误（服务端英文 error 映射成用户文案）

enum OwnAccountError: Error, LocalizedError {
    case message(String)
    /// 鉴权接口 401：token 失效，调用方清 token 跳登录
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .unauthorized: return "登录已过期，请重新登录"
        }
    }

    /// 按状态码 + 服务端 error 串映射（契约见
    /// lvguo-sync/server.py；英文原文绝不直接展示）。
    static func from(status: Int, serverError: String) -> OwnAccountError {
        switch (status, serverError) {
        case (400, "username 3-64"):
            return .message("用户名需为 3–64 个字符")
        case (400, "password 6-256"):
            return .message("密码需为 6–256 个字符")
        case (400, "invalid phone"):
            return .message("手机号格式不正确")
        case (400, "username or phone required"):
            return .message("请输入用户名或手机号")
        case (409, "username exists"):
            return .message("该用户名已被注册，换一个试试")
        case (403, "invite code required or already used"):
            return .message("邀请码无效或已被使用，请向管理员索取新邀请码")
        case (409, "phone already bound"):
            return .message("该手机号已被其他账号绑定")
        case (401, "bad credentials"):
            return .message("账号或密码不正确")
        case (401, "unauthorized"):
            return .unauthorized
        case (429, _):
            return .message("登录失败次数过多，请约 10 分钟后再试")
        case (404, _):
            return .message("同步服务地址不正确或版本不匹配")
        default:
            return .message("同步服务异常（\(status)），请稍后再试")
        }
    }
}

// MARK: - 输入校验（镜像服务端规则，先拦再发）

enum OwnAccountValidation {
    static func usernameError(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "请输入用户名" }
        if name.count < 3 || name.count > 64 {
            return "用户名需为 3–64 个字符"
        }
        return nil
    }

    /// 密码不 strip（空格算字符，与服务端一致）
    static func passwordError(_ password: String) -> String? {
        if password.isEmpty { return "请输入密码" }
        if password.count < 6 || password.count > 256 {
            return "密码需为 6–256 个字符"
        }
        return nil
    }

    /// 手机号规范化（镜像服务端 normalize_phone）：
    /// 去空格/连字符/括号；大陆号统一 11 位；其他
    /// 国际号须 + 开头 7–15 位数字。非法返回 nil。
    static func normalizedPhone(_ raw: String) -> String? {
        // 服务端正则去全部空白（含 Tab）/连字符/括号
        let text = raw.filter {
            !$0.isWhitespace && $0 != "-" && $0 != "(" && $0 != ")"
        }
        if text.isEmpty { return nil }
        // 与服务端同序判定：+86/86+大陆手机号归一
        // 11 位；裸 11 位；其余 +7–15 位国际号原样。
        // 不能先剥 +86 再判——+86 后不是大陆手机号
        // 时服务端按国际号接受，先剥会误拒
        func isMobile(_ value: String) -> Bool {
            guard value.count == 11,
                  value.allSatisfy({ $0.isNumber }),
                  value.hasPrefix("1"),
                  let second = value.dropFirst().first
            else { return false }
            return ("3"..."9").contains(second)
        }
        if text.hasPrefix("+86") {
            let rest = String(text.dropFirst(3))
            if isMobile(rest) { return rest }
        }
        if text.hasPrefix("86") {
            let rest = String(text.dropFirst(2))
            if isMobile(rest) { return rest }
        }
        if isMobile(text) { return text }
        if text.hasPrefix("+") {
            let digits = String(text.dropFirst())
            if digits.count >= 7, digits.count <= 15,
               digits.allSatisfy({ $0.isNumber }) {
                return text
            }
        }
        return nil
    }
}

// MARK: - 同步记录（服务端契约，10 字段）

struct OwnSyncRecord {
    var kind: String        // history / favorite / progress
    var source: String      // 模块 id，按源隔离
    var dramaId: String     // 源内 id（resolvedSourceId）
    var chapterId: String   // 集号标签；收藏/墓碑为空
    var title: String
    var cover: String
    var positionMs: Int64
    var durationMs: Int64
    var deleted: Bool
    var updatedAtMs: Int64

    /// 发送前自校验（镜像服务端静默跳过规则）：
    /// 非法记录不发，免得无限重试还以为同步了
    var isSendable: Bool {
        guard kind == "history" || kind == "favorite"
                || kind == "progress" || kind == "follow"
        else { return false }
        guard !source.isEmpty, source.count <= 64,
              !dramaId.isEmpty, dramaId.count <= 256,
              chapterId.count <= 256,
              updatedAtMs > 0 else { return false }
        return true
    }

    func toJSON() -> [String: Any] {
        [
            "kind": kind,
            "source": source,
            "dramaId": dramaId,
            "chapterId": chapterId,
            "title": String(title.prefix(512)),
            "cover": String(cover.prefix(2048)),
            "positionMs": positionMs,
            "durationMs": durationMs,
            "deleted": deleted,
            "updatedAt": updatedAtMs,
        ]
    }

    static func fromJSON(_ dict: [String: Any]) -> OwnSyncRecord? {
        let kind = JSON.dictString(dict["kind"])
        let source = JSON.dictString(dict["source"])
        let dramaId = JSON.dictString(dict["dramaId"])
        guard !kind.isEmpty, !source.isEmpty, !dramaId.isEmpty
        else { return nil }
        return OwnSyncRecord(
            kind: kind,
            source: source,
            dramaId: dramaId,
            chapterId: JSON.dictString(dict["chapterId"]),
            title: JSON.dictString(dict["title"]),
            cover: JSON.dictString(dict["cover"]),
            positionMs: JSON.dictInt64(dict["positionMs"]),
            durationMs: JSON.dictInt64(dict["durationMs"]),
            deleted: JSON.dictBool(dict["deleted"]),
            updatedAtMs: JSON.dictInt64(dict["updatedAt"])
        ).normalized()
    }

    /// 本机复合键（与 HistoryStore 条目 dramaId 同形）
    var compositeId: String { "\(source):\(dramaId)" }

    /// 旧多账号记录归一（193）：source=旧源、
    /// dramaId 以 platform: 开头且单源已装时
    /// source 映射到单源；追剧 alternates
    /// （chapterId 逗号分隔 source:sourceId）
    /// 逐个同口径映射。拉取应用与推送前共用，
    /// 只映射不删数据，共存不重复
    func normalized() -> OwnSyncRecord {
        var record = self
        if let colon = dramaId.firstIndex(of: ":") {
            let platform = String(dramaId[..<colon])
            record.source = ModuleManifest
                .canonicalModuleId(
                    source: source, platform: platform)
        }
        if kind == "follow", !chapterId.isEmpty {
            record.chapterId = chapterId
                .split(separator: ",")
                .map {
                    ModuleManifest.canonicalDramaId(
                        String($0))
                }
                .joined(separator: ",")
        }
        return record
    }
}

// MARK: - 账号 Store（单飞，UI 观察）

@MainActor
final class OwnAccountStore: ObservableObject {
    static let shared = OwnAccountStore()

    @Published private(set) var state = OwnAccountState.load()
    /// 在途动作名（登录/注册/同步/绑定…），nil=空闲；
    /// UI 据此转圈+禁用，防连点重复发请求
    @Published private(set) var busyAction: String?
    /// token 是否在钥匙串（缓存标记，渲染路径不
    /// 反复读 Keychain）
    @Published private(set) var hasToken =
        !OwnSyncKeychain.readToken().isEmpty
    /// 最近同步异常（181）：连不上/401 不再只进
    /// 日记，我的页/账号页据此明说，成功后清除
    @Published private(set) var syncError: String?

    private init() {}

    var isLoggedIn: Bool {
        !state.username.isEmpty && hasToken
    }

    /// 内测通道清单（beta）：登录后带绿果账号 token
    /// 查服务端按账号下发的更新清单；未登录调用方
    /// 不许调（不暴露内测信息）。失败由调用方
    /// fail-open 回正式更新链，不挡正式更新
    func betaUpdateManifest(
        platform: String
    ) async throws -> [String: Any] {
        try await request(
            path: "update/manifest?platform=\(platform)",
            method: "GET", body: nil, authed: true,
            timeout: 8)
    }

    /// 内测签名直链是相对路径，解析基准（只认
    /// 本账号端点主机，防清单被篡改指向外站）
    var updateEndpointBase: String {
        state.endpointURL?.absoluteString
            ?? OwnAccountState.builtinEndpoint
    }


    /// 进我的页/账号页时重读落盘态（备份恢复等外部
    /// 改动后不摆旧态）
    func reload() {
        state = OwnAccountState.load()
        hasToken = !OwnSyncKeychain.readToken().isEmpty
    }

    private func persist() { state.save() }

    /// 会话同步侧收到 401 时统一标过期（181）
    func markSessionExpired() {
        guard hasToken || !state.sessionExpired else { return }
        OwnSyncKeychain.writeToken("")
        hasToken = false
        state.sessionExpired = true
        state.tokenIssuedAt = nil
        syncError = "登录已过期，请重新登录"
        persist()
        DiaryUploader.shared.reportDeviceBinding()
    }

    // MARK: 登录 / 注册 / 退出

    func login(usernameOrPhone: String, password: String) async throws {
        let account = usernameOrPhone.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if account.isEmpty {
            throw OwnAccountError.message("请输入用户名或手机号")
        }
        if let error = OwnAccountValidation.passwordError(password) {
            throw OwnAccountError.message(error)
        }
        try await run("登录") {
            // 手机号可直接填 username，服务端自行识别
            let dict = try await self.request(
                path: "auth/login", method: "POST",
                body: ["username": account, "password": password,
                       "device": DiaryUploader.shared
                           .authDevicePayload],
                authed: false)
            try self.acceptAuth(dict)
        }
        // 离线队列恢复补推（182）：同账号此前
        // 断网/过期攒下的记录登录后立即推
        flushPendingPush()
        DiaryStore.shared.add("绿果账号：登录成功")
        // 密钥信封：密码只在本机派生包裹密钥拉/传
        // 同步密钥，随后拉会话同步密文（源契约时序）
        SessionSyncCoordinator.shared
            .syncKeyEnvelopeAndPull(password: password)
        // 设备与绿果账号挂钩（153）：账号变化绕过
        // 6 小时节流立即重报设备登记
        DiaryUploader.shared.reportDeviceBinding()
    }

    func register(
        username: String, password: String,
        inviteCode: String, phone: String
    ) async throws {
        let name = username.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if let error = OwnAccountValidation.usernameError(name) {
            throw OwnAccountError.message(error)
        }
        if let error = OwnAccountValidation.passwordError(password) {
            throw OwnAccountError.message(error)
        }
        let invite = inviteCode.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if invite.isEmpty {
            throw OwnAccountError.message("请输入邀请码")
        }
        var body: [String: Any] = [
            "username": name,
            "password": password,
            "inviteCode": invite,
            "device": DiaryUploader.shared.authDevicePayload,
        ]
        let phoneTrimmed = phone.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if !phoneTrimmed.isEmpty {
            guard let normalized =
                    OwnAccountValidation.normalizedPhone(phoneTrimmed)
            else {
                throw OwnAccountError.message("手机号格式不正确")
            }
            body["phone"] = normalized
        }
        try await run("注册") {
            let dict = try await self.request(
                path: "auth/register", method: "POST",
                body: body, authed: false)
            try self.acceptAuth(dict)
        }
        flushPendingPush()
        DiaryStore.shared.add("绿果账号：注册成功")
        SessionSyncCoordinator.shared
            .syncKeyEnvelopeAndPull(password: password)
        DiaryUploader.shared.reportDeviceBinding()
    }

    /// 退出只清本机 token（服务端无吊销接口，旧
    /// token 180 天内仍有效——UI 文案须说清）；本地
    /// 历史/收藏保留，username 留作预填。
    func logout() {
        OwnSyncKeychain.writeToken("")
        hasToken = !OwnSyncKeychain.readToken().isEmpty
        state.phone = ""
        state.tokenIssuedAt = nil
        state.sessionExpired = false
        state.syncedFavoriteIds = []
        state.lastSyncAt = nil
        state.pullWatermarkMs = 0
        // 内存待推清掉（落盘队列按账号保留，
        // 同账号重登继续推）；会话同步节流重置
        pendingPush = [:]
        pendingRestoredFor = nil
        syncError = nil
        persist()
        SessionSyncCoordinator.shared.noteAccountChanged()
        DiaryStore.shared.add(hasToken
            ? "绿果账号：退出时钥匙串令牌删除失败"
            : "绿果账号：已退出登录（本机）")
        // 156 口径：退出发空账号记录解绑（后台可见未登录）
        DiaryUploader.shared.reportDeviceBinding()
    }

    private func acceptAuth(_ dict: [String: Any]) throws {
        let token = JSON.dictString(dict["token"])
        let username = JSON.dictString(dict["username"])
        guard !token.isEmpty, !username.isEmpty else {
            throw OwnAccountError.message("同步服务返回异常，请稍后再试")
        }
        guard OwnSyncKeychain.writeToken(token),
              OwnSyncKeychain.readToken() == token else {
            hasToken = !OwnSyncKeychain.readToken().isEmpty
            throw OwnAccountError.message("登录状态保存失败，请重试")
        }
        // 换账号登录：上个账号的同步状态不带过来
        // （本机历史会并入新账号，属用户登录动作）
        if !state.username.isEmpty, state.username != username {
            // 换账号残留全清（181）：追剧合并记录/
            // 内存待推/水位不带到新账号防串号
            // （落盘待推按账号分开保留）
            state.syncedFavoriteIds = []
            // 追剧换号隔离（182）
            if state.syncedFollowsOwner != username {
                // owner 空但有上个账号名：182 前
                // 残留/退出后离线记录归上个账号，
                // 不串给新账号；从未登录时 username
                // 为空走不到这里，离线追剧正常归入
                state.syncedFollows = []
                state.syncedFollowsOwner = ""
            }
            state.lastSyncAt = nil
            state.pullWatermarkMs = 0
            pendingPush = [:]
            pendingRestoredFor = nil
            lastPullAt = nil
            SessionSyncCoordinator.shared
                .noteAccountChanged()
        }
        if state.username.isEmpty,
           !state.syncedFollowsOwner.isEmpty,
           state.syncedFollowsOwner != username {
            // 备份恢复等残留（182）：本机无账号名
            // 但追剧归属他人，清残留不串号
            state.syncedFollows = []
            state.syncedFollowsOwner = ""
            state.syncedFavoriteIds = []
            state.pullWatermarkMs = 0
        }
        if state.syncedFollowsOwner.isEmpty {
            state.syncedFollowsOwner = username
        }
        syncError = nil
        hasToken = true
        state.username = username
        state.phone = JSON.dictString(dict["phone"])
        state.tokenIssuedAt = Date()
        state.sessionExpired = false
        persist()
    }

    // MARK: 手机号绑定

    /// 绑定/换绑（登记式，不发短信）；空串=解绑，
    /// 调用方须先确认，绝不误发空 body（服务端把
    /// 空/非法 body 当解绑处理）。
    func bindPhone(_ raw: String) async throws {
        let trimmed = raw.trimmingCharacters(
            in: .whitespacesAndNewlines)
        var phoneValue = ""
        if !trimmed.isEmpty {
            guard let normalized =
                    OwnAccountValidation.normalizedPhone(trimmed) else {
                throw OwnAccountError.message("手机号格式不正确")
            }
            phoneValue = normalized
        }
        try await run(phoneValue.isEmpty ? "解绑手机号" : "绑定手机号") {
            let dict = try await self.request(
                path: "account/phone", method: "POST",
                body: ["phone": phoneValue], authed: true)
            // 响应缺 phone 键是异常 200，不能把本地
            // 手机号清掉还报绑定成功（null 是合法解绑）
            guard dict["phone"] != nil else {
                throw OwnAccountError.message(
                    "同步服务返回异常，请稍后再试")
            }
            self.state.phone = JSON.dictString(dict["phone"])
            let username = JSON.dictString(dict["username"])
            if !username.isEmpty { self.state.username = username }
            self.persist()
        }
        DiaryStore.shared.add(
            phoneValue.isEmpty
                ? "绿果账号：已解绑手机号" : "绿果账号：已绑定手机号")
    }

    // MARK: 同步（拉全量合并 → 推本机）

    struct SyncSummary {
        var pulledApplied: Int
        var pulledDeleted: Int
        var pushedApplied: Int
        var pushedSkipped: Int
        var invalidSkipped: Int
    }

    /// 手动/登录后同步：全量 pull（since=0）合并后
    /// 再 push 本机记录。全量拉避开服务端水位线坑
    /// （离线旧记录 updatedAt 小于 serverTime 会被
    /// 增量拉永久漏掉）；历史上限 1000 条量级，全量
    /// 成本可接受。合并口径（三端须对齐）：
    /// - history/progress 记录按 source+dramaId 归组，
    ///   取 updatedAt 最新一条为继续观看状态，
    ///   chapterId 即集号标签；
    /// - favorite 记录决定收藏标记（deleted=取消）；
    /// - history 墓碑（chapterId 为空）不旧于本机
    ///   条目时删除本机条目，条目更新则复活；
    /// - 本机条目推 history（chapterId=集号标签）+
    ///   favorite（收藏中或已知服务端有收藏而本机
    ///   已取消时发墓碑）；本机删除墓碑推 history+
    ///   favorite 双墓碑（chapterId 为空）。
    func syncNow(historyStore: HistoryStore) async throws -> SyncSummary {
        guard isLoggedIn else {
            throw OwnAccountError.message("请先登录绿果账号")
        }
        var summary = SyncSummary(
            pulledApplied: 0, pulledDeleted: 0,
            pushedApplied: 0, pushedSkipped: 0, invalidSkipped: 0)
        do {
            try await run("同步") {
            // 1) 拉
            let pullDict = try await self.request(
                path: "sync/pull?since=0", method: "GET",
                body: nil, authed: true)
            guard let rows = pullDict["records"] as? [Any] else {
                throw OwnAccountError.message(
                    "同步服务返回异常，请稍后再试")
            }
            // 封顶防异常膨胀：记录按 updatedAt 升序，
            // 超量只取最新一段并记日记
            let cappedRows = Array(rows.suffix(20000))
            if cappedRows.count < rows.count {
                DiaryStore.shared.add(
                    "绿果账号同步：远端记录 \(rows.count) 条超上限，只合并最新 \(cappedRows.count) 条")
            }
            let records = cappedRows.compactMap {
                ($0 as? [String: Any]).flatMap(OwnSyncRecord.fromJSON)
            }
            let serverTime = JSON.dictInt64(pullDict["serverTime"])
            if serverTime > 0 {
                self.state.pullWatermarkMs = serverTime
            }
            let applied = self.applyPulled(
                records, historyStore: historyStore,
                fullSnapshot: true)
            summary.pulledApplied = applied.applied
            summary.pulledDeleted = applied.deleted

            // 2) 推（合并后的本机全量）
            let built = self.buildPushRecords(historyStore: historyStore)
            summary.invalidSkipped = built.invalid
            var appliedTotal = 0
            var skippedTotal = 0
            for batch in Self.batches(built.records) {
                let dict = try await self.request(
                    path: "sync/push", method: "POST",
                    body: ["records": batch.map { $0.toJSON() }],
                    authed: true)
                guard dict["applied"] != nil,
                      dict["skipped"] != nil else {
                    throw OwnAccountError.message(
                        "同步服务返回异常，请稍后再试")
                }
                let appliedCount = JSON.dictInt(dict["applied"])
                let skippedCount = JSON.dictInt(dict["skipped"])
                // 服务端静默吞批（超 2MB/非法 JSON）时
                // applied+skipped 对不上发送数，必须
                // 报错，不能假装同步成功
                guard appliedCount + skippedCount == batch.count else {
                    throw OwnAccountError.message(
                        "同步推送未被服务端完整接收，请稍后重试")
                }
                appliedTotal += appliedCount
                skippedTotal += skippedCount
            }
            summary.pushedApplied = appliedTotal
            summary.pushedSkipped = skippedTotal
            // 推送成功后更新已知收藏集合：本机收藏中
            // 的都在服务端有记录，已取消的墓碑已发出
            self.state.syncedFavoriteIds = historyStore.entries
                .filter { $0.favorite }.map { $0.dramaId }
            historyStore.noteFavoriteSynced(
                dramaIds: Set(self.state.syncedFavoriteIds))
            self.state.lastSyncAt = Date()
            self.persist()
            }
        } catch {
            // 手动/自动同步失败都留日记（自动同步无
            // UI 反馈，没日记就无从诊断）
            syncError = error.localizedDescription
            DiaryStore.shared.add(
                "绿果账号同步失败：\(error.localizedDescription)")
            throw error
        }
        syncError = nil
        // 全量推后补推离线队列残余（182）：队列里
        // 可能有已删条目的收藏取消等全量不含记录
        flushPendingPush()
        DiaryStore.shared.add(
            "绿果账号同步：并入 \(summary.pulledApplied) 条、"
                + "删除 \(summary.pulledDeleted) 条、"
                + "推送生效 \(summary.pushedApplied) 条"
                + "（跳过 \(summary.pushedSkipped) 条"
                + (summary.invalidSkipped > 0
                    ? "、本机非法 \(summary.invalidSkipped) 条未发" : "")
                + "）")
        return summary
    }

    /// 把拉到的记录合并进本机历史表，返回实际
    /// 并入/删除条数。
    private func applyPulled(
        _ records: [OwnSyncRecord], historyStore: HistoryStore,
        fullSnapshot: Bool
    ) -> (applied: Int, deleted: Int) {
        var newestWatch: [String: OwnSyncRecord] = [:]
        var newestProgress: [String: OwnSyncRecord] = [:]
        var newestFavorite: [String: OwnSyncRecord] = [:]
        var newestTombstone: [String: OwnSyncRecord] = [:]
        for record in records {
            let key = record.compositeId
            switch record.kind {
            case "history":
                if record.deleted {
                    if let old = newestTombstone[key],
                       old.updatedAtMs >= record.updatedAtMs { continue }
                    newestTombstone[key] = record
                } else {
                    if let old = newestWatch[key],
                       old.updatedAtMs >= record.updatedAtMs { continue }
                    newestWatch[key] = record
                }
            case "progress":
                // progress = 最远进度（159）：不决定
                // 继续播放，只进不退在 applyFurthest 判
                if record.deleted {
                    if let old = newestTombstone[key],
                       old.updatedAtMs >= record.updatedAtMs { continue }
                    newestTombstone[key] = record
                } else {
                    // 最远进度只前进（182）：按集号/
                    // 位置取最远，不按时间取最新——
                    // 旧记录更远时不能被新记录盖掉
                    if let old = newestProgress[key] {
                        let oldEp = Int(old.chapterId) ?? 0
                        let newEp = Int(record.chapterId) ?? 0
                        if oldEp > newEp
                            || (oldEp == newEp
                                && old.positionMs
                                    >= record.positionMs) {
                            continue
                        }
                    }
                    newestProgress[key] = record
                }
            case "follow":
                continue
            case "favorite":
                if let old = newestFavorite[key] {
                    if old.updatedAtMs > record.updatedAtMs {
                        continue
                    }
                    // 同刻取消胜（182 新者为准的
                    // 平局口径）：防收藏复活
                    if old.updatedAtMs == record.updatedAtMs,
                       old.deleted || !record.deleted {
                        continue
                    }
                }
                newestFavorite[key] = record
            default:
                continue
            }
        }
        // 已知服务端收藏集合（181）：全量拉以结果
        // 为准；增量拉只是子集，必须并集增删——
        // 旧版增量拉把集合冲成最近一天的，之后
        // 取消旧收藏发不出墓碑、其他设备复活
        if fullSnapshot {
            state.syncedFavoriteIds = newestFavorite.values
                .filter { !$0.deleted }.map { $0.compositeId }
        } else {
            var known = Set(state.syncedFavoriteIds)
            for favorite in newestFavorite.values {
                if favorite.deleted {
                    known.remove(favorite.compositeId)
                } else {
                    known.insert(favorite.compositeId)
                }
            }
            state.syncedFavoriteIds = Array(known)
        }

        // 本机墓碑（182）：删后未同步的条目不被
        // 远端旧记录复活；远端记录新于墓碑才复活
        let localTombstones = Dictionary(
            OwnSyncState.load(dataDirectory: AppData.directory)
                .tombstones
                .filter {
                    $0.account.isEmpty
                        || $0.account == state.username
                }
                .map { ($0.dramaId, $0.deletedAt) },
            uniquingKeysWith: { first, _ in first })
        func blockedByLocalTombstone(
            _ key: String, updatedAtMs: Int64
        ) -> Bool {
            guard let deletedAt = localTombstones[key]
            else { return false }
            return Int64(
                deletedAt.timeIntervalSince1970 * 1000)
                >= updatedAtMs
        }
        // 墓碑批量删（一次落盘）；墓碑不旧于本机
        // 条目才删，本机更新（删后又看了）保留，
        // 推送阶段自然复活远端
        var deleteIds: Set<String> = []
        for (key, tomb) in newestTombstone {
            guard let local = historyStore.entry(forDramaId: key)
            else { continue }
            let localMs = Int64(
                local.updatedAt.timeIntervalSince1970 * 1000)
            if tomb.updatedAtMs >= localMs {
                deleteIds.insert(key)
            }
        }
        // 应用远端墓碑不重记墓碑时间（与 OwnSync
        // 同口径，防刷新 deletedAt 误杀他设备新编辑）
        historyStore.removeMany(
            dramaIds: deleteIds, recordTombstone: false)
        // 墓碑胜出的收藏记录一并失效，避免之后
        // 重新看时旧收藏标记自动复活
        state.syncedFavoriteIds.removeAll {
            deleteIds.contains($0)
        }

        // 观看记录整条合并（updatedAt 只认观看
        // 记录时间）；收藏标记随后单独按收藏时间
        // 戳应用，两者互不借时间戳盖对方
        var entries: [StationHistoryEntry] = []
        for (key, watch) in newestWatch {
            if let tomb = newestTombstone[key],
               tomb.updatedAtMs >= watch.updatedAtMs {
                continue
            }
            if blockedByLocalTombstone(
                key, updatedAtMs: watch.updatedAtMs) {
                continue
            }
            var entry = StationHistoryEntry()
            entry.dramaId = key
            entry.source = watch.source
            entry.sourceId = watch.dramaId
            entry.title = watch.title
            entry.coverURL = watch.cover
            entry.episodeLabel = watch.chapterId
            entry.episodeIndex = max(
                (Int(watch.chapterId) ?? 1) - 1, 0)
            entry.position = Double(watch.positionMs) / 1000
            entry.duration = Double(watch.durationMs) / 1000
            entry.favorite = false
            entry.hasPlaybackRecord = true
            entry.favoriteFromModule = false
            entry.updatedAt = Date(
                timeIntervalSince1970: Double(watch.updatedAtMs) / 1000)
            entries.append(entry)
        }
        let merged = historyStore.mergeSynced(
            entries, fromOwnAccount: true).merged
        // 最远进度单独应用（墓碑胜出时不复活）
        for (key, progress) in newestProgress {
            if let tomb = newestTombstone[key],
               tomb.updatedAtMs >= progress.updatedAtMs {
                continue
            }
            if blockedByLocalTombstone(
                key, updatedAtMs: progress.updatedAtMs) {
                continue
            }
            var template = StationHistoryEntry()
            template.dramaId = key
            template.source = progress.source
            template.sourceId = progress.dramaId
            template.title = progress.title
            template.coverURL = progress.cover
            template.updatedAt = Date(
                timeIntervalSince1970:
                    Double(progress.updatedAtMs) / 1000)
            historyStore.applyFurthest(
                dramaId: key,
                episodeIndex: max(
                    (Int(progress.chapterId) ?? 1) - 1, 0),
                position: Double(progress.positionMs) / 1000,
                template: template)
        }

        var favoriteChanged = 0
        for (key, favorite) in newestFavorite {
            // 墓碑盖过收藏记录：删除胜出，不复活
            if let tomb = newestTombstone[key],
               tomb.updatedAtMs >= favorite.updatedAtMs {
                continue
            }
            if blockedByLocalTombstone(
                key, updatedAtMs: favorite.updatedAtMs) {
                continue
            }
            var template = StationHistoryEntry()
            template.dramaId = key
            template.source = favorite.source
            template.sourceId = favorite.dramaId
            template.title = favorite.title
            template.coverURL = favorite.cover
            let changed = historyStore.applySyncedFavorite(
                dramaId: key,
                favorite: !favorite.deleted,
                at: Date(timeIntervalSince1970:
                    Double(favorite.updatedAtMs) / 1000),
                template: template)
            if changed { favoriteChanged += 1 }
        }
        // 追剧合并记录落本机（按标题合并键最新胜，
        // 墓碑 dramaId 即合并键）
        var followByKey: [String: OwnSyncRecord] = [:]
        for row in state.syncedFollows {
            if let record = OwnSyncRecord.fromJSON(row) {
                followByKey[Self.followMergeKey(record)] = record
            }
        }
        for record in records where record.kind == "follow" {
            let key = Self.followMergeKey(record)
            if let old = followByKey[key],
               old.updatedAtMs >= record.updatedAtMs {
                continue
            }
            followByKey[key] = record
        }
        state.syncedFollows = followByKey.values
            .map { $0.toJSON() }
        persist()
        return (merged + favoriteChanged, deleteIds.count)
    }

    /// 本机历史表 → 待推记录（含墓碑与收藏取消）。
    private func buildPushRecords(
        historyStore: HistoryStore
    ) -> (records: [OwnSyncRecord], invalid: Int) {
        var records: [OwnSyncRecord] = []
        var invalid = 0
        let knownFavorites = Set(state.syncedFavoriteIds)
        for entry in historyStore.entries {
            // 标题兜底临时键不进跨设备同步（改名换键）
            if entry.resolvedSourceId.hasPrefix("title:") {
                invalid += 1
                continue
            }
            let updatedMs = Int64(
                entry.updatedAt.timeIntervalSince1970 * 1000)
            let chapter = entry.episodeLabel.isEmpty
                ? "\(entry.episodeNumber)" : entry.episodeLabel
            let watch = OwnSyncRecord(
                kind: "history",
                source: entry.source,
                dramaId: entry.resolvedSourceId,
                chapterId: chapter,
                title: entry.title,
                cover: entry.coverURL,
                positionMs: Int64(entry.position * 1000),
                durationMs: Int64(entry.duration * 1000),
                deleted: false,
                updatedAtMs: updatedMs)
            // 零进度条目不发 history（只收藏未看/
            // 取消收藏后的空壳都会污染其他设备继续
            // 观看），收藏状态只走 favorite 记录
            let favoriteOnly = !entry.hasPlaybackRecord
                && entry.position <= 0
                && entry.duration <= 0
            if favoriteOnly {
                // 不计 invalid：这是有意不发
            } else if watch.isSendable {
                records.append(watch)
            } else {
                invalid += 1
            }
            // 最远进度单独发 progress 记录（159）
            if entry.furthestPosition > 0
                || entry.furthestEpisodeIndex > 0 {
                let progress = OwnSyncRecord(
                    kind: "progress",
                    source: entry.source,
                    dramaId: entry.resolvedSourceId,
                    chapterId: "\(entry.furthestEpisodeIndex + 1)",
                    title: entry.title,
                    cover: entry.coverURL,
                    positionMs: Int64(
                        entry.furthestPosition * 1000),
                    durationMs: Int64(entry.duration * 1000),
                    deleted: false,
                    updatedAtMs: updatedMs)
                if progress.isSendable {
                    records.append(progress)
                }
            }
            if entry.favorite || knownFavorites.contains(entry.dramaId) {
                let favorite = OwnSyncRecord(
                    kind: "favorite",
                    source: entry.source,
                    dramaId: entry.resolvedSourceId,
                    chapterId: "",
                    title: entry.title,
                    cover: entry.coverURL,
                    positionMs: 0,
                    durationMs: 0,
                    deleted: !entry.favorite,
                    // 收藏记录用收藏独立时间戳：观看
                    // 刷新 entry 时间不能把收藏记录
                    // 顶新、盖掉别处的取消收藏
                    updatedAtMs: Int64(
                        (entry.favoriteUpdatedAt ?? entry.updatedAt)
                            .timeIntervalSince1970 * 1000))
                if favorite.isSendable {
                    records.append(favorite)
                } else {
                    invalid += 1
                }
            }
        }
        // 追剧合并记录全量推（活+墓碑，owner
        // 不符不推防换号串号 182）
        for row in state.syncedFollows
        where state.syncedFollowsOwner.isEmpty
            || state.syncedFollowsOwner == state.username {
            if let record = OwnSyncRecord.fromJSON(row),
               record.isSendable {
                records.append(record)
            }
        }
        // 本机删除墓碑（历史页删除时记的）：双墓碑
        // 推送，chapterId 为空是三端约定的删除标记
        let syncState = OwnSyncState.load(
            dataDirectory: AppData.directory)
        for tomb in syncState.tombstones {
            // 墓碑换号隔离（182）：只推本账号/离线
            // 未归属的墓碑，上个账号的删除不推到
            // 新账号名下
            guard tomb.account.isEmpty
                    || tomb.account == state.username
            else { continue }
            guard let colon = tomb.dramaId.firstIndex(of: ":")
            else { continue }
            let source = String(tomb.dramaId[..<colon])
            let sourceId = String(
                tomb.dramaId[tomb.dramaId.index(after: colon)...])
            if sourceId.hasPrefix("title:") { continue }
            let deletedMs = Int64(
                tomb.deletedAt.timeIntervalSince1970 * 1000)
            for kind in ["history", "favorite", "progress"] {
                let record = OwnSyncRecord(
                    kind: kind, source: source, dramaId: sourceId,
                    chapterId: "", title: "", cover: "",
                    positionMs: 0, durationMs: 0,
                    deleted: true, updatedAtMs: deletedMs)
                if record.isSendable { records.append(record) }
            }
        }
        return (records, invalid)
    }

    /// 追剧标题合并键（与安卓 FollowStore.titleKey
    /// 同口径：去空白标点小写、季数统一 #sN）
    nonisolated static func followTitleKey(_ title: String) -> String {
        var text = title.lowercased()
        let cn: [Character: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
        ]
        var season = 0
        let pattern = "第\\s*([0-9]+|[一二三四五六七八九十]+)\\s*[季部]"
            + "|season\\s*([0-9]+)|\\bs([0-9]{1,2})\\b"
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(
               in: text,
               range: NSRange(text.startIndex..., in: text)) {
            for group in 1...3 where group < match.numberOfRanges {
                let range = match.range(at: group)
                guard range.location != NSNotFound,
                      let swiftRange = Range(range, in: text)
                else { continue }
                let raw = String(text[swiftRange])
                season = Int(raw)
                    ?? raw.reduce(0) { $0 + (cn[$1] ?? 0) }
                break
            }
            if let swiftRange = Range(match.range, in: text) {
                text.removeSubrange(swiftRange)
            }
        }
        let base = text.filter { $0.isLetter || $0.isNumber }
        return season > 0 ? "\(base)#s\(season)" : base
    }

    static func followMergeKey(_ record: OwnSyncRecord) -> String {
        record.deleted
            ? record.dramaId
            : followTitleKey(record.title)
    }

    /// 本机已知追剧合并记录（活记录）
    /// 追剧记录是否归当前账号/本机离线（182）
    private var followsVisible: Bool {
        state.syncedFollowsOwner.isEmpty
            || (isLoggedIn
                && state.syncedFollowsOwner == state.username)
    }

    func syncedFollowRecords() -> [OwnSyncRecord] {
        guard followsVisible else { return [] }
        return state.syncedFollows.compactMap(OwnSyncRecord.fromJSON)
            .filter { !$0.deleted }
    }

    func followTombstoneKeys() -> Set<String> {
        guard followsVisible else { return [] }
        return Set(state.syncedFollows
            .compactMap(OwnSyncRecord.fromJSON)
            .filter { $0.deleted }
            .map { $0.dramaId })
    }

    /// 追剧立即推（合并记录：主源 source/dramaId，
    /// 备选源 chapterId 逗号分隔，集数借
    /// positionMs=已知/durationMs=最新）
    func pushFollow(
        source: String, sourceId: String, title: String,
        cover: String, knownEpisodes: Int, latestEpisodes: Int,
        alternates: [String]
    ) {
        // 未登录也落本机合并记录（181）：登录后
        // 全量同步带上，不因当时没登录就丢
        guard !source.isEmpty, !sourceId.isEmpty,
              !title.isEmpty else { return }
        let rawRecord = OwnSyncRecord(
            kind: "follow", source: source, dramaId: sourceId,
            chapterId: String(
                alternates.joined(separator: ",").prefix(256)),
            title: title, cover: cover,
            positionMs: Int64(knownEpisodes),
            durationMs: Int64(latestEpisodes),
            deleted: false,
            updatedAtMs: Int64(
                Date().timeIntervalSince1970 * 1000))
        let record = rawRecord.normalized()
        upsertSyncedFollow(record)
        enqueue(record)
    }

    func pushFollowTombstone(title: String) {
        // 未登录删除也记墓碑（181）：旧版直接丢弃，
        // 登录拉取后追剧在其他设备复活
        let key = Self.followTitleKey(title)
        guard !key.isEmpty else { return }
        let record = OwnSyncRecord(
            kind: "follow", source: "follow", dramaId: key,
            chapterId: "", title: "", cover: "",
            positionMs: 0, durationMs: 0, deleted: true,
            updatedAtMs: Int64(
                Date().timeIntervalSince1970 * 1000))
        upsertSyncedFollow(record)
        enqueue(record)
    }

    private func upsertSyncedFollow(_ record: OwnSyncRecord) {
        // 上个账号的追剧残留不与本机新追剧混表
        if !state.syncedFollowsOwner.isEmpty,
           state.syncedFollowsOwner != state.username {
            state.syncedFollows = []
            state.syncedFollowsOwner = state.username
        }
        if isLoggedIn, state.syncedFollowsOwner.isEmpty {
            state.syncedFollowsOwner = state.username
        }
        let key = Self.followMergeKey(record)
        state.syncedFollows.removeAll {
            guard let old = OwnSyncRecord.fromJSON($0)
            else { return false }
            return Self.followMergeKey(old) == key
        }
        state.syncedFollows.append(record.toJSON())
        persist()
    }

    // MARK: 增量拉 / 单条推（159 定版触发）

    private var pullInFlight = false
    private var lastPullAt: Date?
    /// 待推队列（按记录键合并最新）：播放中
    /// 10 秒推、暂停/退出/切集/删除/收藏立即推；
    /// 失败留队列，下次触发/回前台重试
    private var pendingPush: [String: OwnSyncRecord] = [:]
    private var pushInFlight = false

    /// 增量拉（回前台/打开历史/详情/继续播放前）：
    /// 水位回退一天重叠防漏离线旧记录；30 秒内
    /// 不重复拉（force 除外）；未登录/失败静默，
    /// 不挡播放。只拉不推（推走单条队列/全量同步）
    func pullIncremental(
        historyStore: HistoryStore, force: Bool = false
    ) async {
        guard isLoggedIn, !pullInFlight, busyAction == nil
        else { return }
        if !force, let lastPullAt,
           Date().timeIntervalSince(lastPullAt) < 30 {
            return
        }
        pullInFlight = true
        defer { pullInFlight = false }
        // 水位回退 30 天（182）：离线多日才推
        // 上来的旧记录增量拉不永久漏掉
        let since = max(
            Int64(0),
            state.pullWatermarkMs - 30 * 86_400_000)
        do {
            let dict = try await request(
                path: "sync/pull?since=\(since)", method: "GET",
                body: nil, authed: true, timeout: 10)
            guard let rows = dict["records"] as? [Any]
            else { return }
            let records = Array(rows.suffix(20000)).compactMap {
                ($0 as? [String: Any]).flatMap(OwnSyncRecord.fromJSON)
            }
            _ = applyPulled(
                records, historyStore: historyStore,
                fullSnapshot: false)
            let serverTime = JSON.dictInt64(dict["serverTime"])
            if serverTime > state.pullWatermarkMs {
                state.pullWatermarkMs = serverTime
            }
            lastPullAt = Date()
            persist()
            syncError = nil
            // 拉完顺手重试待推队列（含落盘恢复）
            flushPendingPush()
        } catch {
            // 失败明说但不挡播放（181）：401 统一标
            // 过期，连不上记 syncError 待界面提示，
            // 下次回前台/触发再拉自愈
            if case OwnAccountError.unauthorized = error {
                markSessionExpired()
            } else {
                syncError = "连不上绿果同步服务，稍后自动重试"
            }
        }
    }

    /// 单条历史立即/节流推（节流在装配处判）：
    /// history（最后观看）+ progress（最远）
    func pushEntry(_ entry: StationHistoryEntry) {
        // 离线队列（182）：断网/过期/退出后只要
        // 知道归属账号就先落盘排队，登录后补推；
        // 从未登录无归属靠首次全量同步带上
        guard !state.username.isEmpty,
              !entry.resolvedSourceId.hasPrefix("title:")
        else { return }
        let updatedMs = Int64(
            entry.updatedAt.timeIntervalSince1970 * 1000)
        let chapter = entry.episodeLabel.isEmpty
            ? "\(entry.episodeNumber)" : entry.episodeLabel
        enqueue(OwnSyncRecord(
            kind: "history", source: entry.source,
            dramaId: entry.resolvedSourceId, chapterId: chapter,
            title: entry.title, cover: entry.coverURL,
            positionMs: Int64(entry.position * 1000),
            durationMs: Int64(entry.duration * 1000),
            deleted: false, updatedAtMs: updatedMs))
        if entry.furthestPosition > 0
            || entry.furthestEpisodeIndex > 0 {
            enqueue(OwnSyncRecord(
                kind: "progress", source: entry.source,
                dramaId: entry.resolvedSourceId,
                chapterId: "\(entry.furthestEpisodeIndex + 1)",
                title: entry.title, cover: entry.coverURL,
                positionMs: Int64(entry.furthestPosition * 1000),
                durationMs: Int64(entry.duration * 1000),
                deleted: false, updatedAtMs: updatedMs))
        }
    }

    /// 收藏变化立即推（收藏/取消墓碑）
    func pushFavorite(_ entry: StationHistoryEntry) {
        guard !state.username.isEmpty,
              !entry.resolvedSourceId.hasPrefix("title:")
        else { return }
        enqueue(OwnSyncRecord(
            kind: "favorite", source: entry.source,
            dramaId: entry.resolvedSourceId, chapterId: "",
            title: entry.title, cover: entry.coverURL,
            positionMs: 0, durationMs: 0,
            deleted: !entry.favorite,
            updatedAtMs: Int64(
                (entry.favoriteUpdatedAt ?? entry.updatedAt)
                    .timeIntervalSince1970 * 1000)))
        if entry.favorite {
            state.syncedFavoriteIds = Array(
                Set(state.syncedFavoriteIds + [entry.dramaId]))
            persist()
        }
    }

    /// 删除墓碑立即推（history+favorite+progress）
    func pushTombstones(dramaIds: [String]) {
        guard !state.username.isEmpty else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        for dramaId in dramaIds {
            guard let colon = dramaId.firstIndex(of: ":")
            else { continue }
            let source = String(dramaId[..<colon])
            let sourceId = String(
                dramaId[dramaId.index(after: colon)...])
            if sourceId.hasPrefix("title:") { continue }
            for kind in ["history", "favorite", "progress"] {
                enqueue(OwnSyncRecord(
                    kind: kind, source: source, dramaId: sourceId,
                    chapterId: "", title: "", cover: "",
                    positionMs: 0, durationMs: 0,
                    deleted: true, updatedAtMs: nowMs))
            }
            state.syncedFavoriteIds.removeAll { $0 == dramaId }
        }
        persist()
    }

    private func enqueue(_ record: OwnSyncRecord) {
        let record = record.normalized()
        guard record.isSendable,
              !state.username.isEmpty else { return }
        restorePendingPushIfNeeded()
        let key = "\(record.kind)|\(record.source)|"
            + "\(record.dramaId)|\(record.chapterId)"
        if let old = pendingPush[key],
           old.updatedAtMs > record.updatedAtMs {
            return
        }
        pendingPush[key] = record
        persistPendingPush()
        flushPendingPush()
    }

    /// 落盘待推队列恢复（181）：进程重启后首次
    /// 入队/拉取时把本账号未推记录捡回来
    private var pendingRestoredFor: String?
    private func restorePendingPushIfNeeded() {
        let username = state.username
        guard !username.isEmpty,
              pendingRestoredFor != username else { return }
        pendingRestoredFor = username
        for row in state.pendingPushByUser[username] ?? [] {
            guard let record = OwnSyncRecord.fromJSON(row)
            else { continue }
            let key = "\(record.kind)|\(record.source)|"
                + "\(record.dramaId)|\(record.chapterId)"
            if let old = pendingPush[key],
               old.updatedAtMs > record.updatedAtMs {
                continue
            }
            pendingPush[key] = record
        }
    }

    private func persistPendingPush() {
        let username = state.username
        guard !username.isEmpty else { return }
        // 封顶不许任意丢（182）：墓碑优先、再按
        // 时间新到旧保留，旧版字典序 prefix 会
        // 把删除墓碑随机挤掉致复活
        state.pendingPushByUser[username] = Array(
            pendingPush.values.sorted {
                if $0.deleted != $1.deleted {
                    return $0.deleted
                }
                return $0.updatedAtMs > $1.updatedAtMs
            }.prefix(1000)).map { $0.toJSON() }
        persist()
    }

    /// 推送失败退避重试（181）：30 秒后自动再推
    /// 一轮，不等用户下次触发；代次防重复排队
    private var pushRetryGeneration = 0
    private func schedulePushRetry() {
        pushRetryGeneration += 1
        let generation = pushRetryGeneration
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 30_000_000_000)
            guard generation == pushRetryGeneration,
                  isLoggedIn else { return }
            flushPendingPush()
        }
    }

    private func flushPendingPush() {
        restorePendingPushIfNeeded()
        guard isLoggedIn, !pushInFlight,
              !pendingPush.isEmpty, busyAction == nil
        else { return }
        pushInFlight = true
        let batch = Array(pendingPush.values.sorted {
            $0.updatedAtMs < $1.updatedAtMs
        }.prefix(400))
        let keys = batch.map {
            "\($0.kind)|\($0.source)|\($0.dramaId)|\($0.chapterId)"
        }
        Task { @MainActor in
            var succeeded = false
            defer {
                pushInFlight = false
                // 只在成功后续推下一批（182）：
                // 失败无条件续推会绕过 30 秒退避
                // 无限打 sync/push
                if succeeded, !pendingPush.isEmpty {
                    flushPendingPush()
                }
            }
            do {
                let dict = try await request(
                    path: "sync/push", method: "POST",
                    body: ["records": batch.map { $0.toJSON() }],
                    authed: true, timeout: 10)
                let applied = JSON.dictInt(dict["applied"])
                let skipped = JSON.dictInt(dict["skipped"])
                guard applied + skipped == batch.count
                else { return }
                // 只清已确认且未被更新记录顶替的键
                for (key, record) in zip(keys, batch)
                where pendingPush[key]?.updatedAtMs
                        == record.updatedAtMs {
                    pendingPush.removeValue(forKey: key)
                }
                persistPendingPush()
                syncError = nil
                succeeded = true
            } catch {
                if case OwnAccountError.unauthorized = error {
                    markSessionExpired()
                } else {
                    syncError = "连不上绿果同步服务，稍后自动重试"
                    schedulePushRetry()
                }
                // 失败留队列（已落盘），退避后自动重试
            }
        }
    }

    /// 分批：单批 ≤400 条且序列化后 <1.5MB（服务端
    /// 上限 500 条/2MB，留余量防静默吞批）
    private static func batches(
        _ records: [OwnSyncRecord]
    ) -> [[OwnSyncRecord]] {
        var result: [[OwnSyncRecord]] = []
        var current: [OwnSyncRecord] = []
        var currentBytes = 0
        for record in records {
            let approx = 160 + record.title.utf8.count
                + record.cover.utf8.count
                + record.dramaId.utf8.count
                + record.chapterId.utf8.count
            if !current.isEmpty,
               current.count >= 400
                || currentBytes + approx > 1_500_000 {
                result.append(current)
                current = []
                currentBytes = 0
            }
            current.append(record)
            currentBytes += approx
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // MARK: 传输

    /// 单飞包装：在途时新动作直接报错明说，不排队
    /// 不静默吞（控件点了没反应是用户大忌）
    private func run(
        _ action: String, _ work: () async throws -> Void
    ) async throws {
        guard busyAction == nil else {
            throw OwnAccountError.message(
                "正在\(busyAction ?? "处理")，请稍候")
        }
        busyAction = action
        defer { busyAction = nil }
        do {
            try await work()
        } catch OwnAccountError.unauthorized {
            // token 失效：清 token、标过期，本地数据
            // 保留，UI 引导重新登录后继续同步
            OwnSyncKeychain.writeToken("")
            hasToken = false
            state.sessionExpired = true
            state.tokenIssuedAt = nil
            persist()
            DiaryStore.shared.add("绿果账号：登录已过期，已清本机令牌")
            // 156 口径：过期发空账号记录解绑
            DiaryUploader.shared.reportDeviceBinding()
            throw OwnAccountError.unauthorized
        }
    }

    private func request(
        path: String, method: String,
        body: [String: Any]?, authed: Bool,
        timeout: TimeInterval = 15
    ) async throws -> [String: Any] {
        guard let base = state.endpointURL else {
            throw OwnAccountError.message(
                "同步服务还没配置：先在下方填服务地址")
        }
        // 手工拼接：URL(string:relativeTo:) 在端点带
        // 路径前缀且无尾斜杠时会把前缀吃掉
        let baseText = base.absoluteString
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: baseText + "/" + path) else {
            throw OwnAccountError.message("同步服务地址不正确")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if authed {
            let token = OwnSyncKeychain.readToken()
            guard !token.isEmpty else {
                throw OwnAccountError.unauthorized
            }
            request.setValue(
                "Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue(
                "application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(
                withJSONObject: body, options: [.sortedKeys])
        }
        // 连不上自愈（181）：GET 与 sync/push 幂等
        // 可退避重试；登录/注册/绑手机不重试
        // （邀请码/绑定结果歧义不能重打）
        let retryable = method == "GET"
            || path.hasPrefix("sync/push")
        var data: Data?
        var response: URLResponse?
        // 代理（181 合并核验）：自有账号请求走
        // 全局代理设置，不再 URLSession.shared
        let session = ProxySettings.makeSession(
            ephemeral: true)
        defer { session.finishTasksAndInvalidate() }
        for attempt in 0..<(retryable ? 3 : 1) {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds:
                    UInt64(attempt) * 800_000_000)
            }
            do {
                let result = try await session
                    .data(for: request)
                if let http = result.1 as? HTTPURLResponse,
                   http.statusCode >= 500,
                   attempt < 2, retryable {
                    continue
                }
                data = result.0
                response = result.1
                break
            } catch {
                if attempt == (retryable ? 2 : 0) {
                    throw OwnAccountError.message(
                        "连不上同步服务，请检查网络或服务地址")
                }
            }
        }
        guard let data, let response else {
            throw OwnAccountError.message(
                "连不上同步服务，请检查网络或服务地址")
        }
        guard let http = response as? HTTPURLResponse else {
            throw OwnAccountError.message("同步服务返回异常，请稍后再试")
        }
        let dict = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] ?? [:]
        guard http.statusCode == 200 else {
            throw OwnAccountError.from(
                status: http.statusCode,
                serverError: JSON.dictString(dict["error"]))
        }
        return dict
    }
}
