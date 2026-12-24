import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// MARK: - 玻璃设置页通用件

/// 设置分组页外壳：分组卡 + 主题种子色微渐变底，
/// 与 Flutter 版 GroupCard 的观感对位。批次 B 起
/// 内容层不用液态玻璃（玻璃只留浮层：底栏/工具栏/
/// 系统 sheet），卡片走次级底色 + 细描边。
struct SettingsGroupPage<Content: View>: View {
    let title: String
    @EnvironmentObject private var appearance: AppearanceStore
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            // 底栏浮动遮正文：末尾留足净空，
            // 能滚到底且最后一项不被底栏盖住
            .padding(.bottom, 110)
        }
        .neutralPageBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 设置分组卡（对齐 Flutter GroupCard 的形态）。
/// 批次 B：内容层卡片不用液态玻璃（玻璃只留浮层，
/// 且卡内菜单胶囊原先是玻璃叠玻璃）——半透明次级
/// 底 + 细描边压在主题渐变上，观感保留、层级分明。
/// 类型名保留旧名，避免无谓改名波及全部调用点
struct GlassSettingsCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .liquidGlassCard()
    }
}

struct SettingsRowDivider: View {
    var body: some View {
        Divider().padding(.leading, 16)
    }
}

struct SwitchSettingsRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var disabled: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            // Toggle 纯展示：整行 onTap 统一切换，
            // 点开关本体也不会双触发切两次。
            // 样图：右侧绿色开关
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(.green)
                .allowsHitTesting(false)
                .onChange(of: isOn) { _, _ in Haptics.selection() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !disabled else { return }
            isOn.toggle()
        }
        .opacity(disabled ? 0.45 : 1)
        .disabled(disabled)
    }
}

struct MenuSettingsRow: View {
    let title: String
    var subtitle: String? = nil
    let options: [(String, String)]
    @Binding var selection: String
    var disabled: Bool = false
    /// 拦截选择（如选「手动代理」要先开编辑器）：返回 true 表示已处理
    var onSelect: ((String) -> Bool)? = nil

    var body: some View {
        // 整行都是 Menu 的 label：点标题/副标题
        // 也打开菜单，不再只有右侧胶囊可点
        Menu {
            ForEach(options, id: \.0) { option in
                Button(option.1) {
                    Haptics.selection()
                    if onSelect?(option.0) == true { return }
                    selection = option.0
                }
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer()
                // 样图：左标题、右灰值，无胶囊底
                HStack(spacing: 4) {
                    Text(currentLabel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private var currentLabel: String {
        options.first { $0.0 == selection }?.1 ?? ""
    }
}

struct ValueSettingsRow: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var destructive: Bool = false
    var action: (() -> Void)? = nil

    @ViewBuilder
    var body: some View {
        if let action {
            Button {
                Haptics.tap()
                action()
            } label: {
                rowContent
            }
            .buttonStyle(.plain)
        } else {
            // 纯信息行：不套 Button、不降透明度，
            // 不摆假按钮外观（无 chevron 本就如此，
            // 再去掉 disabled 的置灰）
            rowContent
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(destructive ? .red : .primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer()
            if let value {
                Text(value)
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            }
            if action != nil {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct SettingsNote: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .padding(.horizontal, 16)
    }
}

/// 字节数格式，与 Flutter storageSize 一致
func storageSizeText(_ bytes: Int64) -> String {
    if bytes < 0 { return "暂不可用" }
    if bytes < 1 << 20 {
        return String(format: "%.1f KB", Double(bytes) / 1024)
    }
    if bytes < 1 << 30 {
        return String(format: "%.1f MB", Double(bytes) / Double(1 << 20))
    }
    return String(format: "%.2f GB", Double(bytes) / Double(1 << 30))
}

// MARK: - 外观


/// 聚合页导航行（二级全液态玻璃）：整行可点
struct SettingsNavRow<Destination: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    @ViewBuilder var destination: () -> Destination
    var body: some View {
        NavigationLink { destination() } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(subtitle).font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 52)
            .contentShape(
                RoundedRectangle(
                    cornerRadius: SampleStyle.cardRadius))
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            TapGesture().onEnded { Haptics.tap() })
        .liquidGlassCard()
    }
}

/// 播放设置一页展开（build249 老板定：去掉二级菜单，
/// 字幕/弹幕/流量提醒全部并入本页，我的列表不再单摆）
struct PlaybackHubView: View {
    @EnvironmentObject private var danmaku: DanmakuPreferencesStore
    @AppStorage("lvguo.subtitle.enabled")
    private var subtitleEnabled = true
    @AppStorage("lvguo.subtitle.fontScale")
    private var subtitleFontScale = 1.0
    @AppStorage("lvguo.cellularPlayReminder")
    private var cellularPlayReminder = true

    private static let fontScales: [(String, String)] = [
        ("0.8", "小"), ("1.0", "标准"),
        ("1.2", "大"), ("1.5", "特大"),
    ]

    var body: some View {
        List {
            PlaybackSettingsSections()
            Section("字幕设置") {
                Toggle(isOn: $subtitleEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("显示字幕")
                        Text("关闭后新播放默认不显示字幕，播放器里仍可手动选字幕轨")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("字幕字号", selection: Binding(
                    get: {
                        Self.fontScales.first {
                            Double($0.0) == subtitleFontScale
                        }?.0 ?? "1.0"
                    },
                    set: { subtitleFontScale = Double($0) ?? 1.0 }
                )) {
                    ForEach(Self.fontScales, id: \.0) { option in
                        Text(option.1).tag(option.0)
                    }
                }
                .disabled(!subtitleEnabled)
            }
            Section("弹幕设置") {
                Toggle(isOn: $danmaku.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("显示弹幕")
                        Text("与播放页的弹幕开关同步")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                DanmakuSettingsForm()
            }
            Section("流量播放提醒") {
                Toggle(isOn: $cellularPlayReminder) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("蜂窝网络播放前提醒")
                        Text("使用移动网络播放前先确认，避免误耗流量；Wi-Fi 与本地文件不提醒")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .neutralPageBackground()
        .navigationTitle("播放设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 缓存设置一页展开（build249 去二级：储存+下载全展开）
struct StorageHubView: View {
    var body: some View {
        SettingsGroupPage(title: "缓存设置") {
            StorageSettingsContent()
            DownloadSettingsContent()
        }
    }
}

/// 我的系统一页展开（build249 去二级：代理+诊断备份全展开，
/// 关于页直接内嵌本组内容）
struct SystemHubView: View {
    var body: some View {
        SettingsGroupPage(title: "我的系统") {
            ProxySettingsContent()
            DiagnosticsContent()
        }
    }
}

struct AppearanceSettingsView: View {
    @EnvironmentObject private var appearance: AppearanceStore
    /// 强度滑杆预览震的档位记账：拖动跨过 10% 一档
    /// 给一次预览震，不每像素连震
    @State private var hapticsPreviewStep = -1

    var body: some View {
        SettingsGroupPage(title: "外观设置") {
            GlassSettingsCard {
                MenuSettingsRow(
                    title: "主题模式",
                    subtitle: AppearanceStore.themeModes
                        .first { $0.0 == appearance.themeMode }?.1,
                    options: AppearanceStore.themeModes,
                    selection: $appearance.themeMode
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "纯黑深色模式",
                    subtitle: "深色时背景改为纯黑，适合 OLED 屏幕",
                    isOn: $appearance.pureBlack
                )
                SettingsRowDivider()
                swatches
            }
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "青少年模式",
                    subtitle: "封面全部模糊显示",
                    isOn: $appearance.youthMode
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "护眼模式",
                    subtitle: "画面叠加暖色滤镜",
                    isOn: $appearance.eyeCareMode
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "音量均衡",
                    subtitle: "播放音量上限收至 80%",
                    isOn: $appearance.volumeNormalize
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "隐私保护",
                    subtitle: "开启后停止日记自动上报",
                    isOn: $appearance.privacyMode
                )
            }
            GlassSettingsCard {
                MenuSettingsRow(
                    title: "界面模式",
                    options: AppearanceStore.displayModes,
                    selection: $appearance.displayMode
                )
            }
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "震动反馈",
                    subtitle: "点击、选中、弹窗等交互震动，滑动不震",
                    isOn: $appearance.hapticsEnabled
                )
                SettingsRowDivider()
                HStack(spacing: 12) {
                    Text("震动强度")
                    Slider(
                        value: $appearance.hapticsIntensity,
                        in: 0...1
                    ) { editing in
                        if !editing {
                            Haptics.preview(
                                intensity: appearance.hapticsIntensity
                            )
                        }
                    }
                    Text(
                        "\(Int((appearance.hapticsIntensity * 100).rounded()))%"
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .opacity(appearance.hapticsEnabled ? 1 : 0.45)
                .disabled(!appearance.hapticsEnabled)
                .onChange(of: appearance.hapticsIntensity) { _, value in
                    // 调节预览（不是滑动手势接入）：
                    // 跨 10% 一档震一次当前强度
                    let step = Int(value * 10)
                    guard step != hapticsPreviewStep else { return }
                    hapticsPreviewStep = step
                    Haptics.preview(intensity: value)
                }
            }
        }
    }

    private var swatches: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("预设色板")
                Text("选一个种子色生成整套配色")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible()), count: 4
                ),
                spacing: 12
            ) {
                ForEach(ThemeColorOption.allCases, id: \.rawValue) { option in
                    Button {
                        Haptics.selection()
                        appearance.themeColorName = option.rawValue
                    } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                Circle()
                                    .fill(
                                        option == .white
                                            ? Color.white : option.seed
                                    )
                                    .frame(width: 40, height: 40)
                                    .overlay(
                                        Circle().stroke(
                                            .secondary.opacity(
                                                option == .white ? 0.5 : 0
                                            ),
                                            lineWidth: 1
                                        )
                                    )
                                    .overlay(
                                        Circle().stroke(
                                            appearance.themeColorName
                                                == option.rawValue
                                                ? Color.primary : .clear,
                                            lineWidth: 2
                                        )
                                        .padding(-3)
                                    )
                                if appearance.themeColorName
                                    == option.rawValue {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(
                                            option == .white ? .black : .white
                                        )
                                        .font(.body.weight(.bold))
                                }
                            }
                            Text(option.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}


// MARK: - 改动10 新增设置页

/// 首页推荐设置（改动10 入口、改动11 落实）：
/// 当前源呈现模式（推荐流/网格，接既有
/// moduleHomeModes，HomeView stationMode 立即
/// 跟随）+ 推荐配置（真随机/轮播大卡/自动
/// 轮播/横版大卡列数/下拉换一批/不感兴趣
/// 名单，默认按推荐值）+ 原外观页首页段
/// （打开显示收藏/模糊封面）。每项都有
/// HomeView 实际消费点，不摆假开关。
struct HomeRecommendSettingsView: View {
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var moduleStore: ModuleStore

    /// 当前源是否被源声明/短视频模式钉死呈现：
    /// 只网格源与网页播放源恒网格，短视频模式
    /// 开恒推荐流——此时模式选择禁用并说明，
    /// 不让用户改了没反应还以为坏了
    private var forcedModeNote: String? {
        guard let module = moduleStore.currentModule else {
            return "还没有当前站源，先到首页站源里选一个源。"
        }
        if module.manifest?.gridOnlyHome == true
            || module.manifest?.hasOffHostPlayback == true {
            return "当前源「\(module.name)」声明只用网格，首页固定网格。"
        }
        if let manifest = module.manifest,
           manifest.hasShortVideoMode,
           settings.moduleSwitch(
               manifest.id, key: manifest.shortVideoSettingKey,
               default: manifest.shortVideoDefault) {
            return "当前源短视频模式已开启，首页固定推荐流。"
        }
        return nil
    }

    var body: some View {
        SettingsGroupPage(title: "首页推荐设置") {
            GlassSettingsCard {
                MenuSettingsRow(
                    title: "首页呈现",
                    subtitle: forcedModeNote
                        ?? "当前源「\(moduleStore.currentModule?.name ?? "")」在首页的呈现方式，改完回首页立即生效",
                    options: [
                        ("feed", "推荐流"), ("grid", "网格"),
                    ],
                    selection: Binding(
                        get: {
                            settings.moduleHomeMode(
                                moduleStore.currentSourceId)
                        },
                        set: {
                            settings.moduleHomeModes[
                                moduleStore.currentSourceId] = $0
                        }
                    ),
                    disabled: forcedModeNote != nil
                )
            }
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "真随机推荐",
                    subtitle: "网格首页每轮刷新整批真洗牌，不固定源顺序；推荐流保持源顺序并靠下拉换批",
                    isOn: $settings.homeTrueRandom
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "轮播大卡",
                    subtitle: "网格首页顶部横版大海报轮播，关闭后网格从第一条全量展示",
                    isOn: $settings.homeHeroCarousel
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "自动轮播",
                    subtitle: settings.homeHeroCarousel
                        ? "轮播大卡每 4 秒自动进下一张，手动横滑后顺延"
                        : "需先打开轮播大卡",
                    isOn: $settings.homeHeroAutoplay,
                    disabled: !settings.homeHeroCarousel
                )
                SettingsRowDivider()
                MenuSettingsRow(
                    title: "横版大卡列数",
                    subtitle: "手机网格首页横版大卡的列数，推荐两列",
                    options: [("2", "两列"), ("3", "三列")],
                    selection: Binding(
                        get: { String(settings.homeWideCardColumns) },
                        set: {
                            settings.homeWideCardColumns =
                                Int($0) ?? 2
                        }
                    )
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "下拉换一批",
                    subtitle: "首页下拉时带已看记录向源换一批新内容，关闭后下拉不换批",
                    isOn: $settings.homePullRefresh
                )
                SettingsRowDivider()
                ValueSettingsRow(
                    title: "不感兴趣名单",
                    subtitle: "长按首页卡片选「不感兴趣」后本机过滤该剧；清空后刷新首页可恢复",
                    value: "\(settings.homeNotInterested[moduleStore.currentSourceId]?.count ?? 0) 部",
                    action: {
                        settings.clearNotInterested(
                            moduleId: moduleStore.currentSourceId)
                    }
                )
            }
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "打开应用时显示收藏页",
                    subtitle: "打开后进应用直接显示收藏页，关闭则显示首页",
                    isOn: $appearance.launchOnFavorites
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "在主页显示模糊封面按钮",
                    subtitle: "首页站源按钮左边显示眼睛按钮，点一下模糊封面，再点恢复",
                    isOn: $appearance.blurCoversButton
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "模糊所有界面的封面",
                    subtitle: appearance.blurCoversButton
                        ? "关闭后只模糊首页的封面"
                        : "需先打开在主页显示模糊封面按钮",
                    isOn: Binding(
                        get: { appearance.blurCoversButton
                            && appearance.blurAllCovers },
                        set: { appearance.blurAllCovers = $0 }
                    ),
                    disabled: !appearance.blurCoversButton
                )
                SettingsRowDivider()
                MenuSettingsRow(
                    title: "开屏自动模糊封面",
                    subtitle: appearance.blurCoversButton
                        ? nil : "需先打开在主页显示模糊封面按钮",
                    options: AppearanceStore.blurLaunchModes,
                    selection: $appearance.blurCoversLaunch,
                    disabled: !appearance.blurCoversButton
                )
            }
            SettingsNote(
                text: "这些偏好保存在本机，改完立即生效；打开应用时显示收藏页在下次启动时生效。首页呈现按当前源分别保存，切源后各源记各自的选择。"
            )
        }
    }
}

/// 推送设置（改动10 入口、改动13 落实）：
/// 主开关接本地通知权限请求与系统授权状态，
/// 系统通知开关接更新检查的本地通知投递
/// （AppUpdateChecker 发现新版时按此偏好发
/// 本地通知）。无远程推送服务器，新剧/收藏
/// 更新提醒没有后台能力，按规矩不摆假开关。
struct PushSettingsView: View {
    @AppStorage("lvguo.push.enabled")
    private var pushEnabled = false
    @AppStorage("lvguo.push.announcement")
    private var announcement = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var authStatus: UNAuthorizationStatus =
        .notDetermined
    @State private var requesting = false

    private var authorized: Bool {
        authStatus == .authorized
            || authStatus == .provisional
            || authStatus == .ephemeral
    }

    private var statusText: String {
        switch authStatus {
        case .authorized, .provisional, .ephemeral:
            return pushEnabled
                ? "系统通知权限已允许，本地通知可投递"
                : "系统通知权限已允许，本应用开关已关，不投递"
        case .denied:
            return "系统通知权限已被拒绝，点下方去系统设置打开"
        case .notDetermined:
            return "尚未请求系统通知权限，打开开关时请求"
        @unknown default:
            return "系统通知权限状态未知"
        }
    }

    var body: some View {
        SettingsGroupPage(title: "推送设置") {
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "接收推送通知",
                    subtitle: statusText,
                    isOn: Binding(
                        get: { pushEnabled && authorized },
                        set: { setPushEnabled($0) }
                    ),
                    disabled: requesting
                )
                if authStatus == .denied {
                    SettingsRowDivider()
                    ValueSettingsRow(
                        title: "去系统设置打开通知",
                        subtitle: "在系统设置里允许绿果视频发送通知后，回来打开上方开关",
                        action: {
                            if let url = URL(
                                string: UIApplication
                                    .openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    )
                }
            }
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "系统通知",
                    subtitle: "检查到新版本时发一条本地通知提醒",
                    isOn: $announcement,
                    disabled: !(pushEnabled && authorized)
                )
            }
            SettingsNote(
                text: "绿果没有远程推送服务器，这里接的是本机本地通知：打开开关会请求系统通知权限，系统通知在检查到新版本时投递。关掉开关后本应用不再投递，系统权限本身可在系统设置里撤销。"
            )
        }
        .task { await refreshAuthStatus() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await refreshAuthStatus() }
            }
        }
    }

    private func refreshAuthStatus() async {
        let settings = await UNUserNotificationCenter
            .current().notificationSettings()
        authStatus = settings.authorizationStatus
    }

    private func setPushEnabled(_ on: Bool) {
        guard on else {
            pushEnabled = false
            return
        }
        requesting = true
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let current = await center.notificationSettings()
            if current.authorizationStatus == .notDetermined {
                let granted = (try? await center
                    .requestAuthorization(
                        options: [.alert, .sound, .badge]))
                    ?? false
                pushEnabled = granted
            } else {
                pushEnabled =
                    current.authorizationStatus == .authorized
                    || current.authorizationStatus == .provisional
                    || current.authorizationStatus == .ephemeral
            }
            await refreshAuthStatus()
            requesting = false
        }
    }
}

/// 定时关闭（改动10 入口、改动13 落实）：
/// 默认时长 UserDefaults 持久化，播放器每次
/// 打开时以它作「定时停止」初始值并真启动
/// 计时（PlayerView applyDefaultSleepIfNeeded）；
/// 播放器内临时改动只管本次播放，不回写默认。
struct SleepTimerSettingsView: View {
    @AppStorage("lvguo.sleepTimer.defaultOption")
    private var defaultOption = "off"

    private static let options: [(String, String)] = [
        ("off", "关闭"),
        ("episodeEnd", "播完本集"),
        ("15", "15 分钟"),
        ("30", "30 分钟"),
        ("60", "60 分钟"),
        ("90", "90 分钟"),
    ]

    var body: some View {
        SettingsGroupPage(title: "定时关闭") {
            GlassSettingsCard {
                MenuSettingsRow(
                    title: "默认定时时长",
                    subtitle: "每次打开播放器时自动按此时长定时停止",
                    options: Self.options,
                    selection: $defaultOption
                )
            }
            SettingsNote(
                text: "默认时长在每次打开播放器时生效并开始计时，到时自动暂停（播完本集则本集结束暂停）。播放时可在播放器里点「定时停止」临时调整或取消，只影响本次播放；本页改动不改动正在播放的定时。"
            )
        }
    }
}

/// 关于绿果视频（改动10）：版本号 + 简介。原「我的
/// 系统」入口收进本页，代理/诊断/备份/更新不丢。
/// 改动15：日记自动上报整组从播放设置挪到本页——
/// 令牌内置时不展示令牌/仓库，只显状态与手动按钮；
/// 未内置的包才显示手填配置（与旧播放设置页同口径）。
struct AboutLvguoView: View {
    @EnvironmentObject private var settings: SettingsStore
    /// 日记上报令牌草稿（未内置包的手填入口）：真值
    /// 只存 Keychain，本 State 仅作安全输入框缓冲
    @State private var diaryTokenDraft = ""
    @State private var diaryTokenLoaded = false
    @State private var diaryTokenSaveFailed = false
    @State private var diaryConnState: DiaryConnectionState?
    @State private var diaryConnCheckedAt: Date?
    @State private var diaryConnCurrent = false
    @State private var diaryConnChecking = false
    @State private var diaryUploadStatusText: String?
    @State private var diaryUploadBusy = false

    var body: some View {
        SettingsGroupPage(title: "关于绿果视频") {
            // 新样图：图标+版本置顶，其后检查更新/更新日志
            // （诊断组内，只留一份）、代理、日记自动上报、
            // 意见反馈，一页展开无二级
            GlassSettingsCard {
                HStack(spacing: 14) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(.white)
                        .frame(width: 60, height: 60)
                        .background(
                            Color.green,
                            in: RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("绿果视频")
                            .font(.headline)
                        Text(AppVersion.display)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            DiagnosticsContent()
            ProxySettingsContent()
            diaryCard
            GlassSettingsCard {
                Link(destination: URL(
                    string: "https://github.com/chengbut/lvguo-video/issues"
                )!) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("意见反馈")
                                .foregroundStyle(.primary)
                            Text("在 GitHub 提交问题与建议")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
        }
        .onAppear {
            guard !DiaryUploadToken.isBuiltInMode else { return }
            if !diaryTokenLoaded {
                diaryTokenDraft = DiaryUploadKeychain.readToken()
                diaryTokenLoaded = true
            }
            refreshDiaryConnDisplay()
            if diaryShouldAutoValidate {
                runDiaryValidation()
            }
        }
        .onChange(of: diaryTokenDraft) { _, newValue in
            if !DiaryUploadToken.isBuiltInMode, diaryTokenLoaded {
                let result = DiaryUploadKeychain.writeToken(newValue)
                let readBack = DiaryUploadKeychain.readToken()
                let expected = newValue.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if !result.ok {
                    if !diaryTokenSaveFailed {
                        DiaryStore.shared.add("日记自动上报：令牌写入钥匙串失败（OSStatus \(result.status)）")
                    }
                    diaryTokenSaveFailed = true
                } else if readBack != expected {
                    if !diaryTokenSaveFailed {
                        DiaryStore.shared.add("日记自动上报：令牌保存后回读不一致")
                    }
                    diaryTokenSaveFailed = true
                } else {
                    diaryTokenSaveFailed = false
                }
                refreshDiaryConnDisplay()
            }
        }
        .onChange(of: settings.diaryUploadRepo) { _, _ in
            if !DiaryUploadToken.isBuiltInMode {
                refreshDiaryConnDisplay()
            }
        }
    }

    /// 日记自动上报卡：失败自动上报（脱敏后发送、
    /// 同类错误限频，见 DiaryUploader）+ 手动按钮。
    /// 内置令牌模式不展示令牌与仓库，也不摆假开关
    /// （上报器强制启用），只显已开启状态
    @ViewBuilder
    private var diaryCard: some View {
        GlassSettingsCard {
            if DiaryUploadToken.isBuiltInMode {
                ValueSettingsRow(
                    title: "日记自动上报",
                    subtitle: "播放失败后自动上报调试日记（已脱敏，同类错误限频），省去手动截图导出",
                    value: "已开启"
                )
            } else {
                SwitchSettingsRow(
                    title: "日记自动上报",
                    subtitle: "播放失败后自动上报调试日记（已脱敏，同类错误限频），也可手动上报",
                    isOn: $settings.diaryUploadEnabled
                )
                if settings.diaryUploadEnabled {
                    SettingsRowDivider()
                    HStack {
                        Text("上报仓库")
                        TextField(
                            "owner/repo",
                            text: $settings.diaryUploadRepo
                        )
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 44)
                    SettingsRowDivider()
                    HStack {
                        Text("上报令牌")
                        SecureField("GitHub 令牌", text: $diaryTokenDraft)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 44)
                    if diaryTokenSaveFailed {
                        Text("令牌保存失败，请重新粘贴")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 16)
                    }
                    SettingsRowDivider()
                    ValueSettingsRow(
                        title: "连接状态",
                        value: diaryConnStatusText
                    )
                }
            }
            if DiaryUploadToken.isBuiltInMode
                || settings.diaryUploadEnabled {
                SettingsRowDivider()
                HStack(spacing: 12) {
                    if !DiaryUploadToken.isBuiltInMode {
                        Button(
                            diaryConnChecking ? "检测中…" : "检测连接"
                        ) { runDiaryValidation() }
                        .disabled(diaryConnChecking)
                    }
                    Spacer()
                    Button(
                        diaryUploadBusy
                            ? "上报中…" : "立即上报全部日记"
                    ) { runDiaryManualUpload() }
                    .disabled(diaryUploadBusy)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                if let diaryUploadStatusText {
                    Text(diaryUploadStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
            }
        }
        if !DiaryUploadToken.isBuiltInMode,
           settings.diaryUploadEnabled {
            SettingsNote(text: DiaryUploader.deviceReportDisclosure)
        }
    }

    private static let diaryTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var diaryConnStatusText: String {
        if diaryConnChecking { return "检测中…" }
        guard let state = diaryConnState,
              let at = diaryConnCheckedAt else {
            return "尚未检测"
        }
        if !diaryConnCurrent {
            return "令牌或仓库已变更，待重新检测"
        }
        return "\(state.label) · \(Self.diaryTimeFormatter.string(from: at))"
    }

    private var diaryShouldAutoValidate: Bool {
        guard !DiaryUploadToken.isBuiltInMode,
              settings.diaryUploadEnabled else { return false }
        let token = DiaryUploadToken.effectiveToken()
        guard !token.isEmpty else { return false }
        if DiaryUploader.lastConnectionCheck == nil { return true }
        return !DiaryUploader.connectionCheckMatches(
            token: token, repo: settings.diaryUploadRepo
        )
    }

    private func refreshDiaryConnDisplay() {
        if let record = DiaryUploader.lastConnectionCheck {
            diaryConnState = record.state
            diaryConnCheckedAt = record.at
            diaryConnCurrent = DiaryUploader.connectionCheckMatches(
                token: DiaryUploadToken.effectiveToken(),
                repo: settings.diaryUploadRepo
            )
        } else {
            diaryConnState = nil
            diaryConnCheckedAt = nil
            diaryConnCurrent = false
        }
    }

    private func runDiaryValidation() {
        diaryConnChecking = true
        Task { @MainActor in
            _ = await DiaryUploader.shared.validateConnection()
            refreshDiaryConnDisplay()
            diaryConnChecking = false
        }
    }

    private func runDiaryManualUpload() {
        diaryUploadBusy = true
        Task { @MainActor in
            let outcome = await DiaryUploader.shared.manualUpload()
            diaryUploadStatusText = outcome.label
            diaryUploadBusy = false
        }
    }
}

/// 字幕设置（改动14）：开关 + 字号，UserDefaults
/// 持久化（lvguo.subtitle.*），播放器双内核起播时
/// 读取应用（系统内核 legible 选轨 + textStyleRules
/// 相对字号，软件内核字幕轨开关 + 浮层字号）。
/// 关 = 新播放默认关字幕，播放器内仍可手动选轨；
/// 开 = 有字幕轨时按片源/系统默认显示，选轨在
/// 播放器设置面板里。
struct SubtitleSettingsView: View {
    @AppStorage("lvguo.subtitle.enabled")
    private var subtitleEnabled = true
    @AppStorage("lvguo.subtitle.fontScale")
    private var subtitleFontScale = 1.0

    private static let fontScales: [(String, String)] = [
        ("0.8", "小"), ("1.0", "标准"),
        ("1.2", "大"), ("1.5", "特大"),
    ]

    var body: some View {
        SettingsGroupPage(title: "字幕设置") {
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "显示字幕",
                    subtitle: "关闭后新播放默认不显示字幕，播放器里仍可手动选字幕轨",
                    isOn: $subtitleEnabled
                )
                SettingsRowDivider()
                MenuSettingsRow(
                    title: "字幕字号",
                    subtitle: "下次播放生效",
                    options: Self.fontScales,
                    selection: Binding(
                        get: {
                            Self.fontScales.first {
                                Double($0.0) == subtitleFontScale
                            }?.0 ?? "1.0"
                        },
                        set: { subtitleFontScale = Double($0) ?? 1.0 }
                    ),
                    disabled: !subtitleEnabled
                )
            }
            SettingsNote(
                text: "片源带字幕轨时才有字幕；具体选哪条字幕轨，在播放器设置面板的「字幕」区切换。"
            )
        }
    }
}

/// 流量播放提醒（改动14）：开关 UserDefaults 持久化
/// （lvguo.cellularPlayReminder，默认开）。开时蜂窝
/// 网络下进播放页先弹确认，确认才取址/装载，取消
/// 返回；Wi-Fi 与本地文件不提醒。消费点
/// PlayerPage.start 的蜂窝门。
struct CellularPlayReminderSettingsView: View {
    @AppStorage("lvguo.cellularPlayReminder")
    private var cellularPlayReminder = true

    var body: some View {
        SettingsGroupPage(title: "流量播放提醒") {
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "蜂窝网络播放前提醒",
                    subtitle: "使用移动网络播放前先确认，避免误耗流量",
                    isOn: $cellularPlayReminder
                )
            }
            SettingsNote(
                text: "Wi-Fi 下播放和播放已下载的本地文件不提醒。切集、自动下一集不重复提醒，只在进入播放页时确认一次。"
            )
        }
    }
}

// MARK: - 弹幕

struct DanmakuSettingsView: View {
    @EnvironmentObject private var danmaku: DanmakuPreferencesStore

    var body: some View {
        SettingsGroupPage(title: "弹幕设置") {
            GlassSettingsCard {
                SwitchSettingsRow(
                    title: "显示弹幕",
                    subtitle: "与播放页的弹幕开关同步",
                    isOn: $danmaku.enabled
                )
            }
            GlassSettingsCard {
                VStack(alignment: .leading, spacing: 4) {
                    DanmakuSettingsForm()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }
}

// MARK: - 下载

struct DownloadSettingsContent: View {
    private static let concurrencyOptions: [(String, String)] =
        (1...6).map { ("\($0)", "\($0)") }
    @EnvironmentObject private var downloadPreferences:
        DownloadPreferencesStore
    @EnvironmentObject private var resourceSettings: ResourceSettingsStore
    @EnvironmentObject private var downloadManager: DownloadManager

    var body: some View {
        Group {
            GlassSettingsCard {
                MenuSettingsRow(
                    title: "默认画质",
                    subtitle: "指定画质不可用时，使用源站可用画质",
                    options: DownloadPreferencesStore.qualities
                        .map {
                            (String($0), $0 == 0 ? "自动（优先高清）" : "\($0)P")
                        },
                    selection: Binding(
                        get: { String(downloadPreferences.quality) },
                        set: { downloadPreferences.quality = Int($0) ?? 0 }
                    )
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "默认包含 VIP 集",
                    subtitle: "VIP 集可能仅提供试看内容，下载前仍可调整选择",
                    isOn: $downloadPreferences.includeVip
                )
            }
            GlassSettingsCard {
                MenuSettingsRow(
                    title: "同时下载数量",
                    options: Self.concurrencyOptions,
                    selection: Binding(
                        get: { String(resourceSettings.downloadConcurrency) },
                        set: {
                            resourceSettings.downloadConcurrency
                                = Int($0) ?? 2
                        }
                    )
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "按站源分类保存",
                    subtitle: "新任务放入各站源的子目录，已有下载继续使用原位置",
                    isOn: $resourceSettings.downloadBySource
                )
                SettingsRowDivider()
                SwitchSettingsRow(
                    title: "仅 Wi-Fi 下载",
                    subtitle: "蜂窝网络下不启动新下载，单个请求也不走蜂窝",
                    isOn: $resourceSettings.wifiOnlyDownloads
                )
            }
            SettingsNote(
                text: "iOS 下载和媒体处理需要保持应用在前台；切到后台会暂停，回到前台后可继续。"
            )
        }
        .onChange(of: resourceSettings.downloadConcurrency) { _, _ in
            downloadManager.settingsChanged()
        }
        .onChange(of: resourceSettings.wifiOnlyDownloads) { _, _ in
            downloadManager.settingsChanged()
        }
    }
}

// MARK: - 存储

struct StorageUsage {
    var downloadsBytes: Int64 = 0
    var modulesBytes: Int64 = 0
    var cacheBytes: Int64 = 0
    var otherBytes: Int64 = 0
    var downloadFiles: Int = 0
    var freeBytes: Int64 = -1

    var totalBytes: Int64 {
        downloadsBytes + modulesBytes + cacheBytes + otherBytes
    }
}

enum StorageService {
    static func directorySize(_ url: URL) -> Int64 {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(
                forKeys: [.fileSizeKey, .isRegularFileKey]
            )
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    static func fileCount(_ url: URL) -> Int {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return 0 }
        var count = 0
        for case let fileURL as URL in enumerator {
            if (try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey]
            ))?.isRegularFile == true {
                count += 1
            }
        }
        return count
    }

    static var cachesDirectory: URL {
        FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
    }

    static func measure(
        dataDirectory: URL, downloadsDirectory: URL
    ) -> StorageUsage {
        var usage = StorageUsage()
        usage.downloadsBytes = directorySize(downloadsDirectory)
        usage.downloadFiles = fileCount(downloadsDirectory)
        let modules = directorySize(
            dataDirectory.appendingPathComponent("modules")
        ) + directorySize(
            dataDirectory.appendingPathComponent("module-state")
        )
        usage.modulesBytes = modules
        usage.cacheBytes = directorySize(cachesDirectory)
        let dataTotal = directorySize(dataDirectory)
        let downloadsInside = downloadsDirectory.path
            .hasPrefix(dataDirectory.path)
        let accounted = modules + (downloadsInside ? usage.downloadsBytes : 0)
        usage.otherBytes = max(0, dataTotal - accounted)
        if let values = try? dataDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityKey]
        ), let capacity = values.volumeAvailableCapacity {
            usage.freeBytes = Int64(capacity)
        }
        return usage
    }

    /// 内存缓存全清（主线程，181 合并核验）：
    /// 页面数据/首页目录/推荐流已看与磁盘缓存
    /// 同一口径清，旧版清完缓存分类详情仍顶旧
    @MainActor
    static func clearMemoryCaches() {
        PageDataCache.clearAll()
        HomeCatalogCache.clearAll()
        FeedSeenStore.clear()
    }

    /// 清理缓存：URLCache（封面/目录/榜单的网络缓存）整清，
    /// 自建封面加载器的内存缓存一并清（修复轮 15，F1 口径对齐）；
    /// 最近搜索记录文件走 deleteJSON 连 .bak 删
    /// （181 合并核验，防 .bak 复活）
    static func clearCache() {
        URLCache.shared.removeAllCachedResponses()
        CoverImageCache.clear()
        AppData.deleteJSON(AppData.directory
            .appendingPathComponent(
                "recent-searches.json"))
        let fileManager = FileManager.default
        for name in (try? fileManager.contentsOfDirectory(
            atPath: cachesDirectory.path
        )) ?? [] {
            try? fileManager.removeItem(
                at: cachesDirectory.appendingPathComponent(name)
            )
        }
    }

    /// 删除全部数据：清空数据目录与下载目录内容（目录本身保留）。
    /// 契约（修复轮 14，H1）：downloadsBase 的**内容**会被逐项
    /// 删除，调用方必须保证它是 App 专属目录——内置位置传
    /// downloads 的父目录（App 专属），自定义位置必须传
    /// downloads 子目录本身；其父目录是用户自选文件夹，
    /// 拿父目录当删除根会连用户自己的文件一起删光
    static func deleteAllData(dataDirectory: URL, downloadsBase: URL) {
        let fileManager = FileManager.default
        var roots = [dataDirectory]
        if downloadsBase.standardizedFileURL
            != dataDirectory.standardizedFileURL {
            roots.append(downloadsBase)
        }
        for root in roots {
            for name in (try? fileManager.contentsOfDirectory(
                atPath: root.path
            )) ?? [] {
                try? fileManager.removeItem(
                    at: root.appendingPathComponent(name)
                )
            }
        }
        clearCache()
    }
}

/// 存储页统一 alert 目标：迁移确认 / 删除确认 /
/// 结果提示（notice 与 error 合一，就近弹给用户看）
private enum StorageAlert: Identifiable {
    case migrate(String)
    case deleteAll
    case message(String)

    var id: String {
        switch self {
        case .migrate(let location): return "migrate-\(location)"
        case .deleteAll: return "deleteAll"
        case .message(let text): return "message-\(text)"
        }
    }
}

struct StorageSettingsContent: View {
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var resourceSettings: ResourceSettingsStore

    @State private var usage: StorageUsage?
    @State private var cacheBytes: Int64?
    /// 全页只挂一个 alert（迁移确认/删除确认/结果
    /// 提示统一走它）：多 alert 叠同一视图会互相
    /// 吞呈现；结果提示也不再挂列表底部屏外
    @State private var storageAlert: StorageAlert?
    @State private var showFolderPicker = false
    /// 文件夹选完先暂存结果，等 importer 真正关闭
    /// （showFolderPicker 落 false）再呈现 alert，
    /// 不与 importer 抢呈现被丢弃
    @State private var pendingFolderOutcome: StorageAlert?
    /// 已是自定义位置时选完新文件夹直接迁移，同样
    /// 等 importer 关闭后再跑（迁移结果要弹 alert）
    @State private var pendingFolderRelocate = false
    /// 清缓存/删数据进行中（后台执行，主线程不冻）
    @State private var storageBusy = false

    private var dataDirectory: URL { AppData.directory }

    var body: some View {
        Group {
            GlassSettingsCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已使用 \(storageSizeText(usage?.totalBytes ?? 0))")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        "剩余 \(storageSizeText(usage?.freeBytes ?? -1)) · "
                            + "\(usage?.downloadFiles ?? 0) 个下载文件"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                SettingsRowDivider()
                usageRow("下载", usage?.downloadsBytes)
                SettingsRowDivider()
                usageRow("模块", usage?.modulesBytes)
                SettingsRowDivider()
                usageRow("缓存", usage?.cacheBytes)
                SettingsRowDivider()
                usageRow("其他数据", usage?.otherBytes)
                SettingsRowDivider()
                ValueSettingsRow(
                    title: "当前下载目录",
                    subtitle: downloadManager.downloadsDirectory.path,
                    action: {
                        UIPasteboard.general.string =
                            downloadManager.downloadsDirectory.path
                        Haptics.success()
                        storageAlert = .message("路径已复制")
                    }
                )
                SettingsRowDivider()
                MenuSettingsRow(
                    title: "下载位置",
                    subtitle: "更改后迁移已下载内容，下载会先暂停",
                    options: [
                        ("support", "应用内部存储"),
                        ("documents", "文件 App 可见目录"),
                        ("custom", "自定义文件夹…"),
                    ],
                    selection: Binding(
                        get: { resourceSettings.downloadsLocation },
                        set: { _ in }
                    ),
                    onSelect: { value in
                        // 延时一拍呈现（核验修复）：菜单动作
                        // 里直接置 importer/alert，呈现与菜
                        // 单收起抢同一拍会被吞（点了没反应）。
                        // 沿用 showStorageMessage 的 0.45 秒
                        // 延时，等菜单关完再呈现
                        if value == "custom" {
                            // 先选文件夹，选好再走迁移确认
                            // （修复轮 11 第 9 项）
                            DispatchQueue.main.asyncAfter(
                                deadline: .now() + 0.45
                            ) {
                                showFolderPicker = true
                            }
                        } else if value != resourceSettings.downloadsLocation {
                            DispatchQueue.main.asyncAfter(
                                deadline: .now() + 0.45
                            ) {
                                storageAlert = .migrate(value)
                            }
                        }
                        return true
                    }
                )
                if resourceSettings.downloadsLocation == "custom" {
                    SettingsRowDivider()
                    ValueSettingsRow(
                        title: "自定义文件夹",
                        subtitle: resourceSettings.downloadsFolderName.isEmpty
                            ? "点此重新选择" : resourceSettings.downloadsFolderName,
                        action: { showFolderPicker = true }
                    )
                    if downloadManager.customFolderFallback {
                        Text("自定义文件夹书签已失效，当前已回落应用内部存储。点「自定义文件夹」重新选择。")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                }
                SettingsRowDivider()
                ValueSettingsRow(title: "刷新用量") {
                    Task { await measure() }
                }
            }
            GlassSettingsCard {
                ValueSettingsRow(
                    title: "清理缓存",
                    subtitle: [
                        cacheBytes.map { "已用 \(storageSizeText($0))" },
                        "海报、目录和榜单会重新加载",
                    ].compactMap { $0 }.joined(separator: " · "),
                    action: {
                        guard !storageBusy else { return }
                        storageBusy = true
                        Task {
                            StorageService.clearMemoryCaches()
                            // 大缓存删除挪后台：旧版主线程
                            // 同步删数百 MB 封面冻屏
                            await Task.detached(priority: .utility) {
                                StorageService.clearCache()
                            }.value
                            storageBusy = false
                            Haptics.success()
                            storageAlert = .message("缓存已清理")
                            await measure()
                        }
                    }
                )
                SettingsRowDivider()
                ValueSettingsRow(
                    title: "删除全部数据",
                    subtitle: "删除用户、记录、设置、站源模块、缓存和已下载的视频，完成后退出应用",
                    destructive: true,
                    action: { storageAlert = .deleteAll }
                )
            }
        }
        .task { await measure() }
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            handleFolderPick(result)
        }
        .onChange(of: showFolderPicker) { _, shown in
            if !shown { flushPendingFolderOutcome() }
        }
        .alert(
            storageAlertTitle,
            isPresented: Binding(
                get: { storageAlert != nil },
                set: { if !$0 { storageAlert = nil } }
            ),
            presenting: storageAlert
        ) { alert in
            switch alert {
            case .migrate(let target):
                Button("取消", role: .cancel) {}
                Button("迁移") {
                    relocate(to: target, fromAlert: true)
                }
            case .deleteAll:
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    // 删除范围（修复轮 14，H1）：内置位置时
                    // downloads 的父目录是 App 专属目录
                    // （support = 数据目录本身、documents =
                    // Documents/LvguoNative），保持原口径；
                    // 自定义位置时 downloadsDirectory =
                    // <用户文件夹>/downloads，父目录就是
                    // 用户文件夹本身，绝不能当删除根——
                    // 只清 downloads 子目录自身的内容
                    let downloadsBase = resourceSettings.downloadsLocation == "custom"
                        ? downloadManager.downloadsDirectory
                        : downloadManager.downloadsDirectory
                            .deletingLastPathComponent()
                    let dataDir = dataDirectory
                    storageBusy = true
                    Task {
                        await Task.detached(priority: .utility) {
                            StorageService.deleteAllData(
                                dataDirectory: dataDir,
                                downloadsBase: downloadsBase
                            )
                        }.value
                        storageBusy = false
                        Haptics.success()
                        showStorageMessage(
                            "数据已删除，请从后台划掉应用后重新打开。",
                            afterAlert: true
                        )
                        await measure()
                    }
                }
            case .message:
                Button("好", role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .migrate(let target):
                Text(
                    "将下载目录里的全部内容迁移到"
                        + locationDisplayName(target)
                        + "。下载会先暂停，复制成功后清理旧目录。请保证目标有足够空间。"
                )
            case .deleteAll:
                Text(
                    "将删除所有用户、观看记录、设置、已安装模块、缓存和已下载的视频，无法恢复。已导出到相册的视频保留。"
                )
            case .message(let text):
                Text(text)
            }
        }
    }

    private var storageAlertTitle: String {
        switch storageAlert {
        case .migrate: return "迁移已下载内容？"
        case .deleteAll: return "删除全部数据？"
        case .message: return "存储"
        case nil: return "存储"
        }
    }

    /// 结果提示统一弹 alert（不再挂列表底部屏外）；
    /// 从 alert 按钮里触发时等当前 alert 关完再弹，
    /// 同一 alert 状态直接换值会被吞
    private func showStorageMessage(
        _ text: String, afterAlert: Bool = false
    ) {
        if afterAlert {
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.45
            ) {
                storageAlert = .message(text)
            }
        } else {
            storageAlert = .message(text)
        }
    }

    /// importer 关闭后才呈现选文件夹的结果/迁移
    /// 确认；onChange 与选完后的延时兜底都走这里，
    /// 暂存清掉即幂等，不会重复呈现
    private func flushPendingFolderOutcome() {
        guard !showFolderPicker else { return }
        if pendingFolderRelocate {
            pendingFolderRelocate = false
            relocate(to: "custom")
        } else if let outcome = pendingFolderOutcome {
            pendingFolderOutcome = nil
            storageAlert = outcome
        }
    }

    private func usageRow(_ title: String, _ bytes: Int64?) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(bytes.map(storageSizeText) ?? "…")
                .foregroundStyle(.secondary)
                .font(.callout)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func measure() async {
        let data = dataDirectory
        let downloads = downloadManager.downloadsDirectory
        let result = await Task.detached {
            StorageService.measure(
                dataDirectory: data, downloadsDirectory: downloads
            )
        }.value
        usage = result
        cacheBytes = result.cacheBytes
    }

    private func locationDisplayName(_ location: String?) -> String {
        switch location {
        case "documents":
            return "文件 App 可见目录"
        case "custom":
            let name = resourceSettings.downloadsFolderName
            return name.isEmpty ? "自定义文件夹" : "自定义文件夹「\(name)」"
        default:
            return "应用内部存储"
        }
    }

    /// 选完自定义文件夹：先做书签落盘，结果先暂存，
    /// 等 importer 关闭（flushPendingFolderOutcome）
    /// 再呈现迁移确认/错误，不与 importer 抢呈现
    private func handleFolderPick(_ result: Result<[URL], Error>) {
        defer {
            // 兜底：若 importer 已先关（onChange 已跑
            // 过、暂存还没写），延时再 flush 一次
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.6
            ) {
                flushPendingFolderOutcome()
            }
        }
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let bookmark = ResourceSettingsStore
                .makeDownloadsFolderBookmark(url) else {
                pendingFolderOutcome = .message(
                    "无法保存这个文件夹的访问书签，请换一个文件夹重试")
                return
            }
            resourceSettings.downloadsFolderBookmark = bookmark
            resourceSettings.downloadsFolderName = url.lastPathComponent
            if resourceSettings.downloadsLocation == "custom" {
                // 已经是自定义位置：importer 关后直接
                // 切换到新文件夹
                pendingFolderRelocate = true
            } else {
                pendingFolderOutcome = .migrate("custom")
            }
        case .failure(let error):
            pendingFolderOutcome = .message(
                "选择文件夹失败：\(error.localizedDescription)")
        }
    }

    private func relocate(
        to location: String, fromAlert: Bool = false
    ) {
        let base: URL
        if location == "custom" {
            guard let resolved = ResourceSettingsStore.resolveDownloadsFolder(
                bookmarkBase64: resourceSettings.downloadsFolderBookmark
            ) else {
                showStorageMessage(
                    "自定义文件夹书签已失效，请重新选择文件夹",
                    afterAlert: fromAlert)
                return
            }
            downloadManager.beginAccessingCustomFolder(resolved.url)
            base = resolved.url
        } else {
            downloadManager.endAccessingCustomFolder()
            base = ResourceSettingsStore.downloadsBaseDirectory(
                dataDirectory: dataDirectory, location: location
            )
        }
        do {
            try downloadManager.relocateDownloads(toBase: base)
            resourceSettings.downloadsLocation = location
            showStorageMessage(
                "已迁移到" + locationDisplayName(location),
                afterAlert: fromAlert)
            Task { await measure() }
        } catch {
            showStorageMessage(
                error.localizedDescription,
                afterAlert: fromAlert)
        }
    }
}

// MARK: - 代理

private struct ProxyEditorTarget: Identifiable {
    var moduleId: String?     // nil = 全局
    var name: String
    var initial: String
    var id: String { moduleId ?? "__global__" }
}

struct ProxySettingsContent: View {
    @EnvironmentObject private var resourceSettings: ResourceSettingsStore
    @EnvironmentObject private var moduleStore: ModuleStore

    @State private var editorTarget: ProxyEditorTarget?
    @State private var systemStatus = ""
    /// 代理操作结果说明（取消选手动/清除/保存）：
    /// 挂页面顶部就近可见，不静默
    @State private var proxyNotice: String?

    private static let modes: [(String, String)] = [
        ("auto", "自动"), ("direct", "直连"), ("manual", "手动代理"),
    ]
    private static let sourceModes: [(String, String)] = [
        ("follow", "跟随全局"), ("auto", "自动"),
        ("direct", "直连"), ("manual", "手动代理"),
    ]

    var body: some View {
        // 一次过滤（批次 B）：旧版 body 里 filter 两遍
        let usableModules = moduleStore.modules.filter(\.isUsable)
        return Group {
            if let proxyNotice {
                SettingsNote(text: proxyNotice)
            }
            if resourceSettings.proxyMode == "manual",
               !resourceSettings.proxyUrl.isEmpty,
               ProxySettings.dictionary(from: resourceSettings.proxyUrl)
                   == nil {
                SettingsNote(
                    text: "代理地址格式无效，当前按直连处理",
                    color: .red
                )
            }
            GlassSettingsCard {
                MenuSettingsRow(
                    title: "连接方式",
                    subtitle: resourceSettings.proxyMode == "auto"
                        ? systemStatus : nil,
                    options: Self.modes,
                    selection: $resourceSettings.proxyMode,
                    onSelect: { value in
                        if value == "manual" {
                            // 延时一拍呈现（核验修复）：菜单
                            // 动作里直接置 sheet 会与菜单收
                            // 起抢同一拍被吞，沿用本文件
                            // 0.45 秒延时等菜单关完再弹编辑器
                            DispatchQueue.main.asyncAfter(
                                deadline: .now() + 0.45
                            ) {
                                editorTarget = ProxyEditorTarget(
                                    moduleId: nil, name: "全局",
                                    initial: resourceSettings.proxyUrl
                                )
                            }
                            return true
                        }
                        return false
                    }
                )
                if resourceSettings.proxyMode == "manual" {
                    SettingsRowDivider()
                    ValueSettingsRow(
                        title: "代理地址",
                        subtitle: "支持 HTTP、HTTPS、SOCKS5",
                        value: resourceSettings.proxyUrl.isEmpty
                            ? "未设置" : "已设置",
                        action: {
                            editorTarget = ProxyEditorTarget(
                                moduleId: nil, name: "全局",
                                initial: resourceSettings.proxyUrl
                            )
                        }
                    )
                }
            }
            if !usableModules.isEmpty {
                SettingsNote(
                    text: "站源单独设置后，该站源的请求、播放与下载优先使用这里的方式"
                )
                GlassSettingsCard {
                    ForEach(
                        Array(usableModules.enumerated()),
                        id: \.element.id
                    ) { index, module in
                        if index > 0 { SettingsRowDivider() }
                        MenuSettingsRow(
                            title: module.name,
                            options: Self.sourceModes,
                            selection: Binding(
                                get: {
                                    resourceSettings
                                        .sourceProxies[module.id]?.mode
                                        ?? "follow"
                                },
                                set: { _ in }
                            ),
                            onSelect: { value in
                                selectSourceMode(value, for: module)
                                return true
                            }
                        )
                        if resourceSettings.sourceProxies[module.id]?.mode
                            == "manual" {
                            ValueSettingsRow(
                                title: "\(module.name) · 代理地址",
                                value: "已设置",
                                action: {
                                    editorTarget = ProxyEditorTarget(
                                        moduleId: module.id,
                                        name: module.name,
                                        initial: resourceSettings
                                            .sourceProxies[module.id]?.url
                                            ?? ""
                                    )
                                }
                            )
                        }
                    }
                }
            }
        }
        .onAppear {
            systemStatus = ProxySettings.systemStatusText()
        }
        .sheet(item: $editorTarget) { target in
            ProxyAddressEditor(
                target: target,
                onSave: { address in
                    saveProxyAddress(address, for: target)
                },
                onCancel: {
                    // 选了「手动代理」又取消：明说没切换、
                    // 当前仍是什么，不让用户猜
                    if let moduleId = target.moduleId {
                        let mode = resourceSettings
                            .sourceProxies[moduleId]?.mode
                            ?? "follow"
                        proxyNotice = "已取消，未修改「\(target.name)」的代理（当前：\(Self.sourceModes.first { $0.0 == mode }?.1 ?? mode)）。"
                    } else {
                        let mode = resourceSettings.proxyMode
                        proxyNotice = "已取消，未切换到手动代理（当前：\(Self.modes.first { $0.0 == mode }?.1 ?? mode)）。"
                    }
                }
            )
            .solidSheet()
        }
    }

    private func selectSourceMode(_ mode: String, for module: InstalledModule) {
        switch mode {
        case "follow":
            resourceSettings.sourceProxies[module.id] = nil
        case "manual":
            // 同全局菜单（核验修复）：本函数只由站源
            // 菜单 onSelect 调用，sheet 延时一拍呈现
            // 防与菜单收起抢拍被吞
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.45
            ) {
                editorTarget = ProxyEditorTarget(
                    moduleId: module.id, name: module.name,
                    initial: resourceSettings.sourceProxies[module.id]?.url ?? ""
                )
            }
        default:
            resourceSettings.sourceProxies[module.id] =
                SourceProxySetting(mode: mode)
        }
    }

    private func saveProxyAddress(
        _ address: String, for target: ProxyEditorTarget
    ) {
        // 空地址保存 = 明确清除代理：全局切回自动、
        // 站源切回跟随全局，并给说明（不再静默丢弃）
        if address.isEmpty {
            if let moduleId = target.moduleId {
                resourceSettings.sourceProxies[moduleId] = nil
                proxyNotice = "已清除「\(target.name)」的代理，改为跟随全局。"
            } else {
                resourceSettings.proxyUrl = ""
                resourceSettings.proxyMode = "auto"
                proxyNotice = "已清除代理地址，连接方式改为自动。"
            }
            return
        }
        if let moduleId = target.moduleId {
            resourceSettings.sourceProxies[moduleId] =
                SourceProxySetting(mode: "manual", url: address)
            proxyNotice = "「\(target.name)」的代理已保存。"
        } else {
            resourceSettings.proxyMode = "manual"
            resourceSettings.proxyUrl = address
            proxyNotice = "代理地址已保存，连接方式为手动代理。"
        }
    }
}

private struct ProxyAddressEditor: View {
    let target: ProxyEditorTarget
    let onSave: (String) -> Void
    let onCancel: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    /// 格式无效时红字提示且不关页（不再存个无效
    /// 地址进去、回头页面才提示按直连处理）
    @State private var invalidHint = false
    /// 已明确保存/取消（核验修复）：下滑关闭不经工
    /// 具栏按钮，靠它在 onDisappear 区分——没走按钮
    /// 就消失 = 下滑取消，补走 onCancel 给说明；已
    /// 保存/已取消则不重复、不误报
    @State private var finished = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://127.0.0.1:7890", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Text("支持 HTTP、HTTPS、SOCKS5")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if invalidHint {
                        Text("代理地址格式无效，请检查后重试（需带主机，如 http://127.0.0.1:7890）。")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Text(target.moduleId == nil
                        ? "留空保存将清除代理地址，连接方式改为自动。"
                        : "留空保存将清除该站源的代理，改为跟随全局。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(target.moduleId == nil
                        ? "代理地址" : "\(target.name) · 代理地址")
                }
            }
            .navigationTitle("代理地址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        finished = true
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmed = address.trimmingCharacters(
                            in: .whitespaces
                        )
                        // 空地址也交回 onSave 明确清除；
                        // 非空但格式无效则红字提示不关页
                        if !trimmed.isEmpty,
                           ProxySettings.dictionary(
                               from: trimmed) == nil {
                            invalidHint = true
                            Haptics.error()
                            return
                        }
                        finished = true
                        onSave(trimmed)
                        dismiss()
                    }
                }
            }
            .onAppear { address = target.initial }
            .onChange(of: address) { _, _ in
                invalidHint = false
            }
            .onDisappear {
                // 下滑关闭（核验修复）：没点保存/取消就
                // 消失，按取消处理并给「已取消」说明，
                // 不再静默关掉让用户猜切没切手动代理
                guard !finished else { return }
                finished = true
                onCancel()
            }
        }
        // 弹窗底色由调用处 solidSheet() 实体化
    }
}

// MARK: - 诊断

/// 系统分享面板（生成文件后自动弹出，免连点两次：
/// 先点生成、再点一次才分享的旧流程已废）
private struct ActivityShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(
        context: Context
    ) -> UIActivityViewController {
        UIActivityViewController(
            activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(
        _ controller: UIActivityViewController, context: Context
    ) {}
}

struct DiagnosticsContent: View {
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @ObservedObject private var kernelMemory = KernelMemoryStore.shared

    @State private var exportURL: URL?
    /// 备份生成后自动弹分享（不再要连点两次）
    @State private var showExportShare = false
    @State private var showImporter = false
    /// 结果提示统一 alert（不再挂列表底部屏外）
    @State private var diagMessage: String?
    @State private var updateInfo: AppUpdateInfo?
    @State private var updateStatus: String?
    @State private var updateBusy = false
    @State private var updateTask: Task<Void, Never>?
    @State private var mergedIPAURL: URL?

    private var versionText: String {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? ""
        return version.isEmpty ? "版本未知" : "版本 \(version)"
    }

    var body: some View {
        // 一次算清（批次 B）：displayEntries 是排序计算
        // 属性、jobs 过滤旧版都在 body 里反复跑
        let kernelEntries = kernelMemory.displayEntries
        let activeJobs = downloadManager.jobs.filter {
            $0.state == "downloading" || $0.state == "converting"
        }.count
        return Group {
            GlassSettingsCard {
                ValueSettingsRow(
                    title: "绿果视频（原生版）", value: versionText
                )
                SettingsRowDivider()
                ValueSettingsRow(
                    title: "模块状态",
                    value: "已安装 \(moduleStore.modules.count) 个"
                        + (moduleStore.currentModule.map {
                            " · 当前：\($0.name)"
                        } ?? "")
                )
                SettingsRowDivider()
                ValueSettingsRow(
                    title: "下载任务",
                    value: "共 \(downloadManager.jobs.count) 个 · 进行中 "
                        + "\(activeJobs) 个"
                )
            }

            GlassSettingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("检查更新")
                        Spacer()
                        Button(updateBusy ? "取消" : "检查更新") {
                            if updateBusy {
                                updateTask?.cancel()
                            } else {
                                Haptics.tap()
                                checkAppUpdate()
                            }
                        }
                        .font(.subheadline)
                    }
                    if let updateStatus {
                        Text(updateStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let info = updateInfo,
                       AppUpdate.isNewer(info)
                           || info.isRollback {
                        HStack(spacing: 10) {
                            if info.hasDelta,
                               info.deltaFromBuild
                                   == AppUpdate.currentBuild {
                                Button("增量更新") {
                                    Haptics.tap()
                                    downloadDelta(info)
                                }
                                .disabled(updateBusy)
                            }
                            Button("全量下载") {
                                Haptics.tap()
                                downloadFull(info)
                            }
                            .disabled(updateBusy)
                        }
                        .font(.subheadline)
                    }
                    if let mergedIPAURL {
                        ShareLink(item: mergedIPAURL) {
                            Text("发送到 SideStore 安装")
                                .font(.subheadline)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            GlassSettingsCard {
                ValueSettingsRow(
                    title: "更新日志",
                    subtitle: "1.0.0 (249)：所有设置一页展开去二级，字幕/弹幕/流量并入播放，下载并入缓存，关于页按新样图去重，首页榜单/站源胶囊实心玻璃"
                )
            }
            GlassSettingsCard {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("内核记忆")
                            .foregroundStyle(.primary)
                        Spacer()
                        if !kernelMemory.entries.isEmpty {
                            Button("清除") {
                                Haptics.tap()
                                kernelMemory.clearAll()
                            }
                            .font(.subheadline)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                    }
                    Text("每个来源上次播成功用的内核，下次播放优先用它；播不起来会自动换另一个并更新记忆")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if kernelEntries.isEmpty {
                        Text("暂无记录")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(kernelEntries, id: \.key) { entry in
                            HStack {
                                Text(entry.source)
                                    .font(.subheadline)
                                Spacer()
                                Text(entry.kernel.displayName)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            GlassSettingsCard {
                NavigationLink {
                    PlaybackDiaryView()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("播放调试日记")
                                .foregroundStyle(.primary)
                            Text("查看并复制应用运行与播放器的详细事件日志")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // 「小窗对照实验」入口已删（修复轮 32 清理）：
            // 实验使命达成——2026-12-03 真机日记两次给出
            // possible=true，合成帧路径与全部前提已证通；
            // 实验文件 PiPControlExperiment.swift 一并移
            // 除，git 历史里可随时找回
            GlassSettingsCard {
                if let exportURL {
                    ShareLink(item: exportURL) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("导出备份")
                                    .foregroundStyle(.primary)
                                Text("备份已生成，点此再次分享。包含设置、外观、观看记录、下载记录和站源开关；不含已安装模块、源账号会话、绿果账号和视频文件，模块需从商店重装")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    ValueSettingsRow(
                        title: "导出备份",
                        subtitle: "包含设置、外观、观看记录、下载记录和站源开关；不含已安装模块、源账号会话、绿果账号和视频文件，模块需从商店重装",
                        action: {
                            do {
                                exportURL = try BackupService.exportArchive(
                                    dataDirectory: AppData.directory
                                )
                                Haptics.success()
                                // 生成即自动弹分享，不连点两次
                                showExportShare = true
                            } catch {
                                Haptics.error()
                                diagMessage = error.localizedDescription
                            }
                        }
                    )
                }
                SettingsRowDivider()
                ValueSettingsRow(
                    title: "恢复备份",
                    subtitle: "替换本机的设置、外观、观看记录、下载记录和站源开关；不恢复模块与账号会话，已下载视频保留，完成后重启应用生效",
                    action: { showImporter = true }
                )
            }
        }
        .sheet(isPresented: $showExportShare) {
            if let exportURL {
                ActivityShareSheet(url: exportURL)
            }
        }
        .alert(
            "诊断",
            isPresented: Binding(
                get: { diagMessage != nil },
                set: { if !$0 { diagMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) { diagMessage = nil }
        } message: {
            Text(diagMessage ?? "")
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.zip]
        ) { result in
            // 结果等 importer 关闭后再弹 alert，
            // 立刻呈现会被 importer 的关闭吞掉
            let text: String
            switch result {
            case .success(let url):
                do {
                    let count = try BackupService.restore(
                        archiveURL: url, dataDirectory: AppData.directory
                    )
                    text = "已恢复 \(count) 个文件，请从后台划掉应用后重新打开"
                } catch {
                    text = error.localizedDescription
                }
            case .failure(let error):
                text = error.localizedDescription
            }
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.6
            ) {
                diagMessage = text
            }
        }
    }
    private func checkAppUpdate() {
        updateBusy = true
        updateStatus = "检查中…"
        updateTask = Task {
            do {
                let info = try await AppUpdate.check()
                updateInfo = info
                if AppUpdate.isNewer(info) || info.isRollback {
                    let delta = info.hasDelta
                        && info.deltaFromBuild
                            == AppUpdate.currentBuild
                    updateStatus = (info.isBeta
                            ? "内测版 " : info.isRollback
                                ? "可回滚正式版 " : "新版本 ")
                        + "\(info.version)（\(info.build)）"
                        + (delta ? "，可增量更新" : "，全量下载")
                } else {
                    updateStatus = "已是最新版本"
                }
            } catch is CancellationError {
                updateStatus = "已取消检查"
            } catch {
                if Task.isCancelled {
                    updateStatus = "已取消检查"
                } else {
                    Haptics.error()
                    updateStatus = "检查失败："
                        + error.localizedDescription
                }
            }
            updateBusy = false
            updateTask = nil
        }
    }

    /// 全量包应用内下载（镜像主线+原线路兜底，
    /// 校验过了弹分享）；全线失败才提示重试，
    /// 不再把直链甩给浏览器下错都不知道
    private func downloadFull(_ info: AppUpdateInfo) {
        updateBusy = true
        mergedIPAURL = nil
        updateTask = Task {
            do {
                let url = try await AppUpdate.downloadFullIPA(
                    info) { status in
                    Task { @MainActor in updateStatus = status }
                }
                mergedIPAURL = url
                Haptics.success()
                updateStatus = "全量包已下载校验，发送到 SideStore "
                    + "覆盖安装（数据保留）"
            } catch is CancellationError {
                updateStatus = "全量下载已取消"
            } catch {
                if Task.isCancelled {
                    updateStatus = "全量下载已取消"
                } else {
                    Haptics.error()
                    updateStatus = "全量下载失败（"
                        + error.localizedDescription + "），稍后重试"
                }
            }
            updateBusy = false
            updateTask = nil
        }
    }

    private func downloadDelta(_ info: AppUpdateInfo) {
        updateBusy = true
        mergedIPAURL = nil
        updateTask = Task {
            do {
                let url = try await AppUpdate.downloadDeltaIPA(
                    info) { status in
                    Task { @MainActor in updateStatus = status }
                }
                mergedIPAURL = url
                Haptics.success()
                updateStatus = "增量包已合并，发送到 SideStore "
                    + "覆盖安装（数据保留）"
            } catch is CancellationError {
                updateStatus = "增量更新已取消"
            } catch {
                if Task.isCancelled {
                    updateStatus = "增量更新已取消"
                } else {
                    Haptics.error()
                    updateStatus = "增量失败（"
                        + error.localizedDescription
                        + "），请用全量下载"
                }
            }
            updateBusy = false
            updateTask = nil
        }
    }

}

/// 播放调试日记页，对齐 Flutter DiaryView：失败行标红，
/// 可复制全部、导出文本、清空。
struct PlaybackDiaryView: View {
    @ObservedObject private var diary = DiaryStore.shared
    @State private var exportURL: URL?
    /// 导出生成后自动弹分享（不再连点两次）
    @State private var showDiaryShare = false
    /// 「复制全部」反馈：按钮短暂变「已复制」
    @State private var copiedAll = false

    private static let failurePattern = try? NSRegularExpression(
        pattern: "err|fail|exception|异常|失败", options: [.caseInsensitive]
    )

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // 日记条目可达数千行（批次 B）：懒加载，
                // 不再一次把全部 Text 建出来
                LazyVStack(alignment: .leading, spacing: 3) {
                    Text(AppVersion.display)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if diary.entries.isEmpty {
                        Text("暂无记录")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(
                        Array(diary.entries.enumerated()), id: \.offset
                    ) { index, entry in
                        Text(entry)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(
                                isFailure(entry) ? .red : .primary
                            )
                            .textSelection(.enabled)
                            .id(index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .onAppear {
                if let last = diary.entries.indices.last {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
        .navigationTitle("播放调试日记")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showDiaryShare) {
            if let exportURL {
                ActivityShareSheet(url: exportURL)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = diary.fullText
                    Haptics.success()
                    copiedAll = true
                    Task {
                        try? await Task.sleep(
                            nanoseconds: 2_000_000_000)
                        copiedAll = false
                    }
                } label: {
                    Label(
                        copiedAll ? "已复制" : "复制全部",
                        systemImage: copiedAll
                            ? "checkmark" : "doc.on.doc")
                }
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Button {
                        let url = FileManager.default.temporaryDirectory
                            .appendingPathComponent("lvguo-diary.txt")
                        do {
                            try diary.fullText.write(
                                to: url, atomically: true,
                                encoding: .utf8
                            )
                            exportURL = url
                            Haptics.success()
                            // 生成即自动弹分享，不连点两次
                            showDiaryShare = true
                        } catch {
                            Haptics.error()
                        }
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                }
                Button(role: .destructive) {
                    Haptics.tap()
                    diary.clear()
                    exportURL = nil
                } label: {
                    Label("清空", systemImage: "trash")
                }
            }
        }
    }

    private func isFailure(_ entry: String) -> Bool {
        let range = NSRange(entry.startIndex..., in: entry)
        return Self.failurePattern?.firstMatch(in: entry, range: range)
            != nil
    }

}
