import SwiftUI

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
    /// 绿果自有账号（我的页预备）：顶部入口副标题
    /// 跟随登录/同步状态刷新
    @ObservedObject private var ownAccount = OwnAccountStore.shared
    @ObservedObject private var sessionSync =
        SessionSyncCoordinator.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 红果昵称/头像（绿果卡展示用）：独立于当前源
    @State private var hongguoProfile: ModuleAccountProfile?
    @State private var loginWebTarget: ModuleLoginWebTarget?
    @State private var loginNotice: LoginNotice?
    @State private var invokingModuleId: String?
    @State private var syncingModuleId: String?
    @State private var statusModuleId: String?
    /// 登录页关掉后要自动同步历史的模块（修复轮 35，
    /// 用户口径「登录了就抓取」）：唤起登录时若模块声
    /// 明了 historySyncEntry 就登记，网页页一关就同步
    @State private var syncAfterLoginId: String?
    @State private var syncAfterLoginSlotId: String = ""
    @State private var syncAfterLoginSlotName: String = ""
    /// 本次登录页的会话收集盒（关页后 cookie 全量交
    /// 模块；target 置 nil 后靠它留住快照）
    @State private var lastLoginSession: ModuleLoginSessionBox?
    /// 已登录模块的账号资料（2.2.20）：顶部登录区显
    /// 示的头像 + 账号名；多个模块时取第一个已登录
    /// 的，都没登录时为 nil
    @State private var loggedInProfile: ModuleAccountProfile?
    /// 多账号槽位（爱优腾）：当前源各平台登录态，
    /// refreshLoginProfile 从 status.accounts 填
    @State private var accountSlots: [ModuleAccountSlot] = []
    @State private var busyAccountId: String?
    /// 正在刷新同步的平台槽位 id（爱优腾逐平台）
    @State private var syncingAccountId: String?
    /// 账号资料刷新单飞：onAppear/切源/源更新/登录
    /// 关页可并发触发，status 只发一轮；在途时新请
    /// 求记 pending，当前轮完再补一轮不丢刷新
    @State private var refreshingProfile = false
    @State private var profileRefreshPending = false
    @State private var profileRefreshPendingForce = false
    /// 登录关页后处理（pullSession+刷新+同步）
    /// 全程占用：期间账号行/资源入口统一禁用，
    /// 不与退出/再登录/切源动作并发打同一账号
    @State private var postLoginCount = 0
    private var postLoginBusy: Bool { postLoginCount > 0 }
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
    /// 待确认重新登录的平台（222）：已登录也留
    /// 入口，但一条龙要先退出再扫码，先说清再走
    @State private var pendingRelogin:
        (module: InstalledModule, slot: ModuleAccountSlot)?
    /// 资源页全屏呈现（2.2.21）：资源页自带
    /// NavigationStack，不能走 entry 的 NavigationLink
    /// 嵌套进「我的」的栈（内栈会吞掉返回按钮）——
    /// 改走 fullScreenCover，关页按钮见 ResourcesView
    @State private var showResources = false
    /// 账号状态是否已确认（刷新拿到过 status）：
    /// 未确认前账号卡只显「状态确认中」占位，不摆
    /// 登录/退出二选一误导；查不到保留上次已知态
    @State private var profileKnown = false
    @State private var profileRefreshFailed = false
    /// 槽位是上次已知态、最近一轮刷新失败：
    /// 行内标注「状态待确认」，不拿旧态冒充当前
    @State private var accountSlotsStale = false
    /// 呈现冲突排队：sheet/全屏/确认框开着时到达
    /// 的结果文案先排队，呈现空闲后补弹，不丢弃
    @State private var queuedLoginNotices: [String] = []
    /// dialog/alert 关闭后的呈现冷却：冷却期内
    /// 到达的文案也排队，防关闭动画未完立即
    /// 呈现被系统丢弃；序号防旧计时提前解冻
    @State private var presentationCoolingDown = false
    @State private var presentationCooldownSeq = 0
    /// 登录页开着时又唤起的登录目标排队，关页后
    /// 链式打开，不覆盖正在呈现的登录页
    @State private var pendingLoginTarget:
        (target: ModuleLoginWebTarget, moduleId: String,
         slotId: String, slotName: String)?
    /// 头像昵称缺失已强制重试过的源（181 防循环）
    @State private var profileRetrySourceId: String?
    /// 214 腾讯补回收自动触发防循环：每模块版本
    /// 本次进页只自动开一次个人中心补回收，
    /// VIP 仍未知也不反复弹页打官方
    @State private var autoHarvestAttempted: Set<String> = []
    @State private var showRestoreRestart = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12 * mineScale) { // 241 按安卓470定版：卡间距12*scale
                    // 绿果账号卡置顶（红果昵称头像），
                    // 源登录块在账号详情页内
                    ownAccountCard
                    entry(
                        icon: "iphone.and.arrow.forward",
                        title: "我的设备",
                        subtitle: ownAccount.isLoggedIn
                            ? "已绑定绿果账号 "
                                + ownAccount.state.username
                            : "登录绿果账号后查看同账号设备"
                    ) { MyDevicesView() }
                    buttonEntry(
                        icon: "square.stack.3d.up.fill",
                        title: "我的资源",
                        subtitle: accountBusy
                            ? "账号处理中，稍候再打开"
                            : "站源模块管理"
                    ) { showResources = true }
                    .disabled(accountBusy)
                    .opacity(accountBusy ? 0.5 : 1)
                    entry(
                        icon: "paintpalette", title: "外观",
                        subtitle: appearanceSummary
                    ) { AppearanceSettingsView() }
                    entry(
                        icon: "play.circle", title: "播放",
                        subtitle: "播放设置、弹幕、倍速与手势"
                    ) { PlaybackHubView() }
                    entry(
                        icon: "folder", title: "我的储存",
                        subtitle: "储存空间、下载设置、清理缓存"
                    ) { StorageHubView() }
                    entry(
                        icon: "gearshape", title: "我的系统",
                        subtitle: "代理、诊断、备份与更新"
                    ) { SystemHubView() }
                    Text(AppVersion.display)
                        .font(.system(size: 13.5)) // 241 同安卓470版本号
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10) // 241 同安卓470顶部留白10
                // 浮动底栏净空：滚到底版本号不被遮
                .padding(.bottom, 110)
            }
            .neutralPageBackground()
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
            .fullScreenCover(
                isPresented: $showResources,
                onDismiss: { flushQueuedLoginNotice() }
            ) {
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
            // 重新登录确认（222）：会话半死时显示还
            // 是已登录，入口不能被状态藏掉；流程先
            // 退出清 cookie 再开扫码页，中间墓碑暂
            // 扣不推，登上了只推新会话
            .confirmationDialog(
                "重新登录\(pendingRelogin?.slot.name ?? "")？",
                isPresented: Binding(
                    get: { pendingRelogin != nil },
                    set: { if !$0 { pendingRelogin = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("退出并重新扫码登录") {
                    if let pending = pendingRelogin {
                        Task {
                            await invokeSlotRelogin(
                                pending.module, pending.slot)
                        }
                    }
                    pendingRelogin = nil
                }
                Button("取消", role: .cancel) {
                    pendingRelogin = nil
                }
            } message: {
                Text("会先退出本机这组登录并清掉它的网页 cookie，再打开官方扫码页。登录成功前不会把退出同步到其他设备；中途取消的话，其他设备也会随之退出。本机历史和收藏保留。")
            }
            // 进页刷新顶部账号资料（2.2.20）：已登录
            // 就显示模块给的头像 + 账号名
            .onAppear {
                Task { await refreshLoginProfile() }
                Task { await refreshHongguoProfile() }
                if UserDefaults.standard.bool(
                    forKey: BackupService.restartPendingKey) {
                    showRestoreRestart = true
                }
                ownAccount.reload()
                // 已登录且距上次同步超半小时：后台
                // 自动同步一次（单飞+失败只记日记，
                // 不弹窗不卡页面）
                if ownAccount.isLoggedIn,
                   ownAccount.busyAction == nil,
                   ownAccount.state.lastSyncAt.map({
                       Date().timeIntervalSince($0) > 1800
                   }) ?? true {
                    Task {
                        _ = try? await ownAccount.syncNow(
                            historyStore: historyStore)
                    }
                }
            }
            // 切源后账号卡跟随当前源刷新（只显示当前源登录）
            .onChange(of: sessionSync.importRevision) { _, _ in
                Task { await refreshLoginProfile(force: true) }
                Task { await refreshHongguoProfile(force: true) }
            }
            .alert("备份已恢复", isPresented: $showRestoreRestart) {
                Button("知道了", role: .cancel) {
                    UserDefaults.standard.set(
                        false,
                        forKey: BackupService.restartPendingKey)
                }
            } message: {
                Text("请从后台划掉绿果后重新打开，恢复的数据才完整生效。")
            }
            .onChange(of: moduleStore.moduleRevision) { old, new in
                // 当前源刚更新：账号卡按新源 status 重刷
                let current = moduleStore.currentSourceId
                guard new[current] != old[current] else { return }
                Task { await refreshLoginProfile() }
            }
            .onChange(of: moduleStore.currentSourceId) { _, _ in
                // 切源整卡重置：旧源资料/槽位/登录态
                // 一律清掉，新源状态确认前只显占位
                loggedInProfile = nil
                socialProvider = nil
                followingCountDelta = 0
                followingCountBaseline = nil
                loggedInModuleIds = []
                accountSlots = []
                accountSlotsStale = false
                profileKnown = false
                profileRefreshFailed = false
                Task { await refreshLoginProfile() }
            }
            .onChange(of: pendingLogoutModule?.id) { _, newValue in
                // dialog 关闭动画未完就弹 alert 会被
                // 系统丢弃：延时约 0.4s 再 flush
                if newValue == nil {
                    flushQueuedLoginNoticeDelayed()
                }
            }
            .onChange(of: loginNotice?.id) { _, newValue in
                // alert 本身也算呈现占用（见
                // presentationBusy）：关掉后才补弹
                // 队列里的下一条
                if newValue == nil {
                    flushQueuedLoginNoticeDelayed()
                }
            }
        }
    }

    /// 账号相关动作任一在途（登录/同步/退出/槽位/
    /// 状态查询）：期间禁用资源入口等其它呈现入口，
    /// 防结果回来时撞上别的 sheet 被丢弃
    private var accountBusy: Bool {
        invokingModuleId != nil || syncingModuleId != nil
            || statusModuleId != nil
            || loggingOutModuleId != nil
            || busyAccountId != nil
            || syncingAccountId != nil
            || postLoginBusy
    }

    /// 241 我的页比例定版：照安卓 470 mineScale
    /// 档位（屏高<700/800/900/以上 =
    /// 0.92/1/1.08/1.18），不再来回放大缩小；
    /// 六卡约76pt、账号卡约125pt（800-900档）
    private var mineScale: CGFloat {
        let h = UIScreen.main.bounds.height
        if h < 700 { return 0.92 }
        if h < 800 { return 1 }
        if h < 900 { return 1.08 }
        return 1.18
    }

    /// 绿果账号置顶卡：未登录整卡可点进登录，
    /// 卡内另给「注册」直达注册档；已登录显示
    /// 账号名与同步状态，点进账号页同步/绑手机。
    /// 服务地址内置不展示
    private var ownAccountCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 241 标签移出卡外，同安卓470（14sp、
            // 左缩进到卡内文字线），卡高回到约125
            Text("绿果账号 · 主账号")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
            VStack(alignment: .leading, spacing: 0) {
            NavigationLink {
                OwnAccountView(
                    sourceSection: AnyView(moduleLoginSection))
            } label: {
            HStack(spacing: 14 * mineScale) {
                // 红果头像优先，没登录红果回落通用图标
                if let avatarURL = hongguoProfile?.avatarURL {
                    AsyncImage(url: avatarURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 46 * mineScale))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 50 * mineScale, height: 50 * mineScale)
                    .clipShape(Circle())
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 46 * mineScale))
                        .foregroundStyle(
                            ownAccount.isLoggedIn
                                ? Color.green : Color.secondary)
                        .frame(width: 50 * mineScale, height: 50 * mineScale)
                }
                VStack(alignment: .leading, spacing: 4) {
                    // 红果昵称优先，其次绿果账号名
                    Text(hongguoProfile?.name.isEmpty == false
                        ? hongguoProfile!.name
                        : (ownAccount.isLoggedIn
                            ? ownAccount.state.username : "未登录"))
                        .font(.system(size: 17 * max(mineScale, 0.95), weight: .semibold)) // 241 同安卓470标题
                        .lineLimit(1)
                    Text(ownAccountSubtitle)
                        .font(.system(size: 13.5 * max(mineScale, 0.95))) // 241 同安卓470副标
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            }
            .buttonStyle(CardPressButtonStyle())
            .padding(.horizontal, 18 * mineScale)
            .padding(.vertical, 12 * mineScale)
            Divider().padding(.horizontal, 16) // 241 同安卓470分隔行
            // 下载入口紧凑小行（底栏下载位已换追剧）
            NavigationLink { DownloadsView() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 20)) // 241 同安卓470
                        .foregroundStyle(.secondary)
                    Text("我的下载")
                        .font(.system(size: 15.5, weight: .semibold)) // 241 同安卓470
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPressButtonStyle())
            if !ownAccount.isLoggedIn {
                HStack(spacing: 8) {
                    // 241 未登录按钮行内缩进同卡内边距
                    Spacer(minLength: 8)
                    NavigationLink {
                        OwnAccountView(
                            initialMode: "register",
                            sourceSection: AnyView(moduleLoginSection))
                    } label: {
                        capsuleLabel("注册", busy: false)
                    }
                    .buttonStyle(CardPressButtonStyle())
                    NavigationLink {
                        OwnAccountView(
                            initialMode: "login",
                            sourceSection: AnyView(moduleLoginSection))
                    } label: {
                        capsuleLabel(
                            "登录", busy: false, prominent: true)
                    }
                    .buttonStyle(CardPressButtonStyle())
                }
                .padding(.horizontal, 18 * mineScale)
                .padding(.bottom, 8)
            }
            }
            .liquidGlassCard(cornerRadius: 24) // 241 同安卓470圆角24
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
    }

    /// 绿果账号入口副标题：未登录/已登录两态
    /// 明说，不摆假状态（地址内置，无未配置态）
    private var ownAccountSubtitle: String {
        if ownAccount.busyAction == "同步" {
            return "同步中…"
        }
        if ownAccount.isLoggedIn,
           let error = ownAccount.syncError
               ?? sessionSync.syncNotice {
            return error
        }
        if ownAccount.isLoggedIn,
           sessionSync.needsKeyAlignment {
            return "爱优腾免登待对齐，点开输入密码对齐"
        }
        if ownAccount.isLoggedIn {
            if let last = ownAccount.state.lastSyncAt {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.dateStyle = .medium
                formatter.timeStyle = .short
                return "\(ownAccount.state.username) · 上次同步 \(formatter.string(from: last))"
            }
            return "\(ownAccount.state.username) · 还没同步过"
        }
        if ownAccount.state.sessionExpired {
            return "登录已过期，点开重新登录"
        }
        return "未登录 · 同步所有源历史、收藏和进度"
    }

    private var presentationBusy: Bool {
        loginWebTarget != nil || showResources
            || pendingLogoutModule != nil
            || loginNotice != nil
            || presentationCoolingDown
    }

    /// 结果文案统一入口：有呈现占用（含 alert
    /// 本身）时排队，空闲后 flush 补弹；队列
    /// 用数组，后到不覆盖先到
    private func presentLoginNotice(_ text: String) {
        if presentationBusy {
            queuedLoginNotices.append(text)
        } else {
            loginNotice = LoginNotice(text: text)
        }
    }

    private func flushQueuedLoginNotice() {
        guard !presentationBusy,
              !queuedLoginNotices.isEmpty else { return }
        loginNotice = LoginNotice(
            text: queuedLoginNotices.removeFirst())
    }

    /// dialog/alert 关闭后延时约 0.4s 再 flush：
    /// 关闭动画未完立即呈现会被系统丢弃；延时
    /// 期间又有呈现占用时 flush 自行守门，队列
    /// 留待那次呈现关闭时再补弹
    private func flushQueuedLoginNoticeDelayed() {
        presentationCooldownSeq += 1
        let seq = presentationCooldownSeq
        presentationCoolingDown = true
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard seq == presentationCooldownSeq else { return }
            presentationCoolingDown = false
            flushQueuedLoginNotice()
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
    private var entryMinHeight: CGFloat {
        // 241 同安卓470：图标圆46+上下内边距24
        // =70*scale（800-900档约76pt）
        let base = 70 * mineScale
        return dynamicTypeSize.isAccessibilitySize
            ? base + 20 : base
    }

    private func entryLabel(
        icon: String, title: String, subtitle: String
    ) -> some View {
        HStack(spacing: 14 * mineScale) {
            // 241 同安卓470：46*scale 图标圆底
            Image(systemName: icon)
                .font(.system(size: 22 * mineScale))
                .foregroundStyle(.secondary)
                .frame(width: 46 * mineScale,
                       height: 46 * mineScale)
                .background(Color.primary.opacity(0.06),
                            in: Circle())
            VStack(alignment: .leading, spacing: 4 * mineScale) {
                Text(title)
                    .font(.system(size: 17 * max(mineScale, 0.95), weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 13.5 * max(mineScale, 0.95)))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18 * mineScale)
        .padding(.vertical, 12 * mineScale)
        // 卡片动态大小：屏高+字体缩放，不写死，
        // 副标题不截断（lineLimit 2 + 自适应高）
        .frame(minHeight: entryMinHeight)
        .liquidGlassCard(cornerRadius: 24) // 241 同安卓470
        .contentShape(RoundedRectangle(cornerRadius: 24))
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
        .buttonStyle(CardPressButtonStyle())
    }

    /// 动作型入口行（2.2.21）：不跳转，只执行动作
    private func buttonEntry(
        icon: String, title: String, subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            entryLabel(icon: icon, title: title, subtitle: subtitle)
        }
        .buttonStyle(CardPressButtonStyle())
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
                if modules[0].manifest?.hasAccountSlots == true {
                    // 槽位源精简：不摆整源「模块登录」
                    // 大头、不摆整源账号状态/同步行，
                    // 只留源名一行 + 各槽位（多账号三
                    // 平台/单账号一行）头像昵称/VIP/
                    // 刷新同步/登录退出，只显示当前源
                    accountSlotsSection(modules[0])
                } else {
                Text("源账号")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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
                                    .font(.system(size: 36))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 40, height: 40)
                        .clipShape(Circle())
                    } else {
                        Image(systemName: "person.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                            .frame(width: 40, height: 40)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loggedInProfile?.displayName ?? "模块登录")
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text("当前源 · \(modules[0].name)"
                            + (profileKnown
                                ? ""
                                : (refreshingProfile
                                    ? " · 状态确认中"
                                    : " · 状态未确认")))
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
                }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .liquidGlassCard()
        }
    }

    /// 多账号源账号区（爱优腾）：一行源名 + 逐
    /// 平台行。状态未确认时用 manifest 声明的槽
    /// 位先摆行（头像/昵称待 status），但不摆登录
    /// 按钮——已登录平台不能在确认前误显「登录」
    @ViewBuilder
    private func accountSlotsSection(
        _ module: InstalledModule
    ) -> some View {
        let slots = accountSlots.isEmpty
            ? (module.manifest?.accountSlots ?? [])
            : accountSlots
        HStack(spacing: 8) {
            Text("源账号 · \(module.name)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if !profileKnown {
                if refreshingProfile {
                    ProgressView().controlSize(.small)
                    Text("状态确认中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("账号状态未确认")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        Task {
                            await refreshLoginProfile(
                                force: true)
                        }
                    } label: {
                        capsuleLabel("重试", busy: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(accountBusy)
                }
            }
        }
        if slots.isEmpty {
            if profileKnown {
                HStack(spacing: 8) {
                    Text("未能获取平台账号")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button {
                        Task {
                            await refreshLoginProfile(
                                force: true)
                        }
                    } label: {
                        capsuleLabel("重试", busy: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(accountBusy)
                }
            }
        } else {
            ForEach(slots) { slot in
                accountSlotRow(module, slot)
            }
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
        // 热区≥44（视觉不变，数字块居中）
        .frame(minWidth: 44, minHeight: 44)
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
        busyTitle: String? = nil,
        prominent: Bool = false, destructive: Bool = false
    ) -> some View {
        // busy 保留文案（登录中…/同步中…），
        // 不只剩转圈让用户猜在干什么
        HStack(spacing: 5) {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(prominent ? Color(.systemBackground) : nil)
            }
            Text(busy ? (busyTitle ?? "\(title)中…") : title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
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
        // 热区≥44：胶囊视觉仍 32 高，上下留白可点
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func moduleLoginRow(_ module: InstalledModule) -> some View {
        if !profileKnown {
            // 状态未确认：不摆登录/退出二选一，
            // 刷新中显占位、刷新失败给重试
            HStack(spacing: 8) {
                if refreshingProfile {
                    ProgressView().controlSize(.small)
                    Text("状态确认中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(profileRefreshFailed
                        ? "账号状态未确认" : "状态确认中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !refreshingProfile, profileRefreshFailed {
                    Button {
                        Task {
                            await refreshLoginProfile(
                                force: true)
                        }
                    } label: {
                        capsuleLabel("重试", busy: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(accountBusy)
                }
            }
        } else {
        HStack(spacing: 8) {
            // 模块名已在顶部「当前源」显示，这里只
            // 留按钮靠右（顶部紧凑）
            Spacer(minLength: 8)
            // 同步历史只认 history 能力（用户定：只有
            // 绿果/抖音带账号同步，其他源不显示）；
            // 抖音补声明 history 后显示
            // 多账号源（爱优腾）不摆整源刷新同步行：
            // 刷新同步+同步历史分到三平台各自统一
            if module.manifest?.hasHistoryCapability == true,
               module.manifest?.hasAccountSlots != true {
                Button {
                    Task { await invokeSyncHistory(module) }
                } label: {
                    capsuleLabel(
                        "同步历史", busy: syncingModuleId == module.id,
                        busyTitle: "同步中…"
                    )
                }
                .buttonStyle(.plain)
                .disabled(accountBusy)
            }
            // 退出登录：仅已登录且模块有账号体系时出
            // 现（没声明登录的模块不显示）；先确认再退
            if loggedInModuleIds.contains(module.id),
               module.manifest?.supportsAccount == true,
               module.manifest?.hasAccountSlots != true {
                Button(role: .destructive) {
                    pendingLogoutModule = module
                } label: {
                    capsuleLabel(
                        "退出登录",
                        busy: loggingOutModuleId == module.id,
                        busyTitle: "退出中…",
                        destructive: true
                    )
                }
                .buttonStyle(.plain)
                .disabled(accountBusy)
            }
            // 登录与退出登录只显其一：已登录只出退出
            if !loggedInModuleIds.contains(module.id),
               module.manifest?.hasLoginEntry == true,
               module.manifest?.hasAccountSlots != true {
                Button {
                    Task { await invokeLogin(module) }
                } label: {
                    capsuleLabel(
                        "登录",
                        busy: invokingModuleId == module.id,
                        busyTitle: "登录中…",
                        prominent: true
                    )
                }
                .buttonStyle(.plain)
                .disabled(accountBusy)
            } else if !loggedInModuleIds.contains(module.id),
                      module.manifest?.hasAccountSlots != true,
                      module.manifest?.capabilities.contains("login") == true {
                Button {
                    Task { await invokeAccountStatus(module) }
                } label: {
                    capsuleLabel("账号状态", busy: statusModuleId == module.id, busyTitle: "查询中…")
                }
                .buttonStyle(.plain)
                .disabled(accountBusy)
            }
        }
        }
    }

    /// 多账号一行：平台名 + 登录态/账号名，右侧
    /// 登录/退出只动这一个平台账号。
    /// 186：整行 HStack 曾 type-check 超时
    /// （MineView.swift:934），拆成头像/文案/按钮
    /// 三个子视图 + 两个显式 String 函数，
    /// 每段单独推断，行为与拆前逐字一致
    private func accountSlotRow(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) -> some View {
        HStack(spacing: 8) {
            slotAvatarView(slot)
            slotTextColumn(module, slot)
            Spacer(minLength: 8)
            slotActionButtons(module, slot)
        }
    }

    /// 主行文案：昵称作主行（源给才显，没给回落
    /// 平台名），未登录显平台名
    private func slotTitleText(
        _ slot: ModuleAccountSlot
    ) -> String {
        if slot.loggedIn {
            if slot.accountName.isEmpty {
                return "\(slot.name)账号"
            }
            return slot.accountName
        }
        return slot.name
    }

    /// 副行文案：平台名 + 登录态（含 VIP 档位，
    /// 185 先认 VIP，源给才显）
    private func slotStatusText(
        _ slot: ModuleAccountSlot
    ) -> String {
        let statusWord: String
        if !slot.known {
            statusWord = "状态确认中…"
        } else if slot.sessionExpired {
            statusWord = "登录已失效"
        } else if slot.sessionStale {
            statusWord = "登录可能已失效"
        } else if slot.loggedIn {
            if slot.vip {
                let vipWord: String = slot.vipLabel.isEmpty
                    ? "VIP" : slot.vipLabel
                statusWord = "已登录 · " + vipWord
            } else {
                statusWord = "已登录"
            }
        } else {
            statusWord = "未登录"
        }
        let stalePrefix: String = accountSlotsStale
            ? "状态待确认 · " : ""
        return stalePrefix + slot.name + " · " + statusWord
    }

    /// 每平台头像：源给头像才显示，没给回落通用
    /// 图标，不编造。已确认未登录不显旧头像
    /// （181 防串人）：快照头像只在已登录/状态
    /// 未确认时展示
    @ViewBuilder
    private func slotAvatarView(
        _ slot: ModuleAccountSlot
    ) -> some View {
        if let avatarURL = slot.avatarURL,
           slot.loggedIn || !slot.known {
            AsyncImage(url: avatarURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    Image(systemName: "person.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)
            .clipShape(Circle())
        } else {
            Image(systemName: "person.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        }
    }

    /// 昵称主行 + 平台名/登录态副行 + 会话提示
    private func slotTextColumn(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(slotTitleText(slot))
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Text(slotStatusText(slot))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if !slot.sessionHint.isEmpty {
                Text(slot.sessionHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // 原始过期旁账提示（222）：本地 cookie
            // 垫到 180 天永远不过期，官方有效期到
            // 了只能靠旁账说一声。只提示、入口就在
            // 右边菜单里，不标失效不误杀
            if slot.loggedIn,
               let hint = SessionSyncCoordinator.shared
                   .rawExpiryHint(
                       moduleId: module.id,
                       platform: slot.id) {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
    }

    /// 逐平台按钮：已登录留刷新同步，加一个次级
    /// 菜单收重新登录和退出（222；旧版已登录只
    /// 有退出，会话被官方踢了本地还显示已登录
    /// 时，用户只能先退出再猜着登）。会话真失
    /// 效时源置 loggedIn=false+needsRelogin，
    /// 「重新登录」照旧作主按钮出现。状态未确认
    /// 也不摆登录，防已登录平台误显。刷新同步+
    /// 同步历史逐平台统一一个按钮，不再摆整源行
    @ViewBuilder
    private func slotActionButtons(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) -> some View {
        if slot.loggedIn {
            Button {
                Task { await invokeSlotSync(module, slot) }
            } label: {
                capsuleLabel(
                    "刷新同步",
                    busy: syncingAccountId == slot.id,
                    busyTitle: "同步中…")
            }
            .buttonStyle(.plain)
            .disabled(accountBusy)
            Menu {
                Button {
                    pendingRelogin = (module, slot)
                } label: {
                    Label(
                        "重新登录",
                        systemImage: "arrow.clockwise.circle")
                }
                Button(role: .destructive) {
                    Task {
                        await invokeSlotLogout(module, slot)
                    }
                } label: {
                    Label(
                        "退出",
                        systemImage: "arrow.right.circle")
                }
            } label: {
                // 忙时菜单位转圈（退出/重新登录进行
                // 中），不让用户以为没点上
                Group {
                    if busyAccountId == slot.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(accountBusy)
            .accessibilityLabel("\(slot.name)账号更多操作")
        } else if profileKnown, slot.known {
            Button {
                Task {
                    await refreshLoginProfile(force: true)
                }
            } label: {
                capsuleLabel("刷新", busy: false)
            }
            .buttonStyle(.plain)
            .disabled(accountBusy)
            Button {
                Task { await invokeSlotLogin(module, slot) }
            } label: {
                capsuleLabel(
                    slot.needsRelogin ? "重新登录" : "登录",
                    busy: busyAccountId == slot.id,
                    busyTitle: "登录中…",
                    prominent: true)
            }
            .buttonStyle(.plain)
            .disabled(accountBusy)
        }
    }

    /// 逐平台刷新同步：先刷新账号资料（头像/
    /// 昵称/登录态），再同步该平台历史/收藏
    /// （按源+平台区分），结果一条文案说清
    private func invokeSlotSync(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) async {
        syncingAccountId = slot.id
        defer { syncingAccountId = nil }
        await refreshLoginProfile(force: true)
        if let fresh = accountSlots.first(
            where: { $0.id == slot.id }),
           fresh.known, !fresh.loggedIn {
            presentLoginNotice(
                "\(slot.name)登录已失效，请重新登录后再同步。")
            return
        }
        // 刷新同步也推会话（181）：页内刷新过的
        // cookie 靠这里同步到其他端，旧版只同步
        // 历史、会话永远停在登录那一刻
        if let provider = moduleStore.provider(
            for: module.id) {
            SessionSyncCoordinator.shared
                .exportAndPush(provider: provider)
        }
        // 无 history 能力的源不打 history 动作
        // （181 triple『未知的账号操作：history』）：
        // 只刷新资料+推会话，明说不冒充同步历史
        guard module.manifest?.hasHistoryCapability == true
        else {
            presentLoginNotice(
                "\(slot.name)资料已刷新，会话已同步到其他设备。")
            return
        }
        let text = await HistorySyncRunner.run(
            module: module,
            provider: moduleStore.provider(for: module.id),
            historyStore: historyStore,
            manual: true,
            accountId: slot.id,
            accountName: slot.name)
        presentLoginNotice(text)
    }

    private func invokeSlotLogin(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) async {
        guard let provider = moduleStore.provider(for: module.id)
        else {
            presentLoginNotice(
                "模块「\(module.name)」当前不可用，无法打开\(slot.name)登录。")
            return
        }
        busyAccountId = slot.id
        defer { busyAccountId = nil }
        await refreshLoginProfile(force: true)
        if let fresh = accountSlots.first(
            where: { $0.id == slot.id }),
           fresh.known, fresh.loggedIn {
            presentLoginNotice("\(slot.name)已登录，无需重复登录。")
            return
        }
        do {
            let result = try await provider.login(accountId: slot.id)
            handleLoginResult(
                result, module: module, accountId: slot.id)
        } catch {
            presentLoginNotice("\(slot.name)登录唤起失败：\(error)")
        }
    }

    private func invokeSlotLogout(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) async {
        guard let provider = moduleStore.provider(for: module.id)
        else {
            presentLoginNotice(
                "模块「\(module.name)」当前不可用，无法退出\(slot.name)。")
            return
        }
        busyAccountId = slot.id
        defer { busyAccountId = nil }
        do {
            // cookie 域名只认槽位模型（status/
            // manifest 声明）：绝不借 login() 探路
            // 拿域名——已登录调 login 可能开新会话
            // 挤掉官方 App。三家共用一个数据存储，
            // 退一家只删这一家的 cookie，整库清会
            // 把另两家一起踢掉
            var domains = slot.cookieDomains
            if domains.isEmpty {
                domains = SessionSyncCoordinator.shared
                    .cachedCookieDomains(
                        moduleId: module.id, slotId: slot.id)
            }
            let loggedOut = try await provider.logout(
                accountId: slot.id)
            if loggedOut {
                ModuleProvider.clearSlotSnapshot(
                    moduleId: module.id, slotId: slot.id)
                UserDefaults.standard.removeObject(
                    forKey: "webSessionReported:"
                        + module.id + ":" + slot.id)
            }
            if loggedOut, !domains.isEmpty {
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
            // 退出墓碑必推（181）：不只靠源
            // shouldExport 提示，漏推其他端会复活
            if loggedOut,
               let provider = moduleStore.provider(
                   for: module.id) {
                SessionSyncCoordinator.shared
                    .exportAndPush(provider: provider)
            }
            await refreshLoginProfile(force: true)
            if !loggedOut {
                presentLoginNotice(
                    "\(slot.name)退出未确认，仍显示已登录，请刷新查看。")
            } else if domains.isEmpty {
                // 拿不到域名就清不了网页 cookie：
                // 不报完全成功，残留登录态可能被
                // 下次 pullSession 交回，明说
                DiaryStore.shared.add(
                    "槽位退出未清网页 cookie：模块 \(module.id) 槽位 \(slot.id) 未声明 cookieDomains")
                presentLoginNotice(
                    "\(slot.name)源会话已退出，但源未声明 cookie 域名，网页登录态可能残留；如仍显示已登录，请更新该源后重试。")
            }
        } catch {
            presentLoginNotice("\(slot.name)退出失败：\(error)")
        }
    }

    /// 已登录重新登录一条龙（222）：暂扣中间
    /// 墓碑 → 退出（provider 内清本平台网页
    /// cookie，另两家不连带）→ 直接开登录页。
    /// login 传 importFirst=false：刚退完就拉
    /// 服务端，拉回来的是正要换掉的旧会话，
    /// 版本裁决虽会挡下，白等一轮拉取还可能
    /// 把墓碑补推触发出来；设备身份在源的墓碑
    /// 里留着，登录页复用原名额，不占新设备位。
    /// 页面没开成/退出未确认都立刻结束暂扣补
    /// 推当前状态，绝不留一个退出同步不到其他
    /// 设备的悬空态；开成了等关页收尾
    private func invokeSlotRelogin(
        _ module: InstalledModule, _ slot: ModuleAccountSlot
    ) async {
        guard let provider = moduleStore.provider(for: module.id)
        else {
            presentLoginNotice(
                "模块「\(module.name)」当前不可用，无法重新登录\(slot.name)。")
            return
        }
        busyAccountId = slot.id
        defer { busyAccountId = nil }
        DiaryStore.shared.add(
            "重新登录一条龙：模块 \(module.id) 平台 \(slot.id) 开始（暂扣墓碑、退出、开扫码页）")
        SessionSyncCoordinator.shared.beginReloginHold(
            moduleId: module.id, platform: slot.id)
        do {
            let loggedOut = try await provider.logout(
                accountId: slot.id)
            guard loggedOut else {
                SessionSyncCoordinator.shared
                    .endReloginHold(
                        moduleId: module.id,
                        platform: slot.id,
                        provider: provider)
                await refreshLoginProfile(force: true)
                presentLoginNotice(
                    "\(slot.name)退出未确认，没打开登录页，请刷新状态后再试。")
                return
            }
            ModuleProvider.clearSlotSnapshot(
                moduleId: module.id, slotId: slot.id)
            UserDefaults.standard.removeObject(
                forKey: "webSessionReported:"
                    + module.id + ":" + slot.id)
            let result = try await provider.login(
                accountId: slot.id, importFirst: false)
            let opened = handleLoginResult(
                result, module: module, accountId: slot.id)
            if !opened {
                SessionSyncCoordinator.shared
                    .endReloginHold(
                        moduleId: module.id,
                        platform: slot.id,
                        provider: provider)
                await refreshLoginProfile(force: true)
            }
        } catch {
            SessionSyncCoordinator.shared.endReloginHold(
                moduleId: module.id, platform: slot.id,
                provider: provider)
            await refreshLoginProfile(force: true)
            presentLoginNotice(
                "\(slot.name)重新登录没走通：\(error)。当前状态已同步，可点登录重试。")
        }
    }

    /// 唤起模块自己的登录流程（与资源页同一通道）：
    /// 日记只记模块 id 与命令名，不记返回内容
    private func invokeLogin(_ module: InstalledModule) async {
        guard let provider = moduleStore.provider(for: module.id) else {
            presentLoginNotice("模块「\(module.name)」当前不可用，无法打开登录。"
            )
            return
        }
        invokingModuleId = module.id
        defer { invokingModuleId = nil }
        DiaryStore.shared.add(
            "模块登录入口（我的页）：唤起模块 \(module.id) 的登录流程（命令 \(provider.manifest.loginEntry)）"
        )
        do {
            // 214 已登录再唤起登录入口：不走会话
            // 导入短路（旧版导入成功直接合成
            // alreadyLoggedIn，源 harvestOnly 补回收
            // 永远开不了个人中心页）；交源决定
            // harvestOnly/alreadyLoggedIn
            let result = try await provider.login(
                importFirst: !loggedInModuleIds
                    .contains(module.id))
            handleLoginResult(result, module: module)
        } catch {
            Haptics.error()
            presentLoginNotice("模块「\(module.name)」登录唤起失败：\(error)"
            )
        }
    }

    /// 登录命令返回值的通用解读：共享解释器
    /// （LoginResultInterpreter，与资源页同口径：
    /// https+清单域名、qrHints 通用兜底）
    /// 返回登录页是否真打开（或排队）：重新登录
    /// 一条龙靠它决定暂扣留不留，页面没开成还
    /// 暂扣墓碑就成了退出同步不到其他设备
    @discardableResult
    private func handleLoginResult(
        _ result: Any?, module: InstalledModule,
        accountId: String = ""
    ) -> Bool {
        switch LoginResultInterpreter.interpret(
            result, module: module, accountId: accountId) {
        case .alreadyLoggedIn:
            Haptics.success()
            presentLoginNotice(
                "模块「\(module.name)」已登录，无需重复登录。")
            Task { await refreshLoginProfile(force: true) }
            return false
        case .open(let target, let slotId):
            let slotName = accountSlots.first {
                $0.id == slotId
            }?.name ?? slotId
            if loginWebTarget != nil {
                pendingLoginTarget = (
                    target, module.id, slotId, slotName)
            } else {
                syncAfterLoginId = module.id
                syncAfterLoginSlotId = slotId
                syncAfterLoginSlotName = slotName
                lastLoginSession = target.session
                loginWebTarget = target
            }
            return true
        case .message(let text):
            presentLoginNotice(text)
            return false
        case .invoked:
            presentLoginNotice(
                "模块「\(module.name)」的登录流程已唤起。")
            return false
        }
    }

    /// 红果资料刷新（181）：未登录/查不到一律清
    /// 掉，绿果卡不残留旧头像昵称串人
    private func refreshHongguoProfile(
        force: Bool = false
    ) async {
        guard let provider = moduleStore.provider(for: "lvguo")
        else {
            hongguoProfile = nil
            return
        }
        let profile = await provider.accountProfile(
            force: force)
        hongguoProfile = profile?.loggedIn == true
            ? profile : nil
    }

    /// 刷新顶部账号资料（2.2.20）：逐个读登录模块
    /// 的 status，取第一个已登录的；都不登录或都查
    /// 不到时清掉，顶部回落通用图标 +「模块登录」
    /// force：登录关页/退出/手动重试传 true 绕
    /// provider 缓存；进页/切源/源更新走缓存
    private func refreshLoginProfile(
        force: Bool = false
    ) async {
        if refreshingProfile {
            profileRefreshPending = true
            if force { profileRefreshPendingForce = true }
            return
        }
        // 收尾窗口内新请求只记了 pending 时靠
        // 循环末尾复查补跑，不把 pending 留成
        // 死标记等下一次触发
        var roundForce = force
        while true {
            refreshingProfile = true
            profileRefreshPending = false
            profileRefreshPendingForce = false
            await refreshLoginProfileOnce(
                force: roundForce)
            refreshingProfile = false
            if !profileRefreshPending { break }
            roundForce = profileRefreshPendingForce
        }
    }

    private func refreshLoginProfileOnce(
        force: Bool = false
    ) async {
        // 捕获本轮源：切源后旧刷新在途结果不许
        // 写回新源账号卡（await 后校验，见下）
        let sourceId = moduleStore.currentSourceId
        let modules = loginModules
        if modules.isEmpty {
            loggedInProfile = nil
            socialProvider = nil
            loggedInModuleIds = []
            accountSlots = []
            accountSlotsStale = false
            profileKnown = false
            profileRefreshFailed = false
            return
        }
        // 逐个查完（不再首个已登录就返回）：顶部资料
        // 取第一个已登录的，同时收集全部已登录模块
        // id 给退出登录入口门控
        var firstProfile: ModuleAccountProfile?
        var firstSocialProvider: ModuleProvider?
        var loggedInIds: Set<String> = []
        var obtainedProfile: ModuleAccountProfile?
        for module in modules {
            guard let provider = moduleStore.provider(for: module.id)
            else { continue }
            guard let profile = await provider
                .accountProfile(force: force,
                                accountPageIntent: true)
            else { continue }
            obtainedProfile = profile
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
        // await 期间已切源：本轮是旧源结果，整轮
        // 丢弃不写状态；切源触发的刷新已记
        // pending，refreshLoginProfile 会补跑一轮
        guard moduleStore.currentSourceId == sourceId
        else { return }
        guard let obtainedProfile else {
            // 查不到（provider 不可用/status 无返回）：
            // 保留上次已知态不冲掉；从未查到则保持
            // 未知占位，槽位标「状态待确认」
            profileRefreshFailed = true
            if profileKnown, !accountSlots.isEmpty {
                accountSlotsStale = true
            }
            return
        }
        profileKnown = true
        profileRefreshFailed = false
        accountSlotsStale = false
        // 槽位以本轮 status 为准：多账号源本轮没给
        // accounts 就清掉旧槽位，不留过期行；
        // 非多账号源恒清
        accountSlots = modules[0].manifest?.hasAccountSlots == true
            ? obtainedProfile.accounts : []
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
        loggedInProfile = firstProfile
        socialProvider = firstSocialProvider
        loggedInModuleIds = loggedInIds
        // longLogin 能力接住（181）：声明长久登录
        // 的源刷新资料后顺手推会话，页内续命的
        // cookie 同步到其他端，不等下次登录
        if let module = modules.first,
           module.manifest?.capabilities
               .contains("longLogin") == true,
           obtainedProfile.accounts.contains(
               where: { $0.loggedIn })
               || obtainedProfile.loggedIn,
           let provider = moduleStore.provider(
               for: module.id) {
            SessionSyncCoordinator.shared
                .exportAndPush(provider: provider)
        }
        // 214 补回收触发顺序：进账号页资料刷新
        // 完、已登录但 VIP 档位未知且源声明自愈+
        // 补回收契约时，自动唤起一次登录入口开
        // 个人中心 harvestOnly 回收 VIP cookie，
        // 不等用户点集后才 refreshVip（日记535：
        // 点集两次无流、进账号页 refreshVip 才
        // 触发且无 harvest 记录）。每模块版本只
        // 自动一次，关页 pullSession 后再刷新
        if let module = modules.first,
           let manifest = module.manifest,
           manifest.hasVipSelfHealQuery,
           manifest.capabilities
               .contains("cookieHarvestContract"),
           obtainedProfile.accounts.contains(where: {
               $0.loggedIn && !$0.vipKnown
           }),
           loginWebTarget == nil,
           invokingModuleId == nil,
           !postLoginBusy {
            let harvestKey = module.id + "|"
                + manifest.version
            if !autoHarvestAttempted
                .contains(harvestKey) {
                autoHarvestAttempted.insert(harvestKey)
                DiaryStore.shared.add(
                    "账号页自动补回收：模块 \(module.id) 已登录VIP未知，进页先开个人中心回收VIP cookie再点集")
                Task { await invokeLogin(module) }
            }
        }
        // 头像昵称缺失兜底（181）：已登录槽位缺
        // 昵称/头像且本轮非强制时，强制重查一次
        // （每源只重试一次防循环打 status）
        let missingProfile = accountSlots.contains {
            $0.loggedIn
                && ($0.accountName.isEmpty
                    || $0.avatarURL == nil)
        }
        if missingProfile, !force,
           profileRetrySourceId != sourceId {
            profileRetrySourceId = sourceId
            Task { await refreshLoginProfile(force: true) }
        }
    }

    /// 退出登录：调数据层 provider.logout()（模块
    /// accountEntry("logout") + status 复查），以复
    /// 查结果为准提示，不假报成功；完了刷新账号状
    /// 态展示（顶部资料 + 退出按钮随之消失）
    @MainActor
    private func invokeLogout(_ module: InstalledModule) async {
        guard let provider = moduleStore.provider(for: module.id) else {
            presentLoginNotice("模块「\(module.name)」当前不可用，无法退出登录。"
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
            if loggedOut,
               let provider = moduleStore.provider(
                   for: module.id) {
                SessionSyncCoordinator.shared
                    .exportAndPush(provider: provider)
            }
            if module.id == "lvguo" {
                // 红果退出绿果卡立刻清旧头像昵称
                // （181），不等下次进页
                hongguoProfile = nil
            }
            await refreshLoginProfile(force: true)
            presentLoginNotice(loggedOut
                    ? "已退出模块「\(module.name)」的账号。"
                    : "模块「\(module.name)」退出后状态未确认，请刷新查看账号状态。"
            )
        } catch {
            DiaryStore.shared.add(
                "退出登录失败：模块 \(module.id)（\(error)）"
            )
            presentLoginNotice("退出登录失败：\(error)"
            )
        }
    }

    /// 登录页关闭后（修复轮 39）：先让模块经会话桥
    /// 取回登录会话（pullSession），再自动同步一次
    /// 历史到本机
    private func handleLoginSheetDismiss() {
        let moduleId = syncAfterLoginId
        let slotId = syncAfterLoginSlotId
        let slotName = syncAfterLoginSlotName
        syncAfterLoginId = nil
        syncAfterLoginSlotId = ""
        syncAfterLoginSlotName = ""
        let payload = lastLoginSession?.payload
        // 补回收页库里是宿主垫过期的旧 cookie，
        // 原始过期旁账只认真登录关页（222）
        let wasHarvestOnly =
            lastLoginSession?.harvestOnly ?? false
        // payload 已取出（值拷贝），清登录页 cookie
        // 库与快照，不留旧会话给下次 pullSession
        lastLoginSession?.discard()
        lastLoginSession = nil
        // 排队的下一个登录页链式打开
        if let pending = pendingLoginTarget {
            pendingLoginTarget = nil
            syncAfterLoginId = pending.moduleId
            syncAfterLoginSlotId = pending.slotId
            syncAfterLoginSlotName = pending.slotName
            lastLoginSession = pending.target.session
            loginWebTarget = pending.target
        }
        guard let moduleId,
              let module = moduleStore.modules
                .first(where: { $0.id == moduleId })
        else {
            if moduleId != nil {
                presentLoginNotice(
                    "登录页已关闭，但未能确认登录结果，请查看账号状态。")
            }
            flushQueuedLoginNotice()
            return
        }
        // 计数而非布尔：排队登录页链式打开时
        // 两轮关页后处理可重叠，先完一轮不许
        // 把后一轮的占用提前放掉
        postLoginCount += 1
        Task {
            defer { postLoginCount -= 1 }
            // 关页必给结果文案（与资源页统一口径）：
            // pullSession 非 loggedIn 不再静默
            guard let provider = moduleStore.provider(
                for: module.id) else {
                presentLoginNotice(
                    "登录页已关闭，但模块「\(module.name)」当前不可用，未能确认登录结果，请稍后查看账号状态。")
                flushQueuedLoginNotice()
                return
            }
            let session = await provider.pullSession(
                payload: payload)
            var loggedIn = (session?["loggedIn"] as? Bool) == true
            // 关页后 force 刷新顶部资料（2.2.20）：
            // 刚登上的账号头像 + 名字立即显示出来，
            // 不拿登录前缓存
            await refreshLoginProfile(force: true)
            if slotId.isEmpty {
                if loggedInModuleIds.contains(module.id) {
                    loggedIn = true
                }
            } else if accountSlots.first(
                where: { $0.id == slotId })?.loggedIn == true {
                loggedIn = true
            } else {
                loggedIn = false
            }
            // 222 收尾三件：真登录记原始过期旁账、
            // 销死会话账（新关键 cookie 不该被旧账
            // 挡）；重新登录暂扣无论成败都在这结束
            // ——登上了推新会话，没登上补推墓碑
            if loggedIn, !wasHarvestOnly, !slotId.isEmpty {
                SessionSyncCoordinator.shared
                    .noteRawCookieExpiry(
                        moduleId: module.id,
                        platform: slotId,
                        structuredCookies:
                            payload?["cookies"]
                                as? [[String: Any]] ?? [])
                SessionSyncCoordinator.shared
                    .clearDeadSession(
                        moduleId: module.id,
                        platform: slotId)
            }
            SessionSyncCoordinator.shared.endReloginHold(
                moduleId: module.id, platform: slotId,
                provider: provider)
            if loggedIn {
                Haptics.success()
                // 登录后必推会话（181）+ 红果卡刷新
                SessionSyncCoordinator.shared
                    .exportAndPush(provider: provider)
                Task { await refreshHongguoProfile(force: true) }
                // 登录后自动同步一次（只认 history 能力，
                // 无账号同步的源不触发）；同步结果前
                // 缀登录成功，一条文案说清两件事
                if !slotId.isEmpty {
                    let text = await HistorySyncRunner.run(
                        module: module,
                        provider: provider,
                        historyStore: historyStore,
                        manual: false,
                        accountId: slotId,
                        accountName: slotName)
                    presentLoginNotice(
                        "\(slotName.isEmpty ? module.name : slotName)登录成功。" + text)
                } else if module.manifest?.hasHistoryCapability == true {
                    await invokeSyncHistory(
                        module,
                        noticePrefix: "模块「\(module.name)」登录成功。")
                } else {
                    presentLoginNotice(
                        "模块「\(module.name)」登录成功。")
                }
            } else {
                presentLoginNotice(
                    "未确认模块「\(module.name)」登录成功：如已在登录页完成登录，请稍后查看账号状态；未完成可重新登录。")
            }
            flushQueuedLoginNotice()
        }
    }

    /// 同步历史：共享入口 HistorySyncRunner（与资源
    /// 页、安卓 syncHistory 同一条逻辑）
    private func invokeSyncHistory(
        _ module: InstalledModule, noticePrefix: String = ""
    ) async {
        syncingModuleId = module.id
        defer { syncingModuleId = nil }
        let text = await HistorySyncRunner.run(
            module: module,
            provider: moduleStore.provider(for: module.id),
            historyStore: historyStore,
            // 无前缀=用户手动点同步，可绕失败退避；
            // 登录关页自动同步走退避口径
            manual: noticePrefix.isEmpty
        )
        presentLoginNotice(noticePrefix + text)
    }

    /// 账号状态（修复轮 37）：单入口模块没有自有登录
    /// 页时，「我的」页给一个状态查询——经 accountEntry
    /// 查 status 并展示。只查状态，不做登录动作；日
    /// 记只记登录与否，不记账号名
    private func invokeAccountStatus(_ module: InstalledModule) async {
        guard let provider = moduleStore.provider(for: module.id) else {
            presentLoginNotice("模块「\(module.name)」当前不可用，无法查询状态。"
            )
            return
        }
        statusModuleId = module.id
        defer { statusModuleId = nil }
        if let summary = await provider.accountStatusSummary() {
            DiaryStore.shared.add(
                "账号状态查询：模块 \(module.id)（\(summary.hasPrefix("已登录") ? "已登录" : "未登录")）"
            )
            presentLoginNotice("模块「\(module.name)」账号状态：\(summary)。"
                    + (summary == "未登录"
                        ? "登录请在模块自己的登录页完成。"
                        : "")
            )
        } else {
            presentLoginNotice("模块「\(module.name)」没有返回账号状态。"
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
            // 播放内核不设手动选项（178 定版）：一律
            // 自动，优先系统内核、播不了自动换内置
            // 软件内核，谁播成功记谁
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
                    // 本组只在未内置令牌时显示（内置整组隐藏）。
                    // 披露与设备注册表共用同一份文案（153：
                    // 开启上报后设备登记随之开启，不得再写
                    // 「不带账号与设备信息」）
                    Text(DiaryUploader.deviceReportDisclosure)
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
                        Button(diaryConnChecking ? "检测中…" : "检测连接") { runDiaryValidation() }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .disabled(diaryConnChecking)
                        Spacer()
                        Button(diaryUploadBusy ? "上报中…" : "立即上报全部日记") { runDiaryManualUpload() }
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
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .neutralPageBackground()
        .navigationTitle("播放设置")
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
