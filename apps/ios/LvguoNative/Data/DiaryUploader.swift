import Foundation
import Security
import UIKit

/// 日记上报令牌的 Keychain 存取（2.2.6 线 3）：App 内此前
/// 没有 Keychain 存取层，故在此新建最小实现专供上报令牌。
/// 令牌只进 Keychain，绝不进 UserDefaults / 设置 JSON 明文
enum DiaryUploadKeychain {
    private static let service = "com.lvguo.video.diary-upload"
    private static let account = "github-token"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// 最近一次读取的钥匙串状态码（2.2.13，缺陷 6a）：
    /// 读不到令牌时区分「真没存」与「存了但当下读不
    /// 到」（如锁屏后台被可访问级别挡下），跳过行据
    /// 此记清原因，不再只有一句「令牌为空」
    private static let lock = NSLock()
    private static var storedLastReadStatus: OSStatus = errSecSuccess
    static var lastReadStatus: OSStatus {
        lock.lock(); defer { lock.unlock() }
        return storedLastReadStatus
    }
    /// 令牌内存缓存：sendBlockers/上传/检测一轮要读
    /// 好几次，旧版每次都走 SecItemCopyMatching 还顺
    /// 手 SecItemUpdate 写一遍钥匙串。只缓存成功读到
    /// 的非空值——读失败（锁屏被挡）不缓存，下次照常
    /// 重读；写入/清空时同步更新缓存
    private static var cachedToken: String?
    /// 存量可访问级别迁移每进程至多做一次
    private static var migrationDone = false

    static func readToken() -> String {
        lock.lock(); defer { lock.unlock() }
        if let cachedToken { return cachedToken }
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        storedLastReadStatus = status
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return ""
        }
        // 存量迁移（2.2.13，缺陷 6a）：旧条目按默认
        // WhenUnlocked 写入，设备锁屏时后台读取被系统
        // 挡下（#36：后台上报跳过「令牌为空」、启动补
        // 发却成功）。读成功时顺手把可访问级别更新为
        // AfterFirstUnlock，存量令牌无需用户重粘即可
        // 在锁屏后台读到；更新失败不影响本次读取结果
        if !migrationDone {
            migrationDone = true
            SecItemUpdate(
                baseQuery as CFDictionary,
                [kSecAttrAccessible as String:
                    kSecAttrAccessibleAfterFirstUnlock] as CFDictionary
            )
        }
        cachedToken = text
        return text
    }

    /// 写入结果（2.2.7）：旧实现丢弃 SecItemAdd 的
    /// OSStatus、写没写进去全程无痕——真机出现过「粘了
    /// 像存了、实际没存进去、上报器在门口静默退出」。
    /// 现把成败与状态码带回调用方，由设置页回读校验
    struct WriteResult {
        let ok: Bool
        let status: OSStatus
    }

    @discardableResult
    static func writeToken(_ token: String) -> WriteResult {
        lock.lock(); defer { lock.unlock() }
        SecItemDelete(baseQuery as CFDictionary)
        cachedToken = nil
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // 清空即删除：删完就是目标状态，算成功
            return WriteResult(ok: true, status: errSecSuccess)
        }
        guard let data = trimmed.data(using: .utf8) else {
            return WriteResult(ok: false, status: errSecParam)
        }
        var attributes = baseQuery
        attributes[kSecValueData as String] = data
        // 可访问级别（2.2.13，缺陷 6a）：不设此属性时
        // 系统默认 WhenUnlocked——设备锁屏后 App 在后
        // 台被唤醒上报时读不到令牌（errSecInteraction
        // NotAllowed），日记里只剩「跳过（令牌为空）」。
        // 改 AfterFirstUnlock：首次解锁后（含锁屏后台）
        // 可读，安全性与用途匹配（令牌仅日记仓写权限）
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecSuccess {
            // 不直接填缓存：设置页回读校验要真读一遍
            // 钥匙串，缓存填了校验就成同义反复；回读
            // 成功后 readToken 自会缓存
            migrationDone = true // 新条目已是 AfterFirstUnlock
        }
        return WriteResult(ok: status == errSecSuccess, status: status)
    }
}

/// 内置日记令牌：构建期由 CI 从仓库 secret 注入
/// Info.plist 的 LvguoDiaryUploadToken（构建设置
/// LVGUO_DIARY_UPLOAD_TOKEN，仓库内默认为空、绝不写
/// 真令牌进源码）。用户定规（2026-12-16）：令牌内
/// 置后不再显示上传日记——设置页整组上报入口（开
/// 关/仓库/令牌输入/连接检测/手动上报）隐藏，全自
/// 动上报。故内置模式下生效口径一律以内置为准：
/// 强制启用、固定日记仓、内置令牌优先，旧设置
/// （开关关、仓库改过、Keychain 里残留的手填令牌）
/// 一律不许把全自动堵死；手填令牌只在未注入的包
/// （本地/无 secret 构建）里作兜底，那时入口照常
/// 显示、行为与旧版完全一致。令牌值绝不进日记、
/// 日志与界面文案，对外只暴露「有没有、在用哪把」
enum DiaryUploadToken {
    /// 内置令牌唯一有权写的仓库（受限令牌只给此仓
    /// Issues 写权限）；内置模式固定发这里
    static let builtInRepo = "chengbut/lvguo-diary"
    /// 内置令牌（构建期注入；未注入为空串）
    static let builtInToken: String = {
        let raw = Bundle.main.object(
            forInfoDictionaryKey: "LvguoDiaryUploadToken"
        ) as? String ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 构建设置未定义时 plist 里会残留未展开的
        // $(...) 字面量，按未注入处理，绝不当令牌发
        if trimmed.hasPrefix("$(") { return "" }
        return trimmed
    }()

    static var hasBuiltInToken: Bool { !builtInToken.isEmpty }

    /// 内置模式：包里带了内置令牌。设置页据此隐藏
    /// 整组上报入口，上报器据此全自动（见下三项）
    static var isBuiltInMode: Bool { hasBuiltInToken }

    /// 当前生效令牌：内置模式只认内置（入口已隐藏，
    /// 残留手填令牌无从清除、绝不能顶掉内置）；未
    /// 内置时用手填（Keychain）
    static func effectiveToken() -> String {
        isBuiltInMode ? builtInToken : DiaryUploadKeychain.readToken()
    }

    /// 生效开关：内置模式全自动，旧存储的关不作数
    static func effectiveEnabled(stored: Bool) -> Bool {
        // 隐私保护开启：停止日记自动上报
        if UserDefaults.standard.bool(
            forKey: "lvguo.privacyMode") {
            return false
        }
        return isBuiltInMode || stored
    }

    /// 生效仓库：内置模式固定日记仓，旧存储的改仓
    /// 不作数（受限令牌对别的仓也无权）
    static func effectiveRepo(stored: String) -> String {
        isBuiltInMode ? builtInRepo : stored
    }

    /// 当前在用的是不是内置令牌（界面/日记口径用，
    /// 只报来源不报值）
}

/// 连接检测结果（2.2.7，用户点名要「当场知道连没连
/// 上」）：设置页「连接状态」行直接显示 label；持久形
/// 只存枚举与简短原因，绝不存令牌本身
enum DiaryConnectionState: Equatable {
    case connected
    case invalidToken
    case repoInaccessible
    case repoFormatInvalid
    case tokenEmpty
    case networkFailed(String)

    var label: String {
        switch self {
        case .connected: return "已连通"
        case .invalidToken: return "令牌无效"
        case .repoInaccessible: return "仓库不存在或无权访问"
        case .repoFormatInvalid: return "仓库格式不对"
        case .tokenEmpty: return "令牌为空"
        case .networkFailed(let reason): return "网络失败（\(reason)）"
        }
    }

    /// UserDefaults 持久形（检测记录跨页面/跨启动保留）
    var storedForm: String {
        switch self {
        case .connected: return "connected"
        case .invalidToken: return "invalidToken"
        case .repoInaccessible: return "repoInaccessible"
        case .repoFormatInvalid: return "repoFormatInvalid"
        case .tokenEmpty: return "tokenEmpty"
        case .networkFailed(let reason): return "networkFailed|" + reason
        }
    }

    static func fromStoredForm(_ raw: String) -> DiaryConnectionState? {
        switch raw {
        case "connected": return .connected
        case "invalidToken": return .invalidToken
        case "repoInaccessible": return .repoInaccessible
        case "repoFormatInvalid": return .repoFormatInvalid
        case "tokenEmpty": return .tokenEmpty
        default:
            let prefix = "networkFailed|"
            if raw.hasPrefix(prefix) {
                return .networkFailed(String(raw.dropFirst(prefix.count)))
            }
            return nil
        }
    }
}

/// 一次上报的结果（2.2.7）：手动上报按钮把 label 显示
/// 在设置页；自动路径的结果由上报器自己写日记行
enum DiaryUploadOutcome: Equatable {
    case sent(lineCount: Int)
    case failed(reason: String)
    case skipped(reason: String)
    case alreadyRunning

    var label: String {
        switch self {
        case .sent(let count): return "已上报（\(count) 行）"
        case .failed(let reason): return "上报失败：\(reason)"
        case .skipped(let reason): return "未上报：\(reason)"
        case .alreadyRunning: return "正在上报中，请稍候"
        }
    }
}

/// 后台执行时间租约（2.2.7）：beginBackgroundTask 的到
/// 期回调与正常结束共用一把锁防重复 end（重复 end 会
/// 被系统记账异常）。到期 = 后台时间被收回：先留痕再
/// 结束，待发标记兜底、下次启动/回前台补发
private final class DiaryBackgroundLease {
    private let lock = NSLock()
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var ended = false

    func start(named name: String) {
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            guard let self else { return }
            DiaryStore.shared.add("日记自动上报：后台时间到期，本轮未完成（待发保留，下次补发）")
            self.finish()
        }
        lock.lock()
        identifier = id
        let alreadyEnded = ended
        lock.unlock()
        if alreadyEnded, id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    func finish() {
        lock.lock()
        if ended {
            lock.unlock()
            return
        }
        ended = true
        let target = identifier
        lock.unlock()
        if target != .invalid {
            UIApplication.shared.endBackgroundTask(target)
        }
    }
}

/// 日记上报内部错误（2.2.7）：把 HTTP 状态码带回调用
/// 方分类——旧实现 postJSON 只抛 badServerResponse，
/// 401（令牌无效）与断网在日记里长得一模一样，没法查
private enum DiaryUploadError: Error {
    /// retryAfter：服务端 Retry-After 头（秒），退避下限
    case http(status: Int, retryAfter: TimeInterval?)
    case transport(reason: String)
    case badResponse
}

/// 日记自动上报器（2.2.6 线 3 建，2.2.7 上报线改造）：
/// 把播放日记全量发到用户私有仓库的 issue，Muse 侧
/// 经 GitHub 直接读取——用户不必再截图/导出日记。
///
/// 2.2.7 改造（用户原话：全部日志都传、前后结合、要
/// 能当场知道连没连上）：
/// - 内容：当前完整日记（DiaryStore 落盘全量，与日
///   记页导出同源），不再只截尾段；issue 标题带触发
///   来源（失败自动 / 启动补发 / 手动上报）
/// - 触发：失败页防抖 30 秒（保留）、冷启动补发待发
///   标记（保留）、启动时日记内容较上次成功上报有变
///   化则自动传一次、回前台有待发标记立即补发、设
///   置页「立即上报全部日记」按钮手动传
/// - 自检：validateConnection 用令牌实测仓库与
///   issues 可达性，结果枚举落设置页「连接状态」行
/// - 留痕：触发/跳过（逐项写明哪条腿不满足）/发送
///   成败（带 HTTP 状态码）/Keychain 读写失败全部
///   写日记行；旧版「静默无痕」是真机排障的盲区
/// - 抗挂起：防抖等待与上传全程持后台执行时间
///
/// 纪律：网络走 URLSession 异步、只在冷路径，绝不
/// 在播放热路径同步执行；日记上报内容只有日记原文
/// 与版本号。例外是下方「我的设备」注册表（153，
/// 与安卓 378/381 同口径）：开启日记上报后本机设备
/// 信息节流登记到同一仓库，字段如实披露见
/// deviceReportDisclosure，设置页文案须与之对齐，
/// 不得再写「不带账号与设备信息」。令牌绝不进日记
/// 与上报内容。自记的日记行都带「日记自动上报」字
/// 样、且 DiaryStore 侧显式排除该字样行，不会自触
/// 发递归

/// 我的设备一行（153，三端同字段，对齐安卓
/// Diary.kt DeviceInfo）：account 为上报时本机绿果
/// 账号名。156 口径：未登录也照常上报（account
/// 为空，供空间后台显示全部设备）；app 内列表只
/// 在已登录时拉取且只显示同账号设备，空（未绑定/
/// 旧记录无此字段）与其他账号一律过滤
struct DeviceInfo: Identifiable {
    var id: String
    var alias: String = ""
    var form: String = ""
    var model: String = ""
    var os: String = ""
    var versionName: String = ""
    var versionCode: Int = 0
    var modules: String = ""
    var account: String = ""
    var firstSeen: Int64 = 0
    var lastSeen: Int64 = 0
    var isSelf: Bool = false
}

/// 设备列表拉取失败的用户文案（内部
/// DiaryUploadError 不外露，页面直接显示这里的
/// message）
struct DeviceListError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

@MainActor
final class DiaryUploader {
    static let shared = DiaryUploader()

    private var settings: SettingsStore?
    private var debounceTask: Task<Void, Never>?
    private var isUploading = false
    /// 触发计数：上传期间又来了新失败时不清未发送标记，
    /// 上传完再防抖补发一轮（内容取届时最新日记）
    private var triggerCount = 0
    /// 触发/跳过留痕去重：同一场失败的多行日记会连环
    /// 回调钩子，相同签名 30/60 秒内只记一行，防刷掉
    /// 真正的播放日记（环形上限 500 行）
    private var lastTriggerLogAt = Date.distantPast
    private var lastSkipSignature = ""
    private var lastSkipAt = Date.distantPast
    /// 连接检测落行去重：同一检测结果连续重复时不
    /// 重复落日记行（设置页编辑仓库字段时每次指纹
    /// 变化都触发检测、同结果曾在一分钟内刷 17 行）；
    /// 结果一变（含网络失败原因变化）照常落行。只
    /// 影响落行，检测与持久记录本身不变
    private var lastValidationDiaryState: DiaryConnectionState?
    /// 瞬时失败（断网/429/5xx）进程内退避重试：旧版
    /// 失败只置待发、等下次启动/回前台才补，App 一直
    /// 在前台时失败日记能拖很久。30→60→120→240 秒，
    /// 至多 4 次；401/403/404 等配置类错误不重试
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private static let maxRetryAttempts = 4
    /// 连接检测合并：设置页连环触发时共用同一轮检测，
    /// 不并发打 GitHub、不重复落行
    private var validationTask: Task<DiaryConnectionState, Never>?

    private static let pendingKey = "diaryUploadPendingV1"
    /// 上次成功上报时的日记哈希：启动时比对当前日记，
    /// 有变化才自动传（没变化不传、不写成功行）
    private static let lastHashKey = "diaryUploadLastHashV1"
    /// 上次成功上报时刻：冷启动「内容有变化」全量
    /// 上报节流用（每次启动都多一行「应用启动」，
    /// 旧版等于每次冷启动全量传一遍刷屏）
    private static let lastUploadAtKey = "diaryUploadLastAtV1"
    /// 同类错误限频（改动15）：上次失败自动上报
    /// 成功时的错误签名与时刻。6 小时内同签名再
    /// 失败不重复自动上报（手动上报不受限）
    private static let lastFailureSignatureKey =
        "diaryUploadLastFailureSignatureV1"
    private static let lastFailureUploadAtKey =
        "diaryUploadLastFailureUploadAtV1"
    private static let failureRateLimitSeconds: TimeInterval =
        6 * 3600
    /// 连接检测记录（结果/时间/指纹）：指纹 = 令牌与
    /// 仓库的哈希，设置页据此判断「令牌已变更、待重检」
    private static let checkStateKey = "diaryUploadCheckStateV1"
    private static let checkAtKey = "diaryUploadCheckAtV1"
    private static let checkFingerprintKey = "diaryUploadCheckFingerprintV1"
    /// GitHub issue body 上限 65536 字符：单片 60000 留出
    /// 截断说明与续篇前缀的余量，余量拆评论续发
    private static let chunkLimit = 60_000

    // 我的设备（153，与安卓同键名/同标题/同标记）：
    // 复用日记令牌+私有仓，注册表 issue 一条，每台
    // 设备节流上报一条评论（机器标记+人读行），列表
    // 按设备编号去重取最近一次。不取串号/IMEI/位置，
    // 编号本机随机生成；不心跳，版本变、隔 6 小时或
    // 绿果账号变化才报。设备登记蹭日记上报开关
    // （sendBlockers 含开关检查），与安卓同口径，未
    // 擅自拆独立开关
    private static let deviceIdKey = "deviceRegistryIdV1"
    private static let deviceFirstKey = "deviceRegistryFirstV1"
    private static let deviceReportAtKey =
        "deviceRegistryReportAtV1"
    private static let deviceReportVerKey =
        "deviceRegistryReportVerV1"
    private static let deviceReportAccountKey =
        "deviceRegistryReportAccountV1"
    /// V2 存「owner/repo#号」绑仓库；V1 裸号不读
    private static let deviceIssueKey = "deviceRegistryIssueV2"
    private static let deviceIssueTitle = "[设备注册表] 绿果各端设备"
    private static let deviceIssueMarker = "设备注册表"
    /// 设备上报如实披露（设置页与注册表 issue 正文共
    /// 用同一份文案，防两处口径漂移；与安卓
    /// DEVICE_REPORT_DISCLOSURE 同义，仅令牌存法按
    /// iOS 写）
    static let deviceReportDisclosure =
        "开启日记自动上报后，本机还会把设备"
        + "信息节流上报到同一仓库的「设备注册表」（版本变化"
        + "或间隔 6 小时才报一条；未登录也上报、账号为空）：本机随机"
        + "生成的设备编号、设备别名/机型、端（手机/平板/"
        + "电视）、系统版本、绿果版本、已装模块与版本、"
        + "首次/最近在线时间、本机绿果账号名（设备与账号"
        + "挂钩，「我的设备」只显示同账号设备）；"
        + "不取串号、IMEI 与位置。"
        + "令牌只存本机钥匙串；留空则不发送。"
    /// 本机上报/注册表查找单飞（MainActor 内布尔即
    /// 足够）：并发触发只跑一轮，防节流时间未落盘前
    /// 重复评论、防建出两条注册表致列表分裂
    private var deviceReportRunning = false
    private var deviceIssueTask: Task<Int, Error>?
    private var deviceIssueGeneration = 0
    /// 已装模块文案提供者（App 装配时注入，读
    /// ModuleStore 现值）：设备上报与账号变化重报共用
    private var deviceModulesProvider: @MainActor () -> String = { "" }

    private init() {}

    /// 触发来源：写进 issue 标题（titleLabel）与正文
    /// 首行/日记行（logLabel），三类对外口径与内部
    /// 细分分开——标题只认失败自动/启动补发/手动上报
    private enum UploadSource {
        case failure
        case launchPending
        case launchChanged
        case foreground
        case manual

        var titleLabel: String {
            switch self {
            case .failure: return "失败自动"
            case .launchPending, .launchChanged, .foreground: return "启动补发"
            case .manual: return "手动上报"
            }
        }

        var logLabel: String {
            switch self {
            case .failure: return "失败自动"
            case .launchPending: return "启动补发（待发标记）"
            case .launchChanged: return "启动补发（内容有变化）"
            case .foreground: return "回前台补发"
            case .manual: return "手动上报"
            }
        }
    }

    /// App 启动装配（LvguoNativeApp.init 调用）：装日记钩
    /// 子 + 启动检查（延迟 5 秒，避开启动高峰）。
    /// modulesText 供「我的设备」登记已装模块与版本
    static func bootstrap(
        settings: SettingsStore,
        modulesText: @escaping @MainActor () -> String = { "" }
    ) {
        Task { @MainActor in
            shared.install(
                settings: settings, modulesText: modulesText)
        }
    }

    private func install(
        settings: SettingsStore,
        modulesText: @escaping @MainActor () -> String
    ) {
        self.settings = settings
        deviceModulesProvider = modulesText
        DiaryStore.failurePageHook = {
            Task { @MainActor in
                DiaryUploader.shared.noteFailurePage()
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await DiaryUploader.shared.launchCheck()
        }
    }

    /// 启动检查（2.2.7 扩展）：先补发待发标记；没有待
    /// 发时，若日记内容较上次成功上报有变化且可发送，
    /// 自动全量传一次（无变化不传、不留痕）
    private func launchCheck() async {
        // 我的设备：启动节流上报本机（版本变/隔 6 小
        // 时/账号变化才真发，见 reportDevice）。模块
        // 文案为空（首装模块还没下好）本次不报、不写
        // 节流，下次启动或账号变化再报，防空模块行被
        // 6 小时节流锁死（对齐安卓 379）
        reportDeviceBinding()
        if hasPending {
            if sendBlockers().isEmpty {
                DiaryStore.shared.add("日记自动上报：启动补发待发日记")
            }
            let lease = beginBackgroundTask(named: "diary-upload-launch")
            await performUpload(source: .launchPending)
            lease.finish()
            return
        }
        guard sendBlockers().isEmpty, diaryChangedSinceLastUpload else {
            return
        }
        // 冷启动全量节流：距上次成功上报不足 6 小时
        // 不因「应用启动」一行就全量重传；失败待发
        // （hasPending 分支）与手动上报不受此限
        let lastAt = UserDefaults.standard
            .double(forKey: Self.lastUploadAtKey)
        if lastAt > 0,
           Date().timeIntervalSince1970 - lastAt < 6 * 3600 {
            return
        }
        DiaryStore.shared.add("日记自动上报：启动检测到日记有新内容，自动上报")
        let lease = beginBackgroundTask(named: "diary-upload-launch")
        await performUpload(source: .launchChanged)
        lease.finish()
    }

    /// 回前台补检（2.2.7，LvguoNativeApp 的 scenePhase
    /// 回 .active 时调用）：有待发标记立即补发，不等
    /// 下次冷启动——2.2.6 真机就是栽在「切出去导出日
    /// 记、防抖被挂起、标记只能等冷启动」
    func noteForegroundActive() {
        guard hasPending, !isUploading else { return }
        Task { @MainActor in
            if self.sendBlockers().isEmpty {
                DiaryStore.shared.add("日记自动上报：回前台检测到待发日记，立即补发")
            }
            let lease = self.beginBackgroundTask(named: "diary-upload-foreground")
            await self.performUpload(source: .foreground)
            lease.finish()
        }
    }

    // MARK: - 触发

    /// DiaryStore 检出落失败页行时回调（主线程）：可发
    /// 送则置未发送标记并防抖 30 秒——同一场失败的多
    /// 行日记只发一轮；不可发送记跳过行（哪条腿不满
    /// 足写明），不再静默
    func noteFailurePage() {
        let blockers = sendBlockers()
        guard blockers.isEmpty else {
            logSkip(blockers: blockers)
            return
        }
        triggerCount += 1
        // 新失败由防抖轮接管，旧退避重试作废、预算重置
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        setPending()
        let now = Date()
        if now.timeIntervalSince(lastTriggerLogAt) > 30 {
            lastTriggerLogAt = now
            DiaryStore.shared.add("日记自动上报：失败页触发，已排队（30 秒后全量上报）")
        }
        scheduleDebounce()
    }

    private func scheduleDebounce() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            // 防抖的 30 秒等待连同其后的上传全程持后台
            // 执行时间：旧版裸 Task.sleep，用户落页后
            // 一切出 App 就被系统挂起、整轮丢失
            let lease = DiaryUploader.shared.beginBackgroundTask(named: "diary-upload-debounce")
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if Task.isCancelled {
                lease.finish()
                return
            }
            await DiaryUploader.shared.performUpload(source: .failure)
            lease.finish()
        }
    }

    /// 手动上报（设置页按钮）：不走防抖、立即全量，
    /// 结果回给页面显示
    func manualUpload() async -> DiaryUploadOutcome {
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        let lease = beginBackgroundTask(named: "diary-upload-manual")
        let outcome = await performUpload(source: .manual)
        lease.finish()
        return outcome
    }

    // MARK: - 发送条件与未发送标记

    /// 不可发送的原因清单（空 = 可发送）：逐项列出供
    /// 跳过行与页面文案共用，不再只有一个布尔
    private func sendBlockers() -> [String] {
        guard let settings else { return ["设置未就绪"] }
        var blockers: [String] = []
        // 内置模式全自动：旧存储的关不堵（入口已隐藏，
        // 用户无从再打开）
        if !DiaryUploadToken.effectiveEnabled(
            stored: settings.diaryUploadEnabled
        ) {
            blockers.append("开关未开")
        }
        if DiaryUploadToken.effectiveToken().isEmpty {
            blockers.append("令牌为空")
        }
        if repoParts == nil {
            blockers.append("仓库格式不对")
        }
        return blockers
    }

    /// 跳过留痕（去重：同签名 60 秒内只记一行）
    private func logSkip(blockers: [String]) {
        let signature = blockers.joined(separator: ",")
        let now = Date()
        if signature == lastSkipSignature,
           now.timeIntervalSince(lastSkipAt) < 60 {
            return
        }
        lastSkipSignature = signature
        lastSkipAt = now
        var line = "日记自动上报：跳过（\(blockers.joined(separator: "、"))）"
        // 令牌为空时记清钥匙串读取状态（2.2.13，缺陷
        // 6a）：-25300 = 真没存；-25308 = 存了但当下读
        // 不到（锁屏后台被可访问级别挡下）——两者处置
        // 完全不同，旧版混成一句「令牌为空」无从排查
        if blockers.contains("令牌为空") {
            // 手填与内置都为空才会走到这里；内置是否
            // 注入一并记清，区分「包没带令牌」与「钥
            // 匙串读不到」
            line += "（内置令牌\(DiaryUploadToken.hasBuiltInToken ? "已注入" : "未注入")，钥匙串最近读取状态 \(DiaryUploadKeychain.lastReadStatus)）"
        }
        DiaryStore.shared.add(line)
    }

    /// 上报仓库拆 owner/repo：形式不对视为不可发
    private var repoParts: (owner: String, repo: String)? {
        // 内置模式固定日记仓，旧存储的仓库不作数
        let raw = DiaryUploadToken.effectiveRepo(
            stored: settings?.diaryUploadRepo ?? ""
        )
        let parts = raw.trimmingCharacters(in: .whitespaces)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let repo = String(parts[1]).trimmingCharacters(in: .whitespaces)
        // 只放行 GitHub 仓库名合法字符集（字母/数字/-/_/.）：
        // 既防怪字符让下方 URL 构造失败，也挡住把路径
        // 拼歪的输入
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_."
        )
        guard !owner.isEmpty, !repo.isEmpty,
              owner.unicodeScalars.allSatisfy(allowed.contains),
              repo.unicodeScalars.allSatisfy(allowed.contains) else {
            return nil
        }
        return (owner, repo)
    }

    private var hasPending: Bool {
        UserDefaults.standard.bool(forKey: Self.pendingKey)
    }

    private func setPending() {
        UserDefaults.standard.set(true, forKey: Self.pendingKey)
    }

    private func clearPending() {
        UserDefaults.standard.set(false, forKey: Self.pendingKey)
    }

    // MARK: - 日记变化检测

    /// FNV-1a 64 位哈希（纯函数、无凭据）：日记变化
    /// 检测与检测指纹共用，只比对「变没变」，不需
    /// 密码学强度
    nonisolated static func fnvHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    private var diaryChangedSinceLastUpload: Bool {
        guard let stored = UserDefaults.standard.string(forKey: Self.lastHashKey) else {
            // 从未成功上报过：有内容即视为有变化
            return true
        }
        return stored != Self.fnvHash(DiaryStore.shared.fullText)
    }

    /// 成功上报后回存哈希：必须在成功行写入日记之后
    /// 调用——哈希要把上报器自记的那行也算进去，否
    /// 则下次启动会把「已发送」行误判成新内容再传一轮
    private func storeLastUploadedHash() {
        UserDefaults.standard.set(
            Self.fnvHash(DiaryStore.shared.fullText),
            forKey: Self.lastHashKey
        )
        UserDefaults.standard.set(
            Date().timeIntervalSince1970,
            forKey: Self.lastUploadAtKey
        )
    }

    // MARK: - 后台执行时间

    private func beginBackgroundTask(named name: String) -> DiaryBackgroundLease {
        let lease = DiaryBackgroundLease()
        lease.start(named: name)
        return lease
    }

    // MARK: - 上传

    @discardableResult
    private func performUpload(source: UploadSource) async -> DiaryUploadOutcome {
        if isUploading { return .alreadyRunning }
        let blockers = sendBlockers()
        guard blockers.isEmpty, let parts = repoParts else {
            let legs = blockers.isEmpty ? ["仓库格式不对"] : blockers
            logSkip(blockers: legs)
            return .skipped(reason: legs.joined(separator: "、"))
        }
        // 同类错误限频（改动15）：失败自动上报前先
        // 算错误签名（最近失败/错误行去数字归一），
        // 与上次成功自动上报同签名且在 6 小时内就
        // 不再重复发，清待发标记防回前台补发绕过；
        // 手动/启动补发不受限，发送失败的退避重试
        // 因签名只在成功后落存也不受影响
        var failureSignature = ""
        if source == .failure {
            failureSignature = Self.failureSignature(
                entries: DiaryStore.shared.entries
            )
            let defaults = UserDefaults.standard
            let lastSignature = defaults.string(
                forKey: Self.lastFailureSignatureKey
            ) ?? ""
            let lastAt = defaults.double(
                forKey: Self.lastFailureUploadAtKey
            )
            if !failureSignature.isEmpty,
               failureSignature == lastSignature,
               Date().timeIntervalSince1970 - lastAt
                   < Self.failureRateLimitSeconds {
                clearPending()
                DiaryStore.shared.add(
                    "日记自动上报：同类错误 6 小时内已上报过，本次自动上报限频跳过（手动上报不受限）"
                )
                return .skipped(reason: "同类错误限频")
            }
        }
        isUploading = true
        defer { isUploading = false }
        let triggerSnapshot = triggerCount
        let snapshot = DiaryStore.shared.entries
        let lineCount = snapshot.count
        // 脱敏+拼串+分片挪出主线程：满环 500 行时在
        // 主线程做是可感知的卡顿，且与播放无关、
        // 不该占帧。上报内容先脱敏（改动15）：令牌/
        // 密钥/会话/签名类值一律抹掉，诊断信息保留
        let chunks = await Task.detached(priority: .utility) {
            DiaryUploader.chunkText(
                DiaryUploader.sanitizeDiaryText(
                    snapshot.joined(separator: "\n")
                )
            )
        }.value
        guard !chunks.isEmpty else {
            // 日记为空：没有待发内容，清标记收尾（旧实
            // 现在此静默 return、未发送标记永不清）
            clearPending()
            DiaryStore.shared.add("日记自动上报：日记为空，无内容可上报")
            return .skipped(reason: "日记为空")
        }
        let token = DiaryUploadToken.effectiveToken()
        var issueCreated = false
        do {
            var firstBody = "触发来源：\(source.logLabel)\n\n" + chunks[0]
            if chunks.count > 1 {
                firstBody += "\n\n（日记共 \(lineCount) 行，超过单条上限，其余在后续评论）"
            }
            let number = try await createIssue(
                parts: parts, token: token,
                title: Self.issueTitle(source: source), body: firstBody
            )
            issueCreated = true
            for index in chunks.indices.dropFirst() {
                let body = "（续 \(index)/\(chunks.count - 1)）\n" + chunks[index]
                try await addComment(
                    parts: parts, token: token,
                    number: number, body: body
                )
            }
            retryAttempt = 0
            if source == .failure, !failureSignature.isEmpty {
                let defaults = UserDefaults.standard
                defaults.set(
                    failureSignature,
                    forKey: Self.lastFailureSignatureKey
                )
                defaults.set(
                    Date().timeIntervalSince1970,
                    forKey: Self.lastFailureUploadAtKey
                )
            }
            DiaryStore.shared.add("日记自动上报：已发送（\(lineCount) 行）")
            if triggerCount == triggerSnapshot {
                clearPending()
                storeLastUploadedHash()
            } else {
                // 上传期间又有新失败：标记保留，再防抖一轮
                scheduleDebounce()
            }
            return .sent(lineCount: lineCount)
        } catch {
            setPending()
            if let urlError = error as? URLError, urlError.code == .cancelled {
                // 被新一轮触发取消接管：不算失败，不留
                // 失败行，新防抖轮会把最新日记发出去
                return .skipped(reason: "被新的触发接管")
            }
            let reason = Self.failureReason(for: error)
            // issue 已建、续篇评论失败时不整轮重试：
            // 重发会再建一个重复 issue。此情形保留待发
            // 标记走原补发路径，与旧行为一致
            if !issueCreated, let delay = retryDelay(for: error) {
                retryAttempt += 1
                DiaryStore.shared.add(
                    "日记自动上报：发送失败（\(reason)），\(Int(delay)) 秒后自动重试（第 \(retryAttempt)/\(Self.maxRetryAttempts) 次）"
                )
                scheduleRetry(after: delay, source: source)
            } else {
                DiaryStore.shared.add("日记自动上报：发送失败（\(reason)），已置待发，下次补发")
            }
            return .failed(reason: reason)
        }
    }

    /// 失败原因口径：HTTP 状态码 + 一句人话，401 与
    /// 断网从此可分（旧版只记「静默，下次启动重试」）
    private static func failureReason(for error: Error) -> String {
        guard let uploadError = error as? DiaryUploadError else {
            return "未知错误"
        }
        switch uploadError {
        case .http(let status, _):
            switch status {
            case 401: return "HTTP 401，令牌无效"
            case 403, 404: return "HTTP \(status)，仓库不存在或无权访问"
            default: return "HTTP \(status)"
            }
        case .transport(let reason):
            return reason
        case .badResponse:
            return "服务器响应异常"
        }
    }

    /// 退避间隔：瞬时错误才重试（断网类、429、5xx），
    /// 30 秒起翻倍；服务端给了 Retry-After 时取较大者
    /// （上限 15 分钟，防异常头把重试拖没）。配置类
    /// 错误（401/403/404）与预算耗尽返回 nil
    private func retryDelay(for error: Error) -> TimeInterval? {
        guard retryAttempt < Self.maxRetryAttempts,
              let uploadError = error as? DiaryUploadError else {
            return nil
        }
        let base = 30.0 * pow(2.0, Double(retryAttempt))
        switch uploadError {
        case .transport:
            return base
        case .http(let status, let retryAfter)
            where status == 429 || (500..<600).contains(status):
            return min(max(base, retryAfter ?? 0), 900)
        case .http, .badResponse:
            return nil
        }
    }

    private func scheduleRetry(after delay: TimeInterval, source: UploadSource) {
        retryTask?.cancel()
        retryTask = Task { @MainActor in
            let lease = DiaryUploader.shared.beginBackgroundTask(
                named: "diary-upload-retry"
            )
            try? await Task.sleep(
                nanoseconds: UInt64(delay * 1_000_000_000)
            )
            if Task.isCancelled {
                lease.finish()
                return
            }
            await DiaryUploader.shared.performUpload(source: source)
            lease.finish()
        }
    }

    private static let titleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static func issueTitle(source: UploadSource) -> String {
        let formatter = titleFormatter
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "播放日记 \(formatter.string(from: Date())) · 绿果 \(version)(\(build)) · \(source.titleLabel)"
    }

    /// 按行切分正文为 ≤chunkLimit 的片（单行超限时硬切），
    /// 保证组装顺序与原文一致。线性实现：旧版每行都
    /// 拼 candidate 并数 count，满片 6 万字时是平方级
    /// 拷贝；现只累计长度、片内行数组最后一次 join
    /// 上报前脱敏（改动15）：日记原文里可能混有
    /// 取流签名、会话 cookie、令牌等敏感值，发到
    /// 上报仓库前逐类抹掉，只留诊断信息。规则：
    /// GitHub 令牌形态、Bearer、敏感键名赋值
    /// （token/cookie/password/secret/session/sign/
    /// auth/key 等，含 URL 查询参数）、32 位以上
    /// 十六进制串（密钥/签名）。纯函数，脱敏不改
    /// 本机日记原文
    nonisolated static func sanitizeDiaryText(
        _ text: String
    ) -> String {
        var result = text
        let rules: [(String, String)] = [
            // GitHub 令牌形态
            ("(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}", "***"),
            ("github_pat_[A-Za-z0-9_]{20,}", "***"),
            // Bearer 凭证
            ("(?i)Bearer\\s+\\S+", "Bearer ***"),
            // 敏感键名赋值（含 URL 查询参数与请求头）
            (
                "(?i)(authorization|cookie|x-api-key|api[-_]?key|access[-_]?token|refresh[-_]?token|token|password|passwd|secret|session|signature|sign|auth|key)(\\s*[:=]\\s*)[^\\s,;\\]&]+",
                "$1$2***"
            ),
            // 长十六进制串（解密密钥/签名摘要等）
            ("\\b[0-9a-fA-F]{32,}\\b", "***"),
        ]
        for (pattern, template) in rules {
            guard let regex = try? NSRegularExpression(
                pattern: pattern
            ) else { continue }
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(
                    result.startIndex..., in: result
                ),
                withTemplate: template
            )
        }
        return result
    }

    /// 错误签名（改动15 同类错误限频）：取最近
    /// 5 行含「失败/错误」的行，去数字与空白归一
    /// 后哈希——同一类错误的时间/位置/状态码差异
    /// 不算新错误。无失败行回空串（不限频）
    nonisolated static func failureSignature(
        entries: [String]
    ) -> String {
        let failureLines = entries.filter {
            $0.contains("失败") || $0.contains("错误")
        }.suffix(5)
        guard !failureLines.isEmpty else { return "" }
        let normalized = failureLines.joined(separator: "\n")
            .filter { !$0.isNumber && !$0.isWhitespace }
        return fnvHash(normalized)
    }

    nonisolated static func chunkText(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var chunks: [String] = []
        var currentLines: [String] = []
        var currentCount = 0 // 含行间换行
        func flush() {
            guard !currentLines.isEmpty else { return }
            let joined = currentLines.joined(separator: "\n")
            if !joined.isEmpty { chunks.append(joined) }
            currentLines = []
            currentCount = 0
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let piece = String(line)
            let pieceCount = piece.count
            if pieceCount > chunkLimit {
                flush()
                var start = piece.startIndex
                while let cut = piece.index(
                    start, offsetBy: chunkLimit, limitedBy: piece.endIndex
                ), cut != piece.endIndex {
                    chunks.append(String(piece[start..<cut]))
                    start = cut
                }
                let rest = String(piece[start...])
                currentLines = [rest]
                currentCount = rest.count
                continue
            }
            let added = currentLines.isEmpty ? pieceCount : pieceCount + 1
            if currentCount + added > chunkLimit {
                flush()
                currentLines = [piece]
                currentCount = pieceCount
            } else {
                currentLines.append(piece)
                currentCount += added
            }
        }
        flush()
        return chunks
    }

    // MARK: - 连接检测

    /// 最近一次连接检测记录（持久在 UserDefaults）：
    /// 设置页进页时读它显示，不必每次进页都实测
    nonisolated static var lastConnectionCheck: (state: DiaryConnectionState, at: Date)? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: checkStateKey),
              let state = DiaryConnectionState.fromStoredForm(raw) else {
            return nil
        }
        let at = Date(timeIntervalSince1970: defaults.double(forKey: checkAtKey))
        return (state, at)
    }

    /// 检测记录是否还对应当前令牌+仓库：指纹只存哈
    /// 希，令牌或仓库任一变更即视为待重检
    nonisolated static func connectionCheckMatches(token: String, repo: String) -> Bool {
        guard let stored = UserDefaults.standard.string(forKey: checkFingerprintKey) else {
            return false
        }
        return stored == fingerprint(token: token, repo: repo)
    }

    nonisolated static func fingerprint(token: String, repo: String) -> String {
        fnvHash(token + "\n" + repo.trimmingCharacters(in: .whitespaces))
    }

    /// 连接自检（2.2.7，用户点名）：用当前令牌实测
    /// 仓库可达 + issues 可达，结果落持久记录并写
    /// 日记行。令牌只进请求头，绝不进日志/记录
    func validateConnection() async -> DiaryConnectionState {
        if let validationTask {
            return await validationTask.value
        }
        let task = Task { @MainActor in
            await DiaryUploader.shared.runValidation()
        }
        validationTask = task
        let state = await task.value
        validationTask = nil
        return state
    }

    private func runValidation() async -> DiaryConnectionState {
        let state = await performValidation()
        let defaults = UserDefaults.standard
        defaults.set(state.storedForm, forKey: Self.checkStateKey)
        defaults.set(Date().timeIntervalSince1970, forKey: Self.checkAtKey)
        defaults.set(
            Self.fingerprint(
                token: DiaryUploadToken.effectiveToken(),
                repo: DiaryUploadToken.effectiveRepo(
                    stored: settings?.diaryUploadRepo ?? ""
                )
            ),
            forKey: Self.checkFingerprintKey
        )
        if state != lastValidationDiaryState {
            lastValidationDiaryState = state
            DiaryStore.shared.add("日记自动上报：连接检测——\(state.label)")
        }
        return state
    }

    private func performValidation() async -> DiaryConnectionState {
        let token = DiaryUploadToken.effectiveToken()
        if token.isEmpty { return .tokenEmpty }
        guard let parts = repoParts else { return .repoFormatInvalid }
        do {
            let repoURL = URL(
                string: "https://api.github.com/repos/\(parts.owner)/\(parts.repo)"
            )!
            let repoStatus = try await getStatusCode(url: repoURL, token: token)
            if let state = Self.state(forHTTPStatus: repoStatus) {
                return state
            }
            let issuesURL = URL(
                string: "https://api.github.com/repos/\(parts.owner)/\(parts.repo)/issues?per_page=1"
            )!
            let issuesStatus = try await getStatusCode(url: issuesURL, token: token)
            if let state = Self.state(forHTTPStatus: issuesStatus) {
                return state
            }
            return .connected
        } catch {
            if let uploadError = error as? DiaryUploadError,
               case .transport(let reason) = uploadError {
                return .networkFailed(reason)
            }
            return .networkFailed("网络错误")
        }
    }

    /// HTTP 状态到检测结论的映射：2xx 返回 nil 表示
    /// 「这一关过了，继续下一关」
    private static func state(forHTTPStatus status: Int) -> DiaryConnectionState? {
        switch status {
        case 200..<300: return nil
        case 401: return .invalidToken
        case 403, 404: return .repoInaccessible
        default: return .networkFailed("HTTP \(status)")
        }
    }

    /// 网络错误的人话口径（上报失败行与连接检测共用）
    private nonisolated static func networkReason(for error: Error) -> String {
        guard let urlError = error as? URLError else { return "网络错误" }
        switch urlError.code {
        case .notConnectedToInternet: return "网络错误（无网络连接）"
        case .timedOut: return "网络错误（请求超时）"
        case .networkConnectionLost: return "网络错误（连接中断）"
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return "网络错误（无法连接服务器）"
        default: return "网络错误"
        }
    }

    // MARK: - 我的设备（153，与安卓 378/381 同口径）

    /// 本机设备编号：首次随机生成后固定，不轮换——
    /// 轮换会让注册表把同一台设备认成新设备
    var selfDeviceId: String {
        let defaults = UserDefaults.standard
        var id = defaults.string(forKey: Self.deviceIdKey) ?? ""
        if id.isEmpty {
            id = UUID().uuidString
            defaults.set(id, forKey: Self.deviceIdKey)
            defaults.set(
                Int64(Date().timeIntervalSince1970 * 1000),
                forKey: Self.deviceFirstKey)
        }
        return id
    }

    /// 端形态：iPad 报 pad，iPhone 报 ios（安卓列表
    /// 已预留 ios→iPhone/iPad 标签；tv/phone/pad 与
    /// 安卓同义）
    private var deviceForm: String {
        UIDevice.current.userInterfaceIdiom == .pad
            ? "pad" : "ios"
    }

    /// 机型标识（如 iPhone17,1）：utsname machine，
    /// 不取设备名（用户自命名含个人信息）、不取串号
    private var deviceModel: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(
                to: CChar.self,
                capacity: MemoryLayout.size(ofValue: $0.pointee)
            ) { String(cString: $0) }
        }
        return machine.isEmpty
            ? UIDevice.current.model : machine
    }

    private var appVersionName: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? ""
    }

    private var appVersionCode: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"]
            as? String ?? "") ?? 0
    }

    /// 服务端 v7 注册/登录 device 字段（182）：
    /// 与我的设备同一固定编号/机型口径，白名单
    /// key/model/os/form/versionName/versionCode，
    /// 不带设备名/串号
    var authDevicePayload: [String: Any] {
        [
            "key": selfDeviceId,
            "model": deviceModel,
            "os": "\(UIDevice.current.systemName) "
                + UIDevice.current.systemVersion,
            "form": deviceForm,
            "versionName": appVersionName,
            "versionCode": appVersionCode,
        ]
    }

    /// 带当前绿果账号上报本机（156 口径：未登录也
    /// 照常上报、account 为空，供空间后台显示；退出/
    /// 过期发空账号记录解绑）：启动、登录/注册/退出、
    /// 打开设备页时调；模块文案为空不报
    /// （不写节流，见 launchCheck）
    func reportDeviceBinding() {
        let account = OwnAccountStore.shared.isLoggedIn
            ? OwnAccountStore.shared.state.username : ""
        let modulesText = deviceModulesProvider()
        guard !modulesText.isEmpty else { return }
        Task { @MainActor in
            await self.reportDevice(
                modulesText: modulesText, account: account)
        }
    }

    /// 节流上报本机（失败只记日记，不打扰用户）：
    /// 版本变或隔 6 小时才报；绿果账号变化（登录/
    /// 退出/换号）绕过节流立即重报，列表归属不滞后
    func reportDevice(modulesText: String, account: String) async {
        // 未登录 account 为空也照常上报（156 口径）
        guard sendBlockers().isEmpty else { return }
        let defaults = UserDefaults.standard
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let lastAt = (defaults.object(
            forKey: Self.deviceReportAtKey) as? NSNumber)?
            .int64Value ?? 0
        let lastVer = defaults.integer(
            forKey: Self.deviceReportVerKey)
        let accountChanged = defaults.string(
            forKey: Self.deviceReportAccountKey) != account
        if !accountChanged, lastVer == appVersionCode,
           now - lastAt < 6 * 60 * 60 * 1000 {
            return
        }
        // 单飞：已有上报在跑直接跳过（失败不推进节
        // 流，下次触发会再报，不丢登记）
        guard !deviceReportRunning else { return }
        deviceReportRunning = true
        defer { deviceReportRunning = false }
        guard let parts = repoParts else { return }
        let token = DiaryUploadToken.effectiveToken()
        guard !token.isEmpty else { return }
        let first = (defaults.object(
            forKey: Self.deviceFirstKey) as? NSNumber)?
            .int64Value
        let firstSeen = (first ?? 0) > 0 ? first! : now
        let info: [String: Any] = [
            "id": selfDeviceId,
            "alias": UIDevice.current.model,
            "form": deviceForm,
            "model": deviceModel,
            "os": "\(UIDevice.current.systemName) "
                + UIDevice.current.systemVersion,
            "versionName": appVersionName,
            "versionCode": appVersionCode,
            "modules": modulesText,
            "account": account,
            "firstSeen": firstSeen,
            "lastSeen": now,
        ]
        guard let jsonData = try? JSONSerialization.data(
                withJSONObject: info),
              var jsonText = String(
                data: jsonData, encoding: .utf8) else {
            return
        }
        // 标记以 --> 收尾：字段值（如账号名）含 > 时
        // 转义成 \u003e，JSON 解析照常还原，防标记被
        // 提前截断（安卓端同标记同解析）
        jsonText = jsonText.replacingOccurrences(
            of: ">", with: "\\u003e")
        let human = "\(deviceModel) · \(deviceForm) · "
            + "绿果 \(appVersionName)(\(appVersionCode))"
            + (account.isEmpty
                ? " · 未登录"
                : " · 绿果账号 \(account)")
        do {
            try await withDeviceIssue(parts: parts, token: token) {
                number in
                try await self.addComment(
                    parts: parts, token: token, number: number,
                    body: "<!--lvguo-device:\(jsonText)-->\n"
                        + human)
            }
            defaults.set(now, forKey: Self.deviceReportAtKey)
            defaults.set(
                appVersionCode, forKey: Self.deviceReportVerKey)
            defaults.set(
                account, forKey: Self.deviceReportAccountKey)
            DiaryStore.shared.add(
                "我的设备：本机已上报"
                + "（\(appVersionName)/\(appVersionCode)）")
        } catch {
            DiaryStore.shared.add(
                "我的设备：上报失败"
                + "（\(Self.failureReason(for: error))）")
        }
    }

    /// 拉同绿果账号设备（156 口径保留 155 过滤）：
    /// 未登录不拉列表直接回空（上报不受影响）；先按编号取最新记录再按账号
    /// 过滤，未绑定/其他账号/旧无字段一律不显示
    /// （设备换号后旧账号记录不冒充当前归属）
    func loadDevices() async throws -> [DeviceInfo] {
        guard OwnAccountStore.shared.isLoggedIn else {
            return []
        }
        let account = OwnAccountStore.shared.state.username
        guard !account.isEmpty else { return [] }
        guard let parts = repoParts else {
            throw DeviceListError(message: "仓库格式不对")
        }
        let token = DiaryUploadToken.effectiveToken()
        guard !token.isEmpty else {
            throw DeviceListError(
                message: "令牌为空，先在诊断里开启日记上报并填令牌")
        }
        do {
            return try await withDeviceIssue(
                parts: parts, token: token
            ) { number in
                var byId: [String: DeviceInfo] = [:]
                // 接口 per_page 上限 100，只能翻页：最新
                // 在前翻 20 页共 2000 条（与安卓同口径，
                // 评论涨满后久未上线的旧设备不被挤出）
                var page = 1
                while page <= 20 {
                    let url = URL(string:
                        "https://api.github.com/repos/"
                        + "\(parts.owner)/\(parts.repo)"
                        + "/issues/\(number)/comments"
                        + "?per_page=100&page=\(page)"
                        + "&sort=created&direction=desc")!
                    let object = try await self.getJSON(
                        url: url, token: token)
                    guard let comments = object as? [[String: Any]]
                    else {
                        throw DiaryUploadError.badResponse
                    }
                    for comment in comments {
                        let body = JSON.dictString(comment["body"])
                        guard let info = self.parseDeviceMarker(body)
                        else { continue }
                        // 最新在前：同 lastSeen 先到的是后
                        // 登记的，不被更旧的同刻记录覆盖
                        if let old = byId[info.id],
                           old.lastSeen >= info.lastSeen {
                            continue
                        }
                        byId[info.id] = info
                    }
                    if comments.count < 100 { break }
                    page += 1
                }
                return byId.values
                    .filter { $0.account == account }
                    .sorted { $0.lastSeen > $1.lastSeen }
            }
        } catch let error as DeviceListError {
            throw error
        } catch {
            throw DeviceListError(
                message: Self.failureReason(for: error))
        }
    }

    private func parseDeviceMarker(_ body: String) -> DeviceInfo? {
        let prefix = "<!--lvguo-device:"
        guard let start = body.range(of: prefix),
              let end = body.range(
                of: "-->", range: start.upperBound..<body.endIndex),
              let data = body[start.upperBound..<end.lowerBound]
                .data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                with: data),
              let dict = object as? [String: Any] else {
            return nil
        }
        let id = JSON.dictString(dict["id"])
        guard !id.isEmpty else { return nil }
        return DeviceInfo(
            id: id,
            alias: JSON.dictString(dict["alias"]),
            form: JSON.dictString(dict["form"]),
            model: JSON.dictString(dict["model"]),
            os: JSON.dictString(dict["os"]),
            versionName: JSON.dictString(dict["versionName"]),
            versionCode: JSON.dictInt(dict["versionCode"]),
            modules: JSON.dictString(dict["modules"]),
            account: JSON.dictString(dict["account"]),
            firstSeen: JSON.dictInt64(dict["firstSeen"]),
            lastSeen: JSON.dictInt64(dict["lastSeen"]),
            isSelf: id == selfDeviceId)
    }

    /// 在注册表 issue 上执行 block；缓存的 issue 号
    /// 已失效（被删/仓库换了导致 404）时清缓存、重
    /// 新查找或重建后只重试一次，防旧缓存永久卡死
    /// 登记与列表。重找仍是同一号（多半是无权访问
    /// 而非失效）则不重试、原样抛错，免得重复发评论
    private func withDeviceIssue<T>(
        parts: (owner: String, repo: String), token: String,
        block: (Int) async throws -> T
    ) async throws -> T {
        let number = try await ensureDeviceIssue(
            parts: parts, token: token)
        do {
            return try await block(number)
        } catch DiaryUploadError.http(let status, _)
            where status == 404 {
            clearDeviceIssueCache(parts: parts)
            let retry = try await ensureDeviceIssue(
                parts: parts, token: token)
            guard retry != number else {
                throw DiaryUploadError.http(
                    status: status, retryAfter: nil)
            }
            return try await block(retry)
        }
    }

    /// 缓存绑仓库存「owner/repo#号」：换上报仓库后
    /// 旧号绝不误用到新仓
    private func cachedDeviceIssue(
        parts: (owner: String, repo: String)
    ) -> Int {
        guard let raw = UserDefaults.standard.string(
                forKey: Self.deviceIssueKey) else { return 0 }
        let prefix = "\(parts.owner)/\(parts.repo)#"
        guard raw.hasPrefix(prefix) else { return 0 }
        let number = Int(raw.dropFirst(prefix.count)) ?? 0
        return number > 0 ? number : 0
    }

    private func cacheDeviceIssue(
        parts: (owner: String, repo: String), number: Int
    ) {
        UserDefaults.standard.set(
            "\(parts.owner)/\(parts.repo)#\(number)",
            forKey: Self.deviceIssueKey)
    }

    private func clearDeviceIssueCache(
        parts: (owner: String, repo: String)
    ) {
        guard let raw = UserDefaults.standard.string(
                forKey: Self.deviceIssueKey),
              raw.hasPrefix("\(parts.owner)/\(parts.repo)#")
        else { return }
        UserDefaults.standard.removeObject(
            forKey: Self.deviceIssueKey)
    }

    /// 注册表查找/创建单飞：上报与拉列表并发时共用
    /// 同一轮查找，防建出两条致列表分裂（跨设备同
    /// 时首建仍可能重复，靠查找时取最小编号收敛）
    private func ensureDeviceIssue(
        parts: (owner: String, repo: String), token: String
    ) async throws -> Int {
        if let deviceIssueTask {
            return try await deviceIssueTask.value
        }
        let task = Task { @MainActor in
            try await self.findOrCreateDeviceIssue(
                parts: parts, token: token)
        }
        deviceIssueTask = task
        deviceIssueGeneration += 1
        let generation = deviceIssueGeneration
        defer {
            // 只清自己这一轮，防并发等待者把新一轮
            // 查找的单飞引用误清
            if deviceIssueGeneration == generation {
                deviceIssueTask = nil
            }
        }
        return try await task.value
    }

    private func findOrCreateDeviceIssue(
        parts: (owner: String, repo: String), token: String
    ) async throws -> Int {
        let cached = cachedDeviceIssue(parts: parts)
        if cached > 0 { return cached }
        if let found = try await findDeviceIssue(
            parts: parts, token: token) {
            cacheDeviceIssue(parts: parts, number: found)
            return found
        }
        let number = try await createIssue(
            parts: parts, token: token,
            title: Self.deviceIssueTitle,
            body: "绿果各端设备注册表：每台装机节流上报一条，"
                + "app 内「我的设备」按编号去重展示。\n\n"
                + Self.deviceReportDisclosure)
        cacheDeviceIssue(parts: parts, number: number)
        return number
    }

    /// 找已有注册表：先标题搜索（日记 issue 再多也
    /// 不怕被挤出第一页），搜索无果/失败再按创建时
    /// 间正序翻列表兜底（搜索索引对新建 issue 有延
    /// 迟，列表接口即时；注册表通常建得早，正序先
    /// 撞见）。多条重复注册表时取最小编号，各设备
    /// 收敛到同一条。都找不到返回 nil，由调用方创建
    private func findDeviceIssue(
        parts: (owner: String, repo: String), token: String
    ) async throws -> Int? {
        let query = "repo:\(parts.owner)/\(parts.repo) "
            + "in:title \"\(Self.deviceIssueMarker)\""
        var searchComponents = URLComponents(
            string: "https://api.github.com/search/issues")!
        searchComponents.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "per_page", value: "100"),
        ]
        if let searchURL = searchComponents.url,
           let object = try? await getJSON(
               url: searchURL, token: token),
           let dict = object as? [String: Any],
           let items = dict["items"] as? [[String: Any]] {
            var best = 0
            for item in items {
                if item["pull_request"] != nil { continue }
                guard JSON.dictString(item["title"])
                    .hasPrefix(Self.deviceIssueTitle) else {
                    continue
                }
                let number = JSON.dictInt(item["number"])
                if number > 0, best == 0 || number < best {
                    best = number
                }
            }
            if best > 0 { return best }
        }
        // 兜底翻页：per_page 上限 100，翻 10 页共
        // 1000 条；搜索已覆盖更深的情况，这里只补索
        // 引延迟窗口
        var page = 1
        while page <= 10 {
            let url = URL(string:
                "https://api.github.com/repos/"
                + "\(parts.owner)/\(parts.repo)"
                + "/issues?state=all&per_page=100&page=\(page)"
                + "&sort=created&direction=asc")!
            let object = try await getJSON(url: url, token: token)
            guard let issues = object as? [[String: Any]] else {
                throw DiaryUploadError.badResponse
            }
            for issue in issues {
                if issue["pull_request"] != nil { continue }
                guard JSON.dictString(issue["title"])
                    .hasPrefix(Self.deviceIssueTitle) else {
                    continue
                }
                let number = JSON.dictInt(issue["number"])
                if number > 0 { return number }
            }
            if issues.count < 100 { break }
            page += 1
        }
        return nil
    }

    // MARK: - GitHub API

    /// 日记/设备注册表网络走代理设置（旧版三处
    /// URLSession.shared 绕过手动/直连）；每次新建
    /// 短会话读最新快照，用完由系统回收
    private nonisolated static func proxySession() -> URLSession {
        ProxySettings.makeSession(ephemeral: true)
    }

    private nonisolated func createIssue(
        parts: (owner: String, repo: String), token: String,
        title: String, body: String
    ) async throws -> Int {
        let url = URL(
            string: "https://api.github.com/repos/\(parts.owner)/\(parts.repo)/issues"
        )!
        let object = try await postJSON(
            url: url, token: token,
            payload: ["title": title, "body": body]
        )
        guard let number = object["number"] as? Int else {
            throw DiaryUploadError.badResponse
        }
        return number
    }

    private nonisolated func addComment(
        parts: (owner: String, repo: String), token: String,
        number: Int, body: String
    ) async throws {
        let url = URL(
            string: "https://api.github.com/repos/\(parts.owner)/\(parts.repo)/issues/\(number)/comments"
        )!
        _ = try await postJSON(
            url: url, token: token, payload: ["body": body]
        )
    }

    private nonisolated func postJSON(
        url: URL, token: String, payload: [String: Any]
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue(
            "Bearer \(token)", forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            "application/vnd.github+json", forHTTPHeaderField: "Accept"
        )
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type"
        )
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            throw DiaryUploadError.badResponse
        }
        request.httpBody = bodyData
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.proxySession().data(for: request)
        } catch let error as URLError {
            // 任务被取消（新一轮触发接管）要原样上抛，
            // 不能包成网络错误误记失败行
            if error.code == .cancelled { throw error }
            throw DiaryUploadError.transport(reason: Self.networkReason(for: error))
        }
        guard let http = response as? HTTPURLResponse else {
            throw DiaryUploadError.badResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let retryAfter = http.value(
                forHTTPHeaderField: "Retry-After"
            ).flatMap(TimeInterval.init)
            throw DiaryUploadError.http(
                status: http.statusCode, retryAfter: retryAfter
            )
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw DiaryUploadError.badResponse
        }
        return object as? [String: Any] ?? [:]
    }

    private nonisolated func getStatusCode(url: URL, token: String) async throws -> Int {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = "GET"
        request.setValue(
            "Bearer \(token)", forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            "application/vnd.github+json", forHTTPHeaderField: "Accept"
        )
        let response: URLResponse
        do {
            (_, response) = try await Self.proxySession().data(for: request)
        } catch let error as URLError {
            throw DiaryUploadError.transport(reason: Self.networkReason(for: error))
        }
        guard let http = response as? HTTPURLResponse else {
            throw DiaryUploadError.badResponse
        }
        return http.statusCode
    }

    /// GET 并解析 JSON（设备注册表搜索/列表/评论
    /// 共用）：非 2xx 带状态码抛错，404 自愈靠它
    private nonisolated func getJSON(
        url: URL, token: String
    ) async throws -> Any {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = "GET"
        request.setValue(
            "Bearer \(token)", forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            "application/vnd.github+json", forHTTPHeaderField: "Accept"
        )
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.proxySession().data(
                for: request)
        } catch let error as URLError {
            if error.code == .cancelled { throw error }
            throw DiaryUploadError.transport(
                reason: Self.networkReason(for: error))
        }
        guard let http = response as? HTTPURLResponse else {
            throw DiaryUploadError.badResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw DiaryUploadError.http(
                status: http.statusCode, retryAfter: nil)
        }
        guard let object = try? JSONSerialization.jsonObject(
            with: data) else {
            throw DiaryUploadError.badResponse
        }
        return object
    }
}
