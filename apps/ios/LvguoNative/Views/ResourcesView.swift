import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// 胶囊按钮流式布局：固有宽度排不下就换行。
/// 资源行最多四胶囊（设为当前/模块登录/同步历史/
/// 卸载），fixedSize 总宽超行宽时旧 HStack 把整行
/// 撑宽、左右被 List 裁掉（真机截图绿果行）
private struct CapsuleFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                widest = max(widest, x - spacing)
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        widest = max(widest, x > 0 ? x - spacing : 0)
        return CGSize(
            width: min(widest, maxWidth),
            height: y + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX,
               x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(size)
            )
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 登录命令返回值共享解读（181 合并核验收敛）：
/// 资源页/我的页共用同一口径——已登录防互踢、
/// 登录 URL 只许 https+清单域名、qrHints 通用
/// 兜底（forLoginPage）、cookie 域名登记。旧版
/// 我的页放行 http、不验域名、qrHints 只走
/// gated，两页行为不一致
enum LoginResultInterpreter {
    enum Outcome {
        case alreadyLoggedIn
        case open(ModuleLoginWebTarget, slotId: String)
        case message(String)
        case invoked
    }

    static func interpret(
        _ result: Any?, module: InstalledModule,
        accountId: String = ""
    ) -> Outcome {
        if let dict = result as? [String: Any] {
            // 213 腾讯1.1.6 harvestOnly：已登录只补回收VIP cookie，不重登
            let harvestOnly = JSON.dictBool(dict["harvestOnly"])
                && JSON.dictBool(dict["shouldOpen"])
            if !harvestOnly,
               (dict["alreadyLoggedIn"] as? Bool) == true
                || (dict["skipLoginPage"] as? Bool) == true
                || (dict["doNotOpen"] as? Bool) == true
                || (dict["shouldOpen"] as? Bool) == false {
                return .alreadyLoggedIn
            }
            let harvest = dict["harvest"] as? [String: Any] ?? [:]
            let settle = harvest["harvestSettle"] as? [String: Any]
                ?? ((dict["qrHints"] as? [String: Any])?["successHints"]
                    as? [String: Any])?["harvestSettle"]
                    as? [String: Any] ?? [:]
            let settleUrl = JSON.dictString(settle["settleUrl"])
            let urlText = harvestOnly && !settleUrl.isEmpty
                ? settleUrl : JSON.nativeText(dict["url"])
            if let url = URL(string: urlText),
               url.scheme?.lowercased() == "https",
               let host = url.host,
               module.manifest?.hosts.isEmpty != false
                   || module.manifest?.allowsHost(host)
                       == true {
                var slotId = accountId.isEmpty
                    ? JSON.dictString(
                        dict["accountId"] ?? dict["platform"])
                    : accountId
                // 单账号源回包没带标识时补本家槽位
                // （193）：cookie 域名登记/qrHints
                // 平台门控/pullSession 回传靠它
                if slotId.isEmpty {
                    slotId = module.manifest?
                        .singleAccountSlot?.id ?? ""
                }
                SessionSyncCoordinator.shared
                    .rememberCookieDomains(
                        moduleId: module.id, slotId: slotId,
                        domains: JSON.dictStringArray(
                            dict["cookieDomains"]))
                let harvestDomains = JSON.dictStringArray(
                    dict["harvestDomains"] ?? harvest["harvestDomains"])
                let target = ModuleLoginWebTarget(
                    url: url, moduleId: module.id,
                    title: module.name,
                    userAgent: JSON.dictString(
                        dict["userAgent"]),
                    accountId: slotId,
                    cookieDomains: Array(Set(
                        JSON.dictStringArray(dict["cookieDomains"])
                        + harvestDomains)),
                    qrHints: LoginQrHints.forLoginPage(
                        loginPage: dict,
                        manifest: module.manifest,
                        loginURL: url,
                        expectedPlatform: slotId))
                target.session.harvestOnly = harvestOnly
                target.session.harvestDomains = harvestDomains
                target.session.harvestQueryUrls =
                    JSON.dictStringArray(
                        dict["harvestQueryUrls"]
                        ?? harvest["harvestQueryUrls"])
                target.session.vipCookieNames =
                    JSON.dictStringArray(
                        dict["vipCookieNames"]
                        ?? harvest["vipCookieNames"])
                target.session.harvestCookieNames =
                    JSON.dictStringArray(
                        dict["harvestCookieNames"]
                        ?? harvest["harvestCookieNames"])
                target.session.settleUrl = settleUrl
                // 215 腾讯1.1.7三页harvest：visitUrls须真加载，queryUrls只是查询键
                let rawVisitUrls = JSON.dictStringArray(
                    dict["harvestVisitUrls"]
                    ?? harvest["harvestVisitUrls"]
                    ?? settle["visitUrls"])
                target.session.harvestVisitUrls = rawVisitUrls.filter { raw in
                    guard let u = URL(string: raw),
                          u.scheme?.lowercased() == "https",
                          let h = u.host else { return false }
                    return module.manifest?.hosts.isEmpty != false
                        || module.manifest?.allowsHost(h) == true
                        || harvestDomains.contains {
                            let d = $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                            return h == d || h.hasSuffix("." + d)
                        }
                }
                target.session.settlePollMs = max(
                    500, JSON.dictInt(settle["pollMs"]))
                target.session.settleMaxWaitMs = min(
                    30000, max(0, JSON.dictInt(
                        settle["maxWaitMs"])))
                if harvestOnly {
                    // 216 弹窗一出现就锁关闭并显示
                    // 进度：215 真机主人看界面没动静，
                    // 两次在第一页手动关了回收
                    let visitCount =
                        target.session.harvestVisitUrls.count
                    target.control.harvestTotal =
                        max(1, visitCount)
                    target.control.harvestPage = 1
                    target.control.harvestLocked = true
                    DiaryStore.shared.add(
                        "登录补回收harvestOnly：模块 \(module.id) 只回收VIP cookie不重登，域\(harvestDomains.count)，串行访问页\(target.session.harvestVisitUrls.count)")
                }
                return .open(target, slotId: slotId)
            }
            let text = JSON.dictString(dict["message"])
            if !text.isEmpty {
                return .message(text)
            }
        }
        if let text = result as? String, !text.isEmpty {
            return .message(text)
        }
        return .invoked
    }
}

/// 资源页：站源模块管理（安装 / 启用停用 / 设为当前 / 卸载），
/// 添加面板内含模块仓库。文案对齐 Flutter modules_page.dart
/// （动作叫「卸载」不叫「删除」，空状态文案同 Flutter）。
struct ResourcesView: View {
    @EnvironmentObject private var store: ModuleStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var historyStore: HistoryStore
    @State private var installURL = ""
    @State private var installing = false
    /// 结果文案统一 alert（不再挂列表顶部屏外）；
    /// 有呈现占用时排队，空闲后补弹不丢弃
    @State private var messageAlert: String?
    @State private var queuedMessages: [String] = []
    /// dialog/alert 关闭后的呈现冷却：冷却期内
    /// 到达的文案也排队，防关闭动画未完立即
    /// 呈现被系统丢弃；序号防旧计时提前解冻
    @State private var presentationCoolingDown = false
    @State private var presentationCooldownSeq = 0
    /// 添加面板内的就近提示（仓库安装结果等）：
    /// 挂面板列表顶部，不沉底屏外
    @State private var sheetMessage: String?
    /// 「选择本地文件」等添加面板关完（onDismiss）
    /// 再弹 importer，不用 asyncAfter 猜时序
    @State private var pendingFilePick = false
    /// 登录页开着时又唤起的登录目标排队链式打开
    @State private var pendingLoginTarget:
        (target: ModuleLoginWebTarget, moduleId: String)?
    @State private var pendingDelete: InstalledModule?
    /// 18+ 密码面板模式（改动17）：nil = 不开；
    /// set 首次设置 / unlock 输密码显示 /
    /// change 修改密码（先验当前密码）
    @State private var adultPasswordMode: AdultPasswordMode?
    @State private var showAddModule = false
    @State private var showModuleFilePicker = false
    /// 正在唤起登录的模块 id（修复轮 20 条目 8）
    @State private var invokingLoginId: String?
    /// 正在同步历史的模块 id
    @State private var syncingHistoryId: String?
    /// 模块自有登录页的呈现目标（修复轮 20 条目 8）
    @State private var loginWebTarget: ModuleLoginWebTarget?
    /// 最近一次打开登录页的模块 id（修复轮 39，关页
    /// 后经会话桥取回会话用）
    @State private var lastLoginModuleId: String?
    /// 本次登录页的会话收集盒（关页后 cookie 全量交
    /// 模块；target 置 nil 后靠它留住快照）
    @State private var lastLoginSession: ModuleLoginSessionBox?
    /// 模块仓库清单（GitHub module-config/modules.json
    /// 拉回的目录，面板每次打开重新拉，保证版本号是
    /// 仓库当前的，不拿旧清单骗「已安装」）
    @State private var catalogModules: [CatalogModule] = []
    /// 仓库清单是否正在拉取（与手动 URL 安装的
    /// installing 分开，两条路的状态互不冒充）
    @State private var catalogLoading = false
    /// 仓库清单是否已发起过拉取：面板首帧 .task
    /// 还没跑、catalogLoading 还是 false 时靠它把
    /// 空状态挡在加载态后面，不闪「暂时没有模块」
    @State private var catalogLoadAttempted = false
    /// 仓库清单拉取失败的文案；成功或重试时清空
    @State private var catalogError: String?
    /// 正在从仓库安装的模块 id；非 nil 时仓库里所有
    /// 行的按钮都禁用——同时只装一个，防连点把同一
    /// 模块的安装链跑两遍互相覆盖
    @State private var installingCatalogId: String?
    /// 登录关页后处理全程占用（pullSession+
    /// 同步）：期间资源行动作统一禁用
    @State private var postLoginCount = 0
    private var postLoginBusy: Bool { postLoginCount > 0 }
    /// 仓库清单拉取代次：关面板重开/连点重试时
    /// 旧轮结果不许覆盖新轮
    @State private var catalogGeneration = 0
    /// 当前安装任务（手动 URL/仓库共用）：面板
    /// 取消按钮 cancel 它，下载链响应取消
    @State private var installTask: Task<Void, Never>?
    /// 安装下载进度 0–1（181 合并核验）：nil =
    /// 未知总长/未在下载，行内/按钮区展示
    @State private var installProgress: Double?

    /// 仓库四态键：驱动面板内部 opacity 过渡
    private var catalogState: String {
        if catalogModules.isEmpty,
           catalogLoading || !catalogLoadAttempted {
            return "loading"
        }
        if catalogModules.isEmpty, catalogError != nil {
            return "error"
        }
        if catalogModules.isEmpty { return "empty" }
        return "list"
    }
    /// 全屏呈现时的关页回调（2.2.21）：「我的」里经
    /// fullScreenCover 打开时给，底栏页签打开时为
    /// nil——本页自带 NavigationStack，关页按钮挂在
    /// 它自己的导航栏上
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            List {
                Section("站源 · 模块管理") {
                    // 添加入口对齐 Flutter modules_page：组头
                    // 「+ 添加」打开「添加站源模块」，里面
                    // 选择本地文件 / 输入下载地址两条路
                    // （修复轮 11 第 7 项；旧版只有一行内嵌
                    // URL 输入框，且顶部挂着示例模块入口，
                    // 第 8 项已一并移除）
                    Button {
                        sheetMessage = nil
                        showAddModule = true
                    } label: {
                        Label(
                            accountBusy
                                ? "添加模块（账号处理中…）"
                                : "添加模块",
                            systemImage: "plus.circle")
                    }
                    // 登录/同步在途时禁用添加入口：结果
                    // 回来撞上添加面板会被丢弃
                    .disabled(accountBusy)
                }

                // 改动16/17 站源界面：顶部当前源大卡，
                // 下面其余源块状两列网格；18+ 源默认
                // 隐藏，开关输对密码后本次会话才显示
                // （含仓库清单里的 18+ 模块）
                currentSourceSection
                if store.modules.isEmpty {
                    Section("已安装模块") {
                        Text("还没有安装站源模块。点「添加模块」，选择本地文件或输入下载地址安装。")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    installedGridSection(
                        title: "已安装模块 · 非 18+",
                        modules: gridModules(adult: false)
                    )
                }
                adultGateSection
                if adultUnlocked {
                    installedGridSection(
                        title: "已安装模块 · 18+",
                        modules: gridModules(adult: true)
                    )
                }
            }
            .navigationTitle("资源")
            .coverSwipeBack()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 全屏呈现时的关页按钮（2.2.21）：只在
                // onDismiss 给了时出现，底栏打开时没有
                if let onDismiss {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成", action: onDismiss)
                    }
                }
            }
            .sheet(
                isPresented: $showAddModule,
                onDismiss: {
                    // 链式呈现：面板真关完才弹 importer；
                    // 否则补弹排队的结果文案
                    if pendingFilePick {
                        pendingFilePick = false
                        showModuleFilePicker = true
                    } else {
                        flushQueuedMessage()
                    }
                }
            ) {
                addModuleSheet
                    // 安装中禁止下滑关闭：关掉面板
                    // 结果文案无处落（收尾另有分流兜底）
                    .interactiveDismissDisabled(installBusy)
                    .presentationDetents([.medium, .large])
                    .solidSheet()
                    .onAppear { Haptics.tap() }
            }
            // 模块自有登录页（修复轮 20 条目 8）：页面归
            // 模块，UA 与取流对齐、关页 cookie 全量交模块，
            // 不留存页面里的任何输入
            .sheet(item: $loginWebTarget, onDismiss: handleLoginSheetDismiss) { target in
                ModuleLoginPopupView(target: target) {
                    loginWebTarget = nil
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .solidSheet()
                .onAppear { Haptics.tap() }
            }
            // 18+ 密码面板（改动17）：设置/解锁/
            // 改密同一面板，关完补弹排队文案
            .sheet(
                item: $adultPasswordMode,
                onDismiss: { flushQueuedMessage() }
            ) { mode in
                AdultPasswordSheet(mode: mode) { text in
                    queuedMessages.append(text)
                }
                .environmentObject(settings)
                .presentationDetents([.medium])
                .solidSheet()
                .onAppear { Haptics.tap() }
            }
            .fileImporter(
                isPresented: $showModuleFilePicker,
                allowedContentTypes: [.zip, .data],
                allowsMultipleSelection: false
            ) { result in
                handleModuleFilePick(result)
            }
            .confirmationDialog(
                "卸载站源「\(pendingDelete?.name ?? "")」？",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("卸载", role: .destructive) {
                    if let target = pendingDelete {
                        store.uninstall(target.id)
                    }
                    pendingDelete = nil
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            } message: {
                Text("该站源的收藏、观看记录和已下载视频会保留，但在重新安装前不再显示，正在下载的集会暂停。")
            }
            .onChange(of: showModuleFilePicker) { _, shown in
                if !shown { flushQueuedMessageDelayed() }
            }
            .onChange(of: pendingDelete?.id) { _, newValue in
                // dialog 关闭动画未完就弹 alert 会被
                // 系统丢弃：延时约 0.4s 再 flush
                if newValue == nil {
                    flushQueuedMessageDelayed()
                }
            }
            .onChange(of: messageAlert) { _, newValue in
                // alert 本身也算呈现占用（见
                // presentationBusy）：关掉后才补弹
                // 队列里的下一条
                if newValue == nil {
                    flushQueuedMessageDelayed()
                }
            }
        }
        // 结果 alert 挂外层（与 List 上的 sheet/
        // importer/dialog 分属不同视图，不抢呈现）
        .alert(
            "资源",
            isPresented: Binding(
                get: { messageAlert != nil },
                set: { if !$0 { messageAlert = nil } }
            )
        ) {
            Button("好", role: .cancel) { messageAlert = nil }
        } message: {
            Text(messageAlert ?? "")
        }
    }

    /// 登录/同步/关页后处理任一在途
    private var accountBusy: Bool {
        invokingLoginId != nil || syncingHistoryId != nil
            || postLoginBusy
    }

    private var presentationBusy: Bool {
        showAddModule || loginWebTarget != nil
            || showModuleFilePicker || pendingDelete != nil
            || adultPasswordMode != nil
            || messageAlert != nil
            || presentationCoolingDown
    }

    /// 任一安装链在跑（手动 URL / 仓库）
    private var installBusy: Bool {
        installing || installingCatalogId != nil
    }

    /// 结果文案统一入口：有呈现占用（含 alert
    /// 本身）时排队，空闲后 flush 补弹；队列
    /// 用数组，后到不覆盖先到
    private func presentMessage(_ text: String) {
        if presentationBusy {
            queuedMessages.append(text)
        } else {
            messageAlert = text
        }
    }

    private func flushQueuedMessage() {
        guard !presentationBusy,
              !queuedMessages.isEmpty else { return }
        messageAlert = queuedMessages.removeFirst()
    }

    /// dialog/alert 关闭后延时约 0.4s 再 flush：
    /// 关闭动画未完立即呈现会被系统丢弃；延时
    /// 期间又有呈现占用时 flush 自行守门，队列
    /// 留待那次呈现关闭时再补弹
    private func flushQueuedMessageDelayed() {
        presentationCooldownSeq += 1
        let seq = presentationCooldownSeq
        presentationCoolingDown = true
        Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard seq == presentationCooldownSeq else { return }
            presentationCoolingDown = false
            flushQueuedMessage()
        }
    }

    /// 安装结果落点：面板还开着就近显 sheetMessage；
    /// 面板已关（安装中本已锁关闭，此为兜底）走
    /// presentMessage 立即/排队补弹，不丢消息
    private func presentInstallMessage(_ text: String) {
        if showAddModule {
            sheetMessage = text
        } else {
            presentMessage(text)
        }
    }

    /// 本次会话是否已解锁 18+（改动17）：开关
    /// 状态与显示口径都认它，关开关即清回隐藏
    private var adultUnlocked: Bool {
        settings.adultSessionUnlocked
    }

    /// 顶部大卡要显示的当前源：当前源是 18+ 且
    /// 未解锁时不显示（默认隐藏，连名字都不露），
    /// 只给占位说明，解锁后大卡恢复
    private var visibleCurrentModule: InstalledModule? {
        guard let current = store.currentModule else {
            return nil
        }
        if current.manifest?.adult == true, !adultUnlocked {
            return nil
        }
        return current
    }

    private var currentIsHiddenAdult: Bool {
        store.currentModule?.manifest?.adult == true
            && !adultUnlocked
    }

    /// 网格里的源：按 18+ 分组、组内保持原有
    /// 顺序，顶部大卡已占的当前源不在网格重复
    private func gridModules(
        adult: Bool
    ) -> [InstalledModule] {
        store.modules.filter { module in
            (module.manifest?.adult == true) == adult
                && module.id != visibleCurrentModule?.id
        }
    }

    /// 顶部当前源大卡（改动16）：当前源整宽大
    /// 卡，动作与网格块一致（右上角菜单卸载、
    /// 登录/同步/首页展示/源开关都不丢）
    @ViewBuilder
    private var currentSourceSection: some View {
        if let current = visibleCurrentModule {
            Section("当前源") {
                moduleCard(current, prominent: true)
                    .listRowInsets(EdgeInsets(
                        top: 8, leading: 14,
                        bottom: 8, trailing: 14
                    ))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else if currentIsHiddenAdult {
            Section("当前源") {
                Text("当前源为 18+ 源，已按默认隐藏。开启下方「显示 18+ 站源」并输入密码后显示。")
                    .foregroundStyle(.secondary)
            }
        } else if !store.modules.isEmpty {
            Section("当前源") {
                Text("还没有当前源，从下方选择一个源设为当前。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 已安装模块两列块状网格（改动16）：一块
    /// 一个源，设为当前浅绿胶囊、卸载进右上角
    /// 菜单（改动17 样图）；空组整段不渲染
    @ViewBuilder
    private func installedGridSection(
        title: String, modules: [InstalledModule]
    ) -> some View {
        if !modules.isEmpty {
            Section(title) {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                    ],
                    spacing: 12
                ) {
                    ForEach(modules) { module in
                        moduleCard(module, prominent: false)
                    }
                }
                .listRowInsets(EdgeInsets(
                    top: 8, leading: 14,
                    bottom: 8, trailing: 14
                ))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// 18+ 开关区（改动17/18）：单独开关默认
    /// 关、18+ 源默认不显示；开启先设密码（没
    /// 设过）或输密码（设过），输对本次会话显
    /// 示，关开关立即隐藏。首选源选择与密码修
    /// 改也在这区（改动18 相关设置）
    private var adultGateSection: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { adultUnlocked },
                    set: { on in
                        if on {
                            adultPasswordMode =
                                settings.hasAdultPassword
                                ? .unlock : .set
                        } else {
                            settings.adultSessionUnlocked =
                                false
                        }
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("显示 18+ 站源")
                    Text(
                        adultUnlocked
                            ? "本次会话已解锁，关闭开关立即隐藏"
                            : settings.hasAdultPassword
                                ? "开启需输入密码，默认隐藏"
                                : "首次开启先设置密码，默认隐藏"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .disabled(accountBusy || installBusy)
            // 改动19：面容/指纹解锁设置开关；没设
            // 密码时禁用（改动20 先设密码才谈开启）
            Toggle(isOn: $settings.adultBiometricEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("面容 / 指纹解锁")
                    Text(
                        settings.hasAdultPassword
                            ? "开启后先走系统验证，失败回退密码；设备不支持时自动只用密码"
                            : "还没设置密码，先开启上方开关设置密码后可用"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .disabled(
                !settings.hasAdultPassword
                    || accountBusy || installBusy
            )
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("首选源")
                    Text("当前源为 18+ 时开应用输错三次密码，自动切换到首选源")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    let candidates = preferredCandidates
                    if candidates.isEmpty {
                        Text("暂无可用的非 18+ 源")
                    } else {
                        ForEach(candidates) { module in
                            Button {
                                settings.preferredSourceId =
                                    module.id
                            } label: {
                                if module.id
                                    == settings
                                        .preferredSourceId {
                                    Label(
                                        module.name,
                                        systemImage: "checkmark"
                                    )
                                } else {
                                    Text(module.name)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(preferredSourceName)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                        Image(
                            systemName:
                                "chevron.up.chevron.down"
                        )
                        .font(.caption2.weight(.semibold))
                    }
                    .padding(.horizontal, 11)
                    .frame(minHeight: 44)
                    .background(
                        Color.primary.opacity(0.08),
                        in: Capsule()
                    )
                    .contentShape(Rectangle())
                }
                .disabled(accountBusy || installBusy)
            }
            if settings.hasAdultPassword {
                Button {
                    adultPasswordMode = .change
                } label: {
                    Label("修改 18+ 密码", systemImage: "key")
                }
                .disabled(accountBusy || installBusy)
            }
        } header: {
            Text("18+ 站源")
        } footer: {
            Text("18+ 源默认不显示；没设密码不许开启，首次开启必须先设置密码，取消设置开关保持关闭。密码只以加盐哈希存在本机，不存明文。输对后本次会话显示，关闭开关或重启应用后重新隐藏。忘记密码时，可在开应用的密码页切换到首选源。")
        }
    }

    /// 首选源候选：可用的非 18+ 源（停用也可
    /// 选，切换时 setCurrent 会一并启用）
    private var preferredCandidates: [InstalledModule] {
        store.modules.filter {
            $0.isUsable && $0.manifest?.adult != true
        }
    }

    private var preferredSourceName: String {
        preferredCandidates.first {
            $0.id == settings.preferredSourceId
        }?.name ?? "未选择（自动）"
    }

    /// 18+ 标记徽标（已安装行与仓库行共用）
    private var adultBadge: some View {
        Text("18+")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            // 内容层徽标不用玻璃（批次 B）
            .background(
                Color.orange.opacity(0.12),
                in: Capsule()
            )
    }

    /// 小胶囊按钮（同 MineView capsuleLabel 风格）：
    /// 单行不截断、fixedSize 锁定固有尺寸——.bordered
    /// 在 List 行里被撑成巨大椭圆、三按钮并排还截断
    /// 成「设…/模…/…」（真机截图）
    private func capsuleLabel(
        _ title: String, systemImage: String? = nil,
        busy: Bool = false, destructive: Bool = false,
        prominent: Bool = false, green: Bool = false
    ) -> some View {
        HStack(spacing: 5) {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(prominent ? Color(.systemBackground) : nil)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.footnote.weight(.semibold))
            }
            Text(title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 11)
        .frame(height: 28)
        .foregroundStyle(
            prominent ? Color(.systemBackground)
                : destructive ? Color.red
                // 改动17 样图：设为当前浅绿胶囊
                : green
                    ? Color(red: 0.05, green: 0.55, blue: 0.25)
                    : Color.primary
        )
        .background(
            prominent ? Color.primary
                : destructive ? Color.red.opacity(0.10)
                : green ? Color.green.opacity(0.16)
                : Color.primary.opacity(0.08),
            in: Capsule()
        )
        // 热区≥44：胶囊视觉仍 28 高，上下留白可点
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// 一个源的块（改动16/17）：顶部大卡
    /// prominent=true 整宽大字，网格块两列小
    /// 卡。设为当前是浅绿胶囊，卸载进右上角菜
    /// 单并走既有二次确认弹窗；启用开关、模块
    /// 登录、同步历史、首页展示、源设置开关与
    /// 旧行式一致，一项不丢
    private func moduleCard(
        _ module: InstalledModule, prominent: Bool
    ) -> some View {
        // 「当前」徽标只认 currentSourceId + enabled：
        // 优化轮 ⑨：叠一层 module.enabled——存储层
        // currentModule 本就要求启用中才算当前（首页取
        // 的也是它），徽标若不跟这个口径，盘上 current
        // 指向已停用模块时就会出现「开关是关的、徽标
        // 却亮着」的状态矛盾；当前源必然是启用态
        let isCurrent = module.id == store.currentSourceId
            && module.enabled
        let canSetCurrent = !isCurrent && module.enabled
            && module.isUsable && !accountBusy && !installBusy
        return VStack(
            alignment: .leading, spacing: prominent ? 8 : 6
        ) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(module.name)
                            .font(
                                prominent
                                    ? .title3.weight(.semibold)
                                    : .subheadline
                                        .weight(.semibold)
                            )
                            .lineLimit(prominent ? 1 : 2)
                            .truncationMode(.tail)
                        if module.manifest?.adult == true {
                            adultBadge
                                .fixedSize()
                        }
                        if isCurrent {
                            Text("当前")
                                .font(
                                    .caption2.weight(.semibold)
                                )
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                // 内容层徽标不用玻璃（批次 B）
                                .background(
                                    Color.green.opacity(0.16),
                                    in: Capsule()
                                )
                                .fixedSize()
                        }
                    }
                    Text(
                        "\(module.id) · v\(module.manifest?.version ?? "-")"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    if !module.loadError.isEmpty {
                        Text(module.loadError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // 卸载进右上角菜单（改动17 样图）：
                // 点卸载只挂 pendingDelete，二次确
                // 认弹窗与旧版同一套
                Menu {
                    Button(role: .destructive) {
                        pendingDelete = module
                    } label: {
                        Label("卸载", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(accountBusy || installBusy)
                .accessibilityLabel("更多操作")
            }
            HStack(spacing: 8) {
                Text(module.enabled ? "已启用" : "已停用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle(
                    "",
                    isOn: Binding(
                        get: { module.enabled },
                        set: { store.setEnabled(module.id, $0) }
                    )
                )
                .labelsHidden()
                .fixedSize()
                // 账号/安装在途时不许启停：停用摘池
                // 会打断正在跑的登录/同步/安装收尾
                .disabled(accountBusy || installBusy)
            }
            // 设为当前浅绿胶囊（改动17 样图）：每块
            // 都配，停用/不可用时禁用并在下方给原
            // 因，不藏起来让用户猜；当前源显状态胶囊
            if isCurrent {
                capsuleLabel(
                    "当前使用中",
                    systemImage: "checkmark.circle.fill",
                    green: true
                )
            } else {
                Button {
                    DiaryStore.shared.add(
                        "资源页点按：设模块「\(module.name)」为当前"
                    )
                    store.setCurrent(module.id)
                } label: {
                    capsuleLabel(
                        "设为当前",
                        systemImage: "checkmark.circle",
                        green: true
                    )
                    .opacity(canSetCurrent ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .disabled(!canSetCurrent)
            }
            CapsuleFlowLayout(spacing: 8, lineSpacing: 6) {
                // 模块登录入口（修复轮 20 条目 8）：仅当
                // 模块在清单里声明了 loginEntry 才出现；
                // 点按只是把命令交给模块自己的登录流程，
                // 宿主不提供凭据输入、不收集任何账号信息
                // 多账号源不在资源页给单登录入口：源
                // loginPage 必须带 accountId，不带必抛
                // 「请选择平台」，入口是死的；逐平台登
                // 录在「我的」页槽位行
                if module.enabled,
                   module.manifest?.hasLoginEntry == true,
                   module.manifest?.hasMultiAccount != true {
                    Button {
                        Task { await invokeModuleLogin(module) }
                    } label: {
                        if invokingLoginId == module.id {
                            capsuleLabel("打开中…", busy: true)
                        } else {
                            capsuleLabel(
                                "模块登录",
                                systemImage: "person.circle"
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(accountBusy || installBusy)
                }
                // 同步历史只认 history 能力（用户定：只
                // 有绿果/抖音带账号同步，其他源不显示
                // 同步按钮）；抖音补声明 history 后显示
                // 多账号源不在资源页摆整源同步行，
                // 逐平台刷新同步在「我的」页槽位行
                if module.enabled,
                   module.manifest?.hasHistoryCapability == true,
                   module.manifest?.hasMultiAccount != true {
                    Button {
                        Task { await invokeSyncHistory(module) }
                    } label: {
                        if syncingHistoryId == module.id {
                            capsuleLabel("同步中…", busy: true)
                        } else {
                            capsuleLabel(
                                "同步历史",
                                systemImage:
                                    "arrow.triangle.2.circlepath"
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(accountBusy || installBusy)
                }
            }
            // 禁用/隐藏都给原因，不让用户猜
            if !isCurrent, module.enabled, !module.isUsable {
                Text("模块不可用（清单加载失败），修复后才能设为当前。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !isCurrent, !module.enabled {
                Text("已停用，启用后可设为当前。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !module.enabled,
               module.manifest?.hasLoginEntry == true
                || module.manifest?.hasHistoryCapability == true {
                Text("已停用，启用后可登录 / 同步历史。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            // 源下方设置（修复轮 29 追加，用户定）：这个
            // 模块在首页怎么呈现——推荐流还是网格。
            // 网格块窄，标签与分段上下排；大卡横排
            if prominent {
                HStack(spacing: 8) {
                    Text("首页展示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    homeModeControl(module)
                        .frame(maxWidth: 168)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("首页展示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    homeModeControl(module)
                }
            }
            if module.manifest?.gridOnlyHome != true,
               module.manifest?.hasShortVideoMode == true,
               settings.moduleSwitch(
                   module.id,
                   key: module.manifest?
                       .shortVideoSettingKey ?? "",
                   default: module.manifest?
                       .shortVideoDefault ?? false) {
                Text("短视频模式已开启，首页固定推荐流，展示选择暂不生效。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            // 源设置开关（抖音 1.0.13 manifest.settings）：
            // 清单声明什么呈现什么，如短视频模式开关
            ForEach(
                (module.manifest?.settingItems ?? [])
                    .filter { $0.type == "switch" }
            ) { item in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !item.detail.isEmpty {
                            Text(item.detail)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    Toggle(
                        item.label,
                        isOn: Binding(
                            get: {
                                settings.moduleSwitch(
                                    module.id, key: item.key,
                                    default: item.defaultBool)
                            },
                            set: {
                                settings.setModuleSwitch(
                                    module.id, key: item.key,
                                    value: $0)
                                Haptics.selection()
                            }
                        )
                    )
                    .labelsHidden()
                }
            }
        }
        .padding(prominent ? 16 : 12)
        .frame(
            maxWidth: .infinity,
            // 网格块同排等高填满，大卡按内容高
            maxHeight: prominent ? nil : .infinity,
            alignment: .topLeading
        )
        .background(
            prominent
                ? Color.green.opacity(0.10)
                : Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(
                    prominent
                        ? Color.green.opacity(0.35)
                        : Color.primary.opacity(0.06),
                    lineWidth: 1
                )
        )
    }

    /// 首页展示分段控件（大卡/网格块共用）：
    /// 源声明只网格（continuousFeed=false，
    /// 网飞猫）不给推荐流选项，只显网格
    @ViewBuilder
    private func homeModeControl(
        _ module: InstalledModule
    ) -> some View {
        if module.manifest?.gridOnlyHome == true {
            Text("网格（源声明）")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44, alignment: .leading)
        } else {
            Picker(
                "首页展示",
                selection: Binding(
                    get: { settings.moduleHomeMode(module.id) },
                    set: { settings.moduleHomeModes[module.id] = $0 }
                )
            ) {
                Text("推荐流").tag("feed")
                Text("网格").tag("grid")
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
            // 短视频模式开时首页固定推荐流，展示
            // 选择暂不生效，禁用防误解
            .disabled(
                module.manifest?.hasShortVideoMode == true
                    && settings.moduleSwitch(
                        module.id,
                        key: module.manifest?
                            .shortVideoSettingKey ?? "",
                        default: module.manifest?
                            .shortVideoDefault ?? false)
            )
        }
    }

    // MARK: - 模块登录（修复轮 20 条目 8）

    /// 唤起模块自己的登录流程：经既有 account 通道把清
    /// 单声明的命令交给模块，宿主不参与登录本身。日记
    /// 只记模块 id 与命令名（模块声明的公开约定），不记
    /// 返回内容
    private func invokeModuleLogin(_ module: InstalledModule) async {
        guard let provider = store.provider(for: module.id) else {
            Haptics.error()
            presentMessage("模块「\(module.name)」当前不可用，无法打开登录。")
            return
        }
        invokingLoginId = module.id
        defer { invokingLoginId = nil }
        // 资源页登录先查已登录（181）：旧版不查
        // 直接调 login()，已登录重复开登录页=
        // 新会话易挤掉官方 App（防互踢）。走
        // 缓存 status 不 force 探活；查不到/
        // 未登录才唤起，源 alreadyLoggedIn
        // 回包仍是第二道门
        if provider.supportsAccount,
           let profile = await provider.accountProfile(
               force: false),
           profile.loggedIn,
           profile.accounts.allSatisfy({
               !$0.known || $0.loggedIn
                   || $0.needsRelogin == false
                   && $0.sessionExpired == false
           }),
           !profile.accounts.contains(
               where: { $0.known && $0.needsRelogin }) {
            Haptics.success()
            presentMessage(
                "模块「\(module.name)」已登录，无需重复登录。")
            return
        }
        DiaryStore.shared.add(
            "模块登录入口：唤起模块 \(module.id) 的登录流程（命令 \(provider.manifest.loginEntry)）"
        )
        do {
            let result = try await provider.login()
            handleLoginResult(result, module: module)
        } catch {
            Haptics.error()
            presentMessage("模块「\(module.name)」登录唤起失败：\(error)")
        }
    }

    /// 同步历史：共享入口 HistorySyncRunner（与「我
    /// 的」页当前源、安卓 syncHistory 同一条逻辑）
    private func invokeSyncHistory(_ module: InstalledModule) async {
        syncingHistoryId = module.id
        defer { syncingHistoryId = nil }
        presentMessage(await HistorySyncRunner.run(
            module: module,
            provider: store.provider(for: module.id),
            historyStore: historyStore,
            manual: true
        ))
    }

    /// 登录命令返回值的通用解读：共享解释器
    /// （LoginResultInterpreter，与我的页同口径）
    private func handleLoginResult(
        _ result: Any?, module: InstalledModule,
        accountId: String = ""
    ) {
        switch LoginResultInterpreter.interpret(
            result, module: module, accountId: accountId) {
        case .alreadyLoggedIn:
            Haptics.success()
            presentMessage("模块「\(module.name)」已登录，无需重复登录。")
        case .open(let target, _):
            if loginWebTarget != nil {
                pendingLoginTarget = (target, module.id)
            } else {
                lastLoginModuleId = module.id
                lastLoginSession = target.session
                loginWebTarget = target
            }
        case .message(let text):
            presentMessage(text)
        case .invoked:
            presentMessage("已唤起模块「\(module.name)」的登录流程，后续步骤由模块完成。")
        }
    }

    /// 登录页关闭后（修复轮 39）：让模块经会话桥取
    /// 回登录会话（pullSession）；历史合并在「我
    /// 的」页的同步历史里做
    private func handleLoginSheetDismiss() {
        let moduleId = lastLoginModuleId
        lastLoginModuleId = nil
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
            lastLoginModuleId = pending.moduleId
            lastLoginSession = pending.target.session
            loginWebTarget = pending.target
        }
        guard let moduleId else {
            flushQueuedMessage()
            return
        }
        let module = store.modules.first { $0.id == moduleId }
        let moduleName = module?.name ?? moduleId
        // 计数而非布尔：排队登录页链式打开时
        // 两轮关页后处理可重叠，先完一轮不许
        // 把后一轮的占用提前放掉
        postLoginCount += 1
        Task {
            defer { postLoginCount -= 1 }
            // 关页必给结果文案（与「我的」页统一口
            // 径）：pullSession 非 loggedIn 不再静默
            guard let provider = store.provider(for: moduleId)
            else {
                presentMessage(
                    "登录页已关闭，但模块「\(moduleName)」当前不可用，未能确认登录结果，请稍后查看账号状态。")
                flushQueuedMessage()
                return
            }
            let session = await provider.pullSession(
                payload: payload)
            if (session?["loggedIn"] as? Bool) == true {
                Haptics.success()
                // 222 与我的页同口径：真登录记原始
                // 过期旁账、销死会话账，从资源页登
                // 录也不漏
                let slotId = payload?["accountId"]
                    as? String ?? ""
                if !wasHarvestOnly, !slotId.isEmpty {
                    SessionSyncCoordinator.shared
                        .noteRawCookieExpiry(
                            moduleId: moduleId,
                            platform: slotId,
                            structuredCookies:
                                payload?["cookies"]
                                    as? [[String: Any]] ?? [])
                    SessionSyncCoordinator.shared
                        .clearDeadSession(
                            moduleId: moduleId,
                            platform: slotId)
                }
                // 改动8：登录页关闭后不再自动同步
                // 历史，源账号同步只手动触发（我的
                // 页/资源页「同步历史」按钮）
                presentMessage(
                    "模块「\(moduleName)」登录成功。")
            } else {
                presentMessage(
                    "未确认模块「\(moduleName)」登录成功：如已在登录页完成登录，请稍后查看账号状态；未完成可重新登录。")
            }
            flushQueuedMessage()
        }
    }

    // MARK: - 安装

    /// 「添加站源模块」面板（修复轮 11 第 7 项）：三条
    /// 安装路——模块仓库（从 GitHub 仓库 module-config
    /// 拉清单点装，软件不再内置模块后这是主入口，放
    /// 最上方）/ 选择本地文件（文件导入 →
    /// installPackage，与 URL 安装同一条安装链）/ 输入
    /// 下载地址（installFromURL）
    private var addModuleSheet: some View {
        NavigationStack {
            List {
                // 面板内提示挂顶部就近可见，不沉底屏外
                if let sheetMessage {
                    Section {
                        Text(sheetMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                }
                catalogSection
                Section {
                    Button {
                        // 等面板 onDismiss 真关完再弹
                        // importer，链式呈现不猜时序
                        pendingFilePick = true
                        showAddModule = false
                    } label: {
                        Label("选择本地文件", systemImage: "doc.badge.plus")
                    }
                    // 与仓库/URL 安装互斥一致：任一条安
                    // 装链在跑时不许再开文件导入并发装
                    .disabled(installing || installingCatalogId != nil)
                } footer: {
                    Text("从「文件」里选模块包（.zip），包根目录或唯一一层文件夹里要有 manifest.json 和 main.js。")
                }
                Section {
                    TextField("模块包 URL（https://…/module.zip）", text: $installURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote)
                    Button {
                        if installing {
                            installTask?.cancel()
                        } else {
                            installTask = Task {
                                await installFromURL()
                            }
                        }
                    } label: {
                        if installing {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(installProgress.map {
                                    "取消安装 \(Int($0 * 100))%"
                                } ?? "取消安装")
                            }
                        } else {
                            Text("下载并安装")
                        }
                    }
                    // 仓库正在装时手动这条锁住；手动安
                    // 装中按钮本身是取消入口不禁用
                    .disabled(installingCatalogId != nil
                        || (!installing
                            && installURL
                                .trimmingCharacters(
                                    in: .whitespaces)
                                .isEmpty))
                } header: {
                    Text("输入下载地址")
                } footer: {
                    // https-only 提示就近摆（181 合并核验）
                    Text("只支持 https 地址：模块包是可执行代码，http 明文可能被中间人换包。")
                }
            }
            .animation(GlassAnim.fade, value: catalogState)
            // 面板一打开就拉仓库清单（.task 随 sheet 出
            // 现触发、关掉自动取消）；每次打开都重拉，
            // 仓库刚更新的版本不用重启 app 就能看到
            .task { await loadCatalog() }
            .navigationTitle("添加站源模块")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // 安装中按钮变取消安装：cancel 安
                    // 装任务（下载链响应取消），不关
                    // 面板丢结果；非安装时照常关面板
                    Button(installBusy ? "取消安装" : "取消") {
                        if installBusy {
                            installTask?.cancel()
                        } else {
                            showAddModule = false
                        }
                    }
                }
            }
        }
        // 旧 Material 背景已撤（修复轮 15，G1）：让 iOS 26
        // 系统玻璃接管 sheet 呈现
    }

    /// 安装成功文案与设当前口径（181 合并核
    /// 验）：新装不静默 setCurrent 抢走正在用
    /// 的源——已有当前源时只提示可手动设为当
    /// 前；还没有任何当前源时设为当前并明说，
    /// 不让用户装完对着空首页
    private func installedMessage(
        _ manifest: ModuleManifest, wasInstalled: Bool
    ) -> String {
        if wasInstalled {
            return "模块「\(manifest.name)」更新成功。"
        }
        // 改动17：手动装入的 18+ 源在未解锁时不
        // 自动设为当前（否则绕过密码直接进入），
        // 解锁后在网格里手动设为当前
        if manifest.adult == true, !adultUnlocked {
            return "模块「\(manifest.name)」安装成功。18+ 源默认隐藏，开启「显示 18+ 站源」并输入密码后可设为当前源。"
        }
        if store.currentModule == nil {
            store.setCurrent(manifest.id)
            return "模块「\(manifest.name)」安装成功，已设为当前源。"
        }
        return "模块「\(manifest.name)」安装成功，可在已安装列表里设为当前源。"
    }

    /// 下载进度回调：PackageDownloader 在后台
    /// 回调，切主线程写状态；进度只进不退
    private func progressHandler() -> @Sendable (Double) -> Void {
        { value in
            Task { @MainActor in
                let clamped = min(max(value, 0), 1)
                if clamped >= (installProgress ?? 0) {
                    installProgress = clamped
                }
            }
        }
    }

    private func handleModuleFilePick(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            // 本地文件走异步 installPackage(fileURL:)
            // （181 合并核验）：大小先查上限、读包
            // 解压落盘全后台，旧版主线程整读+同步
            // 解压冻屏；security-scoped 由数据层持有
            Task { @MainActor in
                do {
                    let installedIds = Set(
                        store.modules.map(\.id))
                    let manifest = try await store
                        .installPackage(fileURL: url)
                    Haptics.success()
                    presentMessage(installedMessage(
                        manifest,
                        wasInstalled: installedIds
                            .contains(manifest.id)))
                } catch {
                    Haptics.error()
                    presentMessage("\(error)")
                }
            }
        case .failure(let error):
            Haptics.error()
            presentMessage("读取文件失败：\(error.localizedDescription)")
        }
    }

    private func installFromURL() async {
        // URL 只许 https（181 合并核验）：手动地
        // 址无 sha256 校验，http 明文可被中间人
        // 换包，点装前先明说不进下载链
        let trimmed = installURL.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.host != nil else {
            Haptics.error()
            presentInstallMessage(
                "模块包地址只支持 https，请换 https 地址重试。")
            return
        }
        installing = true
        installProgress = nil
        defer {
            installing = false
            installProgress = nil
        }
        do {
            let installedIds = Set(store.modules.map(\.id))
            let manifest = try await store.installFromURL(
                trimmed, progress: progressHandler())
            Haptics.success()
            installURL = ""
            let text = installedMessage(
                manifest,
                wasInstalled: installedIds
                    .contains(manifest.id))
            if showAddModule {
                // 面板关完（onDismiss）再补弹结果
                queuedMessages.append(text)
                showAddModule = false
            } else {
                presentMessage(text)
            }
        } catch is CancellationError {
            presentInstallMessage("安装已取消。")
        } catch {
            if Task.isCancelled {
                presentInstallMessage("安装已取消。")
            } else {
                Haptics.error()
                presentInstallMessage("\(error)")
            }
        }
    }

    // MARK: - 模块仓库

    /// 「模块仓库」区：清单来自 GitHub 仓库的
    /// module-config，点安装即下载。状态四种——拉取
    /// 中 / 拉取失败（可重试）/ 仓库为空 / 模块列表；
    /// 已有旧清单时重拉不清空列表，避免面板闪一下
    /// 变空白，失败也保留旧列表能继续装
    @ViewBuilder
    private var catalogSection: some View {
        if catalogModules.isEmpty {
            Section {
                if catalogLoading || !catalogLoadAttempted {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在拉取模块仓库…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .transition(.opacity)
                } else if let catalogError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(catalogError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await loadCatalog(manual: true) }
                        } label: {
                            capsuleLabel("重试", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.plain)
                    }
                    .transition(.opacity)
                } else {
                    // 真空（拉到了但清单为空）也带重试钮：
                    // 关面板快速重开等竞态下不至于停在假
                    // 空状态没处点
                    VStack(alignment: .leading, spacing: 8) {
                        Text("仓库里暂时没有模块。")
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await loadCatalog(manual: true) }
                        } label: {
                            capsuleLabel("重试", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.plain)
                    }
                    .transition(.opacity)
                }
            } header: {
                Text("模块仓库")
            } footer: {
                Text("模块来自 GitHub 仓库 chengbut/lvguo-video 的 module-config 目录，点「安装」即下载安装；仓库更新后这里会出现「更新」。")
            }
        } else if !adultUnlocked,
                  catalogModules.allSatisfy({ $0.adult }) {
            // 改动17：未解锁时仓库里的 18+ 模块
            // 同样不显示（名字都不露），只给开启
            // 路径，不让添加面板成为绕过密码的门
            Section {
                Text("18+ 模块已隐藏。在站源页开启「显示 18+ 站源」并输入密码后，这里才会显示。")
                    .foregroundStyle(.secondary)
            } header: {
                Text("模块仓库")
            }
        } else {
            // 仓库列表同样按清单 adult 分组：非 18+
            // 在前、18+ 在后，组内保持清单顺序，
            // 空组不显示；说明页脚只挂最后一组。
            // 未解锁时 18+ 组整段不渲染（改动17）
            let visibleCatalog = adultUnlocked
                ? catalogModules
                : catalogModules.filter { !$0.adult }
            catalogModuleSection(
                title: "模块仓库 · 非 18+",
                modules: visibleCatalog.filter { !$0.adult },
                showFooter: visibleCatalog.allSatisfy { !$0.adult },
                showRefresh: true
            )
            if adultUnlocked {
                catalogModuleSection(
                    title: "模块仓库 · 18+",
                    modules: visibleCatalog.filter { $0.adult },
                    showFooter: visibleCatalog.contains { $0.adult },
                    showRefresh: visibleCatalog.allSatisfy { $0.adult }
                )
            }
        }
    }

    /// 仓库列表的一个分组（非 18+ / 18+）
    @ViewBuilder
    private func catalogModuleSection(
        title: String, modules: [CatalogModule],
        showFooter: Bool, showRefresh: Bool = false
    ) -> some View {
        if !modules.isEmpty {
            Section {
                ForEach(modules) { module in
                    catalogRow(module)
                }
            } header: {
                // 清单非空也要有手动刷新入口：仓库刚
                // 更新时不用关面板重开就能重拉最新版
                HStack {
                    Text(title)
                    if showRefresh {
                        Spacer()
                        Button {
                            Task { await loadCatalog(manual: true) }
                        } label: {
                            capsuleLabel(
                                catalogLoading ? "刷新中（等慢线）" : "刷新清单",
                                systemImage: "arrow.clockwise",
                                busy: catalogLoading
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(catalogLoading)
                    }
                }
            } footer: {
                if showFooter {
                    Text("模块来自 GitHub 仓库 chengbut/lvguo-video 的 module-config 目录，点「安装」即下载安装；仓库更新后这里会出现「更新」。")
                }
            }
        }
    }

    /// 仓库里的一行：名字 + 版本（+ 18+ 徽标）/
    /// 说明 / 大小，行尾按钮按安装状态走——未装
    /// 「安装」、装了但仓库版更新「更新」、已是最新
    /// 「已安装」禁用。状态直接读 store.modules，
    /// 装完一行不用手动刷新，行自己变「已安装」
    private func catalogRow(_ module: CatalogModule) -> some View {
        let installed = store.modules.first { $0.id == module.id }
        let hasUpdate = installed != nil
            && ModuleCatalog.isNewer(
                module.version,
                than: installed?.manifest?.version ?? ""
            )
        let isInstallingThis = installingCatalogId == module.id
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(module.name)
                        .lineLimit(1)
                    Text("v\(module.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if module.adult {
                        adultBadge
                    }
                }
                // description 非可选、空串表示清单没给
                // （数据层口径），空就不占一行
                if !module.description.isEmpty {
                    Text(module.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if !module.sizeText.isEmpty {
                    Text(module.sizeText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                if isInstallingThis {
                    installTask?.cancel()
                } else {
                    installTask = Task {
                        await installFromCatalog(module)
                    }
                }
            } label: {
                if isInstallingThis {
                    capsuleLabel(
                        installProgress.map {
                            "取消安装 \(Int($0 * 100))%"
                        } ?? "取消安装",
                        busy: true, prominent: true)
                        .transition(.opacity)
                } else {
                    capsuleLabel(
                        installed == nil ? "安装" : (hasUpdate ? "更新" : "已安装"),
                        prominent: installed == nil || hasUpdate
                    )
                    .transition(.opacity)
                }
            }
            .buttonStyle(.plain)
            .animation(GlassAnim.fade, value: isInstallingThis)
            .animation(
                GlassAnim.fade,
                value: installed == nil ? 0 : (hasUpdate ? 1 : 2)
            )
            // 已是最新、正在装别的行、手动 URL 正在
            // 装、或账号处理中时禁用；本行安装中按
            // 钮是取消入口不禁用
            .disabled(
                !isInstallingThis
                    && ((installed != nil && !hasUpdate)
                        || installingCatalogId != nil
                        || installing
                        || accountBusy)
            )
        }
    }

    /// 拉仓库清单：线路竞速、宽限与取新都在数据层
    /// ModuleCatalog.fetch 里，这里只管状态。manual
    /// 区分用户点了刷新/重试（人就在等，宽限放长到
    /// 能等慢镜像）和面板打开的自动拉（短宽限，别
    /// 拖面板）。关面板触发的取消不算失败，不往界
    /// 面上留假错误
    private func loadCatalog(manual: Bool = false) async {
        // generation 收口：关面板重开/连点重试时
        // 新轮作废旧轮，旧轮结果（哪怕迟到成功）
        // 不覆盖新轮状态；本任务被取消就放弃
        if Task.isCancelled { return }
        catalogGeneration += 1
        let generation = catalogGeneration
        catalogLoadAttempted = true
        catalogLoading = true
        defer {
            if generation == catalogGeneration {
                catalogLoading = false
            }
        }
        do {
            let modules = try await ModuleCatalog.fetch(manual: manual)
            guard generation == catalogGeneration,
                  !Task.isCancelled else { return }
            catalogModules = modules
            catalogError = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == catalogGeneration else {
                return
            }
            // 有旧清单时失败不遮列表，只在无列表可显
            // 时才把错误摆出来（带重试按钮）
            if catalogModules.isEmpty {
                catalogError = "拉取模块仓库失败：\(error)"
            }
        }
    }

    /// 从仓库装一个模块：packageURLs 给的线路（原址
    /// + 镜像）依次试，一条成功即停——国内直连
    /// GitHub 慢或不通时镜像兜底；sha256 交给安装链
    /// 校验，包被镜像换过就装不进去。全新安装设为
    /// 当前源（装完就能用），更新不抢当前源（用户正
    /// 在用的源别被一次更新切走）。面板不自动关闭，
    /// 可以接着装下一个
    private func installFromCatalog(_ module: CatalogModule) async {
        guard installingCatalogId == nil, !installing else { return }
        let wasInstalled = store.modules.contains { $0.id == module.id }
        installingCatalogId = module.id
        installProgress = nil
        defer {
            installingCatalogId = nil
            installProgress = nil
        }
        var lastError: Error?
        for url in ModuleCatalog.packageURLs(for: module) {
            if Task.isCancelled {
                presentInstallMessage("安装已取消。")
                return
            }
            do {
                // expectedId/expectedVersion（181 合
                // 并核验）：镜像回别的模块/旧版包在
                // 落盘前拦下换线路，不装错源
                let manifest = try await store.installFromURL(
                    url, expectedSHA256: module.sha256,
                    expectedId: module.id,
                    expectedVersion: module.version,
                    progress: progressHandler()
                )
                Haptics.success()
                presentInstallMessage(installedMessage(
                    manifest, wasInstalled: wasInstalled))
                return
            } catch is CancellationError {
                presentInstallMessage("安装已取消。")
                return
            } catch {
                if Task.isCancelled {
                    presentInstallMessage("安装已取消。")
                    return
                }
                lastError = error
            }
        }
        Haptics.error()
        presentInstallMessage(
            lastError.map { "\($0)" }
                ?? "下载失败：仓库没有给出可用的下载地址。")
    }
}

/// 18+ 密码面板模式（改动17）：set 首次设
/// 置 / unlock 输密码显示 / change 改密码
enum AdultPasswordMode: Identifiable {
    case set
    case unlock
    case change

    var id: Self { self }
}

/// 系统面容/指纹验证（改动19）：
/// LocalAuthentication 只验生物识别、不走设
/// 备锁屏密码，失败由调用方回退 18+ 密码
enum AdultBiometric {
    static var isAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        )
    }

    static var label: String {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        )
        switch context.biometryType {
        case .faceID: return "面容"
        case .touchID: return "指纹"
        default: return "面容 / 指纹"
        }
    }

    static func authenticate() async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = "使用密码"
        var error: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        ) else { return false }
        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: "验证身份后显示 18+ 站源"
            )
        } catch {
            return false
        }
    }
}

/// 18+ 密码面板（改动17）：密码只交
/// SettingsStore 做加盐哈希校验/存储，明文
/// 不落盘、不进日记。set/unlock 成功即本次
/// 会话解锁；change 先验当前密码、改完不改
/// 变当前解锁状态。结果文案经 onDone 回站源
/// 页排队补弹（面板关完才弹，不抢呈现）
private struct AdultPasswordSheet: View {
    let mode: AdultPasswordMode
    var onDone: (String) -> Void

    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var errorText: String?
    @State private var failedAttempts = 0
    @State private var biometricInFlight = false

    private var title: String {
        switch mode {
        case .set: return "设置 18+ 密码"
        case .unlock: return "输入 18+ 密码"
        case .change: return "修改 18+ 密码"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if mode == .change {
                        SecureField(
                            "当前密码", text: $currentPassword
                        )
                        .textContentType(.password)
                    }
                    if mode == .unlock {
                        SecureField(
                            "密码", text: $currentPassword
                        )
                        .textContentType(.password)
                        .onSubmit(submit)
                    } else {
                        SecureField(
                            mode == .set ? "设置密码" : "新密码",
                            text: $newPassword
                        )
                        .textContentType(.newPassword)
                        SecureField(
                            "再次输入确认",
                            text: $confirmPassword
                        )
                        .textContentType(.newPassword)
                        .onSubmit(submit)
                    }
                } footer: {
                    Text(
                        mode == .unlock
                            ? "输对后 18+ 站源在本次会话显示，关闭开关或重启应用后重新隐藏。"
                            : "密码至少 4 位，只以加盐哈希存在本机，不存明文。忘记密码时可在开应用的密码页切换到首选源。"
                    )
                }
                if let errorText {
                    Section {
                        Text(errorText)
                            .foregroundStyle(.red)
                    }
                }
                // 改动19：解锁模式可先走面容/指纹，
                // 失败留在本页输密码（不计错次）
                if mode == .unlock,
                   settings.adultBiometricEnabled,
                   AdultBiometric.isAvailable {
                    Section {
                        Button {
                            Task { await tryBiometric() }
                        } label: {
                            Label(
                                "使用\(AdultBiometric.label)解锁",
                                systemImage: "faceid"
                            )
                        }
                        .disabled(biometricInFlight)
                    }
                }
            }
            .task {
                // 打开解锁面板先自动验一次生物识别
                if mode == .unlock,
                   settings.adultBiometricEnabled,
                   AdultBiometric.isAvailable {
                    await tryBiometric()
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode == .unlock ? "解锁" : "确定") {
                        submit()
                    }
                    .disabled(submitDisabled)
                }
            }
        }
    }

    private func tryBiometric() async {
        guard !biometricInFlight else { return }
        biometricInFlight = true
        defer { biometricInFlight = false }
        if await AdultBiometric.authenticate() {
            settings.adultSessionUnlocked = true
            Haptics.success()
            onDone("18+ 站源已显示（本次会话）。")
            dismiss()
        } else {
            errorText =
                "\(AdultBiometric.label)验证未通过，请输入密码。"
        }
    }

    private var submitDisabled: Bool {
        switch mode {
        case .unlock:
            return currentPassword.isEmpty
        case .set:
            return newPassword.isEmpty || confirmPassword.isEmpty
        case .change:
            return currentPassword.isEmpty
                || newPassword.isEmpty
                || confirmPassword.isEmpty
        }
    }

    private func submit() {
        switch mode {
        case .unlock:
            if settings.verifyAdultPassword(currentPassword) {
                settings.adultSessionUnlocked = true
                Haptics.success()
                onDone("18+ 站源已显示（本次会话）。")
                dismiss()
            } else {
                failedAttempts += 1
                currentPassword = ""
                errorText =
                    "密码不正确（已错 \(failedAttempts) 次），请重试。"
                Haptics.error()
            }
        case .set, .change:
            if mode == .change,
               !settings.verifyAdultPassword(currentPassword) {
                failedAttempts += 1
                currentPassword = ""
                errorText =
                    "当前密码不正确（已错 \(failedAttempts) 次），请重试。"
                Haptics.error()
                return
            }
            guard newPassword.count >= 4 else {
                errorText = "密码至少 4 位。"
                Haptics.error()
                return
            }
            guard newPassword == confirmPassword else {
                confirmPassword = ""
                errorText = "两次输入的密码不一致，请重新确认。"
                Haptics.error()
                return
            }
            settings.setAdultPassword(newPassword)
            Haptics.success()
            if mode == .set {
                settings.adultSessionUnlocked = true
                onDone("18+ 密码已设置，18+ 站源已显示（本次会话）。")
            } else {
                onDone("18+ 密码已修改。")
            }
            dismiss()
        }
    }
}

/// 开应用启动门（改动18）：当前源为 18+ 时
/// 冷启动先过这一页，内容页不先加载。输对密
/// 码本次会话解锁进入；错三次自动切换到首选
/// 源并提示，点「进入」才进内容页；也可主动
/// 切换到首选源（忘记密码的出口）。还没设过
/// 密码时先在这里设置（与改动17 同一套哈希）
struct AdultLaunchGateView: View {
    var onResolved: () -> Void

    @EnvironmentObject private var store: ModuleStore
    @EnvironmentObject private var settings: SettingsStore
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var errorText: String?
    @State private var failedAttempts = 0
    /// 已切换到首选源的提示文案：非 nil 时只显
    /// 提示与「进入」，不再给密码输入
    @State private var switchedMessage: String?
    @State private var biometricInFlight = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "lock.shield")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("当前源为 18+ 源")
                .font(.title2.weight(.semibold))
            if let switchedMessage {
                Text(switchedMessage)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("进入") { onResolved() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            } else {
                Text(
                    settings.hasAdultPassword
                        ? "输入密码后进入。密码错误三次将自动切换到首选源。"
                        : "还没设置 18+ 密码。先设置密码后进入，或切换到首选源。"
                )
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                VStack(spacing: 12) {
                    SecureField(
                        settings.hasAdultPassword
                            ? "输入密码" : "设置密码（至少 4 位）",
                        text: $password
                    )
                    .textContentType(
                        settings.hasAdultPassword
                            ? .password : .newPassword
                    )
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                    if !settings.hasAdultPassword {
                        SecureField(
                            "再次输入确认", text: $confirmPassword
                        )
                        .textContentType(.newPassword)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(submit)
                    }
                }
                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
                Button(
                    settings.hasAdultPassword
                        ? "解锁进入" : "设置密码并进入"
                ) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(password.isEmpty)
                if settings.hasAdultPassword,
                   settings.adultBiometricEnabled,
                   AdultBiometric.isAvailable {
                    Button("使用\(AdultBiometric.label)解锁") {
                        Task { await tryBiometric() }
                    }
                    .disabled(biometricInFlight)
                }
                Button("切换到首选源") {
                    switchToPreferred(manual: true)
                }
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            // 改动19：开应用先自动验面容/指纹，
            // 失败回退下方密码（不计入错三次）
            if settings.hasAdultPassword,
               settings.adultBiometricEnabled,
               AdultBiometric.isAvailable {
                await tryBiometric()
            }
        }
    }

    private func tryBiometric() async {
        guard !biometricInFlight, switchedMessage == nil
        else { return }
        biometricInFlight = true
        defer { biometricInFlight = false }
        if await AdultBiometric.authenticate() {
            settings.adultSessionUnlocked = true
            Haptics.success()
            onResolved()
        } else {
            errorText =
                "\(AdultBiometric.label)验证未通过，请输入密码。"
        }
    }

    private func submit() {
        if settings.hasAdultPassword {
            if settings.verifyAdultPassword(password) {
                settings.adultSessionUnlocked = true
                Haptics.success()
                onResolved()
            } else {
                failedAttempts += 1
                password = ""
                Haptics.error()
                if failedAttempts >= 3 {
                    switchToPreferred(manual: false)
                } else {
                    errorText =
                        "密码不正确，还可尝试 \(3 - failedAttempts) 次。"
                }
            }
            return
        }
        guard password.count >= 4 else {
            errorText = "密码至少 4 位。"
            Haptics.error()
            return
        }
        guard password == confirmPassword else {
            confirmPassword = ""
            errorText = "两次输入的密码不一致，请重新确认。"
            Haptics.error()
            return
        }
        settings.setAdultPassword(password)
        settings.adultSessionUnlocked = true
        Haptics.success()
        onResolved()
    }

    /// 切到首选源：先认站源页选定的首选源（须
    /// 是可用的非 18+ 源），未选/失效时回落第
    /// 一个启用的非 18+ 源、再回落任一可用非
    /// 18+ 源（setCurrent 会一并启用）。一个都
    /// 没有时不硬切，留在密码页并说明，错误计
    /// 数清零可继续输密码
    private func switchToPreferred(manual: Bool) {
        let candidates = store.modules.filter {
            $0.isUsable && $0.manifest?.adult != true
        }
        let target = candidates.first {
            $0.id == settings.preferredSourceId
        } ?? candidates.first { $0.enabled }
            ?? candidates.first
        guard let target else {
            failedAttempts = 0
            errorText =
                "没有可用的非 18+ 首选源，请先输入正确密码进入，再到站源页选择首选源。"
            Haptics.error()
            return
        }
        store.setCurrent(target.id)
        DiaryStore.shared.add(
            manual
                ? "18+ 启动门：手动切换到首选源"
                : "18+ 启动门：密码错误三次，自动切换到首选源"
        )
        errorText = nil
        switchedMessage = manual
            ? "已切换到首选源「\(target.name)」。"
            : "密码错误三次，已自动切换到首选源「\(target.name)」。"
        Haptics.success()
    }
}

/// 登录页会话收集盒（登录 cookie 全量导出轮）：登录
/// WebView 每次 cookie 变化/页面加载完成就把当前全
/// 部 cookie 快照进盒，关页（点完成或下滑）时由调用
/// 方整盒交给模块 pullSession，不依赖关页时序再去
/// 读 WebView。cookie 值只进模块 payload，不进日记、
/// 不落盘
final class ModuleLoginSessionBox {
    /// 所属模块 id：退出登录时按模块清 cookie 用，
    /// 各源隔离、互不清对方的
    let moduleId: String
    /// 多账号平台 id（爱优腾）：关页 pullSession 必
    /// 须带回，缺了源抛「缺少有效 accountId」、登
    /// 录存不进去、状态永远未登录只能反复登
    var accountId: String = ""
    /// 本平台 cookie 域名（登录返回 cookieDomains）：
    /// 三家共用一个数据存储，交付时只交本平台的，
    /// 不把三家 cookie 混成一串存进一家会话
    var cookieDomains: [String] = []
    /// 登录页域名：单账号源没给 cookieDomains
    /// 时交付范围收敛到登录域名及其父域
    /// cookie（181 单账号全量交付：旧版把
    /// 模块库里所有站 cookie 一并交回，含
    /// 跳转过的第三方授权站会话）
    var loginHost: String = ""
    var harvestOnly = false
    var harvestDomains: [String] = []
    var harvestQueryUrls: [String] = []
    var vipCookieNames: [String] = []
    var harvestCookieNames: [String] = []
    var settleUrl = ""
    var settlePollMs = 1500
    var settleMaxWaitMs = 10000
    var harvestSettleTimedOut = false
    var harvestVisitUrls: [String] = []
    var visitedUrls: [String] = []
    var harvestSequenceComplete = false
    var vipCookiesPresent: Bool {
        !vipCookieNames.isEmpty && vipCookieNames.allSatisfy { name in
            cookies.contains {
                ($0["name"] as? String) == name
                    && !(($0["value"] as? String) ?? "").isEmpty
            }
        }
    }
    /// 登录页实际使用的 UA：与模块取流 UA 对齐——模
    /// 块 fetchText 未声明 UA 时宿主用的就是
    /// ModuleHostBridge.defaultUserAgent（红果模块
    /// webUserAgent 与之同值），登录页设同值，模块
    /// 拿到的会话与后续取流同指纹；payload 里一并
    /// 透传，模块可据此对齐自己声明的 UA
    var userAgent = ModuleHostBridge.defaultUserAgent
    private(set) var cookies: [[String: Any]] = []
    /// 登录页的数据存储（makeUIView 注入，按模块
    /// 隔离的持久化库，与内嵌网页播放共用）
    var dataStore: WKWebsiteDataStore?
    /// 已清理标记：清理后迟到的 harvest 回调不再把
    /// 旧 cookie 写回快照
    private var discarded = false

    init(moduleId: String) {
        self.moduleId = moduleId
        Self.register(self)
    }

    /// 清空快照（防下次 pullSession 交回旧会话）。
    /// cookie 库是按模块隔离的持久化 store（与内
    /// 嵌网页播放共用，登录一次播放免登），关页交
    /// 付后不清库；只有退出登录 wipeStore=true 才
    /// 整库清空
    func discard(wipeStore: Bool = false) {
        discarded = true
        cookies = []
        dataStore = nil
        if wipeStore {
            ModuleWebDataStore.clear(moduleId: moduleId)
        }
    }

    // MARK: - 按模块登记（退出登录清理入口）

    private final class WeakBox {
        weak var box: ModuleLoginSessionBox?
        init(_ box: ModuleLoginSessionBox) { self.box = box }
    }

    /// 最近一次登录会话盒（弱引用，不延长 cookie
    /// 快照与 store 的存活）：「我的」页退出登录时
    /// 跨视图（资源页登录的也算）按模块清。仅主线
    /// 程访问（创建/关页/退出都在主线程）
    private static var liveBoxes: [String: WeakBox] = [:]

    private static func register(_ box: ModuleLoginSessionBox) {
        liveBoxes[box.moduleId] = WeakBox(box)
    }

    /// 退出登录成功后清该模块登录页 cookie：有残
    /// 留会话盒就 discard 并摘登记，返回是否清到
    @discardableResult
    static func clearForLogout(moduleId: String) -> Bool {
        let box = liveBoxes.removeValue(forKey: moduleId)?.box
        box?.discard(wipeStore: true)
        if box == nil {
            // 无残留会话盒也要清持久化库：内嵌网页
            // 播放的登录态不能在退出后还留着
            ModuleWebDataStore.clear(moduleId: moduleId)
        }
        return box != nil
    }

    func update(_ all: [HTTPCookie]) {
        guard !discarded else { return }
        cookies = all.map { cookie in
            var item: [String: Any] = [
                "name": cookie.name,
                "value": cookie.value,
                "domain": cookie.domain,
                "path": cookie.path,
                "secure": cookie.isSecure,
                "httpOnly": cookie.isHTTPOnly,
            ]
            if let expires = cookie.expiresDate {
                item["expiresMs"] = Int64(
                    expires.timeIntervalSince1970 * 1000
                )
                item["expiresAt"] = Int64(
                    expires.timeIntervalSince1970 * 1000
                )
            }
            return item
        }
    }

    /// 交给模块的 payload：cookies 结构化全量 +
    /// cookie 串（与模块 importCookie 约定一致）+
    /// userAgent
    var payload: [String: Any] {
        // 本平台过滤：cookieDomains 给了就只交域名
        // 命中（等于或子域）的 cookie；单账号源没
        // 给保持全量；多账号源（accountId 非空）
        // domains 为空绝不全量交付——三家 cookie
        // 混交一家会串会话，宁可不交让源报错明说
        let domains = cookieDomains.map {
            $0.lowercased().trimmingCharacters(
                in: CharacterSet(charactersIn: "."))
        }.filter { !$0.isEmpty }
        let scoped: [[String: Any]]
        if domains.isEmpty {
            if !accountId.isEmpty {
                scoped = []
            } else if loginHost.isEmpty {
                scoped = []
            } else {
                // 只交登录域名可见的 cookie：cookie
                // 域等于登录 host 或是其父域
                let host = loginHost.lowercased()
                scoped = cookies.filter { item in
                    let domain = (item["domain"]
                        as? String ?? "")
                        .lowercased().trimmingCharacters(
                            in: CharacterSet(
                                charactersIn: "."))
                    return !domain.isEmpty
                        && (host == domain
                            || host.hasSuffix(
                                "." + domain))
                }
            }
        } else {
            scoped = cookies.filter { item in
                let domain = (item["domain"] as? String ?? "")
                    .lowercased().trimmingCharacters(
                        in: CharacterSet(charactersIn: "."))
                return domains.contains {
                    domain == $0
                        || domain.hasSuffix("." + $0)
                }
            }
        }
        // cookie 不分叉：同名+同域+同路径只留最后
        // 一条（最新值）；旧版只按名字去重，爱优腾
        // 同名 cookie 不同域会被误删一家
        var seen: Set<String> = []
        var deduped: [[String: Any]] = []
        for item in scoped.reversed() {
            let name = item["name"] as? String ?? ""
            let key = name + "|"
                + (item["domain"] as? String ?? "") + "|"
                + (item["path"] as? String ?? "")
            if !name.isEmpty, seen.contains(key) { continue }
            seen.insert(key)
            deduped.append(item)
        }
        deduped.reverse()
        let header = deduped.compactMap { item -> String? in
            guard let name = item["name"] as? String,
                  let value = item["value"] as? String
            else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
        var payload: [String: Any] = [
            "cookies": deduped,
            "cookie": header,
            "userAgent": userAgent,
        ]
        if !harvestDomains.isEmpty
            || !harvestQueryUrls.isEmpty {
            var queried: [String] = []
            for raw in harvestQueryUrls {
                if let host = URL(string: raw)?.host,
                   !queried.contains(host) {
                    queried.append(host)
                }
            }
            for domain in harvestDomains
            where !queried.contains(domain) {
                queried.append(domain)
            }
            var byDomain: [String: [[String: Any]]] = [:]
            for item in deduped {
                byDomain[item["domain"] as? String ?? "",
                         default: []].append(item)
            }
            let complete = harvestSequenceComplete
                || vipCookiesPresent
                || harvestSettleTimedOut
            let namesSeen = Array(Set(deduped.compactMap {
                $0["name"] as? String
            })).sorted()
            payload["visitedUrls"] = visitedUrls
            payload["urlsQueried"] = harvestQueryUrls
            payload["namesSeen"] = namesSeen
            payload["domainsQueried"] = queried
            payload["harvestShape"] = "structured"
            payload["harvestComplete"] = complete
            payload["cookiesByDomain"] = byDomain
            payload["harvest"] = [
                "visitedUrls": visitedUrls,
                "urlsQueried": harvestQueryUrls,
                "namesSeen": namesSeen,
                "domainsQueried": queried,
                "shape": "structured",
                "complete": complete,
                "harvestOnly": harvestOnly,
                "vipCookieNames": vipCookieNames,
                "harvestCookieNames": harvestCookieNames,
            ] as [String: Any]
        }
        if !accountId.isEmpty {
            payload["accountId"] = accountId
            payload["platform"] = accountId
        }
        return payload
    }
}

/// 模块登录页的呈现目标（修复轮 20 条目 8；修复轮
/// 35 起「我的」页登录区共用，去 private）
/// 登录页原生控制（181）：方式选择/先选方式
/// 开关/页内提示，弹窗与 WebView 共用。
/// 方式是通用官方选项（扫码/短信/密码/
/// QQ/微信），宿主只把选择转交页面点按，
/// 不写平台专属逻辑
final class ModuleLoginControl: ObservableObject {
    @Published var notice: String?
    @Published var selectedMethod: String?
    @Published var chooseFirst: Bool {
        didSet {
            UserDefaults.standard.set(
                chooseFirst, forKey: "loginChooseFirst")
            onChooseFirstChange?(chooseFirst)
        }
    }
    var onChoose: ((String) -> Void)?
    var onChooseFirstChange: ((Bool) -> Void)?
    // 216 harvestOnly 回收进度与关页原因：
    // 弹窗观察本对象，Coordinator 在主线程更新
    @Published var harvestPage = 1
    @Published var harvestTotal = 0
    @Published var harvestLocked = false
    @Published var harvestTimedOutUnlock = false
    var closeReasonLogged = false

    /// 关页原因只记第一条（216）：自动路径在
    /// 关页前先记，手动路径在点按/消失时记，
    /// 以后看一行定性，不靠缺日志反推
    func logCloseReason(_ reason: String) {
        guard !closeReasonLogged else { return }
        closeReasonLogged = true
        DiaryStore.shared.add(
            "登录页关页原因：\(reason)")
    }
    init() {
        chooseFirst = UserDefaults.standard
            .bool(forKey: "loginChooseFirst")
    }
    func choose(_ method: String) {
        selectedMethod = method
        notice = nil
        onChoose?(method)
    }
}

struct ModuleLoginWebTarget: Identifiable {
    let url: URL
    let title: String
    let session: ModuleLoginSessionBox
    let control = ModuleLoginControl()
    /// 登录二维码提示（爱优腾 1.0.5 qrHints）：
    /// 调用方已过能力+平台+域名三重门控才传，
    /// 登录页注入自动调出二维码放大居中；
    /// 无 hints 旧源为 nil，登录页行为不变
    var qrHints: LoginQrHints? = nil
    var id: String { url.absoluteString }

    init(
        url: URL, moduleId: String, title: String = "",
        userAgent: String = "", accountId: String = "",
        cookieDomains: [String] = [],
        qrHints: LoginQrHints? = nil
    ) {
        self.url = url
        self.title = title
        self.qrHints = qrHints
        session = ModuleLoginSessionBox(moduleId: moduleId)
        session.accountId = accountId
        session.cookieDomains = cookieDomains
        session.loginHost = url.host ?? ""
        // 无 hints 调用方（我的页旧路径）也给
        // 通用兜底：只显示登录界面+默认同意，
        // 不裸开整页（181）
        if self.qrHints == nil {
            self.qrHints = LoginQrHints.generic(
                loginPage: [:],
                expectedPlatform: accountId)
        }
        // 模块返回的 UA 优先：登录页与模块取流同一套
        // 指纹（抖音是桌面 Chrome UA，宿主强塞 iPhone
        // UA 打开桌面登录页会跳移动版/空白、无登录界面）
        let ua = userAgent.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if !ua.isEmpty { session.userAgent = ua }
    }
}

/// 模块登录原生弹窗（同安卓形态）：实体深底 +
/// 原生标题/关闭/完成，内嵌登录 WebView（模块
/// UA）；关闭与完成都走同一关页路径，cookie
/// 导出/pullSession 逻辑不变
struct ModuleLoginPopupView: View {
    let target: ModuleLoginWebTarget
    let onClose: () -> Void
    @ObservedObject private var control: ModuleLoginControl

    init(
        target: ModuleLoginWebTarget,
        onClose: @escaping () -> Void
    ) {
        self.target = target
        self.onClose = onClose
        _control = ObservedObject(
            wrappedValue: target.control)
    }

    private var popupSubtitle: String {
        if target.session.harvestOnly {
            return "自动回收登录状态"
        }
        if let hints = target.qrHints {
            return hints.scanApp.isEmpty
                ? "扫码登录"
                : "用 \(hints.scanApp) 扫一扫"
        }
        return "登录"
    }

    /// 手动关页（216）：回收锁定期直接拦下，
    /// 超时解锁后和普通手动关在日记里分得清。
    /// 自动关页走 onAutoSuccess 直达 onClose，
    /// 不经过这里，锁不住回收完成路径
    private func manualClose() {
        guard !control.harvestLocked else { return }
        if control.harvestTimedOutUnlock {
            control.logCloseReason(
                "回收超时解锁后手动关闭（点按钮）")
        } else {
            control.logCloseReason("手动关闭（点按钮）")
        }
        onClose()
    }

    private var harvestHeadline: String {
        let total = max(1, control.harvestTotal)
        let page = min(control.harvestPage, total)
        if control.harvestTimedOutUnlock {
            return "回收比预期久，已解锁（第 \(page)/\(total) 页）"
        }
        return "正在自动回收登录状态（第 \(page)/\(total) 页）"
    }

    private var harvestDetail: String {
        if control.harvestTimedOutUnlock {
            return "可以继续等它跑完，也可以点右上角「完成」关闭。"
        }
        return "请勿关闭，跑完会自动关。页面停着不动也是在等登录信息稳定，不是卡死了。"
    }

    /// 回收进度横幅（216）：替代登录方式栏，
    /// 回收时选登录方式没有意义，只会误导
    private var harvestBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if control.harvestLocked {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
                Text(harvestHeadline)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
            }
            ProgressView(
                value: Double(min(
                    control.harvestPage,
                    max(1, control.harvestTotal))),
                total: Double(max(1, control.harvestTotal)))
                .tint(Color.accentColor)
            Text(harvestDetail)
                .font(.caption)
                .foregroundStyle(
                    Color.white.opacity(0.7))
                .fixedSize(
                    horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            Color.white.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    /// 官方登录方式（通用选项，181）：源页面
    /// 提供哪种由页面决定，点选转交页面点按；
    /// 页面没有该方式时页内提示，不假装切换
    private var methodBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(
                    [("qr", "扫码"), ("sms", "短信"),
                     ("password", "密码"), ("qq", "QQ"),
                     ("wechat", "微信")],
                    id: \.0
                ) { method, label in
                    Button {
                        control.choose(method)
                    } label: {
                        Text(label)
                            .font(.subheadline.weight(
                                control.selectedMethod
                                    == method
                                    ? .semibold : .regular))
                            .foregroundStyle(
                                control.selectedMethod
                                    == method
                                    ? Color.white
                                    : Color.white.opacity(0.75))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .background(
                                control.selectedMethod
                                    == method
                                    ? Color.accentColor
                                    : Color.white.opacity(0.12),
                                in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Text("先选登录方式")
                    .font(.caption)
                    .foregroundStyle(
                        Color.white.opacity(0.65))
                Text("开：不自动调二维码，自己选上面方式")
                    .font(.caption2)
                    .foregroundStyle(
                        Color.white.opacity(0.45))
                    .lineLimit(1)
                Spacer()
                Toggle(
                    "先选登录方式",
                    isOn: $control.chooseFirst)
                    .labelsHidden()
                    .controlSize(.small)
            }
            if let notice = control.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(
                        Color.white.opacity(0.85))
                    .frame(
                        maxWidth: .infinity,
                        alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: manualClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            Color.white.opacity(0.12),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(control.harvestLocked)
                .opacity(control.harvestLocked ? 0.35 : 1)
                .accessibilityLabel("关闭")
                VStack(alignment: .leading, spacing: 1) {
                    Text(
                        target.title.isEmpty
                            ? "模块登录" : target.title
                    )
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    Text(popupSubtitle)
                    .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Button("完成", action: manualClose)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        Color.accentColor, in: Capsule()
                    )
                    .buttonStyle(.plain)
                    .disabled(control.harvestLocked)
                    .opacity(control.harvestLocked ? 0.35 : 1)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)
            if target.session.harvestOnly {
                harvestBanner
            } else {
                methodBar
            }
            ModuleLoginWebView(
                url: target.url, session: target.session,
                qrHints: target.qrHints,
                control: target.control,
                // 扫码成功综合判定成立自动关页走
                // 同一 pullSession 路径，用户不用
                // 再点「完成」；手动关闭不变
                onAutoSuccess: onClose
            )
            .clipShape(
                RoundedRectangle(cornerRadius: 16)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(
                        Color.white.opacity(0.10),
                        lineWidth: 1
                    )
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .background(SolidPopup.background)
        // 216 回收期间禁下滑误关；本视图在两处
        // sheet（我的页/资源页）里共用，一处生效
        .interactiveDismissDisabled(control.harvestLocked)
        .onDisappear {
            // 没记过原因就消失 = 下滑或系统收起
            if control.harvestTimedOutUnlock {
                control.logCloseReason(
                    "回收超时解锁后手动关闭（下滑或系统收起）")
            } else {
                control.logCloseReason(
                    "手动关闭（下滑或系统收起）")
            }
        }
    }
}

/// 登录二维码注入脚本（爱优腾 1.0.5 qrHints）：
/// 整包 hints 经 JSON 编码传参（选择器不拼进 JS
/// 字符串，防模块输入跳出脚本）；只在登录页域名/
/// cookie 域名内生效，跳去其他域名不注入。流程：
/// 点登录入口 → 切扫码方式（二维码已可见绝不再
/// 点 toggle 钮防切回去）→ 二维码放大居中 →
/// 失效文案出现点刷新。只观察 DOM 回报状态，
/// 绝不打任何接口探活（保护账号第一）；选不到
/// 元素逐个容错，点按有次数上限与冷却，不轰炸
enum LoginQrHintsScript {
    static func make(
        hints: LoginQrHints,
        allowedHosts: [String],
        chooseFirst: Bool = false
    ) -> String? {
        var payload: [String: Any] = [:]
        payload["allowedHosts"] = allowedHosts
        payload["enlargeQr"] = hints.enlargeQr
        payload["loginTriggerSelectors"] =
            hints.loginTriggerSelectors
        payload["loginTriggerTexts"] = hints.loginTriggerTexts
        payload["loginMethodSelectors"] =
            hints.loginMethodSelectors
        payload["loginMethodTexts"] = hints.loginMethodTexts
        payload["qrSelectors"] = hints.qrSelectors
        payload["qrImgSelectors"] = hints.qrImgSelectors
        payload["qrIframeSelectors"] = hints.qrIframeSelectors
        payload["viewportWidth"] = hints.viewportWidth
        payload["waitForTriggerMs"] = hints.waitForTriggerMs
        payload["refreshSelectors"] = hints.refreshSelectors
        payload["expiredTexts"] = hints.expiredTexts
        payload["successTexts"] = hints.successTexts
        // loginCss 登录弹窗放大样式表
        // （1.0.6）：整段注入 style 元素
        payload["loginCss"] = hints.loginCss
        // 1.1.2：源脚本执行时宿主停自点
        // （delegateClicks），只呈现/观察；
        // autoAgree/loadingTexts 声明式兜底
        payload["delegateClicks"] = !hints.injectScript.isEmpty
        payload["autoAgree"] = hints.autoAgree
        payload["agreeSelectors"] = hints.agreeSelectors
        payload["agreeTexts"] = hints.agreeTexts
        payload["loadingTexts"] = hints.loadingTexts
        payload["pollIntervalMs"] = hints.pollIntervalMs
        payload["autoOpenQr"] = hints.autoOpenQr
        payload["isGeneric"] = hints.isGeneric
        payload["chooseFirst"] = chooseFirst
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload),
            var json = String(data: data, encoding: .utf8)
        else { return nil }
        json = json.replacingOccurrences(
            of: "</", with: "<\\/")
            .replacingOccurrences(
                of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(
                of: "\u{2029}", with: "\\u2029")
        let template = #"""
        (function(){try{
        var H=__HINTS_JSON__;
        if(window.__lvguoQrHints)return;
        var host=(location.hostname||'').toLowerCase();
        var allowed=(H.allowedHosts||[]).some(function(d){
          return host===d||host.endsWith('.'+d);});
        if(!allowed)return;
        window.__lvguoQrHints=1;
        function report(state){try{
          window.webkit.messageHandlers.lvguoQrHints
            .postMessage(state);
        }catch(e){}}
        function visible(el){if(!el)return false;
          var r=el.getBoundingClientRect();
          if(r.width<=0||r.height<=0)return false;
          var st=getComputedStyle(el);
          return st.display!=='none'
            &&st.visibility!=='hidden'
            &&st.opacity!=='0'
            &&st.pointerEvents!=='none';}
        function area(el){var r=el.getBoundingClientRect();
          return r.width*r.height;}
        function findFirst(sels,largest){
          for(var i=0;i<(sels||[]).length;i++){
            var els=[];
            try{document.querySelectorAll(sels[i])
              .forEach(function(el){
                if(visible(el))els.push(el);});
            }catch(e){}
            if(els.length){
              els.sort(function(a,b){
                return largest?area(b)-area(a)
                  :area(a)-area(b);});
              return els[0];
            }
          }
          return null;
        }
        function clickEl(el){
          if(!el)return false;
          // 安全兜底：绝不点退出/注销/支付类
          // 元素与密码/提交控件（选择器偏宽时
          // 防误点，自动点按只为调出二维码）
          try{
            var label=(el.innerText||el.textContent
              ||el.value||'').trim();
            if(/退出|注销|支付|付款/.test(label))
              return false;
            if(el.tagName==='INPUT'
               &&/password|submit/.test(
                 (el.type||'').toLowerCase()))
              return false;
          }catch(e){}
          var target=el;
          try{
            if(!/^(A|BUTTON|INPUT)$/.test(el.tagName)
               &&el.getAttribute('role')!=='button'){
              var up=el.closest
                ?el.closest('a,button,[role="button"]')
                :null;
              if(up&&visible(up)
                 &&area(up)<innerWidth*innerHeight*0.5)
                target=up;
            }
            var r=target.getBoundingClientRect();
            if(r.bottom<0||r.top>innerHeight)
              target.scrollIntoView({block:'center'});
            r=target.getBoundingClientRect();
            var cx=r.left+r.width/2,cy=r.top+r.height/2;
            // 同安卓 390：登录组件常只认 pointer/
            // touch 序列，裸 click 点了没反应；
            // 带真实坐标（React 组件常读 clientX）
            // 只发 pointer/mouse/click 一条链：
            // 旧版 touchend+click 双触发，toggle
            // 型扫码钮（优酷 #YT-qrbtn）被点开
            // 又切回去，二维码不出；桌面 UA 页
            // 本就不该有触摸序列
            ['pointerdown','mousedown','pointerup',
             'mouseup','click']
            .forEach(function(t){try{
              var ev;
              if(t.indexOf('pointer')===0
                 &&window.PointerEvent){
                ev=new PointerEvent(t,{bubbles:true,
                  cancelable:true,view:window,
                  clientX:cx,clientY:cy,button:0,
                  buttons:t==='pointerdown'?1:0,
                  pointerId:1,pointerType:'mouse',
                  isPrimary:true});
              }else{
                ev=new MouseEvent(t,{bubbles:true,
                  cancelable:true,view:window,
                  clientX:cx,clientY:cy,button:0,
                  buttons:t==='mousedown'?1:0,
                  detail:1});
              }
              target.dispatchEvent(ev);
            }catch(e){}});
            return true;
          }catch(e){return false;}
        }
        function clickByText(texts){
          var cands=[];
          try{document.querySelectorAll(
            'a,button,[role="button"],span,div,li')
            .forEach(function(el){
              if(!visible(el))return;
              if(area(el)>innerWidth*innerHeight*0.4)
                return;
              var t=(el.innerText||el.textContent||'')
                .trim();
              if(t&&t.length<=40)cands.push([el,t]);
            });}catch(e){}
          for(var pass=0;pass<2;pass++){
            for(var i=0;i<(texts||[]).length;i++){
              var hits=cands.filter(function(c){
                return pass===0?c[1]===texts[i]
                  :c[1].indexOf(texts[i])>=0;});
              if(hits.length){
                hits.sort(function(a,b){
                  return area(a[0])-area(b[0]);});
                return clickEl(hits[0][0]);
              }
            }
          }
          return false;
        }
        function clickTriggerByText(texts){
          // 入口文案兜底（爱奇艺顶栏「立即登录/
          // 登录」）：只认精确文案、优先页面上部
          // 小按钮，防点到页脚/正文里的「登录」
          var cands=[];
          try{document.querySelectorAll(
            'a,button,[role="button"],span,div,li')
            .forEach(function(el){
              if(!visible(el))return;
              var r=el.getBoundingClientRect();
              if(r.width<20||r.height<14
                 ||r.width>260||r.height>90)return;
              var t=(el.innerText||el.textContent||'')
                .trim();
              if((texts||[]).indexOf(t)>=0)
                cands.push([el,r]);
            });}catch(e){}
          if(!cands.length)return false;
          cands.sort(function(a,b){
            var topA=a[1].top<innerHeight*0.4?0:1;
            var topB=b[1].top<innerHeight*0.4?0:1;
            if(topA!==topB)return topA-topB;
            return area(a[0])-area(b[0]);});
          return clickEl(cands[0][0]);
        }
        function bodyHas(texts){
          var body=document.body
            ?(document.body.innerText||''):'';
          return (texts||[]).some(function(t){
            return t&&body.indexOf(t)>=0;});
        }
        function isBlankQr(el){
          // 真检测（同安卓 390）：空白占位不算
          // 二维码已调出——img 加载完无图/canvas
          // 太小/同源 iframe 空文档都是假可见，
          // 不能闩 qrSeen、不能停切扫码
          try{
            if(el.tagName==='IMG'
               &&el.complete&&el.naturalWidth===0)
              return true;
            if(el.tagName==='CANVAS'
               &&(el.width<40||el.height<40))
              return true;
            if(el.tagName==='IFRAME'){
              try{
                var d=el.contentDocument;
                if(d&&d.body
                   &&!(d.body.innerText||'').trim()
                   &&!d.querySelector('canvas,img'))
                  return true;
              }catch(e){}
            }
            var inner=el.querySelector
              ?el.querySelector('img,canvas'):null;
            if(inner&&inner!==el)
              return isBlankQr(inner);
          }catch(e){}
          return false;
        }
        function refreshBlank(el){
          var now=Date.now();
          // 空白二维码刷新上限（181）：旧版每
          // 6 秒无限刷新换码，码永远扫不上；
          // 最多 3 次，之后留给用户手动选方式
          if((window.__lvguoQrBlankCount||0)>=3)
            return;
          if(now-(window.__lvguoQrBlankAt||0)<6000)
            return;
          window.__lvguoQrBlankAt=now;
          window.__lvguoQrBlankCount=
            (window.__lvguoQrBlankCount||0)+1;
          var refresh=findFirst(
            H.refreshSelectors,false);
          if(refresh&&clickEl(refresh))return;
          if(el.tagName==='IFRAME'&&el.src){
            try{
              var src=el.src;
              el.src='about:blank';
              setTimeout(function(){
                try{el.src=src;}catch(e){}
              },300);
            }catch(e){}
          }else if(el.tagName==='IMG'&&el.src){
            try{
              el.src=el.src
                +(el.src.indexOf('?')>=0?'&':'?')
                +'_lv='+now;
            }catch(e){}
          }
        }
        function genericQr(){
          // 选择器全 miss 兜底（同安卓 390）：
          // 近方形 img/canvas/iframe 且类名/id/
          // src 带 qr/scan/ptlogin 特征取最大者
          var best=null,bestScore=-1;
          try{
            document.querySelectorAll(
              'canvas,img,iframe')
            .forEach(function(el){
              if(!visible(el))return;
              var r=el.getBoundingClientRect();
              if(r.width<50||r.height<50)return;
              if(Math.abs(r.width-r.height)
                 >Math.max(r.width,r.height)*0.4)
                return;
              var hint=String(el.className||'')+' '
                +(el.id||'')+' '
                +(el.getAttribute('src')||'')+' '
                +((el.parentElement
                  &&el.parentElement.className)||'');
              if(!/qr|qrcode|scan|ptlogin|qrconnect/i
                  .test(hint))return;
              var sc=r.width*r.height;
              if(sc>bestScore){
                bestScore=sc;best=el;}
            });
          }catch(e){}
          return best;
        }
        function hideAds(qr){
          // VIP/广告/下载浮层盖屏（真机截图）：
          // 只藏 fixed/absolute/高 z 层，且绝不
          // 藏二维码的祖先/后代
          var sels='[class*="vip"],[class*="VIP"],'
            +'[class*="advert"],[class*="ad-pop"],'
            +'[class*="pop-ad"],[class*="banner"],'
            +'[class*="guide"],'
            +'[class*="download-app"],'
            +'[class*="app-download"],'
            +'[class*="open-app"],[id*="banner"],'
            +'[class*="toast"]';
          try{
            document.querySelectorAll(sels)
            .forEach(function(el){
              if(qr&&(el.contains(qr)
                      ||qr.contains(el)))return;
              // 误藏守门（181）：含登录选项/输入
              // 的元素绝不藏（banner 类名常挂在
              // 登录头上，藏掉扫码/短信入口）
              var txt=(el.innerText||'');
              if(/扫码|短信|密码登录|微信|QQ|同意|验证码/.test(txt)
                 &&txt.length<=600)return;
              if(el.querySelector
                 &&el.querySelector(
                   'input[type="password"],'
                   +'input[type="tel"],'
                   +'input[type="checkbox"]'))return;
              var cs=getComputedStyle(el);
              if(cs.position==='fixed'
                 ||cs.position==='absolute'
                 ||parseInt(cs.zIndex||'0',10)>=100)
                el.style.setProperty(
                  'display','none','important');
            });
          }catch(e){}
        }
        var bannerClicks=0;
        function closeBanners(){
          if(bannerClicks>=3)return;
          var texts=['知道了','我知道了','跳过',
            '暂不','以后再说','关闭广告'];
          try{
            document.querySelectorAll(
              'div,span,a,button')
            .forEach(function(el){
              if(bannerClicks>=3)return;
              if(el.dataset
                 &&el.dataset.lvguoBanner)return;
              var t=(el.innerText||'').trim();
              if(texts.indexOf(t)<0)return;
              var r=el.getBoundingClientRect();
              if(r.width<16||r.height<12
                 ||r.width>240||r.height>90)return;
              // 同一元素只点一次（181 误点）：重
              // 渲染的同名钮总量也封顶 3 次
              if(visible(el)){
                if(el.dataset)
                  el.dataset.lvguoBanner='1';
                bannerClicks++;
                clickEl(el);
              }
            });
          }catch(e){}
        }
        function setImportant(el,prop,value){
          try{el.style.setProperty(
            prop,value,'important');}catch(e){}
        }
        var overlayDropped=false;
        function ensureOverlay(){
          if(overlayDropped)return null;
          // 只显示登录界面（用户定，爱优腾都
          // 这样）：整页盖不透明深色遮罩，登录
          // 卡片钉到遮罩之上居中放大，首页/广告/
          // 推荐等其他内容一律不露。遮罩挡点按
          // 防误触底下页面；15 秒还没找到登录
          // 卡/二维码则撤遮罩回落手动登录，
          // 不把用户关在黑屏里
          try{
            var ov=document.getElementById(
              'lvguo-login-only');
            if(!ov){
              ov=document.createElement('div');
              ov.id='lvguo-login-only';
              ov.textContent='正在打开登录…';
              ov.style.cssText='position:fixed;'
                +'left:0;top:0;right:0;bottom:0;'
                +'background:#111;color:#fff;'
                +'display:flex;align-items:center;'
                +'justify-content:center;'
                +'font-size:15px;'
                +'z-index:2147483646;';
              (document.body
                ||document.documentElement)
                .appendChild(ov);
            }
            return ov;
          }catch(e){return null;}
        }
        function passOverlay(){
          // 遮罩只做视觉：登录框出现后绝不挡
          // 命中——选项 tab/切换钮常在钉住的
          // 卡片之外（portal 兄弟节点），旧版
          // 遮罩 z 顶满全屏吞掉所有点按，用户
          // 选不了登录方式、点不动扫码 tab
          try{
            var ov=document.getElementById(
              'lvguo-login-only');
            if(ov)ov.style.pointerEvents='none';
          }catch(e){}
        }
        function dropOverlay(){
          overlayDropped=true;
          try{
            var ov=document.getElementById(
              'lvguo-login-only');
            if(ov)ov.remove();
          }catch(e){}
        }
        function pinCard(card){
          // 登录卡钉屏中央铺满可用宽度（遮罩之
          // 上），祖先 transform/overflow 清掉
          // 防裁剪；每轮幂等重钉
          var anc=card.parentElement;
          while(anc
                &&anc!==document.documentElement){
            setImportant(anc,'transform','none');
            setImportant(anc,'overflow','visible');
            anc=anc.parentElement;
          }
          if(document.body){
            setImportant(
              document.body,'background','#111');
            setImportant(
              document.body,'overflow','hidden');
          }
          setImportant(card,'position','fixed');
          setImportant(card,'left','50%');
          setImportant(card,'top','50%');
          setImportant(card,'transform',
            'translate(-50%,-50%)');
          setImportant(card,'width',
            'min(94vw,440px)');
          setImportant(card,'max-width','94vw');
          setImportant(card,'max-height','94vh');
          setImportant(card,'overflow-y','auto');
          setImportant(card,'overflow-x','hidden');
          setImportant(card,'margin','0');
          setImportant(card,'background','#fff');
          setImportant(card,'z-index','2147483647');
          setImportant(card,'box-sizing',
            'border-box');
          setImportant(card,'visibility','visible');
          setImportant(card,'opacity','1');
        }
        function delegateOn(){
          return H.delegateClicks
            &&!window.__lvguoDelegateFallback;}
        function raiseLoginOptions(card){
          // 登录卡外选项不被遮罩盖（181）：portal
          // 兄弟节点里的扫码/短信/密码/QQ/微信/
          // 同意选项抬到遮罩之上，只抬小元素及
          // 其祖先层级，不抬整页容器
          try{
            document.querySelectorAll(
              'a,button,[role="button"],span,div,li,label')
            .forEach(function(el){
              if(card&&card.contains(el))return;
              if(!visible(el))return;
              var t=(el.innerText||'').trim();
              if(!t||t.length>30)return;
              if(!/扫码|短信|密码|微信|QQ|同意|验证码登录|账号登录/.test(t))
                return;
              var r=el.getBoundingClientRect();
              if(r.width>innerWidth*0.9
                 ||r.height>innerHeight*0.5)return;
              var node=el,depth=0;
              while(node
                    &&node!==document.documentElement
                    &&depth<6){
                var cs=getComputedStyle(node);
                if(cs.position==='static')
                  setImportant(node,'position','relative');
                setImportant(node,'z-index','2147483647');
                node=node.parentElement;depth++;
              }
            });
          }catch(e){}
        }
        function findLoginCard(){
          // 二维码还没调出时先定位登录框本身
          // （含扫码/短信/密码 tab 的最小容器），
          // 钉到遮罩上只露登录界面；文案太长
          // 的是整页容器不认
          var best=null,bestArea=0;
          try{
            document.querySelectorAll(
              'div,section,form')
            .forEach(function(el){
              if(el.id==='lvguo-login-only')return;
              if(!visible(el))return;
              var r=el.getBoundingClientRect();
              if(r.width<220||r.height<180
                 ||r.width>900)return;
              var txt=el.innerText||'';
              if(txt.length>1200)return;
              if(!/扫码登录|短信登录|密码登录|微信扫码|QQ扫码|扫码/.test(txt))
                return;
              if(txt.indexOf('登录')<0)return;
              // 取最外层合格容器：最小容器常只
              // 含二维码区，短信/密码/微信/QQ
              // 选项在它外面被遮罩盖住选不了；
              // 整页容器已被文案长度/宽度排除
              var a=r.width*r.height;
              if(a>bestArea){bestArea=a;best=el;}
            });
          }catch(e){}
          return best;
        }
        function applyViewport(){
          // 源给桌面视口宽（爱奇艺/腾讯 1280）：
          // 桌面布局下顶栏登录按钮/扫码 tab 才
          // 存在；二维码调出后 enlarge 切设备宽
          if(!H.viewportWidth)return;
          try{
            var meta=document.querySelector(
              'meta[name="viewport"]');
            if(!meta){
              meta=document.createElement('meta');
              meta.name='viewport';
              (document.head
                ||document.documentElement)
                .appendChild(meta);
            }
            var want='width='+H.viewportWidth;
            if(meta.getAttribute('content')!==want)
              meta.setAttribute('content',want);
          }catch(e){}
        }
        function setDeviceViewport(){
          try{
            var meta=document.querySelector(
              'meta[name="viewport"]');
            if(!meta){
              meta=document.createElement('meta');
              meta.name='viewport';
              (document.head
                ||document.documentElement)
                .appendChild(meta);
            }
            meta.setAttribute('content',
              'width=device-width,initial-scale=1,'
              +'maximum-scale=1');
          }catch(e){}
        }
        function enlarge(el){
          // 同安卓 390 呈现：桌面站整页缩小、
          // 登录框缩角落——viewport 拉回设备宽、
          // 登录卡片钉屏中央铺满可用宽度、二维
          // 码放大居中；每轮幂等重钉（页面重排
          // 后不丢），不再 transform scale 一次
          // 就闩死（祖先 overflow 会裁掉）
          if(!H.enlargeQr||!el)return;
          setDeviceViewport();
          closeBanners();
          hideAds(el);
          try{
            var card=null,node=el.parentElement;
            var depth=0;
            while(node&&node!==document.body
                  &&node!==document.documentElement
                  &&depth<14){
              depth++;
              var r=node.getBoundingClientRect();
              var txt=node.innerText||'';
              if(r.width>=200&&r.height>=180
                 &&/扫码|登录|二维码|微信|QQ/
                   .test(txt))card=node;
              node=node.parentElement;
            }
            if(!card)card=el.parentElement||el;
            pinCard(card);
            var target=el;
            if(el.tagName!=='IMG'
               &&el.tagName!=='CANVAS'
               &&el.tagName!=='IFRAME'){
              var inner=el.querySelector(
                'canvas,img,iframe');
              if(inner)target=inner;
            }
            var size=Math.min(
              Math.round(innerWidth*0.72),320);
            setImportant(target,'width',size+'px');
            // 腾讯 ptlogin iframe 内含扫码+切换
            // 区，按 loginCss 的 420:520 比例给
            // 高，方形会裁掉下半截
            setImportant(target,'height',
              target.tagName==='IFRAME'
                ?Math.round(size*1.24)+'px'
                :size+'px');
            setImportant(target,'min-width',
              size+'px');
            setImportant(target,'display','block');
            setImportant(target,'margin','12px auto');
            setImportant(target,'object-fit',
              'contain');
            setImportant(target,'background','#fff');
            setImportant(target,'transform','none');
          }catch(e){}
        }
        function applyLoginCss(){
          // 源给登录弹窗放大样式表整段注入
          // style 元素（textContent 赋值不拼
          // HTML）；幂等，页面改掉下一轮补回
          if(!H.loginCss)return;
          try{
            var el=document.getElementById(
              'lvguo-login-css');
            if(!el){
              el=document.createElement('style');
              el.id='lvguo-login-css';
              (document.head
                ||document.documentElement)
                .appendChild(el);
            }
            if(el.textContent!==H.loginCss)
              el.textContent=H.loginCss;
          }catch(e){}
        }
        var qrSeen=false,qrAbsent=0,lastQrState=null;
        var triggerAttempts=0,methodAttempts=0;
        var lastTriggerAt=0,lastMethodAt=0;
        var lastRefreshAt=0,refreshAttempts=0;
        var successReported=false;
        var tickCount=0,baselineSuccess=false;
        var startedAt=Date.now();
        var userInteracted=false,diagReported=false;
        var agreeAttempts=0;
        // 用户真点过（isTrusted）就停自动点按：
        // 旧版每 2.5 秒自动切回扫码，用户选
        // 短信/密码/微信/QQ 立刻被抢回去，
        // 登录方式根本选不了；合成事件
        // isTrusted=false 不误判
        ['pointerdown','touchstart','click']
        .forEach(function(t){
          document.addEventListener(t,function(e){
            if(e&&e.isTrusted&&e.target
               &&e.target.id!=='lvguo-login-only')
              userInteracted=true;
          },true);
        });
        function ensureAgreement(){
          // 同意勾选默认勾上（用户定）：未勾
          // 同意协议时扫码/登录常被拦或点不动；
          // 只勾文案含同意+协议/隐私/条款的
          // 勾选框，用户手动取消后不再抢勾
          // 默认同意不漏（181 三处）：用户已点
          // 方式、源脚本在跑都不停宿主勾选——
          // 源脚本失效/没勾时宿主补勾；同一框
          // 只点一次（dataset），用户手动取消
          // 后不抢勾回来
          if(agreeAttempts>=8)return;
          // 源声明 autoAgree=false 不勾；
          // 未声明（旧源）沿用默认勾口径
          if(H.autoAgree===false
             &&!(H.agreeSelectors||[]).length)
            return;
          try{
            // 1.1.2 agreeSelectors 优先：选择器
            // 命中未勾的框/容器内框只点一次
            var sels=H.agreeSelectors||[];
            for(var si=0;si<sels.length;si++){
              var hits=[];
              try{document.querySelectorAll(sels[si])
                .forEach(function(el){
                  if(visible(el))hits.push(el);});
              }catch(e){}
              for(var hi=0;hi<hits.length;hi++){
                var el=hits[hi];
                var box=(el.tagName==='INPUT'
                  ||el.getAttribute('role')
                    ==='checkbox')?el
                  :(el.querySelector
                    ?el.querySelector(
                      'input[type="checkbox"],'
                      +'[role="checkbox"]'):null);
                var target=box||el;
                var done=target.checked===true
                  ||target.getAttribute(
                    'aria-checked')==='true'
                  ||el.getAttribute('aria-checked')
                    ==='true';
                if(done)continue;
                if(target.dataset
                   &&target.dataset.lvguoAgree)continue;
                if(target.dataset)
                  target.dataset.lvguoAgree='1';
                agreeAttempts++;
                if(clickEl(target)){
                  report({event:'agreeChecked',
                    qrVisible:false});
                }
                return;
              }
            }
            var boxes=document.querySelectorAll(
              'input[type="checkbox"],'
              +'[role="checkbox"]');
            for(var i=0;i<boxes.length;i++){
              var box=boxes[i];
              var checked=box.checked===true
                ||box.getAttribute('aria-checked')
                  ==='true';
              if(checked)continue;
              var node=box,label='';
              for(var d=0;d<5&&node;d++){
                node=node.parentElement;
                if(node)label=node.innerText||'';
                if(label.length>0
                   &&label.length<=200)break;
              }
              if(!/同意/.test(label))continue;
              if(!/协议|隐私|条款|服务/.test(label))
                continue;
              if(box.dataset
                 &&box.dataset.lvguoAgree)continue;
              if(box.dataset)
                box.dataset.lvguoAgree='1';
              agreeAttempts++;
              if(clickEl(box)){
                report({event:'agreeChecked',
                  qrVisible:false});
              }
              return;
            }
          }catch(e){}
        }
        function reportDiag(qrVisible,card){
          if(diagReported)return;
          diagReported=true;
          report({event:'diag',
            qrVisible:!!qrVisible,
            dialogFound:!!card,
            triggerAttempts:triggerAttempts,
            methodAttempts:methodAttempts,
            innerWidth:innerWidth,
            finalHost:host,
            finalPath:location.pathname||'',
            desktopUa:/Windows NT|Macintosh/
              .test(navigator.userAgent||'')});
        }
        function tick(){
          tickCount++;
          applyLoginCss();
          ensureOverlay();
          ensureAgreement();
          var now=Date.now();
          var qr=findFirst(H.qrSelectors,true)
            ||findFirst(H.qrImgSelectors,true)
            ||findFirst(H.qrIframeSelectors,true)
            ||genericQr();
          var qrVisible=false;
          if(qr){
            var r=qr.getBoundingClientRect();
            qrVisible=r.width>=40&&r.height>=40
              &&!isBlankQr(qr);
            if(!qrVisible
               &&r.width>=40&&r.height>=40)
              refreshBlank(qr);
          }
          if(qrVisible){
            qrSeen=true;qrAbsent=0;
            passOverlay();
            enlarge(qr);
            if(lastQrState!==true){
              lastQrState=true;
              report({event:'qr',qrVisible:true});
            }
          }else if(qrSeen){
            qrAbsent++;
            if(qrAbsent>=2&&lastQrState!==false){
              lastQrState=false;
              report({event:'qr',qrVisible:false});
            }
          }
          var successNow=bodyHas(H.successTexts);
          if(tickCount<=2&&successNow)
            baselineSuccess=true;
          // 成功文案不要求见过二维码（181 假阴
          // 性：短信/密码登录没二维码，旧版永
          // 不回报、永不关页无反馈）；基线已有
          // 的文案仍不算
          if(successNow&&!baselineSuccess
             &&!successReported){
            successReported=true;
            report({event:'successText',
              qrVisible:qrVisible});
            return;
          }
          if(qrSeen&&!userInteracted&&refreshAttempts<5
             &&!bodyHas(H.loadingTexts)
             &&bodyHas(H.expiredTexts)
             &&now-lastRefreshAt>5000){
            var refresh=findFirst(
              H.refreshSelectors,false);
            if(refresh&&clickEl(refresh)){
              refreshAttempts++;
              lastRefreshAt=now;
              report({event:'expired',
                qrVisible:qrVisible});
              return;
            }
          }
          if(qrVisible)return;
          var card=findLoginCard();
          var elapsed=now-startedAt;
          var waitMs=H.waitForTriggerMs||10000;
          if(card){
            // 登录框已开：切设备宽 1:1 呈现
            // （1280 视口下钉卡只有约 1/3 大，
            // tab 小到点不中、二维码缩成小图），
            // 遮罩放行命中，选项全可点
            setDeviceViewport();
            passOverlay();
            pinCard(card);
            raiseLoginOptions(card);
          }else{
            if(!qrSeen)applyViewport();
            if(elapsed>8000)passOverlay();
            if(!qrSeen&&elapsed>15000)
              dropOverlay();
          }
          // 遮罩硬超时（181 永久不撤/源脚本失效
          // 整页死遮罩）：45 秒还没二维码就撤
          // 遮罩回落官方页手动登录，卡片钉住
          // 不动，用户不被关在黑屏里
          if(!qrSeen&&elapsed>45000)dropOverlay();
          // 源 injectScript 超时无进展（181）：
          // 超过等待窗仍无二维码/登录卡，宿主
          // 声明式点按接管，不无限等源脚本
          if(delegateOn()&&!qrSeen&&!card
             &&elapsed>Math.max(waitMs,20000)){
            window.__lvguoDelegateFallback=1;
            report({event:'injectFallback',
              qrVisible:false});
          }
          if(elapsed>waitMs)reportDiag(false,card);
          // 源 injectScript 负责点按（单次/
          // 可见性/手动停），宿主不再自点防
          // 双点 toggle；手动切换后同样停
          if(userInteracted||delegateOn())return;
          // 见过二维码绝不再自动点方式/入口
          // （181 重复 toggle 反复换码：码消失
          // 后旧版又点扫码 tab 把码切没/换新）
          if(qrSeen)return;
          var hasTrigger=
            (H.loginTriggerSelectors||[]).length
            +(H.loginTriggerTexts||[]).length>0;
          // 弹窗已开（或直达登录页无入口）才
          // 切扫码：旧版弹窗没开就点 method，
          // 宽选择器点到首页元素把次数烧完，
          // 弹窗真开时已不再切，二维码不出
          // 自动切扫码只在源显式 autoOpenQr 且
          // 用户没开先选方式时（181 二维码可选
          // 全有全无）；最多 3 次、间隔 6 秒，
          // 同一元素只点一次防 toggle 切回
          if(H.autoOpenQr&&!H.chooseFirst
             &&!window.__lvguoChooseFirst
             &&(card||!hasTrigger)
             &&methodAttempts<3
             &&now-lastMethodAt>6000){
            var method=findFirst(
              H.loginMethodSelectors,false);
            if(method&&method.dataset
               &&method.dataset.lvguoMethod)
              method=null;
            if(method&&method.dataset)
              method.dataset.lvguoMethod='1';
            if(method&&clickEl(method)){
              methodAttempts++;
              lastMethodAt=now;
              report({event:'methodClick',
                qrVisible:false});
              return;
            }
            if(clickByText(H.loginMethodTexts)){
              methodAttempts++;
              lastMethodAt=now;
              report({event:'methodClick',
                qrVisible:false});
              return;
            }
          }
          // 弹窗已开绝不再点入口（会把弹窗
          // 关掉）；入口重试到 waitForTriggerMs
          // 为止（SPA 慢渲染），不再 6 次停
          if(!card&&triggerAttempts<4
             &&elapsed<waitMs+15000
             &&now-lastTriggerAt>3000){
            if(triggerAttempts>=2
               &&clickTriggerByText(
                   H.loginTriggerTexts)){
              triggerAttempts++;
              lastTriggerAt=now;
              report({event:'triggerTextClick',
                qrVisible:false});
              return;
            }
            var trigger=findFirst(
              H.loginTriggerSelectors,false);
            if(trigger&&clickEl(trigger)){
              triggerAttempts++;
              lastTriggerAt=now;
              report({event:'triggerClick',
                qrVisible:false});
              return;
            }
            if(clickTriggerByText(
                 H.loginTriggerTexts)){
              triggerAttempts++;
              lastTriggerAt=now;
              report({event:'triggerTextClick',
                qrVisible:false});
              return;
            }
          }
        }
        var lastSourceDiag='';
        function pollSourceDiag(){
          // 诊断回报（1.1.2）：只读源脚本写
          // 的 __tripleQr/__tripleLoginDiag，
          // 状态变化才回报，只带白名单字段
          // （不带完整 URL/UA，宿主记 host/
          // path/桌面UA 布尔）
          try{
            var d=window.__tripleLoginDiag;
            var state=window.__tripleQr||'';
            if(!d&&!state)return;
            d=d||{};
            var key=state+'|'+(d.qrState||'')
              +'|'+(d.triggerFound?1:0)
              +(d.dialogFound?1:0)
              +(d.tabFound?1:0)
              +(d.iframeFound?1:0);
            if(key===lastSourceDiag)return;
            lastSourceDiag=key;
            report({event:'sourceDiag',
              qrVisible:state==='found',
              sourceState:String(state||''),
              qrState:String(d.qrState||''),
              triggerFound:!!d.triggerFound,
              triggerClicked:!!d.triggerClicked,
              dialogFound:!!d.dialogFound,
              tabFound:!!d.tabFound,
              tabClicked:!!d.tabClicked,
              agreeFound:!!d.agreeFound,
              agreeClicked:!!d.agreeClicked,
              iframeFound:!!d.iframeFound,
              innerWidth:innerWidth,
              finalHost:host,
              finalPath:location.pathname||'',
              desktopUa:/Windows NT|Macintosh/
                .test(navigator.userAgent||'')});
          }catch(e){}
        }
        // 原生方式栏点选（181）：通用官方选项
        // 文案点按，宿主不写平台逻辑；点了就
        // 停自动点按，用户选择优先。页面没有
        // 该方式回报 methodNotFound 给原生提示
        window.__lvguoLoginChoose=function(m){
          userInteracted=true;
          passOverlay();
          var texts={
            qr:['扫码登录','二维码登录','扫码'],
            sms:['短信登录','验证码登录',
              '手机号登录','手机登录'],
            password:['密码登录','账号密码登录',
              '账号登录','帐号登录'],
            qq:['QQ登录','QQ扫码','QQ'],
            wechat:['微信登录','微信扫码','微信']
          }[m]||[];
          var ok=clickByText(texts);
          ensureAgreement();
          var card=findLoginCard();
          if(card){pinCard(card);
            raiseLoginOptions(card);}
          report({event:ok?'methodChosen'
            :'methodNotFound',
            qrVisible:false,method:m});
          return ok;
        };
        window.__lvguoSetChooseFirst=function(on){
          window.__lvguoChooseFirst=on?1:0;
          if(on)passOverlay();
        };
        tick();pollSourceDiag();
        var timer=setInterval(function(){
          if(Date.now()-startedAt>15*60*1000){
            clearInterval(timer);return;
          }
          tick();pollSourceDiag();
        },800);
        var moTimer=null;
        try{
          var mo=new MutationObserver(function(){
            if(moTimer)return;
            moTimer=setTimeout(function(){
              moTimer=null;tick();
            },300);
          });
          mo.observe(document.documentElement,
            {childList:true,subtree:true});
          setTimeout(function(){mo.disconnect();},
            120000);
        }catch(e){}
        }catch(e){}})();
        """#
        return template.replacingOccurrences(
            of: "__HINTS_JSON__", with: json)
    }
}

/// 模块登录页（修复轮 20 条目 8；登录 cookie 全量
/// 导出轮改造）：按模块隔离的持久化数据存储（与内
/// 嵌网页播放共用同一库，登录一次播放免登；各模
/// 块互不串站，退出登录整库清空），UA 与模块取流
/// 对齐。qrHints 在时注入自动调二维码脚本并挂
/// 状态消息通道（只收二维码可见/失效/成功文案
/// 状态，不读页面输入）；无 hints 时不注入脚本、
/// 不挂通道，页面输入宿主仍接触不到，只在关页
/// 时把 cookie 全量交模块
struct ModuleLoginWebView: UIViewRepresentable {
    let url: URL
    let session: ModuleLoginSessionBox
    var qrHints: LoginQrHints? = nil
    var control: ModuleLoginControl? = nil
    var onAutoSuccess: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            session: session, qrHints: qrHints,
            loginHost: url.host ?? "",
            control: control,
            onAutoSuccess: onAutoSuccess)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore =
            ModuleWebDataStore.store(for: session.moduleId)
        session.dataStore = configuration.websiteDataStore
        if let hints = qrHints {
            var hosts = Set<String>()
            if let host = url.host {
                hosts.insert(host.lowercased())
            }
            for domain in session.cookieDomains {
                let normalized = domain.lowercased()
                    .trimmingCharacters(
                        in: CharacterSet(charactersIn: "."))
                if !normalized.isEmpty {
                    hosts.insert(normalized)
                }
            }
            if let source = LoginQrHintsScript.make(
                hints: hints,
                allowedHosts: Array(hosts).sorted(),
                chooseFirst: control?.chooseFirst
                    ?? false) {
                configuration.userContentController
                    .addUserScript(WKUserScript(
                        source: source,
                        injectionTime: .atDocumentEnd,
                        forMainFrameOnly: true))
                configuration.userContentController.add(
                    context.coordinator,
                    name: "lvguoQrHints")
                // 源 injectScript（1.1.2）：只在
                // 本登录页执行——已过 gated 门控
                // 才有 qrHints，包装再查域名白
                // 名单、主框架、每页一次；脚本
                // 报错回报诊断不静默。非登录页
                // （播放/详情）永不注入此脚本
                if !hints.injectScript.isEmpty {
                    let hostsJSON = (try? JSONSerialization
                        .data(withJSONObject:
                            Array(hosts).sorted()))
                        .flatMap {
                            String(data: $0,
                                   encoding: .utf8)
                        } ?? "[]"
                    let injectTemplate = #"(function(){try{var host=(location.hostname||'').toLowerCase();var allowed=__HOSTS_JSON__.some(function(d){return host===d||host.endsWith('.'+d);});if(!allowed||window.__lvguoInjectRan)return;window.__lvguoInjectRan=1;__INJECT_SCRIPT__}catch(e){try{window.webkit.messageHandlers.lvguoQrHints.postMessage({event:'injectError',qrVisible:false});}catch(_){}}})();"#
                    let wrapped = injectTemplate
                        .replacingOccurrences(
                            of: "__HOSTS_JSON__",
                            with: hostsJSON)
                        .replacingOccurrences(
                            of: "__INJECT_SCRIPT__",
                            with: hints.injectScript)
                    configuration.userContentController
                        .addUserScript(WKUserScript(
                            source: wrapped,
                            injectionTime: .atDocumentEnd,
                            forMainFrameOnly: true))
                }
                let platformText = hints.platform.isEmpty
                    ? session.accountId : hints.platform
                let loginCssText = hints.loginCss.isEmpty
                    ? "无" : "有"
                let injectScriptText = hints.injectScript.isEmpty
                    ? "无（宿主声明式点按）"
                    : "有（登录页内执行，宿主停自点）"
                // 来源与被拒原因进日记（#558）：
                // 通用兜底旧版也报「生效」加一排 0，
                // 看不出源 hints 是被 version 门丢了
                // 还是压根没给
                var hintsDiary =
                    "登录二维码提示生效：平台 \(platformText)"
                hintsDiary += hints.isGeneric
                    ? "，来源 通用兜底(源 hints 没采纳："
                        + (hints.sourceRejection.isEmpty
                           ? "调用方没给源 hints"
                           : hints.sourceRejection) + ")"
                    : "，来源 源 qrHints v\(hints.version)"
                hintsDiary +=
                    "，入口选择器 \(hints.loginTriggerSelectors.count)"
                hintsDiary +=
                    "，入口文案 \(hints.loginTriggerTexts.count)"
                hintsDiary +=
                    "，扫码选择器 \(hints.loginMethodSelectors.count)"
                hintsDiary +=
                    "，二维码选择器 \(hints.qrSelectors.count)"
                hintsDiary +=
                    "，视口宽 \(hints.viewportWidth)"
                hintsDiary +=
                    "，整组证据 \(hints.requiredCookieGroups.count) 组"
                hintsDiary +=
                    "，登录弹窗样式 \(loginCssText)"
                hintsDiary +=
                    "，源注入脚本 \(injectScriptText)"
                hintsDiary +=
                    "，自动同意 \(hints.autoAgree)"
                hintsDiary +=
                    "，只显示登录界面，只观察不探活"
                DiaryStore.shared.add(hintsDiary)
            }
        }
        let webView = WKWebView(
            frame: .zero, configuration: configuration
        )
        // 桌面 UA（1.1.2）：qrHints 登录页源
        // 给的 UA 优先；源没给/给移动 UA 时
        // 固定桌面 UA，移动 UA 会被重定向
        // 移动站（爱奇艺无扫码 tab）。固定
        // 值不轮换，只占一个网页终端名额
        if qrHints != nil,
           !session.userAgent.contains("Windows NT"),
           !session.userAgent.contains("Macintosh") {
            session.userAgent =
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                + "AppleWebKit/537.36 (KHTML, like Gecko) "
                + "Chrome/126.0.0.0 Safari/537.36"
        }
        webView.customUserAgent = session.userAgent
        webView.navigationDelegate = context.coordinator
        context.coordinator.attach(webView)
        configuration.websiteDataStore.httpCookieStore
            .add(context.coordinator)
        context.coordinator.cookieStore =
            configuration.websiteDataStore.httpCookieStore
        context.coordinator.harvest()
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(
        _ uiView: WKWebView, context: Context
    ) {
        context.coordinator.onAutoSuccess = onAutoSuccess
        context.coordinator.attach(uiView)
    }

    static func dismantleUIView(
        _ uiView: WKWebView, coordinator: Coordinator
    ) {
        coordinator.harvest()
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoQrHints")
        if let store = coordinator.cookieStore {
            store.remove(coordinator)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate,
        WKHTTPCookieStoreObserver, WKScriptMessageHandler {
        let session: ModuleLoginSessionBox
        let qrHints: LoginQrHints?
        let loginHost: String
        let control: ModuleLoginControl?
        weak var webView: WKWebView?
        var onAutoSuccess: (() -> Void)?
        var cookieStore: WKHTTPCookieStore?
        // 扫码成功综合判定状态：二维码见过 +
        // （成功文案新出现，或成功 cookie 新出现/
        // 变化且二维码消失），单信号不自动关页
        private var qrSeen = false
        private var qrSeenAt: Date?
        private var qrGoneAfterSeen = false
        private var successTextSeen = false
        private var baselineSuccessCookies:
            [String: String]?
        private var successCookieChanged = false
        // 整组证据状态（1.0.7）：当前快照是否
        // 任一 requiredCookieGroups 整组齐全、
        // 基线时是否已齐全（残留会话防开页
        // 即误判）、整组内 cookie 是否变化过
        private var evidenceSatisfied = false
        private var baselineEvidenceSatisfied = false
        private var evidenceCookieChanged = false
        private var loggedEvidence = false
        private var autoClosed = false
        private var loggedQrVisible = false
        private var settleStartedAt: Date?
        private var settleTimer: Timer?
        // 215 三页harvest串行状态
        private var harvestVisits: [String] = []
        private var harvestVisitIndex = -1
        private var harvestAwaitingLoad = false
        private var harvestLoadFinishedAt: Date?
        private var harvestLastNames: Set<String>?
        private var harvestStableRounds = 0
        private var harvestLastStableCheckAt: Date?
        private var harvestSequenceStarted = false
        private var harvestLoadStartedAt: Date?
        private var loggedExpired = false

        init(
            session: ModuleLoginSessionBox,
            qrHints: LoginQrHints? = nil,
            loginHost: String = "",
            control: ModuleLoginControl? = nil,
            onAutoSuccess: (() -> Void)? = nil
        ) {
            self.session = session
            self.qrHints = qrHints
            self.loginHost = loginHost
            self.control = control
            self.onAutoSuccess = onAutoSuccess
        }

        /// 原生方式栏接线（181）：点选转交页面
        /// 通用文案点按；先选方式开关实时生效
        func attach(_ webView: WKWebView) {
            self.webView = webView
            control?.onChoose = { [weak self] method in
                self?.webView?.evaluateJavaScript(
                    "window.__lvguoLoginChoose"
                        + "&&window.__lvguoLoginChoose('"
                        + method + "')")
            }
            control?.onChooseFirstChange = {
                [weak self] on in
                self?.webView?.evaluateJavaScript(
                    "window.__lvguoSetChooseFirst"
                        + "&&window.__lvguoSetChooseFirst("
                        + (on ? "true" : "false") + ")")
            }
        }

        func harvest() {
            cookieStore?.getAllCookies { [weak self] all in
                // 216 明确回主线程：回收进度是
                // @Published，定时器也要挂在有
                // runloop 的线程上才保证会跑
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.session.update(all)
                    self.evaluateSuccessCookies(all)
                    self.evaluateHarvestSettle()
                }
            }
        }

        /// 回收总超时解锁看门狗（216）：独立于
        /// 轮询定时器，哪怕轮询或加载回调全断了，
        /// 到点也解锁让主人能关，不做死锁弹窗。
        /// 阈值 = 页数*(每页稳定上限+10秒加载余量)，
        /// 下限 45 秒；三页/每页10秒时是 60 秒，
        /// 215 真机正常跑完只用了 15 秒
        private func scheduleHarvestUnlockWatchdog() {
            guard session.harvestOnly else { return }
            let pages = max(1, harvestVisits.count)
            let perPage = Double(
                max(5000, session.settleMaxWaitMs)) / 1000
                + 10
            let limit = max(45, Double(pages) * perPage)
            DispatchQueue.main.asyncAfter(
                deadline: .now() + limit
            ) { [weak self] in
                guard let self, !self.autoClosed,
                      self.control?.harvestLocked == true
                else { return }
                self.control?.harvestLocked = false
                self.control?.harvestTimedOutUnlock = true
                self.control?.notice = nil
                DiaryStore.shared.add(
                    "登录回收超时解锁：\(Int(limit))秒没跑完（停在第\(self.harvestVisitIndex + 1)/\(max(1, self.harvestVisits.count))页，等加载 \(self.harvestAwaitingLoad)），已允许手动关闭，回收本身继续跑")
            }
        }

        /// 页面文本清洗（216）：先藏账号类字段，
        /// 再去掉网址/邮箱/长令牌串/长数字，压空白
        /// 后截断。日记只留判断页面性质需要的一点
        private func sanitizedPageText(
            _ raw: String, limit: Int
        ) -> String {
            var text = raw
            let patterns: [(String, String)] = [
                ("(账号|用户名|用户|手机号|电话|UID|uid|ID|id)[:： ]+\\S+",
                 "$1:[已隐藏]"),
                ("https?://\\S+", "[网址]"),
                ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+", "[邮箱]"),
                ("[A-Za-z0-9_\\-]{12,}", "[长串]"),
                ("\\d{5,}", "[数字]"),
            ]
            for (pattern, replacement) in patterns {
                text = text.replacingOccurrences(
                    of: pattern, with: replacement,
                    options: .regularExpression)
            }
            text = text.components(
                separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if text.count > limit {
                text = String(text.prefix(limit)) + "…"
            }
            return text.isEmpty ? "(空)" : text
        }

        /// 回收每页标题与可见文本开头记日记
        /// （216）：215 只记「加载完成」，个人中心、
        /// 错误页、让重登的页面分不出来。标题截
        /// 60 字、正文截 100 字，都过清洗
        private func captureHarvestPageText(
            _ webView: WKWebView
        ) {
            guard harvestSequenceStarted,
                  harvestVisitIndex >= 0 else { return }
            let page = harvestVisitIndex + 1
            let total = max(1, harvestVisits.count)
            let location = "\(webView.url?.host ?? "?")"
                + "\(webView.url?.path ?? "")"
            let js = "(function(){var t=document.title||'';"
                + "var b=(document.body&&document.body.innerText)||'';"
                + "return t+'\\u0001'+b.slice(0,400);})()"
            webView.evaluateJavaScript(js) { [weak self] result, error in
                guard let self else { return }
                if let error {
                    DiaryStore.shared.add(
                        "登录回收页\(page)/\(total) 标题读取失败：\(location)（\(error.localizedDescription)）")
                    return
                }
                let raw = result as? String ?? ""
                let parts = raw.components(
                    separatedBy: "\u{1}")
                let title = self.sanitizedPageText(
                    parts.first ?? "", limit: 60)
                let body = self.sanitizedPageText(
                    parts.count > 1 ? parts[1] : "",
                    limit: 100)
                DiaryStore.shared.add(
                    "登录回收页\(page)/\(total) 页面：\(location) 标题「\(title)」正文开头「\(body)」")
            }
        }

        private func evaluateHarvestSettle() {
            guard !autoClosed, onAutoSuccess != nil else { return }
            guard session.harvestOnly || settleStartedAt != nil else { return }
            if !harvestSequenceStarted {
                harvestSequenceStarted = true
                if settleStartedAt == nil { settleStartedAt = Date() }
                harvestVisits = session.harvestVisitUrls.isEmpty
                    ? (session.settleUrl.isEmpty ? [] : [session.settleUrl])
                    : session.harvestVisitUrls
                let interval = Double(max(500, session.settlePollMs)) / 1000
                settleTimer?.invalidate()
                settleTimer = Timer.scheduledTimer(
                    withTimeInterval: interval, repeats: true) { [weak self] _ in
                    self?.harvest()
                }
                DiaryStore.shared.add(
                    "登录回收三页串行开始：访问页\(harvestVisits.count)，每页名字稳定2轮或\(session.settleMaxWaitMs)ms")
                scheduleHarvestUnlockWatchdog()
                if harvestVisits.isEmpty {
                    if session.vipCookiesPresent { closeAfterHarvest(timedOut: false) }
                    return
                }
                loadHarvestVisit(0)
                return
            }
            if harvestVisits.isEmpty {
                if session.vipCookiesPresent {
                    closeAfterHarvest(timedOut: false)
                } else if let start = settleStartedAt,
                          Date().timeIntervalSince(start) * 1000
                            >= Double(session.settleMaxWaitMs) {
                    closeAfterHarvest(timedOut: true)
                }
                return
            }
            // 216 加载回调迟迟不回也要往下走：
            // 215 的每页超时只从加载完成起算，
            // didFinish/didFail 都不来就永远等下去
            if harvestAwaitingLoad,
               let started = harvestLoadStartedAt,
               Date().timeIntervalSince(started) >= 15 {
                harvestAwaitingLoad = false
                harvestLoadFinishedAt = Date()
                DiaryStore.shared.add(
                    "登录回收页\(harvestVisitIndex + 1)/\(max(1, harvestVisits.count)) 加载15秒无回调，按已加载处理继续")
                if let webView {
                    captureHarvestPageText(webView)
                }
            }
            guard !harvestAwaitingLoad,
                  let finished = harvestLoadFinishedAt else { return }
            let now = Date()
            if let last = harvestLastStableCheckAt,
               now.timeIntervalSince(last) * 1000
                < Double(max(500, session.settlePollMs)) {
                return
            }
            harvestLastStableCheckAt = now
            let names = Set(session.cookies.compactMap { $0["name"] as? String })
            if names == harvestLastNames {
                harvestStableRounds += 1
            } else {
                harvestLastNames = names
                harvestStableRounds = 0
            }
            let elapsedMs = now.timeIntervalSince(finished) * 1000
            if harvestStableRounds >= 2
                || elapsedMs >= Double(session.settleMaxWaitMs) {
                advanceHarvestVisit(
                    timedOut: harvestStableRounds < 2)
            }
        }

        private func loadHarvestVisit(_ index: Int) {
            harvestVisitIndex = index
            harvestLastNames = nil
            harvestStableRounds = 0
            harvestLastStableCheckAt = nil
            harvestLoadFinishedAt = nil
            harvestLoadStartedAt = Date()
            if session.harvestOnly {
                control?.harvestPage = index + 1
                control?.harvestTotal =
                    max(1, harvestVisits.count)
            }
            let raw = harvestVisits[index]
            if session.visitedUrls.last != raw {
                session.visitedUrls.append(raw)
            }
            DiaryStore.shared.add(
                "登录回收访问页\(index + 1)/\(harvestVisits.count)：\(URL(string: raw)?.host ?? "?")\(URL(string: raw)?.path ?? "")")
            if webView?.url?.absoluteString == raw,
               webView?.isLoading == false {
                harvestAwaitingLoad = false
                harvestLoadFinishedAt = Date()
                return
            }
            harvestAwaitingLoad = true
            // harvestOnly首载已由makeUIView加载settleUrl(=首访页)，不重复load
            if session.harvestOnly, index == 0,
               raw == session.settleUrl,
               webView?.url == nil || webView?.isLoading == true {
                return
            }
            if let url = URL(string: raw) {
                webView?.load(URLRequest(url: url))
            } else {
                harvestAwaitingLoad = false
                harvestLoadFinishedAt = Date()
            }
        }

        private func advanceHarvestVisit(timedOut: Bool) {
            if harvestVisitIndex + 1 >= harvestVisits.count {
                session.harvestSequenceComplete = true
                closeAfterHarvest(timedOut: timedOut && !session.vipCookiesPresent)
            } else {
                loadHarvestVisit(harvestVisitIndex + 1)
            }
        }

        private func closeAfterHarvest(timedOut: Bool) {
            guard !autoClosed else { return }
            autoClosed = true
            settleTimer?.invalidate()
            session.harvestSettleTimedOut = timedOut
            DiaryStore.shared.add(
                "登录回收完成：VIP cookie \(session.vipCookiesPresent ? "齐" : "未齐")，超时 \(timedOut)，关页交pullSession")
            control?.harvestLocked = false
            control?.logCloseReason(
                "回收完成自动关闭（VIP cookie \(session.vipCookiesPresent ? "齐" : "未齐")，页超时 \(timedOut)\(control?.harvestTimedOutUnlock == true ? "，此前已超时解锁" : "")）")
            if let cookieStore {
                cookieStore.getAllCookies { [weak self] all in
                    self?.session.update(all)
                    DispatchQueue.main.async {
                        self?.onAutoSuccess?()
                    }
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.onAutoSuccess?()
                }
            }
        }

        /// cookie 值是否真实令牌（与源
        /// cookieValueReal 同口径）：空/占位值
        /// 不算，main_login 是登录方式短串
        /// （qq/weixin）门槛低，其余关键
        /// cookie 是长令牌/ID；已过期不算
        private func cookieValueReal(
            _ cookie: HTTPCookie
        ) -> Bool {
            if let expires = cookie.expiresDate,
               expires <= Date() {
                return false
            }
            let value = cookie.value.trimmingCharacters(
                in: .whitespacesAndNewlines)
            let lower = value.lowercased()
            if value.isEmpty
                || ["0", "-1", "null", "undefined",
                    "false", "deleted", "none"]
                    .contains(lower) {
                return false
            }
            return cookie.name == "main_login"
                ? value.count >= 2
                : value.count >= 6
        }

        private func evaluateSuccessCookies(
            _ all: [HTTPCookie]
        ) {
            guard let hints = qrHints,
                  !hints.successCookieNames.isEmpty
                    || hints
                        .requiredCookieGroupsDeclared
            else { return }
            // 跟踪名 = 成功候选 ∪ 整组全部名字
            let trackedNames = Set(
                hints.successCookieNames
                    + hints.requiredCookieGroups
                        .flatMap { $0 })
            let domains = session.cookieDomains.map {
                $0.lowercased().trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            }.filter { !$0.isEmpty }
            var current: [String: String] = [:]
            var realNames = Set<String>()
            for cookie in all
            where trackedNames.contains(cookie.name) {
                let domain = cookie.domain.lowercased()
                    .trimmingCharacters(
                        in: CharacterSet(charactersIn: "."))
                // 多账号源没给 domains：不拿全库
                // cookie 判本平台成功（串平台误判
                // 自动关页）；手动关页路径不受影响
                if domains.isEmpty,
                   !session.accountId.isEmpty {
                    continue
                }
                if !domains.isEmpty,
                   !domains.contains(where: {
                       domain == $0
                           || domain.hasSuffix("." + $0)
                   }) {
                    continue
                }
                current[cookie.name + "|" + domain]
                    = cookie.value
                if cookieValueReal(cookie) {
                    realNames.insert(cookie.name)
                }
            }
            // 整组证据：任一组全部名字都有真实
            // 值在位才成立，单个关键 cookie 或
            // 设备 cookie 出现不算（1.0.7）
            let satisfied = hints
                .requiredCookieGroups.contains {
                    !$0.isEmpty
                        && $0.allSatisfy(
                            realNames.contains)
                }
            guard let baseline = baselineSuccessCookies
            else {
                baselineSuccessCookies = current
                baselineEvidenceSatisfied = satisfied
                evidenceSatisfied = satisfied
                return
            }
            evidenceSatisfied = satisfied
            if satisfied, !loggedEvidence {
                loggedEvidence = true
                DiaryStore.shared.add(
                    "登录关键 cookie 整组证据齐全（平台 \(hints.platform.isEmpty ? session.accountId : hints.platform)），可判登录成功")
            }
            let requiredNames = Set(
                hints.requiredCookieGroups
                    .flatMap { $0 })
            var changed = false
            for (key, value) in current
            where baseline[key] != value {
                changed = true
                let name = String(
                    key.split(separator: "|")
                        .first ?? "")
                if requiredNames.contains(name) {
                    evidenceCookieChanged = true
                }
            }
            if changed {
                successCookieChanged = true
            }
            // 证据新成立（基线未齐→现在齐）也
            // 要复核自动关页，不等下一次变化
            if changed || satisfied {
                evaluateAutoSuccess()
            }
        }

        private func evaluateAutoSuccess() {
            guard !autoClosed, onAutoSuccess != nil
            else { return }
            let qrLongEnough = qrSeenAt.map {
                Date().timeIntervalSince($0) > 4
            } ?? false
            // 新证据：基线未齐→现在齐，或整组内
            // cookie 真变化。残留证据（基线已齐
            // 且无变化）绝不单独成立（181 假阳
            // 性：残留会话+二维码消失旧版就关页
            // 交旧会话冒充新登录）
            let freshEvidence = evidenceSatisfied
                && (!baselineEvidenceSatisfied
                    || evidenceCookieChanged)
            if qrHints?.requiredCookieGroupsDeclared
                == true {
                // 整组证据口径：新鲜整组证据是必要
                // 条件，还须互证——成功文案、二维
                // 码消失（见码超 4 秒）、或没见过
                // 二维码的短信/密码登录（新鲜证据
                // 本身即强信号，不再要求二维码）
                let corroborated = successTextSeen
                    || (qrGoneAfterSeen && qrLongEnough)
                    || !qrSeen
                    || qrLongEnough
                guard freshEvidence, corroborated
                else {
                    noteSuccessSuspected()
                    return
                }
            } else {
                // 无整组声明：成功文案+成功 cookie
                // 变化互证（不要求见过二维码，短信/
                // 密码登录可自动关页）；或见码后
                // cookie 变化+码消失。单文案/单
                // cookie 变化/单码消失都不关页
                let textPath = successTextSeen
                    && successCookieChanged
                let cookiePath = qrSeen
                    && successCookieChanged
                    && qrGoneAfterSeen
                    && qrLongEnough
                guard textPath || cookiePath else {
                    noteSuccessSuspected()
                    return
                }
            }
            if (!session.harvestVisitUrls.isEmpty
                    && !session.harvestSequenceComplete)
                || (!session.vipCookieNames.isEmpty
                    && !session.vipCookiesPresent
                    && session.settleMaxWaitMs > 0) {
                if settleStartedAt == nil {
                    settleStartedAt = Date()
                    evaluateHarvestSettle()
                }
                return
            }
            autoClosed = true
            DiaryStore.shared.add(
                "登录成功判定成立（成功文案 \(successTextSeen)，成功 cookie 变化 \(successCookieChanged)，整组证据 \(evidenceSatisfied)，整组 cookie 变化 \(evidenceCookieChanged)，二维码已消失 \(qrGoneAfterSeen)，见过二维码 \(qrSeen)），自动关页交 pullSession")
            control?.logCloseReason("登录判定成立自动关闭")
            // 先等最后一批 cookie 进快照再关页，
            // 防 pullSession 交回半截会话
            if let cookieStore {
                cookieStore.getAllCookies {
                    [weak self] all in
                    self?.session.update(all)
                    DispatchQueue.main.async {
                        self?.onAutoSuccess?()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    [weak self] in
                    self?.onAutoSuccess?()
                }
            }
        }

        /// 成功迹象未达自动关页门槛时给原生反馈
        /// （181 短信/密码登录无反馈）：提示用户
        /// 点「完成」确认，不静默等
        private var suspectedNoted = false
        private func noteSuccessSuspected() {
            // 216 回收期间不许催主人点完成，
            // 那会把没跑完的回收关了
            guard !session.harvestOnly,
                  !suspectedNoted,
                  successTextSeen || evidenceSatisfied
            else { return }
            suspectedNoted = true
            DispatchQueue.main.async { [weak self] in
                self?.control?.notice =
                    "已检测到登录成功迹象，如已完成登录请点右上角「完成」。"
            }
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == "lvguoQrHints",
                  message.frameInfo.isMainFrame,
                  let body = message.body as? [String: Any]
            else { return }
            // 只认登录页/cookie 域名内的回报
            let host = (message.frameInfo.request.url?
                .host ?? loginHost).lowercased()
            let domains = session.cookieDomains.map {
                $0.lowercased().trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            }
            let allowed = host == loginHost.lowercased()
                || domains.contains {
                    host == $0 || host.hasSuffix("." + $0)
                }
            guard allowed else { return }
            let event = body["event"] as? String ?? ""
            let qrVisible = (body["qrVisible"] as? Bool)
                ?? false
            if qrVisible {
                if !qrSeen {
                    qrSeen = true
                    qrSeenAt = Date()
                }
                qrGoneAfterSeen = false
                if !loggedQrVisible {
                    loggedQrVisible = true
                    DiaryStore.shared.add(
                        "登录二维码已调出并放大居中：\(host)")
                }
            } else if qrSeen, event == "qr" {
                qrGoneAfterSeen = true
            }
            if event == "successText" {
                successTextSeen = true
            }
            if event == "methodNotFound" {
                DispatchQueue.main.async { [weak self] in
                    self?.control?.notice =
                        "该源页面未提供此登录方式，请选其他方式或在页面内操作。"
                }
            }
            if event == "injectFallback" {
                DiaryStore.shared.add(
                    "登录源注入脚本超时无进展，宿主声明式点按接管：\(host)")
            }
            if event == "triggerClick"
                || event == "triggerTextClick"
                || event == "methodClick" {
                DiaryStore.shared.add(
                    "登录自动点按：\(event)（\(host)）")
            }
            if event == "agreeChecked" {
                DiaryStore.shared.add(
                    "登录同意勾选已默认勾上：\(host)")
            }
            if event == "diag" {
                let diagHost =
                    body["finalHost"] as? String ?? host
                let diagPath =
                    body["finalPath"] as? String ?? ""
                let diagDialog =
                    body["dialogFound"] as? Bool ?? false
                let diagTriggerAttempts =
                    body["triggerAttempts"] as? Int ?? -1
                let diagMethodAttempts =
                    body["methodAttempts"] as? Int ?? -1
                let diagInnerWidth =
                    body["innerWidth"] as? Int ?? -1
                let diagDesktopUa =
                    body["desktopUa"] as? Bool ?? false
                var diagDiary =
                    "登录二维码诊断：平台域名 \(diagHost)\(diagPath)"
                diagDiary +=
                    "，登录框 \(diagDialog)，二维码 \(qrVisible)"
                diagDiary +=
                    "，入口点按 \(diagTriggerAttempts)"
                diagDiary +=
                    "，扫码点按 \(diagMethodAttempts)"
                diagDiary +=
                    "，视口宽 \(diagInnerWidth)"
                diagDiary +=
                    "，桌面UA \(diagDesktopUa)"
                DiaryStore.shared.add(diagDiary)
            }
            if event == "sourceDiag" {
                let diagState = body["sourceState"] as? String ?? ""
                let diagQrState = body["qrState"] as? String ?? ""
                let diagTriggerFound =
                    body["triggerFound"] as? Bool ?? false
                let diagTriggerClicked =
                    body["triggerClicked"] as? Bool ?? false
                let diagDialogFound =
                    body["dialogFound"] as? Bool ?? false
                let diagTabFound =
                    body["tabFound"] as? Bool ?? false
                let diagTabClicked =
                    body["tabClicked"] as? Bool ?? false
                let diagAgreeFound =
                    body["agreeFound"] as? Bool ?? false
                let diagAgreeClicked =
                    body["agreeClicked"] as? Bool ?? false
                let diagIframeFound =
                    body["iframeFound"] as? Bool ?? false
                let diagInnerWidth =
                    body["innerWidth"] as? Int ?? -1
                let diagDesktopUa =
                    body["desktopUa"] as? Bool ?? false
                let diagFinalHost =
                    body["finalHost"] as? String ?? host
                let diagFinalPath =
                    body["finalPath"] as? String ?? ""
                var sourceDiagDiary =
                    "登录源脚本诊断：状态 \(diagState)"
                sourceDiagDiary +=
                    "，二维码状态 \(diagQrState)"
                sourceDiagDiary +=
                    "，入口找到 \(diagTriggerFound)"
                sourceDiagDiary +=
                    "/已点 \(diagTriggerClicked)"
                sourceDiagDiary +=
                    "，登录框 \(diagDialogFound)"
                sourceDiagDiary +=
                    "，扫码tab \(diagTabFound)"
                sourceDiagDiary +=
                    "/已点 \(diagTabClicked)"
                sourceDiagDiary +=
                    "，协议 \(diagAgreeFound)"
                sourceDiagDiary +=
                    "/已勾 \(diagAgreeClicked)"
                sourceDiagDiary +=
                    "，扫码iframe \(diagIframeFound)"
                sourceDiagDiary +=
                    "，视口宽 \(diagInnerWidth)"
                sourceDiagDiary +=
                    "，桌面UA \(diagDesktopUa)"
                sourceDiagDiary +=
                    "，页面 \(diagFinalHost)\(diagFinalPath)"
                DiaryStore.shared.add(sourceDiagDiary)
            }
            if event == "injectError" {
                DiaryStore.shared.add(
                    "登录源注入脚本执行报错：\(host)（宿主声明式点按接管，可手动切换登录方式）")
                // 源脚本失效即接管（181）：不等超时
                webView?.evaluateJavaScript(
                    "window.__lvguoDelegateFallback=1")
            }
            if event == "expired", !loggedExpired {
                loggedExpired = true
                DiaryStore.shared.add(
                    "登录二维码失效，已点刷新选择器：\(host)")
            }
            harvest()
            evaluateAutoSuccess()
        }

        func cookiesDidChange(
            in cookieStore: WKHTTPCookieStore
        ) {
            self.cookieStore = cookieStore
            harvest()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction:
                WKNavigationAction,
            decisionHandler: @escaping (
                WKNavigationActionPolicy) -> Void
        ) {
            // 自定义 scheme（181 QQ/微信 App 跳转
            // 被拦死无兜底）：用户真点官方选项
            // （linkActivated）才尝试拉起对应
            // App，拉不起给原生提示回扫码/短信；
            // 页面自动跳转的 scheme 一律拦下，
            // 防广告/官方 App 把用户踢出登录页
            // 丢会话收集
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               !["http", "https", "about", "data",
                 "blob"].contains(scheme) {
                decisionHandler(.cancel)
                if navigationAction.navigationType
                    == .linkActivated {
                    UIApplication.shared.open(
                        url, options: [:]
                    ) { [weak self] opened in
                        if !opened {
                            DispatchQueue.main.async {
                                self?.control?.notice =
                                    "未拉起对应 App（可能未安装），请用扫码或短信登录。"
                            }
                        }
                    }
                }
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            didFinish navigation: WKNavigation!
        ) {
            DiaryStore.shared.add(
                "模块登录页加载完成：\(webView.url?.host ?? "?")\(webView.url?.path ?? "")"
            )
            if harvestSequenceStarted, harvestAwaitingLoad {
                harvestAwaitingLoad = false
                harvestLoadFinishedAt = Date()
            }
            if harvestSequenceStarted {
                captureHarvestPageText(webView)
            }
            harvest()
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            DiaryStore.shared.add(
                harvestSequenceStarted
                    ? "登录回收页\(harvestVisitIndex + 1)/\(max(1, harvestVisits.count)) 加载失败：\(webView.url?.host ?? "?")\(webView.url?.path ?? "")（\(error.localizedDescription)）"
                    : "模块登录页加载失败：\(error.localizedDescription)"
            )
            if harvestSequenceStarted, harvestAwaitingLoad {
                harvestAwaitingLoad = false
                harvestLoadFinishedAt = Date()
                harvest()
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            DiaryStore.shared.add(
                harvestSequenceStarted
                    ? "登录回收页\(harvestVisitIndex + 1)/\(max(1, harvestVisits.count)) 加载失败（初始）：\(webView.url?.host ?? "?")\(webView.url?.path ?? "")（\(error.localizedDescription)）"
                    : "模块登录页加载失败（初始）：\(error.localizedDescription)"
            )
            if harvestSequenceStarted, harvestAwaitingLoad {
                harvestAwaitingLoad = false
                harvestLoadFinishedAt = Date()
                harvest()
            }
        }
    }
}
