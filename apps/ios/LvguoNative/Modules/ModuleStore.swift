import Foundation
import UIKit

/// 已安装模块在资源页的一行
struct InstalledModule: Identifiable {
    var directoryName: String
    var manifest: ModuleManifest?
    var loadError: String = ""
    var enabled: Bool = true

    var id: String { manifest?.id ?? directoryName }
    var name: String { manifest?.name ?? directoryName }
    var isUsable: Bool { manifest != nil }
}

/// 模块存储与管理：布局与 Go 核心一致（<dataDir>/modules/<id>/manifest.json + main.js），
/// 便于三期做数据迁移。原生侧的数据目录固定为
/// Application Support/LvguoNative/，其下：
///   modules/<id>/manifest.json, main.js   —— 已安装模块（同 Go 的 moduleRoot）
///   module-state/module-<id>-<name>       —— host.loadState/saveState 的落盘文件
///   library.json                          —— 管理状态 {current, disabled}
/// library.json 形状刻意保持简单键值，三期迁移时与 Flutter 侧 LocalStore 对照转换。
@MainActor
final class ModuleStore: ObservableObject {
    @Published private(set) var modules: [InstalledModule] = []
    @Published private(set) var currentSourceId: String = ""
    /// 模块安装/更新代次：更新当前源时 id 不变，
    /// 首页/账号卡靠它感知「源换新代码
    /// 了」并重载，不拿旧分类旧状态顶着新源
    @Published private(set) var moduleRevision: [String: Int] = [:]

    func revision(for id: String) -> Int {
        moduleRevision[id] ?? 0
    }

    let dataDirectory: URL
    var modulesDirectory: URL { dataDirectory.appendingPathComponent("modules") }
    var stateDirectory: URL { dataDirectory.appendingPathComponent("module-state") }
    private var libraryFile: URL { dataDirectory.appendingPathComponent("library.json") }
    private var disabledIds: Set<String> = []
    private var pools: [String: ModuleRuntimePool] = [:]
    private var providers: [String: ModuleProvider] = [:]
    private var runtimeErrors: [String: String] = [:]
    /// warmup 节流记账（抖音 1.0.8 配合）：同模块
    /// 5 分钟内只后台预热一次、在途不重复发——
    /// 进首页/切标签回来都触发，靠这里收口不打爆源
    private var lastWarmupAt: [String: Date] = [:]
    private var warmupInFlight: Set<String> = []
    /// warmup 失败记账（模块+版本）：无导出/失败
    /// 后本版本停试，不每次进首页都打；版本变
    /// 化（finishInstall/reload）或卸载时清账重试
    private var warmupFailedKeys: Set<String> = []
    /// 内存警告观察者（夜班精简）：警告时清封面内
    /// 存层 + 回收全部空闲 JS 实例 + 清 host.cache
    private var memoryWarningObserver: NSObjectProtocol?
    /// 非当前模块池延迟释放定时（夜班精简）：切源
    /// 后 60 秒释放旧源池，期间切回则作废
    private var nonCurrentReleaseWork: DispatchWorkItem?

    static let packageLimit = 8 << 20    // Go modulePackageBytes
    static let manifestLimit = 64 << 10  // Go moduleManifestBytes
    static let entryLimit = 4 << 20      // Go moduleEntryBytes

    init() {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        dataDirectory = support.appendingPathComponent("LvguoNative")
        try? FileManager.default.createDirectory(
            at: modulesDirectory, withIntermediateDirectories: true
        )
        try? FileManager.default.createDirectory(
            at: stateDirectory, withIntermediateDirectories: true
        )
        loadLibraryState()
        reload()
        // 内存警告扩围（夜班精简）：旧版警告只释放播
        // 放影子，封面 NSCache 与 JS 池不在名单——
        // 两者都是可再生资源，警告时一并让位零流畅
        // 代价（封面从磁盘层秒回、JS 下次调用重建）
        memoryWarningObserver = NotificationCenter.default
            .addObserver(
                forName: UIApplication
                    .didReceiveMemoryWarningNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                CoverImageCache.clearMemory()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for pool in self.pools.values {
                        pool.trimIdle(keep: 0)
                        pool.clearHostCache()
                    }
                }
            }
    }

    // MARK: - 列表与状态

    func reload() {
        let oldVersions = Dictionary(
            modules.compactMap { module in
                module.manifest.map {
                    (module.id, $0.version)
                }
            },
            uniquingKeysWith: { first, _ in first })
        var loaded: [InstalledModule] = []
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: modulesDirectory, includingPropertiesForKeys: nil
        )) ?? []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  !entry.lastPathComponent.hasPrefix(".") else {
                continue
            }
            var module = InstalledModule(directoryName: entry.lastPathComponent)
            let manifestURL = entry.appendingPathComponent("manifest.json")
            let codeURL = entry.appendingPathComponent("main.js")
            // 清单只读只解析一次（批次 D 去冗余）：旧版
            // 解析失败时把文件重读重解析一遍只为取错误
            // 文案；且先查文件大小，超大清单不整份读入
            let manifestSize = (try? FileManager.default
                .attributesOfItem(atPath: manifestURL.path))?[.size]
                as? Int ?? 0
            if manifestSize > Self.manifestLimit {
                module.loadError = "manifest.json 过大"
            } else if let data = try? Data(contentsOf: manifestURL) {
                do {
                    let manifest = try ModuleManifest.parse(data)
                    if manifest.id != entry.lastPathComponent {
                        module.loadError =
                            "模块文件夹名应与标识 \(manifest.id) 一致"
                    } else if !FileManager.default
                        .fileExists(atPath: codeURL.path) {
                        module.loadError = "模块缺少 main.js"
                    } else {
                        module.manifest = manifest
                    }
                } catch {
                    // 解析失败时把校验错误带出来给用户看
                    module.loadError = "\(error)"
                }
            } else {
                module.loadError = "模块缺少 manifest.json"
            }
            module.enabled = !disabledIds.contains(module.id)
            loaded.append(module)
        }
        modules = loaded
        ModuleManifest.refreshSlotRegistry(
            loaded.filter { $0.enabled && $0.isUsable }
                .compactMap { module in
                    module.manifest.map {
                        (id: module.id,
                         slots: $0.accountSlots.map(\.id))
                    }
                })
        // 加密封面注册表同口径整表刷新（216）：
        // 更新/卸载/停用都经 reload，旧协议不残留
        CoverCryptoRegistry.refresh(
            loaded.filter { $0.enabled && $0.isUsable }
                .compactMap { $0.manifest?.coverCrypto })
        // 版本变化失效 provider/池与账号/评论缓存：
        // 磁盘上源已换新代码时不拿旧 provider 顶
        // （finishInstall 已清的这里重复清无害）；
        // 已消失模块的池一并摘除
        let loadedIds = Set(loaded.map(\.id))
        for id in Array(pools.keys)
        where !loadedIds.contains(id) {
            pools[id] = nil
            providers[id] = nil
        }
        for module in loaded {
            guard let old = oldVersions[module.id],
                  let new = module.manifest?.version,
                  !old.isEmpty, old != new else { continue }
            pools[module.id] = nil
            providers[module.id] = nil
            warmupFailedKeys = warmupFailedKeys.filter {
                !$0.hasPrefix(module.id + "|")
            }
            ModuleProvider.invalidateAccountProfileCache(
                moduleId: module.id)
            ModuleProvider.invalidateShortCommentCache(
                moduleId: module.id)
        }
        if currentModule == nil {
            currentSourceId = loaded.first(where: { $0.enabled && $0.isUsable })?.id ?? ""
            // 自愈结果落盘（优化轮 ⑨ 数据层）：旧版只
            // 改内存，盘上 current 继续指向已停用模块，
            // 每次启动重复自愈、矛盾状态长期存在
            saveLibraryState()
        }
    }

    var currentModule: InstalledModule? {
        modules.first { $0.id == currentSourceId && $0.enabled && $0.isUsable }
    }

    func setCurrent(_ id: String) {
        guard modules.contains(where: { $0.id == id && $0.isUsable }) else { return }
        // 设为当前即启用（优化轮 ⑨ 数据层）：旧版只查
        // isUsable，已停用模块也能被设成当前——存储
        // 层 currentModule 要求 enabled、资源页徽标不
        // 要求，两边口径打架成「顶着当前徽标、开关却
        // 是关的」。设当前时一并启用，状态自此一致
        let wasDisabled = disabledIds.contains(id)
        if wasDisabled {
            disabledIds.remove(id)
        }
        currentSourceId = id
        saveLibraryState()
        if wasDisabled { reload() }
        scheduleNonCurrentPoolRelease()
        prewarmCurrentRuntime()
        // 切源当刻就排模块 warmup（延后 2.5 秒让
        // 首页首载先跑）：旧版只在进首页 onAppear
        // 触发，与分类/第一页/详情取址同刻挤 4
        // 实例池，首播排队；排队标记先占，进首页
        // 的重复触发被节流挡下不双发
        warmupCurrentModuleInBackground(delay: 2.5)
    }

    /// 非当前模块池延迟释放（夜班精简）：旧版切走
    /// 的模块池/provider 按模块常驻，用过几个模块
    /// 就囤几份 JS 堆+源码字符串。切源后等 60 秒
    /// （期间切回即作废、避免来回切源反复重建），
    /// 释放非当前模块的池与 provider 壳；下次要用
    /// （历史续播/切回）provider(for:) 惰性重建，
    /// 模块状态靠落盘不丢。在途调用持有自己的
    /// provider 引用，摘字典不打断正在跑的调用
    private func scheduleNonCurrentPoolRelease() {
        nonCurrentReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let current = self.currentSourceId
                for id in Array(self.pools.keys) where id != current {
                    self.pools[id] = nil
                    self.providers[id] = nil
                }
            }
        }
        nonCurrentReleaseWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 60, execute: work
        )
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        if enabled {
            disabledIds.remove(id)
        } else {
            disabledIds.insert(id)
            // 停用即摘池/provider 与账号/评论缓存：
            // 停用源不留 JS 实例与旧登录态缓存，
            // 重新启用按当前代码重建
            pools[id] = nil
            providers[id] = nil
            ModuleProvider.invalidateAccountProfileCache(
                moduleId: id)
            ModuleProvider.invalidateShortCommentCache(
                moduleId: id)
        }
        saveLibraryState()
        reload()
    }

    func uninstall(_ id: String) {
        let directory = modulesDirectory.appendingPathComponent(id)
        try? FileManager.default.removeItem(at: directory)
        pools[id] = nil
        providers[id] = nil
        runtimeErrors[id] = nil
        lastWarmupAt[id] = nil
        warmupFailedKeys = warmupFailedKeys.filter {
            !$0.hasPrefix(id + "|")
        }
        // 清 module-state（会话/身份落盘）与 WK
        // cookie 库：卸载后不留登录态，重装是干
        // 净新源，不把旧会话交回新代码
        let stateFiles = (try? FileManager.default
            .contentsOfDirectory(
                at: stateDirectory,
                includingPropertiesForKeys: nil)) ?? []
        for file in stateFiles
        where file.lastPathComponent
            .hasPrefix("module-\(id)-") {
            try? FileManager.default.removeItem(at: file)
        }
        ModuleWebDataStore.clear(moduleId: id)
        SessionSyncCoordinator.shared.clearModuleState(
            moduleId: id)
        for slot in modules.first(where: { $0.id == id })?
            .manifest?.accountSlots ?? [] {
            ModuleProvider.clearSlotSnapshot(
                moduleId: id, slotId: slot.id)
            UserDefaults.standard.removeObject(
                forKey: "webSessionReported:"
                    + id + ":" + slot.id)
        }
        ModuleProvider.invalidateAccountProfileCache(
            moduleId: id)
        ModuleProvider.invalidateShortCommentCache(
            moduleId: id)
        PageDataCache.invalidate(moduleId: id)
        HomeCatalogCache.invalidate(moduleId: id)
        // bump revision：首页/账号卡感知源已卸载
        moduleRevision[id] = revision(for: id) + 1
        disabledIds.remove(id)
        saveLibraryState()
        reload()
    }

    // MARK: - 安装

    /// 从 URL 下载模块包（zip）并安装，返回装好的清单。
    /// 下载走流式累计（修复轮 15，H4）：旧版一次性把
    /// 整包读进内存、8MB 校验在下载完成后，超大响应
    /// 先占满内存；现累计字节一超上限立即取消并报错。
    /// expectedSHA256 给了（模块仓库清单的校验值）就
    /// 在下载完成后、解压前校验包本体，镜像篡改/截
    /// 断在此拦下（调用方换下一条线路重试）；nil/空
    /// 串表示无校验值，跳过、靠包内 manifest 兜底。
    func installFromURL(
        _ urlString: String, expectedSHA256: String? = nil,
        expectedId: String? = nil,
        expectedVersion: String? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ModuleManifest {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased() else {
            throw ModuleValidationError(message: "模块包地址无效")
        }
        // 模块包是可执行代码：http 明文可被中间人
        // 换包。无 sha256 校验时只许 https；带校验
        // 值（商店清单）才放行 http
        let hasSHA = !(expectedSHA256 ?? "")
            .trimmingCharacters(in: .whitespaces).isEmpty
        guard scheme == "https" || (scheme == "http" && hasSHA)
        else {
            throw ModuleValidationError(
                message: "模块包只支持 https 地址（http 无校验不安装）")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data = try await PackageDownloader.download(
            request: request, limit: Self.packageLimit,
            progress: progress
        )
        // 仓库清单给了 sha256 就先校验包本体再解压：
        // 对不上说明这条线路的包被篡改/截断，不进安
        // 装链，抛错让调用方换下一条线路
        let expected = (expectedSHA256 ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if !expected.isEmpty {
            let digest = CryptoUtils.sha256Hex(data)
            guard digest == expected else {
                throw ModuleValidationError(
                    message: "模块包校验失败：下载内容与仓库清单不一致，请换一条线路重试"
                )
            }
        }
        // 解压+写盘挪出主线程（批次 D 主线程阻塞）：
        // 本类 @MainActor，旧版 installPackage 在主线
        // 程同步解压（main.js 上限 4MB）并写盘，安装
        // 时界面会卡一拍；重活在 detached 里做，收尾
        // （清池+reload）回主线程
        // 下载后、落盘前响应取消（面板取消安装）：
        // 取消在此之前不进安装链；进入暂存换名后
        // 以一致性优先跑完收尾，不留半装状态
        try Task.checkCancellation()
        let modulesDirectory = self.modulesDirectory
        let manifest = try await Task.detached(priority: .userInitiated) {
            try Self.preparePackage(
                data: data, modulesDirectory: modulesDirectory,
                expectedId: expectedId,
                expectedVersion: expectedVersion
            )
        }.value
        finishInstall(manifest)
        return manifest
    }

    /// 安装收尾（主线程）：清该模块的运行时池与提供者
    /// 缓存、刷新列表，下次取用按新代码重建
    private func finishInstall(_ manifest: ModuleManifest) {
        let oldVersion = modules.first {
            $0.id == manifest.id
        }?.manifest?.version ?? ""
        pools[manifest.id] = nil
        providers[manifest.id] = nil
        runtimeErrors[manifest.id] = nil
        lastWarmupAt[manifest.id] = nil
        warmupFailedKeys = warmupFailedKeys.filter {
            !$0.hasPrefix(manifest.id + "|")
        }
        // 源更新清账号资料与评论预取缓存：旧源
        // 登录态/评论不顶新源
        ModuleProvider.invalidateAccountProfileCache(
            moduleId: manifest.id)
        ModuleProvider.invalidateShortCommentCache(
            moduleId: manifest.id)
        // 源更新后旧页面/首页缓存一并失效，新源分类
        // 与条目从头拉，不拿旧缓存顶上再慢慢纠正
        PageDataCache.invalidate(moduleId: manifest.id)
        HomeCatalogCache.invalidate(moduleId: manifest.id)
        moduleRevision[manifest.id] =
            revision(for: manifest.id) + 1
        DiaryStore.shared.add(
            "模块安装/更新：\(manifest.id) "
                + (oldVersion.isEmpty
                   ? manifest.version
                   : "\(oldVersion) → \(manifest.version)"))
        reload()
        // 当前源刚更新：立刻后台预热新代码，回首页
        // 首调命中热实例，不在首屏串行付 evaluate
        if currentSourceId == manifest.id {
            prewarmCurrentRuntime()
        }
    }

    /// 安装一个 zip 包：包根目录或唯一一层文件夹里放 manifest.json + main.js
    /// （与 Go modulePackageFiles 一致）。
    @discardableResult
    func installPackage(data: Data) throws -> ModuleManifest {
        let manifest = try Self.preparePackage(
            data: data, modulesDirectory: modulesDirectory
        )
        finishInstall(manifest)
        return manifest
    }

    /// 本地文件安装（异步版）：大小先查上限再读，
    /// 读包+解压+落盘全在后台——旧入口调用方在
    /// 主线程 Data(contentsOf:) 整读 + 同步解压，
    /// 大包/慢盘冻屏且无上限。security-scoped
    /// 访问在本函数内持有到装完
    func installPackage(fileURL: URL) async throws -> ModuleManifest {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }
        let size = (try? fileURL.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size <= Self.packageLimit else {
            throw ModuleValidationError(
                message: size > Self.packageLimit
                    ? "安装包超过 8 MB" : "无法读取模块包文件")
        }
        let modulesDirectory = self.modulesDirectory
        let manifest = try await Task.detached(
            priority: .userInitiated
        ) {
            let data = try Data(contentsOf: fileURL)
            try Task.checkCancellation()
            return try Self.preparePackage(
                data: data, modulesDirectory: modulesDirectory)
        }.value
        finishInstall(manifest)
        return manifest
    }

    /// 安装包校验+解压+落盘（批次 D）：不碰任何
    /// @MainActor 状态，可在后台线程跑；installFromURL
    /// 走 detached，文件导入的同步入口保持原签名
    nonisolated private static func preparePackage(
        data: Data, modulesDirectory: URL,
        expectedId: String? = nil,
        expectedVersion: String? = nil
    ) throws -> ModuleManifest {
        guard data.count <= packageLimit else {
            throw ModuleValidationError(message: "安装包超过 8 MB")
        }
        let archive = try ZipArchive(data: data)
        var prefixes: [String] = []
        for entry in archive.entries {
            if entry.name == "manifest.json" {
                prefixes.append("")
            } else if entry.name.hasSuffix("/manifest.json"),
                      entry.name.dropLast("manifest.json".count).filter({ $0 == "/" }).count == 1 {
                prefixes.append(String(entry.name.dropLast("manifest.json".count)))
            }
        }
        guard prefixes.count == 1, let prefix = prefixes.first else {
            throw ModuleValidationError(
                message: "安装包根目录或唯一的文件夹里应有 manifest.json 和 main.js"
            )
        }
        func entryData(_ name: String, limit: Int) throws -> Data {
            guard let entry = archive.entries.first(where: { $0.name == prefix + name }) else {
                throw ModuleValidationError(message: "安装包里缺少 \(name)")
            }
            // 上限透传进解压（修复轮 15，H3）：超限在
            // 解压过程中即中止，不等解完再比对
            let data = try archive.extract(entry, limit: limit)
            guard data.count <= limit else {
                throw ModuleValidationError(message: "\(name) 超过 \(limit >> 10) KB")
            }
            return data
        }
        let manifestData = try entryData(
            "manifest.json", limit: manifestLimit
        )
        let manifest = try ModuleManifest.parse(manifestData)
        // 落盘前核对 id/版本（商店安装）：镜像回了
        // 别的模块/旧版包时在此拦下，不装错源、
        // 不顶掉已装新版（旧版装完才发现 id 对不上）
        if let expectedId, !expectedId.isEmpty,
           manifest.id != expectedId {
            throw ModuleValidationError(
                message: "模块包标识不一致（清单 \(expectedId)，包内 \(manifest.id)），已拒绝安装")
        }
        if let expectedVersion, !expectedVersion.isEmpty,
           isVersion(manifest.version, olderThan: expectedVersion) {
            throw ModuleValidationError(
                message: "模块包版本过旧（清单 v\(expectedVersion)，包内 v\(manifest.version)），请换一条线路重试")
        }
        let codeData = try entryData("main.js", limit: entryLimit)
        let directory = modulesDirectory.appendingPathComponent(manifest.id)
        // 拒降级：已装版本更新时不许旧包覆盖
        // （旧代码可能不认新状态格式/防封口径回
        // 退）；同版重装允许（修复损坏安装）
        let existingManifestURL = directory
            .appendingPathComponent("manifest.json")
        if let existingData = try? Data(
            contentsOf: existingManifestURL),
           let existing = try? ModuleManifest.parse(
            existingData),
           isVersion(manifest.version,
                     olderThan: existing.version) {
            throw ModuleValidationError(
                message: "已安装更新版本 v\(existing.version)，拒绝降级到 v\(manifest.version)")
        }
        // 暂存+原子改名：先在同目录隐藏暂存区写
        // 全两文件，再整目录换名顶替旧版；中途
        // 失败/进程被杀旧版原样可用，不留半装
        let staging = modulesDirectory
            .appendingPathComponent(
                ".staging-\(manifest.id)-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: true
            )
            try manifestData.write(
                to: staging.appendingPathComponent("manifest.json"),
                options: [.atomic])
            try codeData.write(
                to: staging.appendingPathComponent("main.js"),
                options: [.atomic])
            if FileManager.default.fileExists(
                atPath: directory.path) {
                _ = try FileManager.default.replaceItemAt(
                    directory, withItemAt: staging)
            } else {
                try FileManager.default.moveItem(
                    at: staging, to: directory)
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        return manifest
    }

    // MARK: - 运行时

    /// 当前站源的调用入口；没有可用模块时返回 nil。
    func currentProvider() -> ModuleProvider? {
        guard let module = currentModule else { return nil }
        return provider(for: module.id)
    }

    /// 任意已安装可用模块的调用入口（历史续播、下载重试按条目
    /// 自带的模块 id 取，不要求它就是当前模块）。
    func provider(for id: String) -> ModuleProvider? {
        guard let module = modules.first(where: { $0.id == id && $0.enabled && $0.isUsable }),
              let manifest = module.manifest else {
            return nil
        }
        if let provider = providers[manifest.id] {
            return provider
        }
        let codeURL = modulesDirectory
            .appendingPathComponent(manifest.id)
            .appendingPathComponent("main.js")
        guard let code = try? String(contentsOf: codeURL, encoding: .utf8) else {
            runtimeErrors[manifest.id] = "模块缺少 main.js"
            return nil
        }
        // 运行时池惰性建实例（对齐 Go：实例在首次调用时才建），
        // 模块代码的加载错误会在首次调用时以原始错误透出
        let pool = ModuleRuntimePool(
            manifest: manifest, code: code, stateDirectory: stateDirectory
        )
        let provider = ModuleProvider(pool: pool)
        pools[manifest.id] = pool
        providers[manifest.id] = provider
        runtimeErrors[manifest.id] = nil
        return provider
    }

    /// 冷启动预热当前模块运行时（首条无感播放）：
    /// App 启动后台建 JS 实例 evaluate 整份代码，
    /// 首页首调（分类/第一页/首条详情取址）不再串
    /// 行付 evaluate 耗时。不阻塞 UI、失败静默；
    /// 切源后新当前模块同样预热（setCurrent 调用）
    func prewarmCurrentRuntime() {
        guard let provider = currentProvider() else { return }
        provider.pool.prewarm()
    }

    /// 版本号数值比较（拒降级用）：按点分段逐
    /// 段比数字，非数字段按 0；段数不同补 0
    nonisolated private static func isVersion(
        _ version: String, olderThan other: String
    ) -> Bool {
        func parts(_ text: String) -> [Int] {
            text.split(separator: ".").map {
                Int($0.filter(\.isNumber)) ?? 0
            }
        }
        let lhs = parts(version)
        let rhs = parts(other)
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    /// 进首页后台调模块 warmup（抖音 1.0.8：身份+
    /// 推荐首屏缓存预热，首开直接命中）。不阻塞
    /// 首页加载、失败静默；同模块 5 分钟节流，
    /// 切源后新当前模块首次进首页照常预热
    func warmupCurrentModuleInBackground(delay: TimeInterval = 0) {
        guard let provider = currentProvider() else { return }
        let id = provider.manifest.id
        // 只认声明（抖音过渡除外，见 provider.
        // warmup）；231 起 sessionSync 源也放行：
        // 官方源 1.1.13 前 manifest 没声明 warmup、
        // 源 warmup 是空桩，身份预热从未跑（480P
        // 网页未认登录嫌疑），宿主侧先把预热跑起
        // 来不等源更新。本版本已失败记账则停试
        guard provider.manifest.capabilities
                .contains("warmup") || id == "douyin"
                || provider.manifest.hasSessionSync
        else { return }
        let failKey = id + "|" + provider.manifest.version
        guard !warmupFailedKeys.contains(failKey)
        else { return }
        guard !warmupInFlight.contains(id) else { return }
        if let last = lastWarmupAt[id],
           Date().timeIntervalSince(last) < 300 { return }
        warmupInFlight.insert(id)
        lastWarmupAt[id] = Date()
        Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(
                    nanoseconds: UInt64(delay * 1_000_000_000)
                )
                // 延后期间又切走：旧源 warmup 不跑，
                // 不与新源抢网络；节流账一并退回
                if self?.currentSourceId != id {
                    self?.lastWarmupAt[id] = nil
                    self?.warmupInFlight.remove(id)
                    return
                }
            }
            let ok = await provider.warmup()
            // 231 身份预热：sessionSync 源进首页/切源
            // 后台把存档会话注入网页库并对账，点集时
            // 官方页首帧就认登录，不再等播放前注入
            // 也不再匿名开播只给 480P。只读源存档、
            // 不向平台探活，固定身份不轮换
            if provider.manifest.hasSessionSync {
                for slot in provider.manifest
                    .accountSlots {
                    DiaryStore.shared.add(
                        "身份预热：模块 \(id) 平台 \(slot.id)，后台注入对账")
                    await SessionSyncCoordinator.shared
                        .preparePlaybackSession(
                            moduleId: id,
                            platform: slot.id)
                }
            }
            if !ok {
                // 无导出/失败记账停试（本版本），
                // 日记留痕；源更新清账后重试
                self?.warmupFailedKeys.insert(failKey)
                DiaryStore.shared.add(
                    "模块 warmup 失败停试：\(id) v\(provider.manifest.version)（本版本不再重试）")
            }
            self?.warmupInFlight.remove(id)
        }
    }

    /// 最近一次创建当前模块运行时失败的原因（供首页展示诊断）
    func providerError() -> String? {
        guard let module = currentModule else { return nil }
        return runtimeErrors[module.id]
    }

    // MARK: - 管理状态落盘

    private func loadLibraryState() {
        guard let data = try? Data(contentsOf: libraryFile),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        currentSourceId = JSON.dictString(dict["current"])
        disabledIds = Set(JSON.dictStringArray(dict["disabled"]))
    }

    private func saveLibraryState() {
        let dict: [String: Any] = [
            "current": currentSourceId,
            "disabled": Array(disabledIds),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: dict) {
            try? data.write(to: libraryFile, options: [.atomic])
        }
    }
}

/// 流式下载小工具（修复轮 15，H4）：响应体逐块累计，
/// 累计字节一超上限立即取消并报错，不整包读完再校验。
/// 回调在专用串行队列上，状态由 NSLock 保护，
/// continuation 只 resume 一次。
private final class PackageDownloader: NSObject, URLSessionDataDelegate {
    private var continuation: CheckedContinuation<Data, Error>?
    private var buffer = Data()
    private var limit = 0
    private var finished = false
    private var session: URLSession?
    private var progress: (@Sendable (Double) -> Void)?
    private var expectedBytes: Int64 = 0
    private var lastPercent = -1
    private let stateLock = NSLock()

    static func download(
        request: URLRequest, limit: Int,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        let downloader = PackageDownloader()
        downloader.progress = progress
        // 响应调用方取消（批次 D 并发取消）：旧版取消
        // 后仍要等下载自己结束才返回，界面取消了安装
        // 后台还在跑；取消即终止会话并抛 CancellationError
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                downloader.start(
                    request: request, limit: limit,
                    continuation: continuation
                )
            }
        } onCancel: {
            downloader.finish(with: .failure(CancellationError()))
        }
    }

    private func start(
        request: URLRequest, limit: Int,
        continuation: CheckedContinuation<Data, Error>
    ) {
        self.limit = limit
        self.continuation = continuation
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        // 走代理设置（旧版 .default 不读快照，
        // 手动/直连对模块包下载不生效）
        let session = URLSession(
            configuration: ProxySettings.sessionConfiguration(),
            delegate: self, delegateQueue: queue
        )
        self.session = session
        session.dataTask(with: request).resume()
    }

    private func finish(with result: Result<Data, Error>) {
        stateLock.lock()
        guard !finished, let continuation else {
            stateLock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        let session = self.session
        self.session = nil
        stateLock.unlock()
        session?.invalidateAndCancel()
        switch result {
        case .success(let data):
            continuation.resume(returning: data)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            completionHandler(.cancel)
            finish(with: .failure(ModuleValidationError(
                message: "模块包下载失败（HTTP \(http.statusCode)）"
            )))
            return
        }
        expectedBytes = response.expectedContentLength
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data
    ) {
        stateLock.lock()
        buffer.append(data)
        let over = buffer.count > limit
        let received = buffer.count
        stateLock.unlock()
        if expectedBytes > 0 {
            let percent = Int(
                Double(received) / Double(expectedBytes) * 100)
            if percent >= lastPercent + 2 || percent >= 100 {
                lastPercent = percent
                progress?(min(1, Double(percent) / 100))
            }
        }
        if over {
            finish(with: .failure(ModuleValidationError(
                message: "安装包超过 8 MB"
            )))
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            finish(with: .failure(error))
        } else {
            stateLock.lock()
            let data = buffer
            stateLock.unlock()
            finish(with: .success(data))
        }
    }
}
