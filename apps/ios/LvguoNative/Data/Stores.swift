import CryptoKit
import Foundation

/// App 数据目录：与 ModuleStore 同一个位置
/// （Application Support/LvguoNative/），全 App 的落盘数据都放这里。
enum AppData {
    static var directory: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("LvguoNative")
    }

    /// 旧 Flutter 版的 Application Support 根目录（Go 核心 dataDir 与
    /// LocalStore 文件库都在这一层），迁移时只读。
    static var legacySupportDirectory: URL {
        FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
    }

    static func readJSON(_ url: URL) -> Any? {
        // 读前先把该文件挂起的后台写入刷完（批次 C）：
        // writeJSON 已改后台合并落盘，不刷就可能读到旧版
        flushPendingWrites(for: url)
        if let data = try? Data(contentsOf: url),
           let value = try? JSONSerialization.jsonObject(with: data) {
            return value
        }
        // 主文件缺失/损坏时回落 <name>.bak（修复轮 14，
        // M26）：与旧 Flutter 版 LocalFiles 的读法一致。
        // 没有这层兜底时，主文件一坏，Store 就按空数据
        // 初始化，下次任意保存再用空内容原子覆盖坏
        // 文件，还能救的数据整表静默归零
        let backup = URL(fileURLWithPath: url.path + ".bak")
        guard let data = try? Data(contentsOf: backup) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    static func readJSONDictionary(_ url: URL) -> [String: Any]? {
        readJSON(url) as? [String: Any]
    }

    // 后台合并落盘（批次 C）：原先每次 save 都在调用方
    // 线程（多为 @MainActor 的 Store）同步做 JSON 序列化
    // + .bak 拷贝 + 原子写，播放进度/历史逐部入库
    // 时反复卡主线程。现改为串行后台队列执行，同一文件
    // 在写期间的新请求只保留最新一份（合并），顺序与
    // 最终内容与同步版一致；readJSON / 备份导出恢复前
    // 会先 flush，保证读到的不是旧版。调用方传入的须是
    // 新建的值类型字典/数组（全仓调用点皆然），入队后
    // 不得再改动
    private static let writeQueue = DispatchQueue(
        label: "lvguo.appdata.write", qos: .utility
    )
    private static let writeLock = NSLock()
    private static var pendingWrites: [String: (object: Any, url: URL)] = [:]
    private static var writeInFlight: Set<String> = []

    /// 真删 JSON 文件（181 清缓存不清复活）：
    /// 先刷挂起写入，再删主文件与 .bak——只删
    /// 主文件时 readJSON 回落 .bak 把已清数据
    /// 整表复活；挂起的合并写入也要摘掉，
    /// 否则清完后台 drain 又写回来
    static func deleteJSON(_ url: URL) {
        flushPendingWrites(for: url)
        writeLock.lock()
        pendingWrites.removeValue(forKey: url.path)
        writeLock.unlock()
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: url)
        try? fileManager.removeItem(
            at: URL(fileURLWithPath: url.path + ".bak"))
    }

    static func writeJSON(_ object: Any, to url: URL) {
        let key = url.path
        writeLock.lock()
        pendingWrites[key] = (object, url)
        if !writeInFlight.contains(key) {
            writeInFlight.insert(key)
            // 锁内入队（批次 C）：保证 flush 看到 inFlight
            // 时 drain 必已排在队列里，不会被 barrier 抢先
            writeQueue.async { drainWrites(for: key) }
        }
        writeLock.unlock()
    }

    private static func drainWrites(for key: String) {
        while true {
            writeLock.lock()
            let next = pendingWrites.removeValue(forKey: key)
            if next == nil { writeInFlight.remove(key) }
            writeLock.unlock()
            guard let next else { return }
            performWrite(next.object, to: next.url)
        }
    }

    /// 等某文件（或全部，url 为 nil）挂起的后台写入落盘。
    /// 不得在 writeQueue 上调用（会自等死锁）；全仓调用点
    /// 都在主线程/普通线程
    static func flushPendingWrites(for url: URL? = nil) {
        writeLock.lock()
        let busy = url.map { writeInFlight.contains($0.path) }
            ?? !writeInFlight.isEmpty
        writeLock.unlock()
        guard busy else { return }
        // 串行队列 barrier：排在所有已入队写入之后执行，
        // 返回即全部落盘（含 drain 里续写的合并份——续写
        // 在同一 drain 任务内完成，不新入队）
        writeQueue.sync {}
    }

    private static func performWrite(_ object: Any, to url: URL) {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys]
        ) else { return }
        let fileManager = FileManager.default
        // 内容没变就不写（批次 C）：省掉 .bak 拷贝与原子
        // 写，也避免无谓刷新 .bak 把上一版好数据冲掉
        if let existing = try? Data(contentsOf: url), existing == data {
            return
        }
        try? fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        // 覆盖前把现有文件留一份 <name>.bak（修复轮 14，
        // M26）：主文件损坏时 readJSON 靠它回落。.bak
        // 写失败不阻断主流程，只记一条日记
        if fileManager.fileExists(atPath: url.path) {
            let backup = URL(fileURLWithPath: url.path + ".bak")
            do {
                if fileManager.fileExists(atPath: backup.path) {
                    try fileManager.removeItem(at: backup)
                }
                try fileManager.copyItem(at: url, to: backup)
            } catch {
                // writeJSON 可能在后台队列执行（历史
                // 异步落盘），日记内存环只许主线程碰
                let message = "数据文件备份失败（\(url.lastPathComponent)）：\(error.localizedDescription)"
                DispatchQueue.main.async {
                    DiaryStore.shared.add(message)
                }
            }
        }
        try? data.write(to: url, options: [.atomic])
    }

    static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let localFormatterLock = NSLock()
    private static let localFormatters: [DateFormatter] = [
        "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss",
        "yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    static func isoString(_ date: Date) -> String {
        isoFormatter.string(from: date)
    }

    /// 兼容 Dart DateTime.toIso8601String 的输出（带/不带毫秒、带时区偏移）
    static func parseISODate(_ value: Any?) -> Date? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        if let date = isoFormatter.date(from: text) { return date }
        if let date = plainISOFormatter.date(from: text) { return date }
        // Dart 常见形态：2026-11-27T08:00:00.000（无时区，按本地时间理解）
        // 格式化器缓存复用（批次 C）：历史整表解析时
        // 原先每条新建两个格式化器；DateFormatter 非线程
        // 安全，缓存实例的读用锁串行
        localFormatterLock.lock()
        defer { localFormatterLock.unlock() }
        for formatter in localFormatters {
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}

// MARK: - 设置

/// 播放设置：键名与 Flutter 版 PlaybackPreferences 的 JSON 一致
/// （users/<id>/settings.json 的 playback 子对象），迁移可直接对位。
/// 覆盖与原生播放器相关的全部项：倍速、自动连播（仅字段与播放
/// 逻辑，Flutter 设置页没有这个开关条目）、记录历史、保持常亮、
/// 跳过片头/片尾、默认静音、双击快进、滑动调节、时钟/网速显示、
/// 长按倍速、自动画中画、默认画面比例。
/// 弹幕一组与 preload/backgroundPlayback 等 mpv 专属项不在此列
/// （JS 模块源在 Flutter 版同样不支持弹幕，见 README 对齐表）。
@MainActor
final class SettingsStore: ObservableObject {
    @Published var startMuted: Bool { didSet { save() } }
    @Published var autoAdvance: Bool { didSet { save() } }
    @Published var recordHistory: Bool { didSet { save() } }
    @Published var keepScreenAwake: Bool { didSet { save() } }
    @Published var skipIntroSeconds: Int { didSet { save() } }
    @Published var skipOutroSeconds: Int { didSet { save() } }
    @Published var speed: Double { didSet { save() } }
    @Published var doubleTapSeek: Bool { didSet { save() } }
    @Published var swipeLevels: Bool { didSet { save() } }
    @Published var swipeEpisodes: Bool { didSet { save() } }
    @Published var showClock: Bool { didSet { save() } }
    @Published var showNetworkSpeed: Bool { didSet { save() } }
    @Published var autoPictureInPicture: Bool { didSet { save() } }
    /// 后台播放总开关（2.2.4，用户《后台播放标准》定）：
    /// 默认开。开 = 退到后台/锁屏继续播、灵动岛跟随、
    /// 自动小窗可生效；关 = 退后台即暂停、回来保持暂停。
    /// 播放页与灵动岛侧消费此开关，本处只存偏好
    @Published var backgroundPlaybackEnabled: Bool { didSet { save() } }
    /// 日记自动上报开关（2.2.6 线 3，用户全权授权）：
    /// 默认关。开 + 令牌非空时，落失败页后防抖 30 秒
    /// 把日记最近 500 行发到上报仓库的 issue；关或令
    /// 牌为空完全静默。上报器在 DiaryUploader，本处
    /// 只存偏好；令牌存 Keychain，绝不进本文件。包里
    /// 带内置令牌时（DiaryUploadToken.isBuiltInMode）
    /// 设置页整组入口隐藏、全自动上报，此存储值被上
    /// 报器忽略（保留原样，未内置的包回来仍可用）
    @Published var diaryUploadEnabled: Bool { didSet { save() } }
    /// 日记上报仓库（owner/repo 形式）：默认用户的
    /// 私有日记仓，可改指其他仓库；内置模式固定日
    /// 记仓，此存储值同样被忽略
    @Published var diaryUploadRepo: String { didSet { save() } }
    @Published var boostSpeed: Double { didSet { save() } }
    /// 长按倍速开关（修复轮 20）：默认开；关掉后播放页
    /// 长按不再触发临时倍速（手势层以此开关守门，
    /// 其他手势不受影响）
    @Published var longPressBoostEnabled: Bool { didSet { save() } }
    /// 长按倍速区域模式（修复轮 26，用户定）：center
    /// 中央区域 / sides 两侧中间条，二选一
    @Published var boostZone: String { didSet { save() } }
    /// 播放方向（改动21）：auto/landscape/portrait，
    /// 播放页 onAppear 消费请求窗口方向
    @Published var playbackOrientation: String {
        didSet { save() }
    }
    /// 长按倍速区域宽度占比（修复轮 26）：0.2–0.6；
    /// 中央模式 = 中央带宽占比，两侧模式 = 每侧条宽
    /// 占比；横屏中间切集区域同用此宽度
    @Published var boostZoneWidth: Double { didSet { save() } }
    @Published var videoFit: String { didSet { save() } }
    /// 默认画质（改动15）：0 = 自动（源给什么播什么，
    /// 旧行为）；1080/720/480 = 起播/切集时优先选该
    /// 档（无该档选不高于它的最高档，都没有选最低
    /// 档），播放器里手动切画质不受它覆盖。消费点
    /// PlayerPage.effectiveRequest
    @Published var defaultQuality: Int { didSet { save() } }
    /// 倍速记忆（改动15）：默认开。开 = 播放器里选的
    /// 倍速记进 rememberedSpeed，下次进播放（含推荐
    /// 流）自动用它；关 = 每次进播放按默认倍速
    /// speed，播放器里临时改速只管本页不落盘
    @Published var speedMemoryEnabled: Bool { didSet { save() } }
    /// 上次在播放器里选的倍速（倍速记忆开时写）；
    /// 0 = 还没记过，进播放回落默认倍速 speed
    @Published var rememberedSpeed: Double { didSet { save() } }
    /// 每个模块在首页的展示方式（修复轮 29 追加）：
    /// moduleId → "feed"（推荐流，默认）/ "grid"（网格）；
    /// 改动11 起在「首页推荐设置」里按当前源改，
    /// 站源页不再重复摆（改动12），底层存储不变
    @Published var moduleHomeModes: [String: String] { didSet { save() } }

    /// 模块首页展示方式读取（缺省推荐流）
    func moduleHomeMode(_ id: String) -> String {
        moduleHomeModes[id] == "grid" ? "grid" : "feed"
    }

    /// 首页推荐配置（改动11，推荐默认值）：
    /// 真随机开、轮播大卡开、自动轮播关、
    /// 横版大卡两列、下拉换一批开。全部由
    /// HomeView 实际消费，不是只落盘的假开关
    @Published var homeTrueRandom: Bool { didSet { save() } }
    @Published var homeHeroCarousel: Bool { didSet { save() } }
    @Published var homeHeroAutoplay: Bool { didSet { save() } }
    @Published var homeWideCardColumns: Int { didSet { save() } }
    @Published var homePullRefresh: Bool { didSet { save() } }
    /// 长按「不感兴趣」本机名单（改动11）：
    /// moduleId → 条目 id 列表，按源隔离、
    /// 本机持久化，首页各加载路径统一过滤
    @Published var homeNotInterested: [String: [String]] {
        didSet { save() }
    }

    func notInterestedIds(_ moduleId: String) -> Set<String> {
        Set(homeNotInterested[moduleId] ?? [])
    }

    func markNotInterested(moduleId: String, itemId: String) {
        guard !moduleId.isEmpty, !itemId.isEmpty else { return }
        var ids = homeNotInterested[moduleId] ?? []
        ids.removeAll { $0 == itemId }
        ids.append(itemId)
        // 名单封顶防无限膨胀：只留最近 500 条
        if ids.count > 500 {
            ids.removeFirst(ids.count - 500)
        }
        homeNotInterested[moduleId] = ids
    }

    func clearNotInterested(moduleId: String) {
        homeNotInterested[moduleId] = nil
    }

    /// 源设置开关值（抖音 1.0.13 manifest.settings）：
    /// "moduleId/key" → Bool，未设过用清单 default
    @Published var moduleSwitchSettings: [String: Bool] {
        didSet { save() }
    }

    func moduleSwitch(
        _ moduleId: String, key: String, default fallback: Bool
    ) -> Bool {
        moduleSwitchSettings["\(moduleId)/\(key)"] ?? fallback
    }

    func setModuleSwitch(
        _ moduleId: String, key: String, value: Bool
    ) {
        moduleSwitchSettings["\(moduleId)/\(key)"] = value
    }

    /// 18+ 站源密码记录（改动17/18 同一套）：
    /// 只存「盐hex:迭代哈希hex:轮数」，明文永不
    /// 落盘；空串 = 还没设过密码。站源页开关与
    /// 开应用启动门共用这一份校验
    @Published var adultPasswordRecord: String {
        didSet { save() }
    }

    /// 首选源 id（改动18）：当前源为 18+、开应
    /// 用输错三次密码时自动切到它；空串 = 未选，
    /// 切换时回落第一个可用的非 18+ 源。站源页
    /// 18+ 区选择，持久化在本文件
    @Published var preferredSourceId: String {
        didSet { save() }
    }

    /// 共用历史与收藏勾选源（build262，与安卓506
    /// 同口径）：键缺失默认网飞猫+大师兄；键存在
    /// （含空数组）以用户显式选择为准，取消全部
    /// 不回弹默认。取消勾选只拆分显示不删记录。
    /// 18+ 源不进勾选列表（设置页过滤），此处只存 id
    @Published var sharedHistorySources: [String] {
        didSet {
            save()
            if !loading {
                onSharedHistorySourcesChange?(
                    Set(sharedHistorySources))
            }
        }
    }
    /// 勾选变更回调（App 装配注入 HistoryStore+
    /// 日记留痕）；loading 期不触发
    var onSharedHistorySourcesChange: ((Set<String>) -> Void)?

    /// 18+ 解锁到期时间（build272 老板定）：
    /// 解锁一次管 7 天，落盘；过期自动隐藏，
    /// 站源页关开关立即清掉到期时间。App 开着
    /// 跨过到期点也要当场隐藏：adultSession-
    /// Unlocked 是计算属性、到期本身不发
    /// @Published 变更，旧版要等下次任意刷新/
    /// 重启才隐藏；现每次到期时间变化都重排
    /// 定时检查（见 scheduleAdultExpiryCheck），
    /// 到期即清零触发发布，站源页/目录等认
    /// adultSessionUnlocked 的界面随即隐藏
    @Published var adultUnlockUntil: Double = 0 {
        didSet {
            save()
            scheduleAdultExpiryCheck()
        }
    }
    /// 18+ 到期定时检查（App 开着时到期自动
    /// 隐藏）：单发重排，不常驻空转
    private var adultExpiryTimer: Timer?

    /// 排下一次到期检查：未解锁不排；已过期
    /// 立即清零隐藏；未过期在到期点与 30 秒
    /// 后取较早者检查（30 秒一查兜住系统时间
    /// 被改/定时器被挂起漂移，到期点那一发保
    /// 证准时隐藏）。common mode 挂主 RunLoop，
    /// 滚动中也不延误
    private func scheduleAdultExpiryCheck() {
        adultExpiryTimer?.invalidate()
        adultExpiryTimer = nil
        guard adultUnlockUntil > 0 else { return }
        let remaining = adultUnlockUntil
            - Date().timeIntervalSince1970
        guard remaining > 0 else {
            // 已过期：清零即发 @Published 变更，
            // 界面当场隐藏；清零触发 didSet 再进
            // 本函数时 adultUnlockUntil=0 直接退，
            // 不递归
            adultUnlockUntil = 0
            return
        }
        let timer = Timer(
            timeInterval: min(remaining, 30),
            repeats: false
        ) { [weak self] _ in
            // 定时器挂主 RunLoop，回调必在主线程
            MainActor.assumeIsolated {
                self?.scheduleAdultExpiryCheck()
            }
        }
        adultExpiryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    var adultSessionUnlocked: Bool {
        get { adultUnlockUntil > Date().timeIntervalSince1970 }
        set {
            adultUnlockUntil = newValue
                ? Date().timeIntervalSince1970 + 7 * 24 * 3600
                : 0
        }
    }

    /// 18+ 面容/指纹解锁开关（改动19）：默认
    /// 开，站源页 18+ 区可关；开且设备支持时
    /// 启动门/解锁面板先走系统生物识别，失败
    /// 回退密码。没设密码时不生效（改动20）
    @Published var adultBiometricEnabled: Bool {
        didSet { save() }
    }

    var hasAdultPassword: Bool {
        !adultPasswordRecord.isEmpty
    }

    /// 设置/修改 18+ 密码：每次换新盐，迭代
    /// SHA256 后只存盐+哈希+轮数
    func setAdultPassword(_ password: String) {
        var rng = SystemRandomNumberGenerator()
        let salt = Data((0..<16).map { _ in
            UInt8.random(in: .min ... .max, using: &rng)
        })
        let iterations = 120_000
        let hash = Self.adultPasswordHash(
            password: password, salt: salt,
            iterations: iterations)
        adultPasswordRecord = [
            Self.hexString(salt), Self.hexString(hash),
            String(iterations),
        ].joined(separator: ":")
    }

    /// 校验 18+ 密码：记录缺失/损坏一律不通过
    /// （不拿空记录当无密码放行）
    func verifyAdultPassword(_ password: String) -> Bool {
        let parts = adultPasswordRecord.split(
            separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let salt = Self.data(fromHex: String(parts[0])),
              let expected = Self.data(fromHex: String(parts[1])),
              let iterations = Int(parts[2]),
              (1...1_000_000).contains(iterations),
              !salt.isEmpty, !expected.isEmpty
        else { return false }
        let actual = Self.adultPasswordHash(
            password: password, salt: salt,
            iterations: iterations)
        guard actual.count == expected.count else {
            return false
        }
        // 定长异或比较，不因前几字节不同提前返回
        var diff: UInt8 = 0
        for index in actual.indices {
            diff |= actual[index] ^ expected[index]
        }
        return diff == 0
    }

    private static func adultPasswordHash(
        password: String, salt: Data, iterations: Int
    ) -> Data {
        var input = salt
        input.append(Data(password.utf8))
        var digest = Data(SHA256.hash(data: input))
        if iterations > 1 {
            for _ in 1..<iterations {
                var next = digest
                next.append(salt)
                digest = Data(SHA256.hash(data: next))
            }
        }
        return digest
    }

    private static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func data(fromHex hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data()
        data.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(
                hex[index..<next], radix: 16)
            else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    private let file: URL
    private var loading = true

    init(dataDirectory: URL) {
        file = dataDirectory.appendingPathComponent("settings.json")
        let dict = AppData.readJSONDictionary(file) ?? [:]
        startMuted = JSON.dictBool(dict["startMuted"])
        autoAdvance = dict["autoAdvance"] == nil ? true : JSON.dictBool(dict["autoAdvance"])
        recordHistory = dict["recordHistory"] == nil ? true : JSON.dictBool(dict["recordHistory"])
        keepScreenAwake = dict["keepScreenAwake"] == nil ? true : JSON.dictBool(dict["keepScreenAwake"])
        skipIntroSeconds = JSON.dictInt(dict["skipIntroSeconds"])
        skipOutroSeconds = JSON.dictInt(dict["skipOutroSeconds"])
        let storedSpeed = (dict["speed"] as? NSNumber)?.doubleValue ?? 1.0
        speed = storedSpeed > 0 ? storedSpeed : 1.0
        doubleTapSeek = dict["doubleTapSeek"] == nil ? true : JSON.dictBool(dict["doubleTapSeek"])
        swipeLevels = dict["swipeLevels"] == nil ? true : JSON.dictBool(dict["swipeLevels"])
        swipeEpisodes = JSON.dictBool(dict["swipeEpisodes"])
        showClock = dict["showClock"] == nil ? true : JSON.dictBool(dict["showClock"])
        showNetworkSpeed = dict["showNetworkSpeed"] == nil ? true : JSON.dictBool(dict["showNetworkSpeed"])
        // 自动画中画默认开（键缺失时生效，已存设置不受影响）
        autoPictureInPicture = dict["autoPictureInPicture"] == nil ? true : JSON.dictBool(dict["autoPictureInPicture"])
        // 后台播放总开关（2.2.4）：键缺失默认开，与
        // autoAdvance 等默认开偏好同一读法
        backgroundPlaybackEnabled = dict["backgroundPlaybackEnabled"] == nil
            ? true : JSON.dictBool(dict["backgroundPlaybackEnabled"])
        // 日记自动上报（2.2.6 线 3）：仓库缺失或空白
        // 时回落默认私有日记仓。开关：用户显式设过以
        // 存储值为准；从未设过时，包里注入了内置令
        // 牌就默认开，没注入维持旧默认关。内置模式下
        // 上报器另行强制启用+固定仓库（effective*），
        // 这里的存储值只供未内置的包使用、不改写
        diaryUploadEnabled = dict["diaryUploadEnabled"] == nil
            ? DiaryUploadToken.hasBuiltInToken
            : JSON.dictBool(dict["diaryUploadEnabled"])
        let storedDiaryRepo = JSON.dictString(dict["diaryUploadRepo"])
            .trimmingCharacters(in: .whitespaces)
        diaryUploadRepo = storedDiaryRepo.isEmpty
            ? DiaryUploadToken.builtInRepo : storedDiaryRepo
        let storedBoost = (dict["boostSpeed"] as? NSNumber)?.doubleValue ?? 2.0
        boostSpeed = storedBoost > 0 ? storedBoost : 2.0
        longPressBoostEnabled = dict["longPressBoostEnabled"] == nil
            ? true : JSON.dictBool(dict["longPressBoostEnabled"])
        let storedZone = JSON.dictString(dict["boostZone"])
        boostZone = storedZone == "sides" ? "sides" : "center"
        let storedOrientation =
            JSON.dictString(dict["playbackOrientation"])
        playbackOrientation =
            ["landscape", "portrait"].contains(storedOrientation)
            ? storedOrientation : "auto"
        let storedZoneWidth = (dict["boostZoneWidth"] as? NSNumber)?.doubleValue ?? 0.34
        boostZoneWidth = min(max(storedZoneWidth, 0.2), 0.6)
        let storedFit = JSON.dictString(dict["videoFit"])
        videoFit = VideoFitMode(rawValue: storedFit) != nil ? storedFit : VideoFitMode.auto.rawValue
        let storedQuality = JSON.dictInt(dict["defaultQuality"])
        defaultQuality = [0, 1080, 720, 480].contains(storedQuality)
            ? storedQuality : 0
        speedMemoryEnabled = dict["speedMemoryEnabled"] == nil
            ? true : JSON.dictBool(dict["speedMemoryEnabled"])
        let storedRemembered =
            (dict["rememberedSpeed"] as? NSNumber)?.doubleValue ?? 0
        rememberedSpeed = storedRemembered > 0 ? storedRemembered : 0
        moduleHomeModes = dict["moduleHomeModes"] as? [String: String] ?? [:]
        homeTrueRandom = dict["homeTrueRandom"] == nil
            ? true : JSON.dictBool(dict["homeTrueRandom"])
        homeHeroCarousel = dict["homeHeroCarousel"] == nil
            ? true : JSON.dictBool(dict["homeHeroCarousel"])
        homeHeroAutoplay = JSON.dictBool(dict["homeHeroAutoplay"])
        let storedColumns = JSON.dictInt(dict["homeWideCardColumns"])
        homeWideCardColumns = [2, 3].contains(storedColumns)
            ? storedColumns : 2
        homePullRefresh = dict["homePullRefresh"] == nil
            ? true : JSON.dictBool(dict["homePullRefresh"])
        homeNotInterested =
            dict["homeNotInterested"] as? [String: [String]] ?? [:]
        moduleSwitchSettings =
            dict["moduleSwitchSettings"] as? [String: Bool] ?? [:]
        adultPasswordRecord =
            JSON.dictString(dict["adultPasswordRecord"])
        adultUnlockUntil =
            (dict["adultUnlockUntil"] as? NSNumber)?.doubleValue ?? 0
        preferredSourceId =
            JSON.dictString(dict["preferredSourceId"])
        adultBiometricEnabled =
            dict["adultBiometricEnabled"] == nil
            ? true : JSON.dictBool(dict["adultBiometricEnabled"])
        if dict["sharedHistorySources"] == nil {
            sharedHistorySources =
                Array(SharedLibrary.defaultSources).sorted()
        } else {
            sharedHistorySources = Array(Set(
                JSON.dictStringArray(
                    dict["sharedHistorySources"])
                    .filter { !$0.isEmpty })).sorted()
        }
        loading = false
        // 冷启动即排 18+ 到期检查：存量已过期
        // 当场清零隐藏，未过期 App 开着到期时
        // 定时清零隐藏（init 内 didSet 不触发，
        // 必须显式排一次）
        scheduleAdultExpiryCheck()
    }

    private func save() {
        guard !loading else { return }
        let dict: [String: Any] = [
            "startMuted": startMuted,
            "autoAdvance": autoAdvance,
            "recordHistory": recordHistory,
            "keepScreenAwake": keepScreenAwake,
            "skipIntroSeconds": skipIntroSeconds,
            "skipOutroSeconds": skipOutroSeconds,
            "speed": speed,
            "doubleTapSeek": doubleTapSeek,
            "swipeLevels": swipeLevels,
            "swipeEpisodes": swipeEpisodes,
            "showClock": showClock,
            "showNetworkSpeed": showNetworkSpeed,
            "autoPictureInPicture": autoPictureInPicture,
            "backgroundPlaybackEnabled": backgroundPlaybackEnabled,
            "diaryUploadEnabled": diaryUploadEnabled,
            "diaryUploadRepo": diaryUploadRepo,
            "boostSpeed": boostSpeed,
            "longPressBoostEnabled": longPressBoostEnabled,
            "boostZone": boostZone,
            "playbackOrientation": playbackOrientation,
            "boostZoneWidth": boostZoneWidth,
            "videoFit": videoFit,
            "defaultQuality": defaultQuality,
            "speedMemoryEnabled": speedMemoryEnabled,
            "rememberedSpeed": rememberedSpeed,
            "moduleHomeModes": moduleHomeModes,
            "homeTrueRandom": homeTrueRandom,
            "homeHeroCarousel": homeHeroCarousel,
            "homeHeroAutoplay": homeHeroAutoplay,
            "homeWideCardColumns": homeWideCardColumns,
            "homePullRefresh": homePullRefresh,
            "homeNotInterested": homeNotInterested,
            "moduleSwitchSettings": moduleSwitchSettings,
            "adultPasswordRecord": adultPasswordRecord,
            "adultUnlockUntil": adultUnlockUntil,
            "preferredSourceId": preferredSourceId,
            "adultBiometricEnabled": adultBiometricEnabled,
            "sharedHistorySources": sharedHistorySources,
        ]
        AppData.writeJSON(dict, to: file)
    }
}

/// 画面比例，对齐 Flutter VideoFit（name 与 label 逐项一致）
enum VideoFitMode: String, CaseIterable {
    case auto
    case stretch
    case crop
    case fitWidth
    case fitHeight
    case original
    case ratio4x3
    case ratio16x9

    var label: String {
        switch self {
        case .auto: return "自动"
        case .stretch: return "拉伸"
        case .crop: return "裁切"
        case .fitWidth: return "等宽"
        case .fitHeight: return "等高"
        case .original: return "原始"
        case .ratio4x3: return "4:3"
        case .ratio16x9: return "16:9"
        }
    }
}

/// 续播集匹配，逐行对齐 Flutter follow_state.dart 的 resumeEpisodeIndex：
/// 按「集号」在最新选集里找位置——先精确匹配集号；没有精确的，
/// 取第一个集号更大的；再没有（看到的是旧的当前集）取它本身；
/// 都没有则最后一集。绝不能用迁移来的数组下标直接定位：
/// 集号与数组位置并不总是一一对应，下标越界正是真机首测
/// 「这一集已经不存在了」的根因。
enum HistoryResume {
    /// 集号文本取数（build265 不串集）：认纯数字、
    /// 「第5集」「EP05」「5集」等形态，取第一段
    /// 连续数字；「番外/预告」无数字返回 nil 不
    /// 参与匹配。旧版只认 Int(label)，源给
    /// 「第5集」时续播匹配整表落空回最后一集
    static func episodeNumber(fromLabel label: String) -> Int? {
        let characters = Array(label)
        func digits(before index: Int) -> Int? {
            var text = ""
            var cursor = index - 1
            while cursor >= 0,
                  characters[cursor].isNumber {
                text = String(characters[cursor]) + text
                cursor -= 1
            }
            return text.isEmpty ? nil : Int(text)
        }
        func digits(after index: Int) -> Int? {
            var text = ""
            var cursor = index + 1
            while cursor < characters.count,
                  characters[cursor].isNumber {
                text.append(characters[cursor])
                cursor += 1
            }
            return text.isEmpty ? nil : Int(text)
        }
        // 「第2季第5集」认集前数字，不认季号
        if let episodeMark = characters
            .lastIndex(of: "集"),
           let number = digits(before: episodeMark) {
            return number
        }
        // 「S2E03/EP05」认 E 后数字，不认季号
        for (index, character) in characters.enumerated()
        where character == "E" || character == "e" {
            if let number = digits(after: index) {
                return number
            }
        }
        var text = ""
        for character in characters {
            if character.isNumber {
                text.append(character)
            } else if !text.isEmpty {
                break
            }
        }
        return text.isEmpty ? nil : Int(text)
    }

    /// 返回目标集在 chapters 中的下标；chapters 为空返回 nil。
    /// 集号取 ChapterItem.episodeLabel 的整数值（对应 Go 的
    /// Chapter.currentEpisode / Flutter 的 episode.number），
    /// 非数字标签（如「番外」）不参与匹配，与 Flutter 一致。
    static func chapterIndex(
        chapters: [ChapterItem], episodeNumber: Int, finished: Bool,
        preferredIndex: Int? = nil, season: Int = 0
    ) -> Int? {
        guard !chapters.isEmpty else { return nil }
        // 多季错季（181）：集号每季从 1 重排，
        // 只按集号先命中第一季同集号。源给了
        // 季号先按季过滤；没给季号但集号重复时
        // 取离历史下标最近的命中（历史下标是
        // 当时选集位置），不无条件取第一个
        let numbered: [(index: Int, number: Int)] =
            chapters.enumerated().compactMap { index, chapter in
                guard let number = HistoryResume.episodeNumber(
                    fromLabel: chapter.episodeLabel) else {
                    return nil
                }
                if season > 0, chapter.season > 0,
                   chapter.season != season {
                    return nil
                }
                return (index, number)
            }
        let exact = numbered.filter {
            $0.number == episodeNumber
        }.map(\.index)
        if exact.count > 1, let preferredIndex {
            let nearest = exact.min {
                abs($0 - preferredIndex)
                    < abs($1 - preferredIndex)
            }
            if let nearest {
                if !finished { return nearest }
                // 看完取同季下一集：最近命中之后
                // 第一个集号更大的，无则回命中本身
                if let next = numbered.first(where: {
                    $0.index > nearest
                        && $0.number > episodeNumber
                }) {
                    return next.index
                }
                return nearest
            }
        }
        var foundCurrent: Int?
        for (index, number) in numbered {
            if number == episodeNumber {
                if !finished {
                    return index
                }
                foundCurrent = index
            } else if number > episodeNumber, foundCurrent == nil {
                return index
            }
        }
        if let foundCurrent {
            return foundCurrent
        }
        return chapters.count - 1
    }
}

// MARK: - 站源观看历史

/// 站源历史一条：字段语义对齐 Flutter 版 WatchEntry
/// （drama + 集号 + position/duration 秒 + updatedAt）。
struct StationHistoryEntry: Identifiable {
    var dramaId: String = ""       // "source:sourceId"
    var source: String = ""        // 模块 id
    var sourceId: String = ""
    /// 多账号平台（爱优腾 tencent/iqiyi/youku）：
    /// 历史/收藏按源+平台区分，同剧不同平台
    /// 各记各的
    var platform: String = ""
    var title: String = ""
    var coverURL: String = ""
    var totalEpisodes: Int = 0
    var episodeIndex: Int = 0      // 0 基下标（详情页集数列表位置）
    var episodeLabel: String = ""  // 集号文本（对应 WatchEntry.episode）
    var position: Double = 0
    var duration: Double = 0
    var updatedAt: Date = Date()
    /// 收藏标记（修复轮 27）：随条目落盘；进度回写
    /// （HistoryStore.record）必须保留，不许覆盖掉
    var favorite: Bool = false
    /// 收藏标记的独立时间戳（绿果账号同步）：收藏/
    /// 取消与观看进度分开判新旧，否则继续看会把
    /// 别处取消的收藏复活、旧进度借收藏时间回滚。
    /// nil=旧数据未记，同步时以 updatedAt 兜底
    var favoriteUpdatedAt: Date?
    /// 同步来的收藏标记是否由模块明确给出（2.2.20）：
    /// 瞬态标记，不进 toJSON/fromJSON、不落盘——合
    /// 并时模块给了才以模块为准，没给保留本机旧标记
    var favoriteFromModule: Bool = false
    /// 单集视频 id（抖音 awemeId）：模块历史条目带回、
    /// 回推时原样带上，模块靠它写回云端（缺了全被
    /// skipped，日记 294 抖音 pushed=0 skipped=300）
    var videoId: String = ""
    /// 最远进度（159 定版）：实际连续看约 30 秒才
    /// 推进，拖进度/跳集不算；与最后观看
    /// （episodeIndex/position，决定继续播放）分开
    var furthestEpisodeIndex: Int = 0
    var furthestPosition: Double = 0
    /// 是否真播放过（播放开始即建记录）：只收藏
    /// 未看的空壳为 false，同步不发 history
    var hasPlaybackRecord: Bool = false
    /// 自有账号已同步标记（159 冲突自有优先）：
    /// 模块官方同步不许覆盖这类条目的观看/收藏
    var ownSynced: Bool = false
    /// 自有账号记录时间（181 合并核验）：ownSynced
    /// 闩锁改时间比较——源条目 updatedAt 不新于
    /// 本时间才挡，源有更新的观看记录照常并入，
    /// 不再一次自有同步后源历史永远进不来。
    /// nil = 旧数据未记，按无闩锁处理（仍有
    /// updatedAt 新旧守门）
    var ownSyncedAt: Date?
    /// 共用合并键（build262，只增字段旧版忽略）：
    /// 规范化标题；空=旧条目，读时按标题现算，
    /// 原始条目/源内ID保留不改
    var sharedKey: String = ""

    var resolvedSharedKey: String {
        sharedKey.isEmpty
            ? SharedLibrary.normalizeTitle(title)
            : sharedKey
    }

    var id: String { dramaId }
    var finished: Bool { duration > 1 && position >= duration - 1 }
    /// 集号（修复轮 32 收敛）：标签能转数字就用标签，
    /// 否则按 0 基下标 +1——原先同一表达式在历史/详情/
    /// 推荐流四处各抄一份，统一收回条目本体
    var episodeNumber: Int {
        HistoryResume.episodeNumber(fromLabel: episodeLabel)
            ?? episodeIndex + 1
    }

    func toJSON() -> [String: Any] {
        var dict: [String: Any] = [
            "dramaId": dramaId,
            "source": source,
            "sourceId": sourceId,
            "platform": platform,
            "title": title,
            "coverURL": coverURL,
            "totalEpisodes": totalEpisodes,
            "episodeIndex": episodeIndex,
            "episodeLabel": episodeLabel,
            "position": position,
            "duration": duration,
            "updatedAt": AppData.isoString(updatedAt),
            "favorite": favorite,
            "videoId": videoId,
            "furthestEpisodeIndex": furthestEpisodeIndex,
            "furthestPosition": furthestPosition,
            "hasPlaybackRecord": hasPlaybackRecord,
            "ownSynced": ownSynced,
            "sharedKey": resolvedSharedKey,
        ]
        if let ownSyncedAt {
            dict["ownSyncedAt"] =
                AppData.isoString(ownSyncedAt)
        }
        if let favoriteUpdatedAt {
            dict["favoriteUpdatedAt"] = AppData.isoString(favoriteUpdatedAt)
        }
        return dict
    }

    /// 回推给模块的条目字典（2.2.22 B1）：字段名与拉取
    /// 格式同名（见 ModuleHistorySync.entries 的解析口
    /// 径），模块可用同一套解析认领；episodeIndex 按拉
    /// 取口径给 1 基集号；dramaId 与 sourceId 同时给，
    /// 模块按自己方便的认（dramaId 是 "模块id:源内id"
    /// 复合键，sourceId 是源内 id）
    func toSyncJSON() -> [String: Any] {
        [
            "title": title,
            "dramaId": dramaId,
            "id": resolvedSourceId,
            "sourceId": resolvedSourceId,
            "seriesId": resolvedSourceId,
            "cover": coverURL,
            "coverURL": coverURL,
            "totalEpisodes": totalEpisodes,
            "episodeCount": totalEpisodes,
            "episodeLabel": episodeLabel,
            // 与安卓同口径：episode 为 1 基集号、
            // episodeIndex 为 0 基下标（旧版把
            // episodeIndex 给成 1 基，模块按 0 基
            // 认会整体差一集）
            "episode": episodeNumber,
            "episodeIndex": episodeIndex,
            "positionMs": Int(sanitizedSeconds(position) * 1000),
            "durationMs": Int(sanitizedSeconds(duration) * 1000),
            "positionSeconds": position,
            "durationSeconds": duration,
            "updatedAt": AppData.isoString(updatedAt),
            "favorite": favorite,
            "platform": platform,
            "accountId": platform,
            "awemeId": videoId,
            "videoId": videoId,
            "sharedKey": resolvedSharedKey,
        ]
    }

    static func fromJSON(_ dict: [String: Any]) -> StationHistoryEntry? {
        var entry = StationHistoryEntry()
        entry.dramaId = JSON.dictString(dict["dramaId"])
        guard !entry.dramaId.isEmpty else { return nil }
        entry.source = JSON.dictString(dict["source"])
        entry.sourceId = JSON.dictString(dict["sourceId"])
        entry.platform = JSON.dictString(dict["platform"])
        entry.title = JSON.dictString(dict["title"])
        entry.coverURL = JSON.dictString(dict["coverURL"])
        entry.totalEpisodes = JSON.dictInt(dict["totalEpisodes"])
        entry.episodeIndex = JSON.dictInt(dict["episodeIndex"])
        entry.episodeLabel = JSON.dictString(dict["episodeLabel"])
        entry.position = (dict["position"] as? NSNumber)?.doubleValue ?? 0
        entry.duration = (dict["duration"] as? NSNumber)?.doubleValue ?? 0
        entry.favorite = JSON.dictBool(dict["favorite"])
        entry.favoriteUpdatedAt = AppData.parseISODate(dict["favoriteUpdatedAt"])
        entry.videoId = JSON.dictString(dict["videoId"])
        entry.furthestEpisodeIndex =
            JSON.dictInt(dict["furthestEpisodeIndex"])
        entry.furthestPosition =
            (dict["furthestPosition"] as? NSNumber)?.doubleValue ?? 0
        entry.hasPlaybackRecord =
            JSON.dictBool(dict["hasPlaybackRecord"])
            || entry.position > 0 || entry.duration > 0
        entry.ownSynced = JSON.dictBool(dict["ownSynced"])
        entry.ownSyncedAt =
            AppData.parseISODate(dict["ownSyncedAt"])
        entry.sharedKey = JSON.dictString(dict["sharedKey"])
        entry.updatedAt = AppData.parseISODate(dict["updatedAt"]) ?? Date(timeIntervalSince1970: 0)
        return entry
    }

    /// 详情查找用的源内 id（修复轮 29）：老条目（含
    /// Flutter 迁移与早期版本记录）的 sourceId 可能
    /// 为空，拿空 id 调 detail() 会让模块回落到默认
    /// /第一部剧——「历史点哪部都播第一个节目」的
    /// 根。dramaId 是 "source:sourceId" 复合键，
    /// sourceId 缺失时从它剥出来
    var resolvedSourceId: String {
        if !sourceId.isEmpty { return sourceId }
        guard let colon = dramaId.firstIndex(of: ":") else {
            return dramaId
        }
        return String(dramaId[dramaId.index(after: colon)...])
    }

    /// 落盘前补齐 sourceId（修复轮 29）：拼条目时
    /// sourceId 为空就按复合键回填，新条目不再带空
    mutating func normalizeSourceId() {
        if sourceId.isEmpty {
            sourceId = resolvedSourceId
        }
    }

    /// 平台派生：播放/收藏建记录时没显式带
    /// platform，从源内 id 前缀认（爱优腾
    /// tencent:/iqiyi:/youku:），历史收藏按
    /// 源+平台区分不靠调用方逐处传
    mutating func normalizePlatform() {
        guard platform.isEmpty else { return }
        // 平台认该源 manifest 槽位声明（181），
        // 宿主不硬编码平台名；源未声明槽位时
        // 不猜前缀（sourceId 冒号可能是源内
        // 命名空间，猜错会串历史/收藏）
        let sid = resolvedSourceId
        for slot in ModuleManifest.accountSlotIds(
            moduleId: source)
        where sid.hasPrefix(slot + ":") {
            platform = slot
            return
        }
    }

    /// 旧多账号记录归一（193）：source=旧源、
    /// platform/sourceId 前缀=某平台且该平台
    /// 单源已装时，source/dramaId 映射到单源
    /// （triple:tencent:raw → tencent:tencent:
    /// raw）。只映射归属不删字段；单源没装
    /// 原样保留，续播仍回旧源
    mutating func normalizeLegacySource() {
        normalizeSourceId()
        normalizePlatform()
        var platform = platform
        if platform.isEmpty {
            // sourceId 前缀认平台：只认注册表里
            // 有单源的平台，不猜任意冒号命名空间
            let sid = resolvedSourceId
            if let colon = sid.firstIndex(of: ":") {
                let candidate = String(sid[..<colon])
                if ModuleManifest.canonicalModuleId(
                    source: source, platform: candidate)
                    != source {
                    platform = candidate
                }
            }
        }
        let canonical = ModuleManifest
            .canonicalModuleId(
                source: source, platform: platform)
        guard canonical != source else { return }
        self.platform = platform
        source = canonical
        dramaId = canonical + ":" + resolvedSourceId
    }

    /// 归一副本（193）：显示/续播路由用，
    /// 不改落盘原条目
    func canonicalized() -> StationHistoryEntry {
        var copy = self
        copy.normalizeLegacySource()
        return copy
    }

    var dramaItem: DramaItem {
        DramaItem(
            id: dramaId,
            source: source,
            sourceId: resolvedSourceId,
            platform: platform,
            title: title,
            desc: "",
            coverURL: coverURL,
            totalEpisodes: totalEpisodes
        )
    }
}

/// 模块历史同步的返回解析（修复轮 35）：模块经
/// account(historySyncEntry) 返回的观看历史数组 →
/// 本地历史条目。字段宽容读取：title 必填；源内 id
/// 依次认 sourceId / id / dramaId，都缺时以标题兜底
/// 成键（条目可见，续播要等模块能按标题认领）；
/// episodeIndex 按集号（第 N 集，1 基）解读、
/// episodeLabel 给了优先；positionSeconds/position、
/// durationSeconds/duration、coverURL/cover 各取其
/// 一；收藏认 favorite（兼认 isFavorite，favorite
/// 优先），带了就记瞬态标记 favoriteFromModule（2.2.20）。
/// 单条解析不出只跳过该条，不整批失败
enum ModuleHistorySync {
    static func entries(
        from payload: Any?, moduleId: String,
        accountId: String = "",
        accountSlotIds: [String] = []
    ) -> [StationHistoryEntry] {
        // 信封形 {items:[...]} / {history:[...]} 与
        // 裸数组同认（与安卓 mergeSyncedHistory 同口径）
        let rows: [Any]
        if let array = payload as? [Any] {
            rows = array
        } else if let dict = payload as? [String: Any],
                  let array = (dict["items"] ?? dict["history"])
                      as? [Any] {
            rows = array
        } else {
            return []
        }
        var result: [StationHistoryEntry] = []
        // 条数封顶与历史表上限同口径 3000：异常
        // 膨胀不冲爆本机历史表
        for case let dict as [String: Any] in rows.prefix(3000) {
            let title = JSON.dictString(dict["title"])
            var entry = StationHistoryEntry()
            entry.source = moduleId
            entry.title = title
            var sourceId = JSON.dictString(dict["sourceId"])
            if sourceId.isEmpty {
                sourceId = JSON.dictString(dict["seriesId"])
            }
            if sourceId.isEmpty { sourceId = JSON.dictString(dict["id"]) }
            if sourceId.isEmpty {
                sourceId = JSON.dictString(dict["dramaId"])
            }
            // 模块直接回了复合键（模块id:源内id）时剥掉
            // 前缀，避免拼出双重前缀
            let prefix = "\(moduleId):"
            if sourceId.hasPrefix(prefix) {
                sourceId = String(sourceId.dropFirst(prefix.count))
            }
            // 标题与 id 都没有才丢；标题空但有 id 时
            // 保留，合并时用本机旧标题补（安卓同口径）
            if sourceId.isEmpty && title.isEmpty { continue }
            if sourceId.isEmpty { sourceId = "title:" + title }
            // 按源+平台区分：平台取条目声明或本次
            // 同步的平台；源内 id 没带平台前缀时补
            // 上（爱优腾口径 tencent:<rawId>），同剧
            // 不同平台不串历史/收藏
            let declared = [
                JSON.dictString(dict["platform"]),
                JSON.dictString(dict["accountId"]),
            ].first { !$0.isEmpty } ?? ""
            var platform = accountId.isEmpty
                ? declared : accountId
            // 平台候选只认槽位声明（181）：本次
            // 同步平台/条目声明/槽位前缀三者对
            // 齐，宿主不硬编码平台名
            let slotIds = accountSlotIds.isEmpty
                ? ModuleManifest.accountSlotIds(
                    moduleId: moduleId)
                : accountSlotIds
            if !accountId.isEmpty, !declared.isEmpty,
               declared != accountId,
               slotIds.contains(declared) {
                continue
            }
            for known in slotIds
            where sourceId.hasPrefix(known + ":") {
                if platform.isEmpty { platform = known }
                sourceId = String(
                    sourceId.dropFirst(known.count + 1))
            }
            entry.platform = platform
            if !platform.isEmpty {
                sourceId = platform + ":" + sourceId
            }
            entry.sourceId = sourceId
            entry.dramaId = "\(moduleId):\(sourceId)"
            let cover = JSON.dictString(dict["cover"])
            entry.coverURL = !cover.isEmpty ? cover
                : !JSON.dictString(dict["coverURL"]).isEmpty
                    ? JSON.dictString(dict["coverURL"])
                    : JSON.dictString(dict["coverUrl"])
            entry.totalEpisodes = [
                "totalEpisodes", "episodeCount",
                "episode_count", "totalEpisode",
            ].lazy.map { JSON.dictInt(dict[$0]) }
                .first { $0 > 0 } ?? 0
            // 集号口径与安卓一致：episode 为 1 基集
            // 号、episodeIndex 为 0 基下标，两者都给
            // 以 episode 为准；episodeLabel 给了优先
            let label = JSON.dictString(dict["episodeLabel"])
            let episode = JSON.dictInt(dict["episode"])
            if !label.isEmpty {
                entry.episodeLabel = label
                entry.episodeIndex = max(
                    (Int(label) ?? episode) - 1, 0
                )
            } else if episode > 0 {
                entry.episodeLabel = "\(episode)"
                entry.episodeIndex = episode - 1
            } else if dict["episodeIndex"] != nil,
                      !(dict["episodeIndex"] is NSNull) {
                entry.episodeIndex = max(
                    JSON.dictInt(dict["episodeIndex"]), 0
                )
                entry.episodeLabel = "\(entry.episodeIndex + 1)"
            }
            // 进度：毫秒字段优先，其次秒字段（安卓同口径）
            entry.position = secondsValue(
                dict, ms: "positionMs",
                seconds: "positionSeconds", fallback: "position"
            )
            entry.duration = secondsValue(
                dict, ms: "durationMs",
                seconds: "durationSeconds", fallback: "duration"
            )
            // 收藏标记（2.2.20）：认 favorite，兼认
            // isFavorite，favorite 优先；字段缺失或
            // null 都算“模块没给”，合并时以本机为准
            var favoriteValue = dict["favorite"]
            if favoriteValue == nil || favoriteValue is NSNull {
                favoriteValue = dict["isFavorite"]
            }
            if let favoriteValue,
               !(favoriteValue is NSNull) {
                entry.favorite = JSON.dictBool(favoriteValue)
                entry.favoriteFromModule = true
            }
            // 观看时间（2.2.21，C1）：模块给 updatedAt
            //（ISO 8601）或 timestamp（秒级 epoch）时
            // 用它；都没给时继续用同步时刻兜底——旧
            // 行为是全部打上同步时刻，历史顺序全乱
            // 模块没给时间不打同步时刻冒充最新：记
            // epoch 0，合并时保留本机旧时间、新条目
            // 排最后（与安卓同口径，防假时间赢过真进度）
            entry.videoId = ["awemeId", "videoId", "itemId"]
                .lazy.map { JSON.dictString(dict[$0]) }
                .first { !$0.isEmpty } ?? ""
            // 最远进度（182 官方对账）：模块给了
            // 就认，合并只前进不回退
            entry.furthestEpisodeIndex = max(
                JSON.dictInt(dict["furthestEpisodeIndex"]), 0)
            entry.furthestPosition = secondsValue(
                dict, ms: "furthestPositionMs",
                seconds: "furthestPositionSeconds",
                fallback: "furthestPosition")
            entry.updatedAt = Self.syncedDate(item: dict)
                ?? Date(timeIntervalSince1970: 0)
            result.append(entry)
        }
        return result
    }

    /// 同步条目时间（2.2.21，C1）：优先 updatedAt
    ///（ISO 8601 字符串），其次 timestamp（秒级
    /// epoch，数值或数字字符串；JS Date.now() 式
    /// 毫秒值除以 1000——阈值 40 亿秒约 2096 年）；
    /// 非法/缺失时回 nil，调用方用同步时刻兜底
    private static func syncedDate(
        item: [String: Any]
    ) -> Date? {
        if let date = AppData.parseISODate(item["updatedAt"]) {
            return date
        }
        // updatedAt 数字形（绿果模块给毫秒数）：与
        // timestamp 同口径认秒/毫秒
        if let value = (item["updatedAt"] as? NSNumber)?.doubleValue,
           value > 0 {
            let normalized = value > 4_000_000_000
                ? value / 1_000 : value
            return Date(timeIntervalSince1970: normalized)
        }
        if let seconds = (item["timestamp"] as? NSNumber)?.doubleValue {
            let normalized = seconds > 4_000_000_000
                ? seconds / 1_000 : seconds
            return Date(timeIntervalSince1970: normalized)
        }
        if let text = item["timestamp"] as? String,
           let seconds = TimeInterval(text) {
            let normalized = seconds > 4_000_000_000
                ? seconds / 1_000 : seconds
            return Date(timeIntervalSince1970: normalized)
        }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double {
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let text = value as? String {
            return Double(text) ?? 0
        }
        return 0
    }

    private static func secondsValue(
        _ dict: [String: Any], ms: String,
        seconds: String, fallback: String
    ) -> Double {
        let millis = doubleValue(dict[ms])
        if millis > 0 { return millis / 1_000 }
        let secs = doubleValue(dict[seconds])
        if secs > 0 { return secs }
        return doubleValue(dict[fallback])
    }
}


/// 共用历史与收藏统一口径（build262，与安卓506
/// SharedLibrary 逐项一致）：同一剧=规范化标题
/// 合并键（去空格/标点/季集后缀），保留各源原始
/// 条目与源内ID；只有当前源与条目源同在勾选集
/// 才跨源可见，未勾选源绝不串入当前源（首页
/// 网格/历史/收藏三处同此过滤）；同键合并显示
/// 一条（最新更新、进度只进取最大、任一收藏即
/// 收藏），展示条目优先当前源原始条目（点开在
/// 本源播），无当前源条目才用最新共用源条目。
/// 取消勾选只改可见范围，原始条目不删，重新
/// 勾选即恢复合并；全取消不回弹默认。
enum SharedLibrary {
    static let defaultSources: Set<String> = ["ncat", "dsxys"]

    static func normalizeTitle(_ title: String) -> String {
        var text = title.trimmingCharacters(
            in: .whitespaces).lowercased()
        for _ in 0..<3 {
            var stripped = text
            while let last = stripped.last,
                  " ·:：-—_()（）[]【】".contains(last) {
                stripped.removeLast()
            }
            stripped = stripped.replacingOccurrences(
                of: "(第[0-9一二三四五六七八九十百]+[季部集]|"
                    + "season\\s*[0-9]+|s[0-9]{1,2}(e[0-9]+)?)$",
                with: "", options: [.regularExpression, .caseInsensitive])
            if stripped == text { break }
            text = stripped
        }
        return String(text.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        })
    }

    static func isVisible(
        entrySource: String, currentSource: String,
        shared: Set<String>
    ) -> Bool {
        if currentSource.isEmpty { return true }
        guard !entrySource.isEmpty else { return false }
        return entrySource == currentSource
            || (shared.contains(currentSource)
                && shared.contains(entrySource))
    }

    static func mergeForDisplay(
        _ entries: [StationHistoryEntry],
        currentSource: String, shared: Set<String>
    ) -> [StationHistoryEntry] {
        let visible = entries.map { $0.canonicalized() }
            .filter {
                isVisible(
                    entrySource: $0.source,
                    currentSource: currentSource,
                    shared: shared)
            }
        var groups: [String: [StationHistoryEntry]] = [:]
        var order: [String] = []
        for entry in visible {
            let key: String
            if shared.contains(currentSource),
               shared.contains(entry.source),
               !entry.resolvedSharedKey.isEmpty {
                key = "shared:" + entry.resolvedSharedKey
            } else {
                key = "own:" + entry.dramaId
            }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(entry)
        }
        return order.compactMap { groups[$0] }.map { group in
            guard group.count > 1 else { return group[0] }
            let latest = group.max {
                $0.updatedAt < $1.updatedAt }!
            let progress = group.max {
                ($0.episodeIndex, $0.position)
                    < ($1.episodeIndex, $1.position) }!
            let furthest = group.max {
                ($0.furthestEpisodeIndex, $0.furthestPosition)
                    < ($1.furthestEpisodeIndex,
                       $1.furthestPosition) }!
            var base = group.filter {
                $0.source == currentSource
            }.max { $0.updatedAt < $1.updatedAt } ?? latest
            if !latest.title.isEmpty { base.title = latest.title }
            if !latest.coverURL.isEmpty {
                base.coverURL = latest.coverURL
            }
            base.totalEpisodes = max(
                base.totalEpisodes,
                group.map(\.totalEpisodes).max() ?? 0)
            base.episodeIndex = progress.episodeIndex
            base.episodeLabel = progress.episodeLabel
            base.position = progress.position
            base.duration = max(
                progress.duration,
                group.map(\.duration).max() ?? 0)
            base.furthestEpisodeIndex =
                furthest.furthestEpisodeIndex
            base.furthestPosition = furthest.furthestPosition
            base.hasPlaybackRecord = group.contains {
                $0.hasPlaybackRecord }
            base.updatedAt = latest.updatedAt
            base.favorite = group.contains { $0.favorite }
            base.favoriteUpdatedAt = group.compactMap(
                \.favoriteUpdatedAt).max()
            base.sharedKey = base.resolvedSharedKey
            return base
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
}

/// 共用源健康记账（build262 一期，与安卓507同
/// 口径）：按源记取流成功/失败与耗时均值，落盘
/// 跨重启；分数0-100（成功率70+速度30，无数据
/// 中性50）。只用于勾选共用源之间起播选优，
/// 不串未勾选源；卡顿跨源切备线为二期。
enum SourceHealthStore {
    private static let key = "lvguo.sourceHealth.v1"
    private static let lock = NSLock()

    static func record(
        source: String, ok: Bool, latencyMs: Double
    ) {
        guard !source.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var root = loadLocked()
        var item = root[source] as? [String: Any] ?? [:]
        var okCount = JSON.dictInt(item["ok"])
        var failCount = JSON.dictInt(item["fail"])
        if okCount + failCount >= 50 {
            okCount /= 2; failCount /= 2
        }
        if ok { okCount += 1 } else { failCount += 1 }
        let prevLat = (item["lat"] as? NSNumber)?.doubleValue ?? 0
        let lat = ok && latencyMs > 0
            ? (prevLat > 0
                ? (prevLat * 3 + latencyMs) / 4 : latencyMs)
            : prevLat
        item["ok"] = okCount
        item["fail"] = failCount
        item["lat"] = lat
        item["last"] = Date().timeIntervalSince1970
        root[source] = item
        if let data = try? JSONSerialization.data(
            withJSONObject: root),
           let text = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(text, forKey: key)
        }
    }

    static func score(_ source: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard let item = loadLocked()[source]
            as? [String: Any] else { return 50 }
        let ok = JSON.dictInt(item["ok"])
        let fail = JSON.dictInt(item["fail"])
        guard ok + fail > 0 else { return 50 }
        let rate = ok * 70 / (ok + fail)
        let lat = (item["lat"] as? NSNumber)?.doubleValue ?? 0
        let speed: Int
        if lat <= 0 { speed = 15 }
        else if lat <= 2000 { speed = 30 }
        else if lat >= 15000 { speed = 0 }
        else { speed = Int(30 * (15000 - lat) / 13000) }
        return min(max(rate + speed, 0), 100)
    }

    private static func loadLocked() -> [String: Any] {
        guard let text = UserDefaults.standard.string(
            forKey: key),
              let data = text.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(
                with: data) as? [String: Any]
        else { return [:] }
        return dict
    }
}

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var entries: [StationHistoryEntry] = []

    /// 共用源勾选集（build262，App 装配注入/更新）：
    /// 删除与取消收藏墓碑只在勾选源之间跨源传播
    var sharedSources: Set<String> =
        SharedLibrary.defaultSources

    /// 与 entry 同合并键且同在勾选集的原始条目（含自身）
    func sharedCounterparts(
        _ entry: StationHistoryEntry
    ) -> [StationHistoryEntry] {
        let entry = entry.canonicalized()
        guard sharedSources.contains(entry.source),
              !entry.resolvedSharedKey.isEmpty
        else { return [entry] }
        let peers = entries.map { $0.canonicalized() }.filter {
            sharedSources.contains($0.source)
                && $0.resolvedSharedKey
                    == entry.resolvedSharedKey
        }
        return peers.isEmpty ? [entry] : peers
    }

    /// 共用口径收藏判定：本源无条目时同键共用源
    /// 任一收藏即收藏（详情星标与收藏页一致）
    func isFavoriteShared(
        dramaId: String, title: String, source: String
    ) -> Bool {
        if entry(forDramaId: dramaId)?.favorite == true {
            return true
        }
        guard sharedSources.contains(source) else {
            return false
        }
        let key = SharedLibrary.normalizeTitle(title)
        guard !key.isEmpty else { return false }
        return entries.contains {
            let e = $0.canonicalized()
            return e.favorite
                && sharedSources.contains(e.source)
                && e.resolvedSharedKey == key
        }
    }

    /// 共用口径最佳进度条目：本源与同键共用源取
    /// 集号/位置最大者（进度只进），续播不回退；
    /// 收藏标记按共用口径并入
    func bestProgressEntry(
        dramaId: String, title: String, source: String
    ) -> StationHistoryEntry? {
        let own = entry(forDramaId: dramaId)
        guard sharedSources.contains(source) else {
            return own
        }
        var key = SharedLibrary.normalizeTitle(title)
        if key.isEmpty { key = own?.resolvedSharedKey ?? "" }
        guard !key.isEmpty else { return own }
        let pool = entries.map { $0.canonicalized() }.filter {
            sharedSources.contains($0.source)
                && $0.resolvedSharedKey == key
        }
        guard var best = pool.max(by: {
            ($0.episodeIndex, $0.position)
                < ($1.episodeIndex, $1.position)
        }) else { return own }
        if pool.contains(where: { $0.favorite }) {
            best.favorite = true
        }
        return best
    }

    /// 按标题取消/设置共用收藏：同键勾选源条目
    /// 逐条摘标记+逐条收藏墓碑（本源无条目也能
    /// 清共用源，取消不回弹）
    func setFavoriteSharedByTitle(
        title: String, source: String, favorite: Bool
    ) {
        guard sharedSources.contains(source) else { return }
        let key = SharedLibrary.normalizeTitle(title)
        guard !key.isEmpty else { return }
        for entry in entries.map({ $0.canonicalized() })
        where sharedSources.contains(entry.source)
            && entry.resolvedSharedKey == key {
            setFavorite(
                dramaId: entry.dramaId, favorite: favorite)
        }
    }

    /// 重新观看/收藏即复活：同键勾选源墓碑一并清，
    /// 否则合并显示会被异源旧墓碑盖住。只清本账号
    /// /未归属墓碑，不动其他账号
    private var clearedTombstoneIds: Set<String> = []

    private func clearTombstones(
        for entry: StationHistoryEntry
    ) {
        // 同一条目本会话只清一次：record 每5秒回写，
        // 不反复读墓碑表
        let selfId = entry.canonicalized().dramaId
        guard !clearedTombstoneIds.contains(selfId)
        else { return }
        clearedTombstoneIds.insert(selfId)
        let ids = Set(sharedCounterparts(entry).map(\.dramaId)
            + [selfId])
        var state = OwnSyncState.load(
            dataDirectory: dataDirectory)
        let username = OwnAccountStore.shared.state.username
        let before = state.tombstones.count
        state.tombstones.removeAll {
            ids.contains($0.dramaId)
                && ($0.account.isEmpty
                    || $0.account == username)
        }
        if state.tombstones.count != before {
            state.save(dataDirectory: dataDirectory)
        }
    }

    private let file: URL
    private let dataDirectory: URL
    /// 全局上限 3000（多源共用一张表：单源云端
    /// 已近 500，旧上限 1000 下多源同步互相挤
    /// 掉；mergeSynced 另有每源保底，落盘走既有
    /// 后台串行队列，3000 条序列化不卡主线程）
    static let limit = 3000

    init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
        file = dataDirectory.appendingPathComponent("history.json")
        if let rows = AppData.readJSON(file) as? [Any] {
            // 加载归一（193）：旧 triple 记录映射
            // 到已装单源，与新源条目同键合并去重
            // （新者为准、收藏/最远进度取并集），
            // triple 共存不重复显示、不丢收藏续播
            var byId: [String: StationHistoryEntry] = [:]
            for var entry in rows.compactMap({
                ($0 as? [String: Any])
                    .flatMap(StationHistoryEntry.fromJSON)
            }) {
                entry.normalizeLegacySource()
                if let old = byId[entry.dramaId] {
                    var merged = entry.updatedAt
                        >= old.updatedAt ? entry : old
                    let other = merged.dramaId
                        == entry.dramaId
                        && merged.updatedAt
                            == entry.updatedAt ? old : entry
                    if other.favorite, !merged.favorite,
                       (other.favoriteUpdatedAt
                           ?? other.updatedAt)
                           >= (merged.favoriteUpdatedAt
                               ?? .distantPast) {
                        merged.favorite = true
                        merged.favoriteUpdatedAt =
                            other.favoriteUpdatedAt
                    }
                    if other.furthestEpisodeIndex
                        > merged.furthestEpisodeIndex
                        || (other.furthestEpisodeIndex
                                == merged
                                    .furthestEpisodeIndex
                            && other.furthestPosition
                                > merged.furthestPosition) {
                        merged.furthestEpisodeIndex =
                            other.furthestEpisodeIndex
                        merged.furthestPosition =
                            other.furthestPosition
                    }
                    if merged.title.isEmpty {
                        merged.title = other.title
                    }
                    if merged.coverURL.isEmpty {
                        merged.coverURL = other.coverURL
                    }
                    merged.hasPlaybackRecord =
                        merged.hasPlaybackRecord
                        || other.hasPlaybackRecord
                    byId[entry.dramaId] = merged
                } else {
                    byId[entry.dramaId] = entry
                }
            }
            entries = Array(byId.values
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(Self.limit))
        }
    }

    func entry(forDramaId dramaId: String) -> StationHistoryEntry? {
        entries.first { $0.dramaId == dramaId }
            ?? entries.first {
                $0.dramaId == ModuleManifest
                    .canonicalDramaId(dramaId)
            }
    }

    /// 进度回写后回调（播放上报）：App 装配处接模块
    /// pushHistory 防抖推送，与安卓 scheduleHistoryPush
    /// 同口径（5 秒防抖、只推所属源）
    /// 进度回写回调：immediate=true 为播放开始/
    /// 暂停/退出/切集（立即推），false 为播放中
    /// 周期回写（自有账号 10 秒节流推）
    var onRecord: ((StationHistoryEntry, Bool) -> Void)?
    /// 删除回调（墓碑立即推自有账号）
    var onDelete: (([String]) -> Void)?
    /// 收藏变化回调（立即推自有账号）
    var onFavoriteChange: ((StationHistoryEntry) -> Void)?

    /// 实际观看采样（最远进度判定）：同集位置
    /// 连续小步前进才累计，seek 跳跃/切集清零
    private var watchSample: (
        dramaId: String, episodeIndex: Int,
        position: Double, at: Date, segment: Double
    )?

    func record(
        _ entry: StationHistoryEntry, immediate: Bool = false
    ) {
        // 播放开始即建记录（159）：零进度也收，
        // hasPlaybackRecord 与只收藏空壳区分
        guard !entry.dramaId.isEmpty else { return }
        var entry = entry
        entry.normalizeLegacySource()
        entry.normalizePlatform()
        entry.hasPlaybackRecord = true
        clearTombstones(for: entry)
        let old = entries.first { $0.dramaId == entry.dramaId }
        if sharedCounterparts(entry).contains(
            where: { $0.favorite }) {
            entry.favorite = true
        }
        if let old {
            if old.favorite { entry.favorite = true }
            if entry.favoriteUpdatedAt == nil {
                entry.favoriteUpdatedAt = old.favoriteUpdatedAt
            }
            if entry.videoId.isEmpty { entry.videoId = old.videoId }
            entry.ownSynced = entry.ownSynced || old.ownSynced
            entry.ownSyncedAt = [entry.ownSyncedAt,
                                 old.ownSyncedAt]
                .compactMap { $0 }.max()
            entry.furthestEpisodeIndex = old.furthestEpisodeIndex
            entry.furthestPosition = old.furthestPosition
            if entry.totalEpisodes <= 0 {
                entry.totalEpisodes = old.totalEpisodes
            }
        }
        // 最远进度：实际连续看约 30 秒才推进。
        // 采样间隔内位置前进 0–间隔*4+2 秒算真看
        // （倍速上限内），跳跃/回退/切集不累计
        let now = Date()
        var segment = 0.0
        if let sample = watchSample,
           sample.dramaId == entry.dramaId,
           sample.episodeIndex == entry.episodeIndex {
            let elapsed = now.timeIntervalSince(sample.at)
            let delta = entry.position - sample.position
            if elapsed > 0, elapsed < 30,
               delta > 0, delta <= elapsed * 4 + 2 {
                segment = sample.segment + delta
            }
        }
        watchSample = (
            entry.dramaId, entry.episodeIndex,
            entry.position, now, segment)
        if segment >= 30 {
            // 本段已真看满 30 秒：最远跟随当前
            // （只进不退，集号优先比位置）
            if entry.episodeIndex > entry.furthestEpisodeIndex
                || (entry.episodeIndex
                        == entry.furthestEpisodeIndex
                    && entry.position > entry.furthestPosition) {
                entry.furthestEpisodeIndex = entry.episodeIndex
                entry.furthestPosition = entry.position
            }
        }
        // 本地观看进总账本队列（182）：打总账本
        // 时间，官方旧记录不盖本地新进度/收藏
        if !OwnAccountStore.shared.state.username.isEmpty {
            entry.ownSynced = true
            entry.ownSyncedAt = max(
                entry.ownSyncedAt ?? .distantPast,
                entry.updatedAt)
        }
        var next = entries.filter { $0.dramaId != entry.dramaId }
        next.insert(entry, at: 0)
        entries = Array(next.prefix(Self.limit))
        save()
        if !entry.source.isEmpty {
            onRecord?(entry, immediate)
        }
    }

    /// 截断口径（2.2.22 A1/A2）：总量超上限时，
    /// `protected` 里的条目（本地独有 / 新收藏）优先
    /// 保留，其余按 updatedAt 倒序取满；protected 本
    /// 身超上限时只留最新的上限条。旧版先全量排序再
    /// prefix(limit)，模块一次返回 491 条就把本地独
    /// 有历史全挤掉（2.2.20 同步丢数据根因）。
    private static func capped(
        _ entries: [StationHistoryEntry],
        protectedIds: Set<String>,
        floorIds: Set<String> = []
    ) -> [StationHistoryEntry] {
        let sorted = entries.sorted { $0.updatedAt > $1.updatedAt }
        guard sorted.count > limit else { return sorted }
        // 保底（每源同步条目最新若干）先留，再留
        // 受保护（本地独有/新收藏），余下按新旧
        // 取满；三段去重不重叠计数
        var keptIds = Set<String>()
        var kept: [StationHistoryEntry] = []
        for tier in [floorIds, protectedIds] {
            for entry in sorted
            where tier.contains(entry.dramaId)
                && keptIds.insert(entry.dramaId).inserted {
                kept.append(entry)
                if kept.count >= limit { break }
            }
            if kept.count >= limit { break }
        }
        if kept.count < limit {
            for entry in sorted
            where !keptIds.contains(entry.dramaId) {
                kept.append(entry)
                if kept.count >= limit { break }
            }
        }
        return kept.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 模块历史同步合并（修复轮 35）：把模块经 account
    /// 通道返回的历史条目并入本地——同 dramaId 以同步
    /// 条目为准，本地独有的条目不动、不删；合并后按
    /// 更新时间倒序、总量仍受 limit 约束，一次落盘。
    /// 同步条目允许零进度（账号侧只有剧目级记录时仍
    /// 是有效历史），故不走 record() 的进度门槛。
    /// 收藏合并（2.2.20）：模块明确给了 favorite 才
    /// 以模块为准（true 置收藏，false 取消）；没给
    /// 时保留本机旧条目的收藏标记。返回（并入条数，
    /// 其中模块明确标收藏的条数）
    @discardableResult
    func mergeSynced(
        _ synced: [StationHistoryEntry],
        fromOwnAccount: Bool = false
    ) -> (merged: Int, favorites: Int) {
        let result = mergeSyncedDetailed(
            synced, fromOwnAccount: fromOwnAccount)
        return (result.merged, result.favorites)
    }

    /// 同 mergeSynced，另回实际并入的 dramaId
    /// （182 官方对账后把变化条目进绿果总账本）
    @discardableResult
    func mergeSyncedDetailed(
        _ synced: [StationHistoryEntry],
        fromOwnAccount: Bool = false
    ) -> (merged: Int, favorites: Int, mergedIds: [String]) {
        var merged = 0
        var favoriteCount = 0
        // 线性合并（批次 C）：原先每条同步记录都对 next
        // 做 first + removeAll 全表扫描，491 条同步即
        // O(n²) 且在主线程。现先按 dramaId 建索引、同步
        // 条目同 id 只留最后一条（与原 removeAll+append
        // 的「后到赢」一致），再拼 本地独有 + 同步 两段；
        // 最终顺序由 capped 按 updatedAt 倒序决定
        let oldById = Dictionary(
            entries.map { ($0.dramaId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var syncedById: [String: StationHistoryEntry] = [:]
        var syncedOrder: [String] = []
        // 本机墓碑（182）：官方/远端旧记录不许
        // 复活本机已删条目，记录新于墓碑才复活
        let tombstoneAccount =
            OwnAccountStore.shared.state.username
        let tombstones = Dictionary(
            OwnSyncState.load(dataDirectory: dataDirectory)
                .tombstones
                .filter {
                    $0.account.isEmpty
                        || $0.account == tombstoneAccount
                }
                .map {
                    (ModuleManifest.canonicalDramaId(
                        $0.dramaId), $0.deletedAt)
                },
            uniquingKeysWith: { first, _ in first })
        for var entry in synced {
            guard !entry.dramaId.isEmpty else { continue }
            entry.normalizeLegacySource()
            entry.normalizeSourceId()
            entry.normalizePlatform()
            if fromOwnAccount {
                entry.ownSynced = true
                entry.ownSyncedAt = [
                    entry.ownSyncedAt, entry.updatedAt,
                    oldById[entry.dramaId]?.ownSyncedAt,
                ].compactMap { $0 }.max()
            }
            let old = oldById[entry.dramaId]
            if let deletedAt = tombstones[entry.dramaId],
               max(entry.updatedAt,
                   old?.updatedAt
                       ?? Date(timeIntervalSince1970: 0))
                   <= deletedAt {
                continue
            }
            // 本地更新的进度不被旧同步覆盖（进度取
            // 新，与安卓同口径）；同步条目没给时间
            // （epoch 0）时不判新旧，照常并入但保留
            // 本机旧时间
            if let old,
               entry.updatedAt.timeIntervalSince1970 > 0,
               old.updatedAt > entry.updatedAt {
                // 观看以新者为准，但收藏/最远进度
                // 各自判（182）：旧观看记录带来的
                // 更新收藏标记/更远进度不丢；绿果
                // 总账本已同步且不旧于该记录时收藏
                // 不被官方盖（总账本最高）
                var filled = old
                if entry.favoriteFromModule,
                   entry.favorite != old.favorite,
                   entry.updatedAt > (old.favoriteUpdatedAt
                       ?? .distantPast),
                   !(old.ownSynced
                       && entry.updatedAt
                           <= (old.ownSyncedAt
                               ?? old.updatedAt)) {
                    filled.favorite = entry.favorite
                    filled.favoriteUpdatedAt = entry.updatedAt
                }
                if entry.furthestEpisodeIndex
                        > filled.furthestEpisodeIndex
                    || (entry.furthestEpisodeIndex
                            == filled.furthestEpisodeIndex
                        && entry.furthestPosition
                            > filled.furthestPosition) {
                    filled.furthestEpisodeIndex =
                        entry.furthestEpisodeIndex
                    filled.furthestPosition =
                        entry.furthestPosition
                }
                if filled.favorite != old.favorite
                    || filled.furthestEpisodeIndex
                        != old.furthestEpisodeIndex
                    || filled.furthestPosition
                        != old.furthestPosition {
                    if syncedById[filled.dramaId] == nil {
                        syncedOrder.append(filled.dramaId)
                        merged += 1
                        if filled.favorite {
                            favoriteCount += 1
                        }
                    }
                    syncedById[filled.dramaId] = filled
                }
                continue
            }
            // 冲突自有账号优先（159）：自有已同步
            // 条目不被源官方同步覆盖观看/收藏，
            // 只补缺失的标题/封面/总集数/videoId
            if let old, old.ownSynced, !fromOwnAccount,
               entry.updatedAt
                   <= (old.ownSyncedAt ?? old.updatedAt) {
                var filled = old
                if filled.title.isEmpty { filled.title = entry.title }
                if filled.coverURL.isEmpty {
                    filled.coverURL = entry.coverURL
                }
                if filled.totalEpisodes <= 0 {
                    filled.totalEpisodes = entry.totalEpisodes
                }
                if filled.videoId.isEmpty {
                    filled.videoId = entry.videoId
                }
                // 进度只前进不受总账本闩锁挡（182）
                if entry.furthestEpisodeIndex
                        > filled.furthestEpisodeIndex
                    || (entry.furthestEpisodeIndex
                            == filled.furthestEpisodeIndex
                        && entry.furthestPosition
                            > filled.furthestPosition) {
                    filled.furthestEpisodeIndex =
                        entry.furthestEpisodeIndex
                    filled.furthestPosition =
                        entry.furthestPosition
                }
                if filled.title != old.title
                    || filled.coverURL != old.coverURL
                    || filled.totalEpisodes != old.totalEpisodes
                    || filled.videoId != old.videoId
                    || filled.furthestEpisodeIndex
                        != old.furthestEpisodeIndex
                    || filled.furthestPosition
                        != old.furthestPosition {
                    if syncedById[filled.dramaId] == nil {
                        syncedOrder.append(filled.dramaId)
                        merged += 1
                    }
                    syncedById[filled.dramaId] = filled
                }
                continue
            }
            // 远程字段为空/零时保留本地旧值：只收藏
            // 未看过的零进度条目不冲掉本地进度/标题/
            // 封面/总集数（与安卓同口径）
            if let old {
                if entry.title.isEmpty { entry.title = old.title }
                if entry.coverURL.isEmpty {
                    entry.coverURL = old.coverURL
                }
                if entry.videoId.isEmpty {
                    entry.videoId = old.videoId
                }
                if entry.totalEpisodes <= 0 {
                    entry.totalEpisodes = old.totalEpisodes
                }
                if entry.position <= 0 {
                    entry.position = old.position
                }
                if entry.duration <= 0 {
                    entry.duration = old.duration
                }
                if entry.episodeLabel.isEmpty {
                    entry.episodeLabel = old.episodeLabel
                    entry.episodeIndex = old.episodeIndex
                }
                if entry.updatedAt.timeIntervalSince1970 <= 0 {
                    entry.updatedAt = old.updatedAt
                }
                if !entry.favoriteFromModule {
                    entry.favorite = old.favorite
                    entry.favoriteUpdatedAt =
                        old.favoriteUpdatedAt
                } else if entry.updatedAt
                    > (old.favoriteUpdatedAt ?? .distantPast) {
                    entry.favoriteUpdatedAt = entry.updatedAt
                } else {
                    // 总账本收藏更新（182）：官方旧
                    // 收藏标记不许复活已取消收藏
                    entry.favorite = old.favorite
                    entry.favoriteUpdatedAt =
                        old.favoriteUpdatedAt
                }
                entry.ownSynced = entry.ownSynced || old.ownSynced
                entry.ownSyncedAt = [entry.ownSyncedAt,
                                     old.ownSyncedAt]
                    .compactMap { $0 }.max()
                // 最远进度只进不退（跨设备取更远）
                if old.furthestEpisodeIndex
                        > entry.furthestEpisodeIndex
                    || (old.furthestEpisodeIndex
                            == entry.furthestEpisodeIndex
                        && old.furthestPosition
                            > entry.furthestPosition) {
                    entry.furthestEpisodeIndex =
                        old.furthestEpisodeIndex
                    entry.furthestPosition = old.furthestPosition
                }
                entry.hasPlaybackRecord =
                    entry.hasPlaybackRecord
                    || old.hasPlaybackRecord
                // 时间相同且关键字段一致视为无变化跳
                // 过：重复同步不置顶、计数不虚高（幂等）
                if entry.updatedAt == old.updatedAt,
                   entry.episodeIndex == old.episodeIndex,
                   entry.position == old.position,
                   entry.duration == old.duration,
                   entry.favorite == old.favorite,
                   entry.title == old.title {
                    continue
                }
            }
            guard !entry.title.isEmpty else { continue }
            if syncedById[entry.dramaId] == nil {
                syncedOrder.append(entry.dramaId)
                merged += 1
                if entry.favoriteFromModule && entry.favorite {
                    favoriteCount += 1
                }
            }
            syncedById[entry.dramaId] = entry
        }
        let mergedIds = Set(syncedOrder)
        var next = entries.filter { !mergedIds.contains($0.dramaId) }
        next += syncedOrder.compactMap { syncedById[$0] }
        guard merged > 0 else { return (0, 0, []) }
        // 截断修复（2.2.22 A1）：本地独有条目（本次
        // 同步 payload 里没有的 dramaId）永不被截断；
        // 上限只截同步进来的条目。截断发生时前后
        // 各落一行日记，让日记能验证保留/截掉数。
        let localOnlyCount = next.filter { !mergedIds.contains($0.dramaId) }.count
        let syncedCount = next.count - localOnlyCount
        if next.count > Self.limit {
            DiaryStore.shared.add(
                "历史合并截断前：本地独有 \(localOnlyCount) 条、同步条目 \(syncedCount) 条，共计 \(next.count) 条（上限 \(Self.limit)）"
            )
        }
        let protectedIds = Set(
            next.lazy.map { $0.dramaId }.filter { !mergedIds.contains($0) }
        )
        // 每源保底：本次同步条目按源各留最新 300
        // 条不被截断（多源共用上限时单源同步不
        // 把另一源刚同步的挤光）
        var floorIds = Set<String>()
        var bySource: [String: [StationHistoryEntry]] = [:]
        for entry in next where mergedIds.contains(entry.dramaId) {
            bySource[entry.source + "/" + entry.platform,
                     default: []].append(entry)
        }
        for group in bySource.values {
            for entry in group
                .sorted(by: { $0.updatedAt > $1.updatedAt })
                .prefix(300) {
                floorIds.insert(entry.dramaId)
            }
        }
        entries = Self.capped(
            next, protectedIds: protectedIds,
            floorIds: floorIds)
        if next.count > Self.limit {
            let keptLocal = entries.filter { !mergedIds.contains($0.dramaId) }.count
            let keptSynced = entries.count - keptLocal
            DiaryStore.shared.add(
                "历史合并截断后：保留本地独有 \(keptLocal) 条、保留同步条目 \(keptSynced) 条（上限 \(Self.limit)，截掉 \(next.count - entries.count) 条）"
            )
        }
        save()
        return (merged, favoriteCount, syncedOrder)
    }

    /// 收藏开关（修复轮 27）：条目不存在时无操作（收
    /// 藏建立在历史之上，没有历史就没有可收藏的条目）
    func setFavorite(dramaId: String, favorite: Bool) {
        setFavoriteOne(dramaId: dramaId, favorite: favorite)
        // build262 收藏/取消跨勾选源传播：同键条目
        // 逐条同步标记与收藏墓碑，合并显示不自相
        // 矛盾；未勾选源条目不动
        guard let entry = entry(forDramaId: dramaId)
        else { return }
        for peer in sharedCounterparts(entry)
        where peer.dramaId != entry.dramaId {
            setFavoriteOne(
                dramaId: peer.dramaId, favorite: favorite)
        }
    }

    private func setFavoriteOne(
        dramaId: String, favorite: Bool
    ) {
        let dramaId = ModuleManifest
            .canonicalDramaId(dramaId)
        guard let index = entries.firstIndex(where: { $0.dramaId == dramaId })
        else { return }
        entries[index].normalizePlatform()
        entries[index].favorite = favorite
        // 收藏/取消收藏是写操作（2.2.22 C1）：时间戳
        // 更新为现在，否则双向合并时新旧判错（旧时间
        // 的收藏改动会被模块的旧条目盖掉）。收藏独立
        // 时间戳同步更新（绿果账号按它判收藏新旧）
        entries[index].updatedAt = Date()
        entries[index].favoriteUpdatedAt = entries[index].updatedAt
        if !OwnAccountStore.shared.state.username.isEmpty {
            entries[index].ownSynced = true
            entries[index].ownSyncedAt =
                entries[index].updatedAt
        }
        save()
        onFavoriteChange?(entries[index])
    }

    /// 收藏一部还没看过的剧（修复轮 27）：详情页星标
    /// 在无历史条目时用它建条（只带剧目信息、无进
    /// 度），已有条目则只改标记
    func favoriteEntry(_ entry: StationHistoryEntry) {
        if entries.contains(where: { $0.dramaId == entry.dramaId }) {
            setFavorite(dramaId: entry.dramaId, favorite: true)
            return
        }
        var entry = entry
        entry.normalizeLegacySource()
        entry.normalizeSourceId()
        entry.normalizePlatform()
        clearTombstones(for: entry)
        entry.favorite = true
        entry.favoriteUpdatedAt = Date()
        // 新收藏的条目受保护（2.2.22 A2）：截断只挤
        // 掉最旧的非保护条目，不许把新收藏本身挤掉
        entries.insert(entry, at: 0)
        entries = Self.capped(entries, protectedIds: [entry.dramaId])
        save()
        onFavoriteChange?(entry)
    }

    func remove(dramaId: String) {
        removeMany(dramaIds: [dramaId])
    }

    /// 批量删除：一次落盘 + 一次墓碑落盘，不逐
    /// 条 remove 反复 save。recordTombstone=false
    /// 供自有同步应用远端墓碑时用（不把墓碑时
    /// 间刷新成现在，防误杀他设备的新编辑）
    func removeMany(
        dramaIds: Set<String>,
        recordTombstone: Bool = true
    ) {
        guard !dramaIds.isEmpty else { return }
        // build262 删除合并条目=删同键全部勾选源
        // 原始条目，逐条墓碑跨源传播；未勾选源
        // 同名条目保留。远端墓碑（recordTombstone
        // =false）同此展开，防换源复活
        var expanded = Set(dramaIds.map {
            ModuleManifest.canonicalDramaId($0)
        })
        for dramaId in Array(expanded) {
            guard let entry = entry(forDramaId: dramaId)
            else { continue }
            for peer in sharedCounterparts(entry) {
                expanded.insert(peer.dramaId)
            }
        }
        let dramaIds = expanded
        entries.removeAll { dramaIds.contains($0.dramaId) }
        save()
        if recordTombstone {
            OwnSyncCoordinator.shared.noteDeleted(
                dramaIds: Array(dramaIds),
                dataDirectory: dataDirectory)
            onDelete?(Array(dramaIds))
        }
    }

    /// 应用远端收藏标记（绿果账号同步）：按收藏
    /// 独立时间戳判新旧，不动观看进度与 updatedAt
    /// （整条 LWW 会让继续看复活已取消的收藏）。
    /// 条目不存在且收藏=true 时用 template 建零进
    /// 度收藏条目；取消且不存在时无操作。返回是否
    /// 实际改变。
    @discardableResult
    func applySyncedFavorite(
        dramaId: String, favorite: Bool, at date: Date,
        template: StationHistoryEntry?,
        propagateShared: Bool = true
    ) -> Bool {
        // build262 远端取消收藏跨勾选源传播：同键
        // 共用源条目按同一收藏时间戳逐条应用
        // （各自新旧守门，更新的本地收藏不被旧
        // 墓碑误杀），防换源复活
        defer {
            if propagateShared, !favorite,
               let entry = entry(forDramaId: dramaId) {
                for peer in sharedCounterparts(entry)
                where peer.dramaId != entry.dramaId {
                    _ = applySyncedFavorite(
                        dramaId: peer.dramaId,
                        favorite: false, at: date,
                        template: nil, propagateShared: false)
                }
            }
        }
        if let index = entries.firstIndex(
            where: { $0.dramaId == dramaId }) {
            let known = entries[index].favoriteUpdatedAt
                ?? entries[index].updatedAt
            // 新者为准，同刻取消胜（182 防复活）
            guard date > known
                    || (date == known && !favorite
                        && entries[index].favorite)
            else { return false }
            let changed = entries[index].favorite != favorite
            entries[index].favorite = favorite
            entries[index].favoriteUpdatedAt = date
            entries[index].ownSynced = true
            entries[index].ownSyncedAt = max(
                entries[index].ownSyncedAt ?? .distantPast,
                date)
            save()
            return changed
        }
        guard favorite, var entry = template else { return false }
        entry.normalizeSourceId()
        entry.normalizePlatform()
        entry.ownSynced = true
        entry.ownSyncedAt = date
        entry.favorite = true
        entry.favoriteUpdatedAt = date
        entry.updatedAt = date
        entries.insert(entry, at: 0)
        entries = Self.capped(entries, protectedIds: [dramaId])
        save()
        return true
    }

    /// 应用远端最远进度（自有同步 progress 记录）：
    /// 只进不退，不动最后观看（继续播放）与时间
    func applyFurthest(
        dramaId: String, episodeIndex: Int, position: Double,
        template: StationHistoryEntry?
    ) {
        if let index = entries.firstIndex(
            where: { $0.dramaId == dramaId }) {
            let old = entries[index]
            guard episodeIndex > old.furthestEpisodeIndex
                || (episodeIndex == old.furthestEpisodeIndex
                    && position > old.furthestPosition)
            else { return }
            entries[index].furthestEpisodeIndex = episodeIndex
            entries[index].furthestPosition = position
            entries[index].ownSynced = true
            entries[index].ownSyncedAt = max(
                entries[index].ownSyncedAt ?? .distantPast,
                template?.updatedAt ?? Date())
            save()
            return
        }
        guard var entry = template else { return }
        entry.normalizeSourceId()
        entry.normalizePlatform()
        entry.furthestEpisodeIndex = episodeIndex
        entry.furthestPosition = position
        entry.episodeIndex = episodeIndex
        entry.position = position
        entry.hasPlaybackRecord = true
        entry.ownSynced = true
        entry.ownSyncedAt = entry.updatedAt
        entries.insert(entry, at: 0)
        entries = Self.capped(entries, protectedIds: [dramaId])
        save()
    }

    /// 绿果账号推送成功后给旧条目补收藏时间戳
    /// （favoriteUpdatedAt 为 nil 的存量条目以其
    /// updatedAt 固化，之后取消收藏能正确判新旧）
    func noteFavoriteSynced(dramaIds: Set<String>) {
        var changed = false
        for index in entries.indices
        where dramaIds.contains(entries[index].dramaId)
            && entries[index].favoriteUpdatedAt == nil {
            entries[index].favoriteUpdatedAt = entries[index].updatedAt
            changed = true
        }
        if changed { save() }
    }

    // 一键清空已删除（182 用户定）：历史/收藏
    // 只支持单个/多选逐条删除逐条墓碑，不留
    // 按源/平台整批清空入口防误删整表

    /// 落盘串行队列（首页卡顿修复）：record 每 5 秒
    /// 一次，旧版主线程同步全量序列化（1000 条）+
    /// 读旧文件比对 + 拷 .bak + 原子写，播放中每
    /// 5 秒卡一帧。快照（COW 数组拷贝）后投后台
    /// 串行写，顺序不乱；合并/清空等结构变更同走
    /// 此路，至多晚毫秒级落盘
    private let saveQueue = DispatchQueue(
        label: "com.lvguo.video.history-save", qos: .utility
    )

    private func save() {
        for index in entries.indices {
            entries[index].normalizePlatform()
        }
        let snapshot = entries
        let file = file
        saveQueue.async {
            AppData.writeJSON(
                snapshot.map { $0.toJSON() }, to: file
            )
        }
    }
}

/// 同步历史共享入口（双端一致）：「我的」页当前源与
/// 资源页共用同一条逻辑；同步按钮只认 history 能
/// 力（只有绿果/抖音显示，其他源隐藏），无能力时
/// 本入口只作兜底回落本机；有历史能力的源先
/// pullSession 接回会话，再拉云端合并去重（进度取
/// 新、本地独有保留），合并后把本机该源全量回推；
/// 404 / 模块未实现 history 回落本机同步并说明，
/// 登录态不作废；其余错误原样展示
@MainActor
enum HistorySyncRunner {
    /// 按模块单飞 + 失败退避：同模块并发同步
    /// 只跑一轮；失败后非手动触发在退避窗内
    /// 直接回落，不连环打源账号接口。手动同步
    /// （manual=true）可绕退避，但不绕单飞
    private static var inFlight: Set<String> = []
    private static var lastFailureAt: [String: Date] = [:]
    private static var failureCount: [String: Int] = [:]

    private static func noteFailure(_ moduleId: String) {
        lastFailureAt[moduleId] = Date()
        failureCount[moduleId] =
            (failureCount[moduleId] ?? 0) + 1
    }

    private static func noteSuccess(_ moduleId: String) {
        lastFailureAt[moduleId] = nil
        failureCount[moduleId] = nil
    }

    static func run(
        module: InstalledModule,
        provider: ModuleProvider?,
        historyStore: HistoryStore,
        manual: Bool = false,
        accountId: String = "",
        accountName: String = ""
    ) async -> String {
        // 单账号源 accountId 归一本家（193）：
        // 资源页整源同步没带槽位时也按单槽走，
        // 历史/收藏条目平台归属不丢
        var accountId = accountId
        var accountName = accountName
        if accountId.isEmpty,
           let slot = module.manifest?
               .singleAccountSlot {
            accountId = slot.id
            if accountName.isEmpty {
                accountName = slot.name
            }
        }
        // 共存防重复打官方（193）：多账号源的
        // 某平台已有单源装好时，该平台官方
        // 历史只走单源一份，triple 跳过不双打
        if let manifest = module.manifest,
           manifest.hasMultiAccount,
           !accountId.isEmpty,
           ModuleManifest.canonicalModuleId(
               source: module.id, platform: accountId)
               != module.id {
            return "「\(accountName.isEmpty ? module.name : accountName)」已由单源同步，本源跳过避免重复请求。"
        }
        // 多账号按平台单飞/退避：三平台互不挡
        let runKey = accountId.isEmpty
            ? module.id : module.id + "/" + accountId
        let displayName = accountName.isEmpty
            ? module.name : accountName
        if inFlight.contains(runKey) {
            return "「\(module.name)」历史同步进行中，请稍候。"
        }
        if !manual,
           let last = lastFailureAt[runKey] {
            let count = failureCount[runKey] ?? 1
            let delay = min(
                600.0, 30.0 * pow(2.0, Double(count - 1)))
            if Date().timeIntervalSince(last) < delay {
                DiaryStore.shared.add(
                    "历史同步退避中：模块 \(module.id)（上次失败后 \(Int(delay)) 秒内非手动不重试）")
                return "上次同步失败，稍后再试。"
            }
        }
        inFlight.insert(runKey)
        defer { inFlight.remove(runKey) }
        let localCount = historyStore.entries
            .filter {
                $0.source == module.id
                    && (accountId.isEmpty
                        || $0.platform == accountId
                        || $0.sourceId.hasPrefix(
                            accountId + ":"))
            }.count
        func localFallback(_ reason: String) -> String {
            DiaryStore.shared.add(
                "历史同步回落本机：模块 \(module.id)"
                    + "（\(reason)）本机该源历史 \(localCount) 条"
            )
            return "已同步本机「\(displayName)」历史 "
                + "\(localCount) 条（\(reason)）"
        }
        // 门控（181 合并核验）：manifest 未知或
        // 未声明 history/对应槽位不打源接口，
        // 回落本机；多账号逐平台认声明槽位
        guard module.manifest?
                .canSyncHistory(accountId: accountId)
                == true else {
            return localFallback("该源无账号历史")
        }
        guard let provider else {
            return "模块「\(module.name)」当前不可用，无法同步。"
        }
        // 未登录先试 pullSession 接回会话（登录页验完
        // 码关页时会话还没到，点同步能接回来）
        if module.manifest?.supportsAccount == true {
            // 不 force 探活（181 防封扇出）：三平台
            // 同步旧版逐个 force 打 status，源
            // status 可能向平台探活。走缓存+单飞；
            // 登录关页 pullSession 已失效缓存，
            // 这里自然拿到新态；缓存说未登录才
            // pullSession 接回，不重复探
            let profile = await provider.accountProfile(
                force: false)
            let slotLoggedIn = accountId.isEmpty
                ? profile?.loggedIn == true
                : profile?.accounts.first {
                    $0.id == accountId
                }?.loggedIn == true
            if !slotLoggedIn {
                _ = await provider.pullSession(
                    payload: accountId.isEmpty
                        ? nil
                        : ["accountId": accountId,
                           "platform": accountId])
            }
        }
        do {
            let payload = try await provider
                .syncHistoryFlexible(accountId: accountId)
            let parsed = ModuleHistorySync.entries(
                from: payload, moduleId: module.id,
                accountId: accountId,
                accountSlotIds: module.manifest?
                    .accountSlots.map(\.id) ?? []
            )
            let detailed = historyStore
                .mergeSyncedDetailed(parsed)
            let merged = detailed.merged
            let favorites = detailed.favorites
            // 官方双向对账进总账本（182）：官方
            // 并入/更新的条目立即排队推绿果账号，
            // 总账本始终是最高汇总；断网走离线
            // 队列落盘，登录/回前台补推
            for dramaId in detailed.mergedIds {
                guard let local = historyStore
                    .entry(forDramaId: dramaId)
                else { continue }
                if local.hasPlaybackRecord {
                    OwnAccountStore.shared.pushEntry(local)
                }
                // 无收藏时间戳的未收藏条目不发收藏
                // 墓碑（182）：观看时间冒充取消
                // 时间会盖掉他设备真收藏
                if local.favorite
                    || local.favoriteUpdatedAt != nil {
                    OwnAccountStore.shared
                        .pushFavorite(local)
                }
            }
            // 官方收藏追加一拉（193）：声明
            // favorites 能力的源（爱奇艺）把
            // 官方收藏 favorite=true 合并进
            // 本机收藏；不支持的源 provider 内
            // 如实跳过不打接口。收藏条目零进度
            // 空壳不冲观看进度（mergeSynced
            // 既有口径），并入后推总账本
            var favoriteMerged = 0
            if let favPayload = await provider
                   .officialFavorites(
                       accountId: accountId) {
                let favEntries = ModuleHistorySync
                    .entries(
                        from: favPayload,
                        moduleId: module.id,
                        accountId: accountId,
                        accountSlotIds: module.manifest?
                            .accountSlots.map(\.id) ?? []
                    ).map { entry in
                        var entry = entry
                        entry.favorite = true
                        entry.favoriteFromModule = true
                        return entry
                    }
                let favDetailed = historyStore
                    .mergeSyncedDetailed(favEntries)
                favoriteMerged = favDetailed.merged
                for dramaId in favDetailed.mergedIds {
                    if let local = historyStore
                        .entry(forDramaId: dramaId),
                       local.favorite {
                        OwnAccountStore.shared
                            .pushFavorite(local)
                    }
                }
                if favoriteMerged > 0 {
                    DiaryStore.shared.add(
                        "官方收藏同步：模块 \(module.id) 并入 \(favoriteMerged) 条")
                }
            }
            noteSuccess(runKey)
            DiaryStore.shared.add(
                "历史同步：模块 \(module.id) 返回 \(parsed.count) 条、并入 \(merged) 条（其中收藏 \(favorites) 条）"
            )
            // 回推只推增量（日记 294：全量 300 条回推，
            // 模块限速写回必超 60 秒 accountEntry 超时
            // 报废实例）：云端已有且不旧于本机的不推，
            // 只推云端没有/本机更新的；云端返回 0 条时
            // 全推本机该源。推失败只记日记+文案说明，
            // 不改拉取结果
            let cloudById = Dictionary(
                parsed.map { ($0.dramaId, $0.updatedAt) },
                uniquingKeysWith: { first, _ in first }
            )
            // 日记325：本机独有884条一次全推，模块限速
            // 逐条写回必超时报废。每次只推最近30条，
            // 已推的下次进云端名单自然轮到更旧的
            let pushCandidates = historyStore.entries
                .filter {
                    $0.source == module.id
                        && (accountId.isEmpty
                            || $0.platform == accountId
                            || $0.sourceId.hasPrefix(
                                accountId + ":"))
                }
                .filter { entry in
                    guard let cloudAt = cloudById[entry.dramaId]
                    else { return true }
                    return entry.updatedAt > cloudAt
                }
                .sorted { $0.updatedAt > $1.updatedAt }
            let pushItems = pushCandidates.prefix(30)
                .map { $0.toSyncJSON() }
            if pushCandidates.count > pushItems.count {
                DiaryStore.shared.add(
                    "历史回推：待推 \(pushCandidates.count) 条，本次只推最近 \(pushItems.count) 条，余下下次同步继续")
            }
            var pushed: Int? = nil
            var pushFailed = false
            if !pushItems.isEmpty {
                if let accepted = await provider
                    .pushHistory(items: pushItems, accountId: accountId) {
                    pushed = accepted
                    DiaryStore.shared.add(
                        "历史回推：向模块 \(module.id) 推送 \(pushItems.count) 条（接受 \(accepted) 条）"
                    )
                } else {
                    pushFailed = true
                    DiaryStore.shared.add(
                        "历史回推失败：模块 \(module.id)（未实现或返回异常），拉取结果不受影响"
                    )
                }
            }
            if pushFailed {
                noteFailure(runKey)
                return "已同步 \(merged) 条观看历史，"
                    + "回推失败（下次同步重试）"
            }
            if merged > 0, let pushed {
                return "已同步 \(merged) 条观看历史，已回推 \(pushed)/\(pushItems.count) 条"
            }
            if merged > 0 {
                return "已同步 \(merged) 条观看历史"
            }
            if let pushed, pushed > 0 {
                return "没有新的观看历史，已回推 \(pushed)/\(pushItems.count) 条"
            }
            return "没有新的观看历史"
        } catch {
            let message = "\(error)"
            noteFailure(runKey)
            DiaryStore.shared.add(
                "历史同步失败：模块 \(module.id)（\(message)）"
            )
            // 404（账号历史接口暂不可用）/模块未实现
            // history（如抖音未声明 history 能力）回落
            // 本机同步，不算同步失败（安卓 322 同口径）
            if message.contains("404") {
                return localFallback("账号历史接口暂不可用")
            }
            if message.contains("未知")
                || message.contains("未实现")
                || message.contains("not implemented") {
                return localFallback("该源暂未提供云端历史")
            }
            return "同步历史失败：\(message)"
        }
    }
}

/// 播放上报防抖：同一时刻只保留最后一轮，5 秒内
/// 连写只推一轮（与安卓 scheduleHistoryPush 同口径）
@MainActor
final class HistoryPushDebouncer {
    static let shared = HistoryPushDebouncer()
    private var tasks: [String: Task<Void, Never>] = [:]

    func schedule(
        key: String = "",
        _ work: @escaping @MainActor () async -> Void
    ) {
        tasks[key]?.cancel()
        tasks[key] = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await work()
        }
    }
}
