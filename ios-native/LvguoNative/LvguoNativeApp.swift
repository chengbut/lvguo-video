import SwiftUI

@main
struct LvguoNativeApp: App {
    /// 场景阶段（2.2.7 日记上报回前台补检用）
    @Environment(\.scenePhase) private var scenePhase
    /// 全 App 共享的存储：资源页管理、首页/详情/历史/下载消费同一份
    @StateObject private var moduleStore: ModuleStore
    @StateObject private var historyStore: HistoryStore
    @StateObject private var settingsStore: SettingsStore
    @StateObject private var downloadManager: DownloadManager
    @StateObject private var appearanceStore: AppearanceStore
    @StateObject private var resourceSettingsStore: ResourceSettingsStore
    @StateObject private var downloadPreferencesStore: DownloadPreferencesStore
    @StateObject private var danmakuPreferencesStore: DanmakuPreferencesStore
    @StateObject private var coverBlurState: CoverBlurState
    /// 启动/回前台自动检查更新（218），弹窗挂根视图
    @ObservedObject private var updateChecker = AppUpdateChecker.shared

    init() {
        // 崩溃取证（2.3.0 闪退修复）：MetricKit 订阅越早越好——
        // 下次启动时系统把上次闪退的崩溃诊断送回来，随日记上报
        CrashDiagnosticsReporter.shared.start()
        // 播放 / 画中画依赖 .playback 音频会话，尽早配置
        // category（2.3.3，问题 3）：只配 category 不激活——
        // 启动时 App 尚未进入前台，后台态 setActive(true)
        // 会被系统拒绝（#97）；激活推迟到 scene 回 .active
        // 后补调（见 body 的 .active 回调）与起播前
        PlaybackEngine.configureAudioSessionCategory()
        // 旧 Flutter 版数据迁移已移除（修复轮 32，用户
        // 定）：当年同包名覆盖安装时把旧版的模块/历史/
        // 设置搬进原生存储，数据早已搬完、旧版也
        // 已弃用，Migration 整模块删除。已搬入的数据在
        // 原生存储里，不受影响
        let dataDirectory = AppData.directory
        DiaryStore.shared.add("应用启动")
        let appearance = AppearanceStore(dataDirectory: dataDirectory)
        // 资源设置先于下载管理器建：它的 init 会把代理/下载
        // 策略同步进线程安全快照，各网络层建会话时读
        let resources = ResourceSettingsStore(dataDirectory: dataDirectory)
        let downloadPrefs = DownloadPreferencesStore(
            dataDirectory: dataDirectory
        )
        let modules = ModuleStore()
        SessionSyncCoordinator.shared
            .register(moduleStore: modules)
        // 冷启动预热当前模块 JS 运行时（首条无感播
        // 放）：后台 evaluate 整份模块代码，与首屏
        // 渲染并行，首页首调直接用热实例
        modules.prewarmCurrentRuntime()
        // 本地文件服务预热推迟到首帧后：启动串行
        // 初始化里它与 JS 预热/首页首载抢 CPU，
        // 下载本地播放才需要，不必堵冷启动
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                LocalFileServer.shared.prewarm()
            }
        }
        let downloads = DownloadManager(dataDirectory: dataDirectory)
        downloads.installResolvers(moduleStore: modules)
        downloads.installSettings(
            resourceSettings: resources, downloadPreferences: downloadPrefs
        )
        downloads.settingsChanged()
        _moduleStore = StateObject(wrappedValue: modules)
        let history = HistoryStore(dataDirectory: dataDirectory)
        // 播放上报（与安卓 scheduleHistoryPush 同口
        // 径）：进度回写后 5 秒防抖，把刚记录的
        // 一条回推模块；无历史能力/未登录静默不推，
        // 不打扰播放
        // 自有账号单条推节流（159）：播放中 10 秒
        // 一推，开始/暂停/退出/切集立即推
        var lastOwnPushAt: [String: Date] = [:]
        // 官方双向对账推送（182）：播放进度与
        // 收藏变化都回推官方账号（按源+平台），
        // 失败不丢——本地缓存是队列，下次同步
        // 对账按云端新旧补推
        let scheduleOfficialPush: (StationHistoryEntry) -> Void = {
            [weak modules] entry in
            let source = entry.source
            guard let modules,
                  let module = modules.modules
                      .first(where: { $0.id == source }),
                  module.manifest?.hasHistoryCapability == true
                    || module.manifest?.hasMultiAccount == true
            else { return }
            HistoryPushDebouncer.shared.schedule(
                key: source + "/" + entry.platform + "/" + entry.dramaId) {
                guard let provider = modules.provider(for: source)
                else { return }
                // 播放上报用缓存登录态（provider 层
                // TTL+单飞），不每轮 force 打 status；
                // 防抖被新一轮取消后不补推旧条目
                if let profile = await provider.accountProfile() {
                    let slotLoggedIn = entry.platform.isEmpty
                        ? profile.loggedIn
                        : profile.accounts.first {
                            $0.id == entry.platform
                        }?.loggedIn == true
                    if !slotLoggedIn { return }
                }
                if Task.isCancelled { return }
                // 只推刚记录的最新一条（日记 294：播放
                // 上报全量回推 300 条，模块限速写回超
                // 60 秒超时报废实例）；全量增量同步走
                // 同步按钮的 HistorySyncRunner
                let items = [entry.toSyncJSON()]
                guard !items.isEmpty else { return }
                _ = await provider.pushHistory(items: items, accountId: entry.platform)
            }
        }
        history.onRecord = { entry, immediate in
            // 设备实时心跳（217）：播放进度/切集即时
            // 上报（防抖在 DeviceHeartbeat 内），
            // 只连自有服务器、不打扰播放
            DeviceHeartbeat.shared.notePlayback(
                source: entry.source,
                title: entry.title,
                episode: entry.episodeLabel,
                positionSec: entry.position,
                playing: true)
            if immediate
                || Date().timeIntervalSince(
                    lastOwnPushAt[entry.dramaId] ?? .distantPast)
                    >= 10 {
                lastOwnPushAt[entry.dramaId] = Date()
                OwnAccountStore.shared.pushEntry(entry)
            }
            scheduleOfficialPush(entry)
        }
        history.onDelete = { dramaIds in
            OwnAccountStore.shared.pushTombstones(
                dramaIds: dramaIds)
            // 官方历史单删（193）：本地删一条
            // 同步删官方一条（deleteHistory 单条，
            // 绝不清空）；非官方库源 no-op。
            // dramaId 已归一，源=单源/旧源
            for dramaId in dramaIds {
                let canonical = ModuleManifest
                    .canonicalDramaId(dramaId)
                guard let colon = canonical
                    .firstIndex(of: ":") else { continue }
                let source = String(canonical[..<colon])
                let sourceId = String(canonical[
                    canonical.index(after: colon)...])
                let platform = sourceId
                    .split(separator: ":").first
                    .map(String.init) ?? ""
                guard let provider = modules.provider(
                    for: source),
                      provider.usesOfficialLibrary
                else { continue }
                Task { @MainActor in
                    await provider.deleteOfficialHistory(
                        sourceId: sourceId,
                        accountId: platform)
                }
            }
        }
        history.onFavoriteChange = { entry in
            OwnAccountStore.shared.pushFavorite(entry)
            // 官方库源收藏写回走 setFavorite 单条
            // （193，含取消收藏）；混进 progress
            // 批量会被源拒/误墓碑。其他源原路径
            if let provider = modules.provider(
                for: entry.source),
               provider.usesOfficialLibrary {
                Task { @MainActor in
                    await provider.pushFavoriteOfficial(
                        item: entry.toSyncJSON(),
                        accountId: entry.platform)
                }
            } else {
                scheduleOfficialPush(entry)
            }
        }
        _historyStore = StateObject(wrappedValue: history)
        _settingsStore = StateObject(wrappedValue: SettingsStore(dataDirectory: dataDirectory))
        _downloadManager = StateObject(wrappedValue: downloads)
        _appearanceStore = StateObject(wrappedValue: appearance)
        _resourceSettingsStore = StateObject(wrappedValue: resources)
        _downloadPreferencesStore = StateObject(wrappedValue: downloadPrefs)
        _danmakuPreferencesStore = StateObject(
            wrappedValue: DanmakuPreferencesStore(dataDirectory: dataDirectory)
        )
        _coverBlurState = StateObject(
            wrappedValue: CoverBlurState(appearance: appearance)
        )
        // 日记自动上报装配（2.2.6 线 3）：装 DiaryStore
        // 落失败页钩子 + 启动补发未发送日记；开关/令牌
        // 不满足时全程静默。modulesText 供「我的设备」
        // 登记已装模块与版本（153，与安卓同格式
        // 「名 版本、名 版本」；读现值不缓存快照）
        DiaryUploader.bootstrap(
            settings: _settingsStore.wrappedValue,
            modulesText: { [weak modules] in
                modules?.modules
                    .filter { $0.manifest != nil }
                    .map {
                        "\($0.name) \($0.manifest?.version ?? "")"
                    }
                    .joined(separator: "、") ?? ""
            })
        // 设备实时心跳（217）：源版本读 ModuleStore
        // 现值，前台 20 秒一次、后台报一次停报
        DeviceHeartbeat.shared.sourceVersionsProvider = {
            [weak modules] in
            Dictionary(
                uniqueKeysWithValues: (modules?.modules ?? [])
                    .compactMap { module in
                        module.manifest.map {
                            (module.id, $0.version)
                        }
                    })
        }
        DeviceHeartbeat.shared.start()
        // 自动检查更新（218）：冷启动延迟 8 秒静默查，
        // 有新版且没在播放才弹一键更新提示
        Task { @MainActor in
            AppUpdateChecker.shared.checkAfterLaunch()
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(initialTab: appearanceStore.launchOnFavorites ? 2 : 0)
                .environmentObject(moduleStore)
                .environmentObject(historyStore)
                .environmentObject(settingsStore)
                .environmentObject(downloadManager)
                .environmentObject(appearanceStore)
                .environmentObject(resourceSettingsStore)
                .environmentObject(downloadPreferencesStore)
                .environmentObject(danmakuPreferencesStore)
                .environmentObject(coverBlurState)
                // 自动更新提示（218）：有新版才弹，一键更新
                // 走增量合并交 SideStore 或镜像全量直链，
                // 覆盖安装不丢数据；播放中由检查器延迟到
                // 停播后再弹，不打断观看
                .alert(
                    "发现新版本 "
                        + (updateChecker.promptInfo?.version ?? "")
                        + "（"
                        + (updateChecker.promptInfo?.build ?? "")
                        + "）",
                    isPresented: Binding(
                        get: { updateChecker.promptInfo != nil },
                        set: { shown in
                            if !shown {
                                updateChecker.dismissPrompt()
                            }
                        })
                ) {
                    Button("立即更新") {
                        if let info = updateChecker.promptInfo {
                            updateChecker.startUpdate(info)
                        }
                    }
                    Button("稍后", role: .cancel) {
                        updateChecker.dismissPrompt()
                    }
                } message: {
                    Text("当前 "
                        + AppUpdate.currentVersion + "（"
                        + AppUpdate.currentBuild
                        + "）。覆盖安装，数据与设置保留。")
                }
                .alert(
                    "正在更新",
                    isPresented: Binding(
                        get: { updateChecker.statusText != nil },
                        set: { shown in
                            if !shown {
                                updateChecker.statusText = nil
                            }
                        })
                ) {
                    Button("后台进行", role: .cancel) {
                        updateChecker.statusText = nil
                    }
                } message: {
                    Text(updateChecker.statusText ?? "")
                }
                // 日记上报回前台补检（2.2.7）：回到前台
                // 时有待发标记立即补发，不等下次冷启动
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        DeviceHeartbeat.shared
                            .setForeground(true)
                        // 回前台复查更新（218，自带 1 小时节流）
                        AppUpdateChecker.shared.checkOnForeground()
                        Task { @MainActor in
                            DiaryUploader.shared.noteForegroundActive()
                        }
                        // 音频会话前台补激活（2.3.3，问题 3）：
                        // init 只配了 category，激活在此补调；
                        // 已激活或仍在后台时内部直接返回
                        PlaybackEngine.retryAudioSessionActivationIfNeeded()
                        // 会话同步拉取（启动/回前台，
                        // 自带节流，未登录绿果账号静默）
                        SessionSyncCoordinator.shared
                            .pullAll()
                        // 回前台增量拉错峰 3 秒（自带节
                        // 流）：与会话同步/日记补发同刻
                        // 发起是启动网络风暴，错开不抢
                        // 首页首载带宽
                        Task { @MainActor in
                            try? await Task.sleep(
                                nanoseconds: 3_000_000_000)
                            guard !Task.isCancelled else {
                                return
                            }
                            await OwnAccountStore.shared
                                .pullIncremental(
                                    historyStore: historyStore)
                        }
                    } else if newPhase == .background {
                        DeviceHeartbeat.shared
                            .setForeground(false)
                        // 退后台兜底（批次 D）：writeJSON 已改
                        // 后台合并落盘，进程可能在队列排空前
                        // 被系统回收；进后台时同步刷完挂起的
                        // 写入，历史/进度/设置不丢最后一笔。
                        // flushPendingWrites 已确认存在于
                        // AppData（Data/Stores.swift），无挂起
                        // 写入时立即返回，不拖慢退后台
                        AppData.flushPendingWrites()
                    }
                }
        }
    }
}
