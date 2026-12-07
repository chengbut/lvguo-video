import SwiftUI

@main
struct LvguoNativeApp: App {
    /// 场景阶段（2.2.7 日记上报回前台补检用）
    @Environment(\.scenePhase) private var scenePhase
    /// 全 App 共享的存储：资源页管理、首页/详情/历史/下载消费同一份
    @StateObject private var moduleStore: ModuleStore
    @StateObject private var fileStore: FileSourceStore
    @StateObject private var historyStore: HistoryStore
    @StateObject private var settingsStore: SettingsStore
    @StateObject private var downloadManager: DownloadManager
    @StateObject private var appearanceStore: AppearanceStore
    @StateObject private var resourceSettingsStore: ResourceSettingsStore
    @StateObject private var downloadPreferencesStore: DownloadPreferencesStore
    @StateObject private var danmakuPreferencesStore: DanmakuPreferencesStore
    @StateObject private var coverBlurState: CoverBlurState
    /// 刮削片库（修复轮 27）
    @StateObject private var libraryStore: LibraryStore
    /// Telegram 直连（2.3.0 Phase 0+1）：资源页第 4
    /// 个源，登录状态机 + Keychain 存 api 凭据
    @StateObject private var telegramService: TelegramService

    init() {
        // 崩溃取证（2.3.0 闪退修复）：MetricKit 订阅越早越好——
        // 下次启动时系统把上次闪退的崩溃诊断送回来，随日记上报
        CrashDiagnosticsReporter.shared.start()
        // 播放 / 画中画依赖 .playback 音频会话，尽早配置
        PlaybackEngine.configureAudioSession()
        // 旧 Flutter 版数据迁移已移除（修复轮 32，用户
        // 定）：当年同包名覆盖安装时把旧版的模块/历史/
        // 设置/文件源搬进原生存储，数据早已搬完、旧版也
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
        let files = FileSourceStore(dataDirectory: dataDirectory)
        let downloads = DownloadManager(dataDirectory: dataDirectory)
        downloads.installResolvers(moduleStore: modules, fileStore: files)
        downloads.installSettings(
            resourceSettings: resources, downloadPreferences: downloadPrefs
        )
        downloads.settingsChanged()
        _moduleStore = StateObject(wrappedValue: modules)
        _fileStore = StateObject(wrappedValue: files)
        _historyStore = StateObject(wrappedValue: HistoryStore(dataDirectory: dataDirectory))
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
        _libraryStore = StateObject(
            wrappedValue: LibraryStore(dataDirectory: dataDirectory)
        )
        _telegramService = StateObject(wrappedValue: TelegramService.shared)
        // 日记自动上报装配（2.2.6 线 3）：装 DiaryStore
        // 落失败页钩子 + 启动补发未发送日记；开关/令牌
        // 不满足时全程静默
        DiaryUploader.bootstrap(settings: _settingsStore.wrappedValue)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(initialTab: appearanceStore.launchOnFavorites ? 2 : 0)
                .environmentObject(moduleStore)
                .environmentObject(fileStore)
                .environmentObject(historyStore)
                .environmentObject(settingsStore)
                .environmentObject(downloadManager)
                .environmentObject(appearanceStore)
                .environmentObject(resourceSettingsStore)
                .environmentObject(downloadPreferencesStore)
                .environmentObject(danmakuPreferencesStore)
                .environmentObject(coverBlurState)
                .environmentObject(libraryStore)
                .environmentObject(telegramService)
                // Telegram 直连（2.3.0 Phase 0+1）：已登
                // 录过的会话由 TDLib 自己恢复，App 只唤醒
                .task { telegramService.startIfConfigured() }
                // 日记上报回前台补检（2.2.7）：回到前台
                // 时有待发标记立即补发，不等下次冷启动
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task { @MainActor in
                            DiaryUploader.shared.noteForegroundActive()
                        }
                    }
                }
        }
    }
}
