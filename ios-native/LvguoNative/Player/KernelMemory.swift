import Foundation

/// 播放内核：系统内核 = AVPlayer（主内核，系统画中画、
/// 画面调节等原生能力齐全）；软件内核 = KSPlayer 的
/// FFmpeg 内核 KSMEPlayer（兜底 AVPlayer 不认的容器）。
enum PlaybackKernel: String {
    case avplayer
    case software

    var displayName: String {
        switch self {
        case .avplayer: return "系统内核"
        case .software: return "软件内核"
        }
    }
}

/// 播放内核选择（178，用户 2026-12-17 定版）：
/// 不再手动强制选核，一律自动——优先系统内核，
/// 系统播不了（探针判定不支持/编码拒收/打开失败）
/// 自动换内置软件内核，谁真播成功记谁（来源记忆，
/// 下次同源直接用好播的那个，不重复试注定失败的
/// 一轮）。旧设置里存的强制档忽略，设置页不再摆
/// 播放内核选项。枚举与落盘键保留只为旧备份兼容，
/// 选核判断全仓只经 KernelPreferenceStore.current
/// 一处读取，恒为自动
enum KernelPreference: String, CaseIterable {
    case auto
    case system
    case software

    var label: String {
        switch self {
        case .auto: return "自动"
        case .system: return "系统内核"
        case .software: return "软件内核"
        }
    }
}

enum KernelPreferenceStore {
    private static let key = "kernelPreference.v1"

    /// 恒自动：系统优先、内置兜底、成功记忆选核。
    /// 旧版存的强制档不再生效（178 定版）
    static var current: KernelPreference { .auto }

    static func sync(_ preference: KernelPreference) {
        UserDefaults.standard.set(
            KernelPreference.auto.rawValue, forKey: key)
    }
}

/// 按来源记住「上次哪个内核播成功了」，落盘
/// kernel-memory.json（与 settings.json 同目录）。
/// 记忆键以来源（模块）id 为主，来源为空时用主机名。
/// 「播成功」的判定在引擎侧：进入 ready 且播放位置
/// 确实推进过，不是「打开没报错」就算数；软件内核
/// 再加首帧渲染证据与视图上屏校验（修复轮 6，其
/// 位置是墙钟推算、与渲染无关，曾出现假阳性）。
/// 诊断页可查看与清除（方便排查路由是否符合预期）。
final class KernelMemoryStore: ObservableObject {
    static let shared = KernelMemoryStore()

    /// 记忆键 → 内核（rawValue）。键形如 "src:<模块id>"
    /// 或 "host:<主机名>"。仅作主线程展示镜像（诊断页
    /// 观察它）；真源是 lock 保护的 storage——record 可
    /// 能从引擎的非主线程回调进来，直接改 @Published
    /// 会在后台发 UI 更新（批次 D 线程安全）
    @Published private(set) var entries: [String: String] = [:]
    private var storage: [String: String] = [:]
    private let lock = NSLock()
    private var publishGeneration = 0

    /// 记忆条数上限（批次 D 缓存上限）：host 键随 CDN
    /// 主机名增长无上限时，文件与诊断页列表都会一直
    /// 膨胀；超限先淘汰 host 键、再淘汰 src 键
    private static let maxEntries = 256

    private var fileURL: URL {
        AppData.directory.appendingPathComponent("kernel-memory.json")
    }

    private init() {
        if let dict = AppData.readJSONDictionary(fileURL) {
            // 只收合法内核值与合理长度的键，旧文件里
            // 的脏数据不进内存（批次 D）
            storage = dict.compactMapValues { $0 as? String }
                .filter {
                    $0.key.count <= 256
                        && PlaybackKernel(rawValue: $0.value) != nil
                }
            Self.trim(&storage, keeping: nil)
            entries = storage
        }
    }

    /// 超限淘汰：host 键优先（CDN 主机名最易膨胀）、
    /// 同类按字典序确定性淘汰；keeping 指向刚记的键，
    /// 永不淘汰它。调用方须已持 lock（init 除外）
    private static func trim(
        _ dict: inout [String: String], keeping: String?
    ) {
        guard dict.count > maxEntries else { return }
        let victims = dict.keys
            .filter { $0 != keeping }
            .sorted {
                let aHost = $0.hasPrefix("host:")
                let bHost = $1.hasPrefix("host:")
                if aHost != bHost { return aHost }
                return $0 < $1
            }
        for key in victims.prefix(dict.count - maxEntries) {
            dict[key] = nil
        }
    }

    /// 把 storage 快照发到展示镜像：已在主线程直接赋，
    /// 否则投递主队列，避免后台发 @Published 更新
    private func publish(
        _ snapshot: [String: String], generation: Int
    ) {
        // 代次校验：后台投递的旧快照不能盖掉更新的
        // 一次 record/clear 已发出的镜像
        let apply = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let current = self.publishGeneration == generation
            self.lock.unlock()
            if current { self.entries = snapshot }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    /// 播放请求的记忆键：来源 id 优先，其次主机名；
    /// 都没有（如本地文件）返回空串 = 不记
    static func key(for request: PlaybackRequest) -> String {
        if !request.sourceId.isEmpty {
            // 三平台分键（181）：爱优腾共用一个模块
            // id，只按模块记会让腾讯播成功的内核被
            // 爱奇艺/优酷直接套用、互相污染。带
            // platformId 的请求按「模块:平台」分开记；
            // 旧键（无平台）保留兼容普通源
            if !request.platformId.isEmpty {
                return "src:\(request.sourceId):\(request.platformId)"
            }
            return "src:\(request.sourceId)"
        }
        if let host = request.url?.host, !host.isEmpty {
            return "host:\(host)"
        }
        return ""
    }

    /// 展示用来源名（去掉键前缀）
    static func displaySource(forKey key: String) -> String {
        if key.hasPrefix("src:") { return String(key.dropFirst(4)) }
        if key.hasPrefix("host:") { return String(key.dropFirst(5)) }
        return key
    }

    func kernel(for request: PlaybackRequest) -> PlaybackKernel? {
        let key = Self.key(for: request)
        guard !key.isEmpty else { return nil }
        lock.lock()
        let raw = storage[key]
        lock.unlock()
        guard let raw else { return nil }
        return PlaybackKernel(rawValue: raw)
    }

    /// 记下某来源播成功的内核。返回是否发生了变化
    /// （含首次记录）；无键可记时返回 false
    @discardableResult
    func record(_ kernel: PlaybackKernel, for request: PlaybackRequest) -> Bool {
        let key = Self.key(for: request)
        guard !key.isEmpty, key.count <= 256 else { return false }
        lock.lock()
        guard storage[key] != kernel.rawValue else {
            lock.unlock()
            return false
        }
        storage[key] = kernel.rawValue
        Self.trim(&storage, keeping: key)
        publishGeneration += 1
        let generation = publishGeneration
        let snapshot = storage
        lock.unlock()
        AppData.writeJSON(snapshot, to: fileURL)
        publish(snapshot, generation: generation)
        return true
    }

    func clearAll() {
        lock.lock()
        storage = [:]
        publishGeneration += 1
        let generation = publishGeneration
        lock.unlock()
        AppData.writeJSON([String: String](), to: fileURL)
        publish([:], generation: generation)
    }

    /// 诊断页展示行（按来源名排序）
    var displayEntries: [(key: String, source: String, kernel: PlaybackKernel)] {
        lock.lock()
        let snapshot = storage
        lock.unlock()
        return snapshot
            .compactMap { key, raw in
                PlaybackKernel(rawValue: raw).map {
                    (key: key, source: Self.displaySource(forKey: key), kernel: $0)
                }
            }
            .sorted { $0.source < $1.source }
    }
}
