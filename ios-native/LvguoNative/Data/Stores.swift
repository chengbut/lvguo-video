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
    // + .bak 拷贝 + 原子写，播放进度/历史/刮削逐部入库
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
                DiaryStore.shared.add(
                    "数据文件备份失败（\(url.lastPathComponent)）：\(error.localizedDescription)"
                )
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
        // 格式化器缓存复用（批次 C）：历史/片库整表解析时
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
    /// 只存偏好；令牌存 Keychain，绝不进本文件
    @Published var diaryUploadEnabled: Bool { didSet { save() } }
    /// 日记上报仓库（owner/repo 形式）：默认用户的
    /// 私有日记仓，可改指其他仓库
    @Published var diaryUploadRepo: String { didSet { save() } }
    @Published var boostSpeed: Double { didSet { save() } }
    /// 长按倍速开关（修复轮 20）：默认开；关掉后播放页
    /// 长按不再触发临时倍速（手势层以此开关守门，
    /// 其他手势不受影响）
    @Published var longPressBoostEnabled: Bool { didSet { save() } }
    /// 长按倍速区域模式（修复轮 26，用户定）：center
    /// 中央区域 / sides 两侧中间条，二选一
    @Published var boostZone: String { didSet { save() } }
    /// 长按倍速区域宽度占比（修复轮 26）：0.2–0.6；
    /// 中央模式 = 中央带宽占比，两侧模式 = 每侧条宽
    /// 占比；横屏中间切集区域同用此宽度
    @Published var boostZoneWidth: Double { didSet { save() } }
    @Published var videoFit: String { didSet { save() } }
    /// 播放内核偏好（修复轮 18）：auto / system /
    /// software，默认 auto。didSet 除落盘外同步引擎侧
    /// 镜像（KernelPreferenceStore），选核只经引擎读
    /// 镜像一处判断
    @Published var kernelPreference: String {
        didSet {
            save()
            if let value = KernelPreference(rawValue: kernelPreference) {
                KernelPreferenceStore.sync(value)
            }
        }
    }
    /// TMDB API Key 列表（2.3.2 多 Key 槽，刮削片库用）：
    /// 用户在「片库设置」里自填多个（themoviedb.org 免费
    /// 申请的 v3 Key），按顺序尝试；空 = 刮削只走
    /// Bangumi。只存本机设置文件，不外传
    @Published var tmdbApiKeys: [String] { didSet { save() } }

    /// 刮削用的 Key 列表（2.3.2）：仅用户自加的 Key，
    /// 按添加顺序、去重去空；无内置兜底
    var effectiveTmdbKeys: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for key in tmdbApiKeys {
            let trimmed = key.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
    /// 首页跟随的源类（修复轮 29 追加，用户定）：资源页
    /// 里不管文件源还是模块源点「设为当前」，最后设的
    /// 那类赢——首页跟随它呈现。"module" / "file"
    @Published var homeFollowKind: String { didSet { save() } }
    /// 每个模块在首页的展示方式（修复轮 29 追加）：
    /// moduleId → "feed"（推荐流，默认）/ "grid"（网格）；
    /// 在资源页该源下方的设置里改
    @Published var moduleHomeModes: [String: String] { didSet { save() } }
    /// 每个文件源在首页的展示方式（修复轮 29 追加）：
    /// sourceId → "grid"（片库网格，默认）/ "list"（文件列表）
    @Published var fileHomeModes: [String: String] { didSet { save() } }

    /// 模块首页展示方式读取（缺省推荐流）
    func moduleHomeMode(_ id: String) -> String {
        moduleHomeModes[id] == "grid" ? "grid" : "feed"
    }

    /// 文件源首页展示方式读取（缺省片库网格）
    func fileHomeMode(_ id: String) -> String {
        fileHomeModes[id] == "list" ? "list" : "grid"
    }
    /// 自动画中画默认开的一次性迁移标记（修复轮 13）：
    /// 随 save() 一起落盘；缺失时把 autoPictureInPicture
    /// 强制置 true 一次并写标记，之后以用户设置为准
    private var autoPipDefaultV2Applied: Bool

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
        // 修复轮 12 用户拍板：自动画中画默认开（仅键缺失时生效，已存设置不受影响）
        // 修复轮 13 一次性迁移：1.6 的「默认开」对从 1.5 覆盖
        // 安装、已存过 autoPictureInPicture=false 的用户不生效
        // （键已存在、走的不是缺省分支）——迁移标记缺失时
        // 强制置 true 一次并立即落盘写标记；标记在时以用户
        // 后来改的设置为准，不再干预
        let pipMigrationApplied = dict["autoPipDefaultV2Applied"] != nil
        autoPipDefaultV2Applied = pipMigrationApplied
        if pipMigrationApplied {
            autoPictureInPicture = dict["autoPictureInPicture"] == nil ? true : JSON.dictBool(dict["autoPictureInPicture"])
        } else {
            autoPictureInPicture = true
            autoPipDefaultV2Applied = true
        }
        // 后台播放总开关（2.2.4）：键缺失默认开，与
        // autoAdvance 等默认开偏好同一读法
        backgroundPlaybackEnabled = dict["backgroundPlaybackEnabled"] == nil
            ? true : JSON.dictBool(dict["backgroundPlaybackEnabled"])
        // 日记自动上报（2.2.6 线 3）：开关默认关；仓库
        // 缺失或空白时回落默认私有日记仓
        diaryUploadEnabled = JSON.dictBool(dict["diaryUploadEnabled"])
        let storedDiaryRepo = JSON.dictString(dict["diaryUploadRepo"])
            .trimmingCharacters(in: .whitespaces)
        diaryUploadRepo = storedDiaryRepo.isEmpty
            ? "chengbut/lvguo-diary" : storedDiaryRepo
        let storedBoost = (dict["boostSpeed"] as? NSNumber)?.doubleValue ?? 2.0
        boostSpeed = storedBoost > 0 ? storedBoost : 2.0
        longPressBoostEnabled = dict["longPressBoostEnabled"] == nil
            ? true : JSON.dictBool(dict["longPressBoostEnabled"])
        let storedZone = JSON.dictString(dict["boostZone"])
        boostZone = storedZone == "sides" ? "sides" : "center"
        let storedZoneWidth = (dict["boostZoneWidth"] as? NSNumber)?.doubleValue ?? 0.34
        boostZoneWidth = min(max(storedZoneWidth, 0.2), 0.6)
        let storedFit = JSON.dictString(dict["videoFit"])
        videoFit = VideoFitMode(rawValue: storedFit) != nil ? storedFit : VideoFitMode.auto.rawValue
        let storedKernel = JSON.dictString(dict["kernelPreference"])
        kernelPreference = KernelPreference(rawValue: storedKernel) != nil
            ? storedKernel : KernelPreference.auto.rawValue
        // 多 Key 槽（2.3.2）：读用户 Key 列表；旧单 Key
        // 非空则作为第一个并入、然后丢弃旧字段（下次
        // save() 起旧键不再落盘）
        var storedKeys = (dict["tmdbApiKeys"] as? [Any] ?? [])
            .compactMap { $0 as? String }
        let legacyKey = JSON.dictString(dict["tmdbApiKey"])
            .trimmingCharacters(in: .whitespaces)
        if !legacyKey.isEmpty, !storedKeys.contains(legacyKey) {
            storedKeys.insert(legacyKey, at: 0)
        }
        tmdbApiKeys = storedKeys
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        homeFollowKind = JSON.dictString(dict["homeFollowKind"]) == "file"
            ? "file" : "module"
        moduleHomeModes = dict["moduleHomeModes"] as? [String: String] ?? [:]
        fileHomeModes = dict["fileHomeModes"] as? [String: String] ?? [:]
        // 引擎侧镜像在 init 同步一次（didSet 在 init 里
        // 不触发）：引擎读到的偏好与设置页始终一致
        KernelPreferenceStore.sync(
            KernelPreference(rawValue: kernelPreference) ?? .auto
        )
        loading = false
        if !pipMigrationApplied {
            // 迁移结果（值 + 标记）立即落盘，保证「只强制一次」
            save()
        }
    }

    private func save() {
        guard !loading else { return }
        AppData.writeJSON([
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
            "autoPipDefaultV2Applied": autoPipDefaultV2Applied,
            "boostSpeed": boostSpeed,
            "longPressBoostEnabled": longPressBoostEnabled,
            "boostZone": boostZone,
            "boostZoneWidth": boostZoneWidth,
            "videoFit": videoFit,
            "kernelPreference": kernelPreference,
            "tmdbApiKeys": tmdbApiKeys,
            "homeFollowKind": homeFollowKind,
            "moduleHomeModes": moduleHomeModes,
            "fileHomeModes": fileHomeModes,
        ], to: file)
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
    /// 返回目标集在 chapters 中的下标；chapters 为空返回 nil。
    /// 集号取 ChapterItem.episodeLabel 的整数值（对应 Go 的
    /// Chapter.currentEpisode / Flutter 的 episode.number），
    /// 非数字标签（如「番外」）不参与匹配，与 Flutter 一致。
    static func chapterIndex(
        chapters: [ChapterItem], episodeNumber: Int, finished: Bool
    ) -> Int? {
        guard !chapters.isEmpty else { return nil }
        var foundCurrent: Int?
        for (index, chapter) in chapters.enumerated() {
            let label = chapter.episodeLabel.trimmingCharacters(in: .whitespaces)
            guard let number = Int(label) else { continue }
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
    /// 同步来的收藏标记是否由模块明确给出（2.2.20）：
    /// 瞬态标记，不进 toJSON/fromJSON、不落盘——合
    /// 并时模块给了才以模块为准，没给保留本机旧标记
    var favoriteFromModule: Bool = false

    var id: String { dramaId }
    var finished: Bool { duration > 1 && position >= duration - 1 }
    /// 集号（修复轮 32 收敛）：标签能转数字就用标签，
    /// 否则按 0 基下标 +1——原先同一表达式在历史/详情/
    /// 推荐流四处各抄一份，统一收回条目本体
    var episodeNumber: Int { Int(episodeLabel) ?? episodeIndex + 1 }

    func toJSON() -> [String: Any] {
        [
            "dramaId": dramaId,
            "source": source,
            "sourceId": sourceId,
            "title": title,
            "coverURL": coverURL,
            "totalEpisodes": totalEpisodes,
            "episodeIndex": episodeIndex,
            "episodeLabel": episodeLabel,
            "position": position,
            "duration": duration,
            "updatedAt": AppData.isoString(updatedAt),
            "favorite": favorite,
        ]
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
            "sourceId": resolvedSourceId,
            "coverURL": coverURL,
            "totalEpisodes": totalEpisodes,
            "episodeLabel": episodeLabel,
            "episodeIndex": episodeNumber,
            "positionSeconds": position,
            "durationSeconds": duration,
            "updatedAt": AppData.isoString(updatedAt),
            "favorite": favorite,
        ]
    }

    static func fromJSON(_ dict: [String: Any]) -> StationHistoryEntry? {
        var entry = StationHistoryEntry()
        entry.dramaId = JSON.dictString(dict["dramaId"])
        guard !entry.dramaId.isEmpty else { return nil }
        entry.source = JSON.dictString(dict["source"])
        entry.sourceId = JSON.dictString(dict["sourceId"])
        entry.title = JSON.dictString(dict["title"])
        entry.coverURL = JSON.dictString(dict["coverURL"])
        entry.totalEpisodes = JSON.dictInt(dict["totalEpisodes"])
        entry.episodeIndex = JSON.dictInt(dict["episodeIndex"])
        entry.episodeLabel = JSON.dictString(dict["episodeLabel"])
        entry.position = (dict["position"] as? NSNumber)?.doubleValue ?? 0
        entry.duration = (dict["duration"] as? NSNumber)?.doubleValue ?? 0
        entry.favorite = JSON.dictBool(dict["favorite"])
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

    var dramaItem: DramaItem {
        DramaItem(
            id: dramaId,
            source: source,
            sourceId: resolvedSourceId,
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
        from payload: Any?, moduleId: String
    ) -> [StationHistoryEntry] {
        guard let rows = payload as? [Any] else { return [] }
        var result: [StationHistoryEntry] = []
        for case let dict as [String: Any] in rows {
            let title = JSON.dictString(dict["title"])
            guard !title.isEmpty else { continue }
            var entry = StationHistoryEntry()
            entry.source = moduleId
            entry.title = title
            var sourceId = JSON.dictString(dict["sourceId"])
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
            if sourceId.isEmpty { sourceId = "title:" + title }
            entry.sourceId = sourceId
            entry.dramaId = "\(moduleId):\(sourceId)"
            let cover = JSON.dictString(dict["coverURL"])
            entry.coverURL = cover.isEmpty
                ? JSON.dictString(dict["cover"]) : cover
            entry.totalEpisodes = JSON.dictInt(dict["totalEpisodes"])
            let label = JSON.dictString(dict["episodeLabel"])
            let number = JSON.dictInt(dict["episodeIndex"])
            if !label.isEmpty {
                entry.episodeLabel = label
                entry.episodeIndex = max(
                    (Int(label) ?? number) - 1, 0
                )
            } else if number > 0 {
                entry.episodeLabel = "\(number)"
                entry.episodeIndex = number - 1
            }
            entry.position = doubleValue(
                dict["positionSeconds"] ?? dict["position"]
            )
            entry.duration = doubleValue(
                dict["durationSeconds"] ?? dict["duration"]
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
            entry.updatedAt = Self.syncedDate(item: dict) ?? Date()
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
        (value as? NSNumber)?.doubleValue ?? 0
    }
}

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var entries: [StationHistoryEntry] = []

    private let file: URL
    static let limit = 300

    init(dataDirectory: URL) {
        file = dataDirectory.appendingPathComponent("history.json")
        if let rows = AppData.readJSON(file) as? [Any] {
            entries = rows
                .compactMap { ($0 as? [String: Any]).flatMap(StationHistoryEntry.fromJSON) }
                .sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func entry(forDramaId dramaId: String) -> StationHistoryEntry? {
        entries.first { $0.dramaId == dramaId }
    }

    func record(_ entry: StationHistoryEntry) {
        guard entry.position >= 0.1 || entry.duration > 0 else { return }
        var entry = entry
        // 收藏保留（修复轮 27）：进度回写整条替换时，
        // 收藏标记从旧条目继承，不许被新条目冲掉
        if let old = entries.first(where: { $0.dramaId == entry.dramaId }),
           old.favorite {
            entry.favorite = true
        }
        var next = entries.filter { $0.dramaId != entry.dramaId }
        next.insert(entry, at: 0)
        entries = Array(next.prefix(Self.limit))
        save()
    }

    /// 截断口径（2.2.22 A1/A2）：总量超上限时，
    /// `protected` 里的条目（本地独有 / 新收藏）优先
    /// 保留，其余按 updatedAt 倒序取满；protected 本
    /// 身超上限时只留最新的上限条。旧版先全量排序再
    /// prefix(limit)，模块一次返回 491 条就把本地独
    /// 有历史全挤掉（2.2.20 同步丢数据根因）。
    private static func capped(
        _ entries: [StationHistoryEntry],
        protectedIds: Set<String>
    ) -> [StationHistoryEntry] {
        let sorted = entries.sorted { $0.updatedAt > $1.updatedAt }
        guard sorted.count > limit else { return sorted }
        let keptProtected = sorted.filter { protectedIds.contains($0.dramaId) }
        let rest = sorted.filter { !protectedIds.contains($0.dramaId) }
        let kept = Array(keptProtected.prefix(limit))
        let keptRest = Array(rest.prefix(max(limit - kept.count, 0)))
        return (kept + keptRest).sorted { $0.updatedAt > $1.updatedAt }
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
    func mergeSynced(_ synced: [StationHistoryEntry]) -> (merged: Int, favorites: Int) {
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
        for var entry in synced {
            guard !entry.dramaId.isEmpty, !entry.title.isEmpty
            else { continue }
            entry.normalizeSourceId()
            if let old = oldById[entry.dramaId],
               !entry.favoriteFromModule {
                entry.favorite = old.favorite
            }
            if entry.favoriteFromModule && entry.favorite {
                favoriteCount += 1
            }
            if syncedById[entry.dramaId] == nil {
                syncedOrder.append(entry.dramaId)
            }
            syncedById[entry.dramaId] = entry
            merged += 1
        }
        let mergedIds = Set(syncedOrder)
        var next = entries.filter { !mergedIds.contains($0.dramaId) }
        next += syncedOrder.compactMap { syncedById[$0] }
        guard merged > 0 else { return (0, 0) }
        // 截断修复（2.2.22 A1）：本地独有条目（本次
        // 同步 payload 里没有的 dramaId）永不被截断；
        // 300 上限只截同步进来的条目。截断发生时前后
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
        entries = Self.capped(next, protectedIds: protectedIds)
        if next.count > Self.limit {
            let keptLocal = entries.filter { !mergedIds.contains($0.dramaId) }.count
            let keptSynced = entries.count - keptLocal
            DiaryStore.shared.add(
                "历史合并截断后：保留本地独有 \(keptLocal) 条、保留同步条目 \(keptSynced) 条（上限 \(Self.limit)，截掉 \(next.count - entries.count) 条）"
            )
        }
        save()
        return (merged, favoriteCount)
    }

    /// 收藏开关（修复轮 27）：条目不存在时无操作（收
    /// 藏建立在历史之上，没有历史就没有可收藏的条目）
    func setFavorite(dramaId: String, favorite: Bool) {
        guard let index = entries.firstIndex(where: { $0.dramaId == dramaId })
        else { return }
        entries[index].favorite = favorite
        // 收藏/取消收藏是写操作（2.2.22 C1）：时间戳
        // 更新为现在，否则双向合并时新旧判错（旧时间
        // 的收藏改动会被模块的旧条目盖掉）
        entries[index].updatedAt = Date()
        save()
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
        entry.favorite = true
        // 新收藏的条目受保护（2.2.22 A2）：截断只挤
        // 掉最旧的非保护条目，不许把新收藏本身挤掉
        entries.insert(entry, at: 0)
        entries = Self.capped(entries, protectedIds: [entry.dramaId])
        save()
    }

    func remove(dramaId: String) {
        entries.removeAll { $0.dramaId == dramaId }
        save()
    }

    func clear() {
        entries = []
        save()
    }

    /// 按源清空（2.3.1）：只删该模块的条目，其他源
    /// 的不动；空 id 不操作。历史页跟随当前源后清
    /// 空菜单只清当前源，绝不能继续调全清
    func clear(source: String) {
        guard !source.isEmpty else { return }
        entries.removeAll { $0.source == source }
        save()
    }

    private func save() {
        AppData.writeJSON(entries.map { $0.toJSON() }, to: file)
    }
}
