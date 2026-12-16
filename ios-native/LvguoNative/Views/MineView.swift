import SwiftUI
import WebKit

/// 我的：照搬 Flutter mine_page.dart 的结构——页头下一列
/// 设置分组入口卡（内容层卡片，批次 B 起不用液态玻璃，
/// 玻璃只留浮层），点开进各自的子页。分组与原版设置页同序：
/// 外观 / 播放 / 弹幕 / 下载 / 存储 / 代理 / 诊断（摸鱼组是
/// 桌面端专属，iOS 上原版也不显示）。底栏历史页签被外观
/// 设置关掉时，这里补一个观看记录入口（原版语义）。
struct MineView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var historyStore: HistoryStore
    @State private var loginWebTarget: ModuleLoginWebTarget?
    @State private var loginNotice: LoginNotice?
    @State private var invokingModuleId: String?
    @State private var syncingModuleId: String?
    @State private var statusModuleId: String?
    /// 登录页关掉后要自动同步历史的模块（修复轮 35，
    /// 用户口径「登录了就抓取」）：唤起登录时若模块声
    /// 明了 historySyncEntry 就登记，网页页一关就同步
    @State private var syncAfterLoginId: String?
    /// 本次登录页的会话收集盒（关页后 cookie 全量交
    /// 模块；target 置 nil 后靠它留住快照）
    @State private var lastLoginSession: ModuleLoginSessionBox?
    /// 已登录模块的账号资料（2.2.20）：顶部登录区显
    /// 示的头像 + 账号名；多个模块时取第一个已登录
    /// 的，都没登录时为 nil
    @State private var loggedInProfile: ModuleAccountProfile?
    /// 多账号槽位（三平台）：当前源各平台登录态，
    /// refreshLoginProfile 从 status.accounts 填
    @State private var accountSlots: [ModuleAccountSlot] = []
    @State private var busyAccountId: String?
    /// 账号资料刷新单飞：onAppear/切源/源更新/登录
    /// 关页可并发触发，status 只发一轮；在途时新请
    /// 求记 pending，当前轮完再补一轮不丢刷新
    @State private var refreshingProfile = false
    @State private var profileRefreshPending = false
    /// 当前源已登录且带短视频账号体系时的调用入口
    /// （关注/粉丝列表用）：refreshLoginProfile 查
    /// status 时顺带登记，body 里不现取 provider
    /// （取入口可能读模块文件，不进渲染路径）；
    /// 没登记时关注/粉丝只显示数字不可点
    @State private var socialProvider: ModuleProvider?
    /// 列表里取消/重新关注的本地增量 + 增量对应
    /// 的源计数基线：源取关不更新资料快照，返回
    /// 我的页刷新会拿旧数冲掉本地增减；源计数与
    /// 基线一致时继续叠增量，源计数变了（已追上
    /// 或外部变化）就清增量以源为准
    @State private var followingCountDelta = 0
    @State private var followingCountBaseline: Int?
    /// 已登录的模块 id 集合（退出登录入口门控）：
    /// refreshLoginProfile 逐个查 status 时一并收集，
    /// 只有真已登录的模块行才显示「退出登录」
    @State private var loggedInModuleIds: Set<String> = []
    /// 待确认退出登录的模块（确认弹窗呈现目标）
    @State private var pendingLogoutModule: InstalledModule?
    /// 正在退出登录的模块 id（按钮转圈防连点）
    @State private var loggingOutModuleId: String?
    /// 资源页全屏呈现（2.2.21）：资源页自带
    /// NavigationStack，不能走 entry 的 NavigationLink
    /// 嵌套进「我的」的栈（内栈会吞掉返回按钮）——
    /// 改走 fullScreenCover，关页按钮见 ResourcesView
    @State private var showResources = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    moduleLoginSection
                    // 资源入口（2.2.21，用户定）：底栏资源
                    // 页签已改成收藏，资源页搬进「我的」、
                    // 放在「外观」上面
                    buttonEntry(
                        icon: "square.stack.3d.up.fill",
                        title: "资源",
                        subtitle: "站源模块管理"
                    ) {
                        showResources = true
                    }
                    entry(
                        icon: "paintpalette",
                        title: "外观",
                        subtitle: appearanceSummary
                    ) {
                        AppearanceSettingsView()
                    }
                    entry(
                        icon: "play.circle",
                        title: "播放",
                        subtitle: "倍速、静音、跳过片头片尾、手势与显示"
                    ) {
                        PlaybackSettingsView()
                    }
                    entry(
                        icon: "captions.bubble",
                        title: "弹幕",
                        subtitle: "字号、颜色、显示区域与屏蔽词"
                    ) {
                        DanmakuSettingsView()
                    }
                    entry(
                        icon: "arrow.down.circle",
                        title: "下载",
                        subtitle: "默认画质、VIP 集、同时下载数量"
                    ) {
                        DownloadSettingsView()
                    }
                    entry(
                        icon: "folder",
                        title: "存储",
                        subtitle: "下载目录、清理缓存、删除全部数据"
                    ) {
                        StorageSettingsView()
                    }
                    entry(
                        icon: "globe",
                        title: "代理",
                        subtitle: "连接方式、代理地址"
                    ) {
                        ProxySettingsView()
                    }
                    entry(
                        icon: "list.bullet.clipboard",
                        title: "诊断",
                        subtitle: "播放调试日记、备份与恢复"
                    ) {
                        DiagnosticsView()
                    }
                    if !appearance.historyTab {
                        entry(
                            icon: "clock.arrow.circlepath",
                            title: "观看记录",
                            subtitle: "底栏历史页签已关闭，从这里打开"
                        ) {
                            HistoryView()
                        }
                    }
                    Text(AppVersion.display)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
                .padding(16)
            }
            .background(
                LinearGradient(
                    colors: [
                        appearance.themeColor.seed.opacity(0.10),
                        Color(.systemBackground),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()
            )
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
            // 模块自有登录页（修复轮 35）：与资源页同一套
            // 网页页 UA 与模块取流对齐，关页 cookie 全量交模块 pullSession
            .sheet(item: $loginWebTarget, onDismiss: handleLoginSheetDismiss) { target in
                ModuleLoginPopupView(target: target) {
                    loginWebTarget = nil
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .solidSheet()
                .onAppear { Haptics.tap() }
            }
            // 资源页全屏呈现（2.2.21）：见 showResources
            // 的注释——不用 NavigationLink 嵌套进栈
            .fullScreenCover(isPresented: $showResources) {
                ResourcesView(onDismiss: { showResources = false })
            }
            .alert(
                "模块登录",
                isPresented: Binding(
                    get: { loginNotice != nil },
                    set: { if !$0 { loginNotice = nil } }
                )
            ) {
                Button("好", role: .cancel) { loginNotice = nil }
            } message: {
                Text(loginNotice?.text ?? "")
            }
            // 退出登录确认：清的是模块自己的会话，本地
            // 历史/收藏不受影响，文案说清再让用户点
            .confirmationDialog(
                "退出模块「\(pendingLogoutModule?.name ?? "")」的账号？",
                isPresented: Binding(
                    get: { pendingLogoutModule != nil },
                    set: { if !$0 { pendingLogoutModule = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("退出登录", role: .destructive) {
                    if let module = pendingLogoutModule {
                        Task { await invokeLogout(module) }
                    }
                    pendingLogoutModule = nil
                }
                Button("取消", role: .cancel) {
                    pendingLogoutModule = nil
                }
            } message: {
                Text("只退出该模块的账号会话，本机观看历史和收藏保留。")
            }
            // 进页刷新顶部账号资料（2.2.20）：已登录
            // 就显示模块给的头像 + 账号名
            .onAppear {
                Task { await refreshLoginProfile() }
            }
            // 切源后账号卡跟随当前源刷新（只显示当前源登录）
            .onChange(of: moduleStore.moduleRevision) { old, new in
                // 当前源刚更新：账号卡按新源 status 重刷
                let current = moduleStore.currentSourceId
                guard new[current] != old[current] else { return }
                Task { await refreshLoginProfile() }
            }
            .onChange(of: moduleStore.currentSourceId) { _, _ in
                loggedInProfile = nil
                socialProvider = nil
                followingCountDelta = 0
                followingCountBaseline = nil
                loggedInModuleIds = []
                Task { await refreshLoginProfile() }
            }
        }
    }

    private var appearanceSummary: String {
        let mode = AppearanceStore.themeModes
            .first { $0.0 == appearance.themeMode }?.1 ?? "跟随系统"
        let display = AppearanceStore.displayModes
            .first { $0.0 == appearance.displayMode }?.1 ?? "自动识别设备"
        return [mode, appearance.themeColor.label, display]
            .joined(separator: " · ")
    }

    /// 入口行共用外观（2.2.21）：entry（跳转）与
    /// buttonEntry（动作，如全屏打开资源页）同一套
    /// 玻璃行，只差外层是 NavigationLink 还是 Button
    private func entryLabel(
        icon: String, title: String, subtitle: String
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(height: 72)
        // 入口卡是内容层（批次 B）：不用液态玻璃，
        // 半透明次级底 + 细描边压在主题渐变上，
        // 玻璃只留系统浮层（底栏/工具栏）
        .background(
            Color.primary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 20)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }

    private func entry<Destination: View>(
        icon: String, title: String, subtitle: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            entryLabel(icon: icon, title: title, subtitle: subtitle)
        }
        .buttonStyle(.plain)
    }

    /// 动作型入口行（2.2.21）：不跳转，只执行动作
    private func buttonEntry(
        icon: String, title: String, subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            entryLabel(icon: icon, title: title, subtitle: subtitle)
        }
        .buttonStyle(.plain)
    }

    // 「旧版数据迁移」卡片已删（修复轮 32）：旧 Flutter
    // 版数据早已搬完，Migration 整模块移除（见 App 入
    // 口同轮改动），我的页不再展示迁移状态

    // MARK: - 模块登录区（修复轮 35）

    /// 顶部登录区数据源：门控统一读数据层
    /// supportsAccount；只显示当前源的登录（用户定：切换哪个源就用
    /// 哪个源的登录，不堆叠全部源，参考安卓端）：
    /// 当前源没有账号体系时顶部账号卡整块不出现
    private var loginModules: [InstalledModule] {
        guard let current = moduleStore.currentModule,
              current.manifest?.supportsAccount == true
        else { return [] }
        return [current]
    }

    /// 顶部登录区：用户定放「我的」页最上面。登录页与
    /// 登录流程归模块（loginEntry 唤起、返回 url 开模
    /// 块自有页面），宿主只放入口；声明了同步命令的模
    /// 块多一个「同步历史」，登录页关闭后也会自动同
    /// 步一次（用户口径：登录了就抓取）
    @ViewBuilder
    private var moduleLoginSection: some View {
        let modules = loginModules
        if !modules.isEmpty {
            // 顶部紧凑：头像/昵称与关注/粉丝同一行，
            // 按钮行只留按钮（模块名已在「当前源」
            // 里，不再重复摆一行）
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    if let avatarURL = loggedInProfile?.avatarURL {
                        // 已登录且模块给了头像（2.2.20）：圆
                        // 形头像；拉取失败时回退通用图标
                        AsyncImage(url: avatarURL) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFill()
                            default:
                                Image(systemName: "person.circle.fill")
                                    .font(.system(size: 40))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 40, height: 40)
                        .clipShape(Circle())
                    } else {
                        Image(systemName: "person.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                            .frame(width: 40, height: 40)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loggedInProfile?.displayName ?? "模块登录")
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text("当前源 · \(modules[0].name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    // 关注/粉丝（短视频账号口径）：源
                    // status 给了才显示，没给不摆假 0；
                    // 带短视频账号体系时可点进列表
                    if let profile = loggedInProfile,
                       profile.loggedIn,
                       profile.hasFollowingCount
                        || profile.hasFollowerCount {
                        HStack(spacing: 20) {
                            if profile.hasFollowingCount {
                                socialStatEntry(
                                    profile.followingCount,
                                    "关注", kind: .following)
                            }
                            if profile.hasFollowerCount {
                                socialStatEntry(
                                    profile.followerCount,
                                    "粉丝", kind: .followers)
                            }
                        }
                    }
                }
                ForEach(modules) { module in
                    moduleLoginRow(module)
                    if module.manifest?.hasMultiAccount == true,
                       !accountSlots.isEmpty {
                        ForEach(accountSlots) { slot in
                            accountSlotRow(module, slot)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 20)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
        }
    }

    /// 关注/粉丝数字（我的页账号卡）：登记了
    /// socialProvider（已登录+短视频账号体系）
    /// 时整块可点进对应列表，否则只显示数字
    @ViewBuilder
    private func socialStatEntry(
        _ value: Int, _ label: String, kind: SocialListKind
    ) -> some View {
        if let provider = socialProvider {
            NavigationLink {
                SocialListView(
                    provider: provider, kind: kind,
                    onFollowingCountChange: {
                        adjustFollowingCount($0)
                    })
            } label: {
                socialStat(value, label, tappable: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label)列表")
        } else {
            socialStat(value, label, tappable: false)
        }
    }

    private func socialStat(
        _ value: Int, _ label: String, tappable: Bool
    ) -> some View {
        VStack(spacing: 2) {
            Text(ShortCount.text(value))
                .font(.headline)
                .foregroundStyle(.primary)
            HStack(spacing: 1) {
                Text(label)
                if tappable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7, weight: .bold))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    /// 列表里取消/重新关注后顶部关注数即时增减
    /// （status 是旧快照、刷新也可能拿不到新数，
    /// 先本地跟随，下次资料刷新以源为准）
    private func adjustFollowingCount(_ delta: Int) {
        followingCountDelta += delta
        guard var profile = loggedInProfile else { return }
        profile.followingCount = max(
            0, profile.followingCount + delta)
        loggedInProfile = profile
    }

    /// 小胶囊按钮（顶部账号卡专用）：单行不换行不
    /// 截断、fixedSize 锁定固有尺寸——之前用
    /// .bordered + .large 时按钮被撑成巨大椭圆、
    /// 文字还换行/截断（真机截图）
    private func capsuleLabel(
        _ title: String, busy: Bool,
        prominent: Bool = false, destructive: Bool = false
    ) -> some View {
        Group {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(prominent ? Color(.systemBackground) : nil)
            } else {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 14)
        .frame(height: 32)
        .foregroundStyle(
            prominent ? Color(.systemBackground)
                : destructive ? Color.red : Color.primary
        )
        .background(
            prominent ? Color.primary
                : destructive ? Color.red.opacity(0.10)
                : Color.primary.opacity(0.08),
            in: Capsule()
        )
        .contentShape(Capsule())
    }

    private func moduleLoginRow(_ module: InstalledModule) -> some View {
        HStack(spacing: 8) {
            // 模块名已在顶部「当前源」显示，这里只
            // 留按钮靠右（顶部紧凑）
            Spacer(minLength: 8)
            // 同步历史只认 history 能力（用户定：只有
            // 绿果/抖音带账号同步，其他源不显示）；
            // 抖音补声明 history 后显示
            if module.manifest?.hasHistoryCapability == true {
                Button {
                    Task { await invokeSyncHistory(module) }
                } label: {
                    capsuleLabel(
                        "同步历史", busy: syncingModuleId == module.id
                    )
                }
                .buttonStyle(.plain)
                .disabled(syncingModuleId != nil)
            }
            // 退出登录：仅已登录且模块有账号体系时出
            // 现（没声明登录的模块不显示）；先确认再退
            if loggedInModuleIds.contains(module.id),
               module.manifest?.supportsAccount == true,
               module.manifest?.hasMultiAccount != true {
                Button(role: .destructive) {
                    pendingLogoutModule = module
                } label: {
                    capsuleLabel(
                        "退出登录",
                        busy: loggingOutModuleId == module.id,
                        destructive: true
                    )
                }
                .buttonStyle(.plain)
                .disabled(loggingOutModuleId != nil)
            }
            // 登录与退出登录只显其一：已登录只出退出
            if !loggedInModuleIds.contains(module.id),
               module.manifest?.hasLoginEntry == true,
               module.manifest?.hasMultiAccount != true {
                Button {
                    Task { await invokeLogin(module) }
                } label: {
                    capsuleLabel(
                        "登录",
                        busy: invokingModuleId == module.id,
                        prominent: true
                    )
                }
                .buttonStyle(.plain)
                .disabled(invokingModuleId != nil)
            } else if !loggedInModuleIds.contains(module.id),
                      module.manifest?.capabilities.contains("login") == true {
                Button {
                    Task { await invokeAccountStatus(module) }
                } label: {
                    capsuleLabel("账号状态", busy: statusModuleId == module.id)
                }
                .buttonStyle(.plain)
                .disabled(statusModuleId != nil)
            }
        }
    }

    /// 多账号一行：平台名 + 登录态/账号名，右侧
    /// 登录/退出只动这一个平台账号
    private func accountSlotRow(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) -> some View {
        HStack(spacing: 8) {
            Text(slot.name)
                .font(.subheadline.weight(.medium))
            Text(slot.sessionExpired
                 ? "登录已失效"
                 : (slot.sessionStale
                    ? "登录可能已失效"
                    : (slot.loggedIn
                       ? (slot.accountName.isEmpty
                          ? "已登录" : slot.accountName)
                       : "未登录")))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if slot.needsRelogin {
                Button {
                    Task { await invokeSlotLogin(module, slot) }
                } label: {
                    capsuleLabel(
                        "重新登录",
                        busy: busyAccountId == slot.id,
                        prominent: true)
                }
                .buttonStyle(.plain)
                .disabled(busyAccountId != nil)
            }
            if slot.loggedIn {
                Button {
                    Task { await invokeSlotLogout(module, slot) }
                } label: {
                    capsuleLabel(
                        "退出", busy: busyAccountId == slot.id,
                        destructive: true)
                }
                .buttonStyle(.plain)
                .disabled(busyAccountId != nil)
            } else {
                Button {
                    Task { await invokeSlotLogin(module, slot) }
                } label: {
                    capsuleLabel(
                        slot.needsRelogin ? "重新登录" : "登录",
                        busy: busyAccountId == slot.id,
                        prominent: true)
                }
                .buttonStyle(.plain)
                .disabled(busyAccountId != nil)
            }
        }
    }

    private func invokeSlotLogin(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) async {
        guard let provider = moduleStore.provider(for: module.id)
        else { return }
        busyAccountId = slot.id
        defer { busyAccountId = nil }
        do {
            let result = try await provider.login(accountId: slot.id)
            handleLoginResult(
                result, module: module, accountId: slot.id)
        } catch {
            loginNotice = LoginNotice(
                text: "\(slot.name)登录唤起失败：\(error)")
        }
    }

    private func invokeSlotLogout(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) async {
        guard let provider = moduleStore.provider(for: module.id)
        else { return }
        busyAccountId = slot.id
        defer { busyAccountId = nil }
        do {
            // 先向源要本平台 cookie 域名（loginPage
            // 本地返回、不发请求）：三家共用一个数据
            // 存储，退一家只删这一家的 cookie，整库
            // 清会把另两家一起踢掉；不删则网页仍登
            // 录、下次 pullSession 又交回旧会话
            var domains: [String] = []
            if let raw = try? await provider.login(
                accountId: slot.id),
               let dict = raw as? [String: Any] {
                domains = JSON.dictStringArray(
                    dict["cookieDomains"])
            }
            _ = try await provider.logout(accountId: slot.id)
            if !domains.isEmpty {
                let store = ModuleWebDataStore.store(
                    for: module.id).httpCookieStore
                let normalized = domains.map {
                    $0.lowercased().trimmingCharacters(
                        in: CharacterSet(charactersIn: "."))
                }
                for cookie in await store.allCookies() {
                    let domain = cookie.domain.lowercased()
                        .trimmingCharacters(
                            in: CharacterSet(charactersIn: "."))
                    if normalized.contains(where: {
                        domain == $0
                            || domain.hasSuffix("." + $0)
                    }) {
                        await store.deleteCookie(cookie)
                    }
                }
            }
            await refreshLoginProfile()
        } catch {
            loginNotice = LoginNotice(
                text: "\(slot.name)退出失败：\(error)")
        }
    }

    /// 唤起模块自己的登录流程（与资源页同一通道）：
    /// 日记只记模块 id 与命令名，不记返回内容
    private func invokeLogin(_ module: InstalledModule) async {
        guard let provider = moduleStore.provider(for: module.id) else {
            loginNotice = LoginNotice(
                text: "模块「\(module.name)」当前不可用，无法打开登录。"
            )
            return
        }
        invokingModuleId = module.id
        defer { invokingModuleId = nil }
        DiaryStore.shared.add(
            "模块登录入口（我的页）：唤起模块 \(module.id) 的登录流程（命令 \(provider.manifest.loginEntry)）"
        )
        do {
            let result = try await provider.login()
            handleLoginResult(result, module: module)
        } catch {
            Haptics.error()
            loginNotice = LoginNotice(
                text: "模块「\(module.name)」登录唤起失败：\(error)"
            )
        }
    }

    /// 登录命令返回值的通用解读（与资源页一致）：字典
    /// 带 url → 打开模块自有登录页（并登记关页后自动
    /// 同步）；带 message 或纯字符串 → 展示文案；其
    /// 余 → 视为流程已由模块接管
    private func handleLoginResult(
        _ result: Any?, module: InstalledModule,
        accountId: String = ""
    ) {
        if let dict = result as? [String: Any] {
            // 防互踢（抖音 1.0.11）：已登录不开登录页
            if (dict["alreadyLoggedIn"] as? Bool) == true
                || (dict["skipLoginPage"] as? Bool) == true
                || (dict["doNotOpen"] as? Bool) == true {
                Haptics.success()
                loginNotice = LoginNotice(
                    text: "模块「\(module.name)」已登录，无需重复登录。"
                )
                Task { await refreshLoginProfile() }
                return
            }
            let urlText = JSON.nativeText(dict["url"])
            if let url = URL(string: urlText),
               let scheme = url.scheme?.lowercased(),
               scheme == "https" || scheme == "http" {
                // 登录关页必调 pullSession（去 history
                // 门控）：无历史能力的模块也要把登录会
                // 话与 cookie 交回去
                syncAfterLoginId = module.id
                // 多账号：accountId 以槽位传入为准，
                // 登录返回自带 accountId/platform 兜底；
                // 关页 pullSession 必须带回（三平台缺
                // 了必抛错、登录存不进去）
                let slotId = accountId.isEmpty
                    ? JSON.dictString(
                        dict["accountId"] ?? dict["platform"])
                    : accountId
                let target = ModuleLoginWebTarget(
                    url: url, moduleId: module.id,
                    title: module.name,
                    userAgent: JSON.dictString(dict["userAgent"]),
                    accountId: slotId,
                    cookieDomains: JSON.dictStringArray(
                        dict["cookieDomains"])
                )
                lastLoginSession = target.session
                loginWebTarget = target
                return
            }
            let text = JSON.dictString(dict["message"])
            if !text.isEmpty {
                loginNotice = LoginNotice(text: text)
                return
            }
        }
        if let text = result as? String, !text.isEmpty {
            loginNotice = LoginNotice(text: text)
            return
        }
        loginNotice = LoginNotice(
            text: "模块「\(module.name)」的登录流程已唤起。"
        )
    }

    /// 刷新顶部账号资料（2.2.20）：逐个读登录模块
    /// 的 status，取第一个已登录的；都不登录或都查
    /// 不到时清掉，顶部回落通用图标 +「模块登录」
    private func refreshLoginProfile() async {
        if refreshingProfile {
            profileRefreshPending = true
            return
        }
        refreshingProfile = true
        defer { refreshingProfile = false }
        await refreshLoginProfileOnce()
        while profileRefreshPending {
            profileRefreshPending = false
            await refreshLoginProfileOnce()
        }
    }

    private func refreshLoginProfileOnce() async {
        // 逐个查完（不再首个已登录就返回）：顶部资料
        // 取第一个已登录的，同时收集全部已登录模块
        // id 给退出登录入口门控
        var firstProfile: ModuleAccountProfile?
        var firstSocialProvider: ModuleProvider?
        var loggedInIds: Set<String> = []
        for module in loginModules {
            guard let provider = moduleStore.provider(for: module.id)
            else { continue }
            guard let profile = await provider.accountProfile()
            else { continue }
            if !profile.accounts.isEmpty {
                accountSlots = profile.accounts
            }
            if profile.loggedIn {
                loggedInIds.insert(module.id)
                if firstProfile == nil {
                    firstProfile = profile
                    // 关注/粉丝列表入口：已登录且带短
                    // 视频账号体系才登记（数字可点）
                    if provider.supportsShortVideo {
                        firstSocialProvider = provider
                    }
                }
            }
        }
        // 本地关注增量跨刷新保留（见
        // followingCountDelta 注释）
        if var profile = firstProfile,
           profile.hasFollowingCount {
            if let baseline = followingCountBaseline,
               profile.followingCount == baseline {
                profile.followingCount = max(
                    0, profile.followingCount
                        + followingCountDelta)
            } else {
                followingCountBaseline = profile.followingCount
                followingCountDelta = 0
            }
            firstProfile = profile
        } else if firstProfile == nil {
            followingCountDelta = 0
            followingCountBaseline = nil
        }
        if loginModules.isEmpty
            || loginModules[0].manifest?.hasMultiAccount != true {
            accountSlots = []
        }
        loggedInProfile = firstProfile
        socialProvider = firstSocialProvider
        loggedInModuleIds = loggedInIds
    }

    /// 退出登录：调数据层 provider.logout()（模块
    /// accountEntry("logout") + status 复查），以复
    /// 查结果为准提示，不假报成功；完了刷新账号状
    /// 态展示（顶部资料 + 退出按钮随之消失）
    @MainActor
    private func invokeLogout(_ module: InstalledModule) async {
        guard let provider = moduleStore.provider(for: module.id) else {
            loginNotice = LoginNotice(
                text: "模块「\(module.name)」当前不可用，无法退出登录。"
            )
            return
        }
        loggingOutModuleId = module.id
        defer { loggingOutModuleId = nil }
        DiaryStore.shared.add(
            "退出登录入口（我的页）：模块 \(module.id)"
        )
        do {
            let loggedOut = try await provider.logout()
            // accountEntry logout 已成功（未抛错）：清
            // 该模块登录页 cookie 库，防下次登录
            // pullSession 交回旧会话；只清本模块登记
            // 的会话盒，不影响其他源
            let cleared = ModuleLoginSessionBox
                .clearForLogout(moduleId: module.id)
            if lastLoginSession?.moduleId == module.id {
                lastLoginSession?.discard()
                lastLoginSession = nil
            }
            DiaryStore.shared.add(
                "退出登录清登录页 cookie：模块 \(module.id)（\(cleared ? "残留会话盒已清" : "无残留会话盒")）"
            )
            await refreshLoginProfile()
            loginNotice = LoginNotice(
                text: loggedOut
                    ? "已退出模块「\(module.name)」的账号。"
                    : "模块「\(module.name)」退出后状态未确认，请刷新查看账号状态。"
            )
        } catch {
            DiaryStore.shared.add(
                "退出登录失败：模块 \(module.id)（\(error)）"
            )
            loginNotice = LoginNotice(
                text: "退出登录失败：\(error)"
            )
        }
    }

    /// 登录页关闭后（修复轮 39）：先让模块经会话桥
    /// 取回登录会话（pullSession），再自动同步一次
    /// 历史到本机
    private func handleLoginSheetDismiss() {
        guard let moduleId = syncAfterLoginId else { return }
        syncAfterLoginId = nil
        let payload = lastLoginSession?.payload
        // payload 已取出（值拷贝），清登录页 cookie
        // 库与快照，不留旧会话给下次 pullSession
        lastLoginSession?.discard()
        lastLoginSession = nil
        guard let module = loginModules.first(where: { $0.id == moduleId })
        else { return }
        Task {
            if let provider = moduleStore.provider(for: module.id) {
                _ = await provider.pullSession(payload: payload)
            }
            // 关页后刷新顶部资料（2.2.20）：刚登上的
            // 账号头像 + 名字立即显示出来
            await refreshLoginProfile()
            if loggedInModuleIds.contains(module.id) {
                Haptics.success()
            }
            // 登录后自动同步一次（只认 history 能力，
            // 无账号同步的源不触发）
            if module.manifest?.hasHistoryCapability == true {
                await invokeSyncHistory(module)
            }
        }
    }

    /// 同步历史：共享入口 HistorySyncRunner（与资源
    /// 页、安卓 syncHistory 同一条逻辑）
    private func invokeSyncHistory(_ module: InstalledModule) async {
        syncingModuleId = module.id
        defer { syncingModuleId = nil }
        let text = await HistorySyncRunner.run(
            module: module,
            provider: moduleStore.provider(for: module.id),
            historyStore: historyStore
        )
        loginNotice = LoginNotice(text: text)
    }

    /// 账号状态（修复轮 37）：单入口模块没有自有登录
    /// 页时，「我的」页给一个状态查询——经 accountEntry
    /// 查 status 并展示。只查状态，不做登录动作；日
    /// 记只记登录与否，不记账号名
    private func invokeAccountStatus(_ module: InstalledModule) async {
        guard let provider = moduleStore.provider(for: module.id) else {
            loginNotice = LoginNotice(
                text: "模块「\(module.name)」当前不可用，无法查询状态。"
            )
            return
        }
        statusModuleId = module.id
        defer { statusModuleId = nil }
        if let summary = await provider.accountStatusSummary() {
            DiaryStore.shared.add(
                "账号状态查询：模块 \(module.id)（\(summary.hasPrefix("已登录") ? "已登录" : "未登录")）"
            )
            loginNotice = LoginNotice(
                text: "模块「\(module.name)」账号状态：\(summary)。"
                    + (summary == "未登录"
                        ? "登录请在模块自己的登录页完成。"
                        : "")
            )
        } else {
            loginNotice = LoginNotice(
                text: "模块「\(module.name)」没有返回账号状态。"
            )
        }
    }
}

/// 登录区文案提示的呈现目标（修复轮 35）
private struct LoginNotice: Identifiable {
    let id = UUID()
    let text: String
}

/// 倍速显示：用普通字符串拼（Swift 字符串插值给最短形，
/// 1.0 → "1.0"），与 Dart 的 '${speed}x' 一致。
/// 绝不能直接写进 Text 的插值——那会按 %f 输出 "1.000000x"。
func speedLabel(_ speed: Double) -> String {
    "\(speed)x"
}

/// 播放设置子页：内容与 Flutter 设置页「播放」组一致。
struct PlaybackSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    /// 日记上报令牌草稿（2.2.6 线 3）：真值只存 Keychain，
    /// 本 State 仅作安全输入框的编辑缓冲，进页时从
    /// Keychain 载入、改动即写回（不经 SettingsStore，
    /// 不落设置 JSON 明文）
    @State private var diaryTokenDraft = ""
    @State private var diaryTokenLoaded = false
    /// 令牌保存失败标记（2.2.7）：写入 Keychain 后回读
    /// 不一致时置位，字段下方红字提示，不再静默无痕
    @State private var diaryTokenSaveFailed = false
    /// 连接状态显示（2.2.7）：从 DiaryUploader 的最近
    /// 一次检测记录刷新，检测本身在上报器里跑
    @State private var diaryConnState: DiaryConnectionState?
    @State private var diaryConnCheckedAt: Date?
    @State private var diaryConnCurrent = false
    @State private var diaryConnChecking = false
    /// 手动上报结果行（2.2.7）：点「立即上报全部日
    /// 记」后把结果显示在这里，同时上报器写日记行
    @State private var diaryUploadStatusText: String?
    @State private var diaryUploadBusy = false

    private static let speeds: [Double] = [0.5, 0.75, 1.0, 1.1, 1.25, 1.5, 2.0, 3.0]
    private static let introOptions: [(Int, String)] = [
        (0, "关闭"), (5, "5 秒"), (10, "10 秒"), (15, "15 秒"), (30, "30 秒"),
    ]
    private static let outroOptions: [(Int, String)] = [
        (0, "关闭"), (10, "10 秒"), (30, "30 秒"), (60, "60 秒"), (90, "90 秒"),
    ]
    private static let boostSpeeds: [Double] = [1.5, 2.0, 2.5, 3.0, 4.0]

    var body: some View {
        List {
            // 播放内核（修复轮 18）：自动 = 按来源记忆
            // 与失败自动换核（原行为）；系统 / 软件 =
            // 强制先走所选内核。所选内核结构上播不了
            // 的内容（如加密流选了系统内核）会明确提示
            // 后回退，不静默换核
            Section {
                Picker("播放内核", selection: $settings.kernelPreference) {
                    ForEach(KernelPreference.allCases, id: \.self) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
            } footer: {
                Text("自动：按来源记忆选内核、播不了自动换。系统 / 软件：所有内容先走所选内核；加密流只能用软件内核、只有播放列表文本的内容只能用系统内核，遇到这类内容会提示后回退。")
            }
            Picker("默认倍速", selection: $settings.speed) {
                ForEach(Self.speeds, id: \.self) { speed in
                    Text(speedLabel(speed)).tag(speed)
                }
            }
            .pickerStyle(.inline)
            Toggle(isOn: $settings.startMuted) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("默认静音播放")
                    Text("打开后每次进播放先静音，点音量按钮恢复声音")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // 注意：Flutter 设置页没有「自动连播」开关条目——
            // 只有 PlaybackPreferences.autoAdvance 字段（默认开）
            // 与播放逻辑。按先照搬原则此处不摆开关，字段与
            // 默认值在 SettingsStore 里保留、行为不变。
            Picker("跳过片头", selection: $settings.skipIntroSeconds) {
                ForEach(Self.introOptions, id: \.0) { option in
                    Text(option.1).tag(option.0)
                }
            }
            Picker("跳过片尾", selection: $settings.skipOutroSeconds) {
                ForEach(Self.outroOptions, id: \.0) { option in
                    Text(option.1).tag(option.0)
                }
            }
            Toggle(isOn: $settings.keepScreenAwake) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("播放时保持屏幕常亮")
                    Text("播放中禁止自动熄屏，退出播放后恢复")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $settings.recordHistory) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("记录观看历史")
                    Text("关闭后不再保存观看进度与历史")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // 后台播放总开关（2.2.4，用户《后台播放标准》）：
            // 默认开；关 = 退后台即暂停。自动小窗从下方
            // 「手势与显示」组归位到此行下方——它只在
            // 后台播放开时生效，本就是这一对（同一绑定
            // $settings.autoPictureInPicture，存储不变）
            Toggle(isOn: $settings.backgroundPlaybackEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("后台播放")
                    Text("切到其他应用或锁屏时继续播放，关闭后退到后台即暂停")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle("自动画中画", isOn: $settings.autoPictureInPicture)
            // 日记上报入口：包里带内置令牌时整组隐藏、
            // 全自动上报（用户 2026-12-16 定规：内置后
            // 不再显示上传日记）；未内置的包才显示下方
            // 手动配置入口，行为与旧版一致
            if !DiaryUploadToken.isBuiltInMode {
                // 日记自动上报（2.2.6 线 3，用户全权授权）：
                // 与后台播放同组——落失败页后自动把日记发到
                // 私有仓库，Muse 侧直接读，用户不再截图。
                // 默认关；令牌存 Keychain，此处只摆输入行
                Toggle(isOn: $settings.diaryUploadEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("日记自动上报")
                        Text("播放失败后自动把全部调试日记发到上报仓库，也可手动上报，省去手动截图导出")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if settings.diaryUploadEnabled {
                    HStack {
                        Text("上报仓库")
                        TextField("owner/repo", text: $settings.diaryUploadRepo)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                    HStack {
                        Text("上报令牌")
                        SecureField("GitHub 令牌", text: $diaryTokenDraft)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                    // 本组只在未内置令牌时显示（内置整组隐藏）
                    Text("令牌只存本机钥匙串，只发日记原文，不带账号与设备信息；留空则不发送。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if diaryTokenSaveFailed {
                        Text("令牌保存失败，请重新粘贴")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    // 连接状态（2.2.7）：最近一次自检结果+
                    // 时间；令牌/仓库变更后记录即过期，显
                    // 示待重检——用户当场就知道连没连上
                    HStack {
                        Text("连接状态")
                        Spacer()
                        Text(diaryConnStatusText)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("检测连接") { runDiaryValidation() }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .disabled(diaryConnChecking)
                        Spacer()
                        Button("立即上报全部日记") { runDiaryManualUpload() }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .disabled(diaryUploadBusy)
                    }
                    if let diaryUploadStatusText {
                        Text(diaryUploadStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("手势与显示") {
                Toggle("双击快进 / 快退", isOn: $settings.doubleTapSeek)
                Toggle("滑动调节亮度 / 音量", isOn: $settings.swipeLevels)
                Toggle("滑动切换集数", isOn: $settings.swipeEpisodes)
                Toggle("显示时钟", isOn: $settings.showClock)
                Toggle("显示网速", isOn: $settings.showNetworkSpeed)
                // 「自动画中画」开关已归位到上方「后台播放」
                // 行下方（2.2.4），此处不再重复摆
                // 长按倍速开关（修复轮 20）：默认开；关掉后
                // 播放页长按不再触发临时倍速，倍率选择随之禁用
                Toggle("长按倍速", isOn: $settings.longPressBoostEnabled)
                Picker("长按倍速倍率", selection: $settings.boostSpeed) {
                    ForEach(Self.boostSpeeds, id: \.self) { speed in
                        Text(speedLabel(speed)).tag(speed)
                    }
                }
                .disabled(!settings.longPressBoostEnabled)
                // 长按倍速区域（修复轮 26 立、2026-12-16
                // 重划）：模式二选一 + 宽度可调，横竖屏都
                // 可触发；双击左/右 30% 快退/快进、中央
                // 40% 播停，长按靠时长区分不冲突
                Picker("长按倍速区域", selection: $settings.boostZone) {
                    Text("中央区域").tag("center")
                    Text("两侧中间条").tag("sides")
                }
                .disabled(!settings.longPressBoostEnabled)
                HStack {
                    Text("区域宽度")
                    Slider(
                        value: $settings.boostZoneWidth,
                        in: 0.2...0.6, step: 0.02
                    )
                    Text("\(Int((settings.boostZoneWidth * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .frame(width: 38, alignment: .trailing)
                }
                .disabled(!settings.longPressBoostEnabled)
                Picker("默认画面比例", selection: $settings.videoFit) {
                    ForEach(VideoFitMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
            }
        }
        .navigationTitle("播放")
        .navigationBarTitleDisplayMode(.inline)
        // 令牌草稿与 Keychain 同步（2.2.6 线 3）：进页载
        // 入一次，之后每次改动写回 Keychain（清空即删除）。
        // 内置模式整组入口隐藏：不载草稿、不自动检测，
        // 上报全自动走 DiaryUploader 的启动/失败触发
        .onAppear {
            guard !DiaryUploadToken.isBuiltInMode else { return }
            if !diaryTokenLoaded {
                diaryTokenDraft = DiaryUploadKeychain.readToken()
                diaryTokenLoaded = true
            }
            refreshDiaryConnDisplay()
            // 进页自动检测（2.2.7）：令牌非空且从未检
            // 测、或令牌/仓库已变更时自动测一次
            if diaryShouldAutoValidate {
                runDiaryValidation()
            }
        }
        // 令牌保存后回读校验（2.2.7）：写入结果带回
        // OSStatus，存完立即回读比对——不一致/写失败
        // 就红字提示+写日记行，堵住 2.2.6「粘了像存
        // 了、实际没存进去」的静默坑
        .onChange(of: diaryTokenDraft) { _, newValue in
            // 内置模式不碰 Keychain（草稿从未载入，
            // 此守卫防残留状态误写回/误删旧手填令牌）
            if !DiaryUploadToken.isBuiltInMode, diaryTokenLoaded {
                let result = DiaryUploadKeychain.writeToken(newValue)
                let readBack = DiaryUploadKeychain.readToken()
                let expected = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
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

    // MARK: - 日记上报自检与手动上报（2.2.7）

    private static let diaryTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var diaryConnStatusText: String {
        if diaryConnChecking { return "检测中…" }
        guard let state = diaryConnState, let at = diaryConnCheckedAt else {
            return "尚未检测"
        }
        if !diaryConnCurrent {
            return "令牌或仓库已变更，待重新检测"
        }
        return "\(state.label) · \(Self.diaryTimeFormatter.string(from: at))"
    }

    private var diaryShouldAutoValidate: Bool {
        // 内置模式入口隐藏、不做连接检测（全自动上报）
        guard !DiaryUploadToken.isBuiltInMode,
              settings.diaryUploadEnabled else { return false }
        let token = DiaryUploadToken.effectiveToken()
        guard !token.isEmpty else { return false }
        if DiaryUploader.lastConnectionCheck == nil { return true }
        return !DiaryUploader.connectionCheckMatches(
            token: token, repo: settings.diaryUploadRepo
        )
    }

    /// 从上报器的持久记录刷新连接状态显示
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
