import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// 资源页：站源组 = 模块管理（安装 / 启用停用 / 设为当前 / 卸载），
/// 文件源组 = 文件源管理（添加 / 打开 / 删除，与首页文件模式
/// 同一份数据）。文案对齐 Flutter modules_page.dart
/// （动作叫「卸载」不叫「删除」，空状态文案同 Flutter）。
struct ResourcesView: View {
    @EnvironmentObject private var store: ModuleStore
    @EnvironmentObject private var fileStore: FileSourceStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var settings: SettingsStore
    @State private var installURL = ""
    @State private var installing = false
    @State private var message: String?
    @State private var pendingDelete: InstalledModule?
    @State private var showAddFileSource = false
    @State private var pendingDeleteFileSource: FileSource?
    @State private var showAddModule = false
    @State private var showModuleFilePicker = false
    @EnvironmentObject private var telegram: TelegramService
    /// Telegram 登录输入（2.3.0 Phase 0+1）：只放内存，
    /// api_id / api_hash 提交时才进钥匙串
    @State private var tgApiId = ""
    @State private var tgApiHash = ""
    @State private var tgPhone = ""
    @State private var tgCode = ""
    @State private var tgPassword = ""
    @State private var tgNotice: String?
    @State private var tgShowLogoutConfirm = false
    @State private var tgPrefilled = false
    /// 验证码重发冷却（点一次后 60 秒内不许再点，
    /// 防 PHONE_NUMBER_FLOOD）
    @State private var tgResendCoolingDown = false
    /// 正在唤起登录的模块 id（修复轮 20 条目 8）
    @State private var invokingLoginId: String?
    /// 模块自有登录页的呈现目标（修复轮 20 条目 8）
    @State private var loginWebTarget: ModuleLoginWebTarget?
    /// 最近一次打开登录页的模块 id（修复轮 39，关页
    /// 后经会话桥取回会话用）
    @State private var lastLoginModuleId: String?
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
                        showAddModule = true
                    } label: {
                        Label("添加模块", systemImage: "plus.circle")
                    }
                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("已安装模块") {
                    if store.modules.isEmpty {
                        Text("还没有安装站源模块。点「添加模块」，选择本地文件或输入下载地址安装。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.modules) { module in
                        moduleRow(module)
                    }
                }

                Section("文件源") {
                    if fileStore.sources.isEmpty {
                        Text("还没有文件源。点「添加文件源」，把网盘或服务器挂进来。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(fileStore.sources) { source in
                        // 与模块同等待遇（修复轮 29 补修，用
                        // 户点名）：卡片上直达「设为当前」「删
                        // 除」按钮，不再藏滑动手势（旧版单个
                        // 文件源时滑动设为当前根本不出现）；
                        // 「当前」徽标认统一当前——文件类内部
                        // 当前 + 首页跟随在文件类才是真当前
                        let isCurrentFile = settings.homeFollowKind == "file"
                            && fileStore.currentSourceId == source.id
                        NavigationLink {
                            FileSourceOpenView(source: source)
                        } label: {
                            // 优化轮 ⑪：List 里的 NavigationLink
                            // 自带披露箭头，行组件的手写箭头要
                            // 关掉，否则两个箭头叠成「>>」
                            FileSourceRow(
                                source: source,
                                isCurrent: isCurrentFile,
                                showsChevron: false
                            )
                        }
                        .swipeActions(edge: .trailing) {
                            Button("删除", role: .destructive) {
                                pendingDeleteFileSource = source
                            }
                        }
                        // 操作行独立成行（修复轮 31）：旧版
                        // 把链接、按钮、选择器塞进同一个
                        // List 行，行内的 NavigationLink 会
                        // 吞掉按钮与选择器的点按——「设为当
                        // 前」点了没反应、首页不跟随的根源
                        // 就在这里；拆成独立行后各控件可点
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                if !isCurrentFile {
                                    Button {
                                        // 点按留痕（修复轮 32）：按钮
                                        // 到底有没有执行，日记为证
                                        DiaryStore.shared.add(
                                            "资源页点按：设文件源「\(source.name)」为当前"
                                        )
                                        fileStore.setCurrentSource(source.id)
                                        settings.homeFollowKind = "file"
                                    } label: {
                                        // 优化轮 ⑩：按钮文字不许
                                        // 折行（与模块行同口径）
                                        Label("设为当前", systemImage: "checkmark.circle")
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                Button(role: .destructive) {
                                    pendingDeleteFileSource = source
                                } label: {
                                    Label("删除", systemImage: "trash")
                                        .lineLimit(1)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Spacer()
                            }
                            // 源下方设置（修复轮 29 追加，用户
                            // 定）：这个源在首页怎么呈现
                            HStack(spacing: 8) {
                                Text("首页展示")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Picker(
                                    "首页展示",
                                    selection: Binding(
                                        get: { settings.fileHomeMode(source.id) },
                                        set: { settings.fileHomeModes[source.id] = $0 }
                                    )
                                ) {
                                    Text("片库网格").tag("grid")
                                    Text("文件列表").tag("list")
                                }
                                .pickerStyle(.segmented)
                                .frame(maxWidth: 200)
                            }
                        }
                    }
                    Button {
                        showAddFileSource = true
                    } label: {
                        Label("添加文件源", systemImage: "plus.circle")
                    }
                }

                Section("Telegram · 收藏") {
                    telegramSection
                }
                .onAppear(perform: prefillTelegramFields)
                .onChange(of: telegram.authState) { _, new in
                    if new == .waitingCode {
                        tgResendCoolingDown = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                            tgResendCoolingDown = false
                        }
                    }
                }
            }
            .navigationTitle("资源")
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
            .sheet(isPresented: $showAddFileSource) {
                FileSourceTypePickerView()
            }
            .sheet(isPresented: $showAddModule) {
                addModuleSheet
            }
            // 模块自有登录页（修复轮 20 条目 8）：页面归
            // 模块，宿主只呈现——不读 Cookie、不注入脚本、
            // 不留存页面里的任何输入
            .sheet(item: $loginWebTarget, onDismiss: handleLoginSheetDismiss) { target in
                NavigationStack {
                    ModuleLoginWebView(url: target.url)
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle("模块登录")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { loginWebTarget = nil }
                            }
                        }
                }
            }
            .fileImporter(
                isPresented: $showModuleFilePicker,
                allowedContentTypes: [.zip, .data],
                allowsMultipleSelection: false
            ) { result in
                handleModuleFilePick(result)
            }
            .confirmationDialog(
                "删除文件源「\(pendingDeleteFileSource?.name ?? "")」？",
                isPresented: Binding(
                    get: { pendingDeleteFileSource != nil },
                    set: { if !$0 { pendingDeleteFileSource = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let target = pendingDeleteFileSource {
                        fileStore.remove(id: target.id)
                    }
                    pendingDeleteFileSource = nil
                }
                Button("取消", role: .cancel) { pendingDeleteFileSource = nil }
            } message: {
                Text("只删这个文件源的连接信息，网盘和服务器上的文件不受影响。")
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
                Text("该站源的追剧、观看记录和已下载视频会保留，但在重新安装前不再显示，正在下载的集会暂停。")
            }
            .confirmationDialog(
                "退出 Telegram 登录？",
                isPresented: $tgShowLogoutConfirm,
                titleVisibility: .visible
            ) {
                Button("退出登录", role: .destructive) {
                    telegram.logOut()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("退出后 Telegram 会话将被清除，下次登录需重新验证。")
            }
        }
    }

    // MARK: - Telegram · 收藏（2.3.0 Phase 0+1）

    /// Telegram 源入口（第 4 个 Section，文件源之后）：
    /// 状态驱动——未登录填 api_id / api_hash / 手机号；
    /// 登录中按状态机出验证码/二次验证密码框；已登录
    /// 出账号行 + 同步收藏 + 退出登录。同步收藏本轮
    /// 只是占位提示，不拉列表
    @ViewBuilder
    private var telegramSection: some View {
        if let error = telegram.errorMessage {
            Text(error)
                .font(.footnote)
                .foregroundStyle(.red)
        }
        switch telegram.authState {
        case .unconfigured, .closed:
            TextField("api_id（my.telegram.org 申请的数字）", text: $tgApiId)
                .keyboardType(.numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote)
            SecureField("api_hash（32 位）", text: $tgApiHash)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote)
            TextField("手机号（+86 138…）", text: $tgPhone)
                .keyboardType(.phonePad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote)
            Button {
                tgNotice = nil
                guard let apiId = Int(tgApiId.trimmingCharacters(in: .whitespaces)) else {
                    tgNotice = "api_id 填数字。"
                    return
                }
                telegram.beginLogin(apiId: apiId, apiHash: tgApiHash, phoneNumber: tgPhone)
            } label: {
                Label("登录 Telegram 账号", systemImage: "paperplane")
            }
            .disabled(telegram.isBusy)
            Text(telegram.statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .starting, .loggingOut:
            HStack(spacing: 8) {
                ProgressView()
                Text(telegram.statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .waitingPhone:
            TextField("手机号（+86 138…）", text: $tgPhone)
                .keyboardType(.phonePad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote)
            Button {
                telegram.submitPhoneNumber(tgPhone)
            } label: {
                Label("发送验证码", systemImage: "message")
            }
            .disabled(telegram.isBusy || tgPhone.isEmpty)
            Text(telegram.statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .waitingCode:
            TextField("验证码（6 位）", text: $tgCode)
                .keyboardType(.numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote)
            HStack(spacing: 10) {
                Button {
                    telegram.submitCode(tgCode)
                } label: {
                    Label("验证", systemImage: "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(telegram.isBusy || tgCode.isEmpty)
                Button {
                    tgResendCoolingDown = true
                    telegram.submitPhoneNumber(tgPhone)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                        tgResendCoolingDown = false
                    }
                } label: {
                    Label("重新发送", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(telegram.isBusy || tgResendCoolingDown || tgPhone.isEmpty)
            }
            Text(telegram.statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .waitingPassword:
            SecureField("二次验证密码", text: $tgPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote)
            Button {
                telegram.submitPassword(tgPassword)
            } label: {
                Label("验证", systemImage: "checkmark.circle")
            }
            .disabled(telegram.isBusy || tgPassword.isEmpty)
            Text(telegram.statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .ready:
            HStack(spacing: 10) {
                Image(systemName: "person.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(telegram.accountName.isEmpty ? "Telegram 账号" : telegram.accountName)
                    if !telegram.accountPhone.isEmpty {
                        Text(telegram.accountPhone)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text("已登录")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .glassEffect(.regular.tint(.white.opacity(0.35)), in: Capsule())
            }
            HStack(spacing: 10) {
                Button {
                    tgNotice = "收藏列表同步在 2.3.0 后续版本提供"
                } label: {
                    Label("同步收藏", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button(role: .destructive) {
                    tgShowLogoutConfirm = true
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        case .unsupported(let text):
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                telegram.abandonLogin()
            } label: {
                Label("重新开始", systemImage: "arrow.counterclockwise")
            }
        }
        if let notice = tgNotice {
            Text(notice)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// 资源页进页时把钥匙串里的 api 凭据回填进输入
    /// 框（只填一次；退出登录后重进不用重填 api）
    private func prefillTelegramFields() {
        guard !tgPrefilled else { return }
        tgPrefilled = true
        if tgApiId.isEmpty, let apiId = TelegramAuthKeychain.readApiId() {
            tgApiId = String(apiId)
        }
        if tgApiHash.isEmpty {
            tgApiHash = TelegramAuthKeychain.readApiHash()
        }
    }

    private func moduleRow(_ module: InstalledModule) -> some View {
        // 「当前」徽标认统一当前（修复轮 29 补修）：模块
        // 类内部当前 + 首页跟随也在模块类，才是真当前；
        // 文件源后来被设为当前时，这里的徽标要让位。
        // 优化轮 ⑨：再叠一层 module.enabled——存储层
        // currentModule 本就要求启用中才算当前（首页取
        // 的也是它），徽标若不跟这个口径，盘上 current
        // 指向已停用模块时就会出现「开关是关的、徽标
        // 却亮着」的状态矛盾；当前源必然是启用态
        let isCurrent = module.id == store.currentSourceId
            && module.enabled
            && settings.homeFollowKind == "module"
        // 动作呈现对齐 Flutter _InstalledCard（修复轮 11
        // 第 6 项）：「设为当前」「卸载」是卡片上的直达
        // 按钮，不再藏进省略号菜单；启用开关仍在行尾。
        // 「设为当前」只在可切换时出现（已启用且不是
        // 当前），「卸载」恒显示、走既有确认弹窗
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(module.name)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                        if isCurrent {
                            Text("当前")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .glassEffect(.regular.tint(.white.opacity(0.35)), in: Capsule())
                        }
                    }
                    Text("\(module.id) · v\(module.manifest?.version ?? "-")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !module.loadError.isEmpty {
                        Text(module.loadError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Toggle(
                    "",
                    isOn: Binding(
                        get: { module.enabled },
                        set: { store.setEnabled(module.id, $0) }
                    )
                )
                .labelsHidden()
            }
            HStack(spacing: 10) {
                if !isCurrent, module.enabled {
                    Button {
                        DiaryStore.shared.add(
                            "资源页点按：设模块「\(module.name)」为当前"
                        )
                        store.setCurrent(module.id)
                        // 首页跟随切到模块源（修复轮 29
                        // 追加：统一当前，最后设的赢）
                        settings.homeFollowKind = "module"
                    } label: {
                        // 优化轮 ⑩：按钮文字不许折行——旧版
                        // 「设为当前」折成两行把胶囊撑得比
                        // 单行的「卸载」高，同排必须等高
                        Label("设为当前", systemImage: "checkmark.circle")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!module.isUsable)
                }
                // 模块登录入口（修复轮 20 条目 8）：仅当
                // 模块在清单里声明了 loginEntry 才出现；
                // 点按只是把命令交给模块自己的登录流程，
                // 宿主不提供凭据输入、不收集任何账号信息
                if module.manifest?.hasLoginEntry == true {
                    Button {
                        Task { await invokeModuleLogin(module) }
                    } label: {
                        if invokingLoginId == module.id {
                            Label {
                                Text("打开中…")
                                    .lineLimit(1)
                            } icon: {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        } else {
                            Label("模块登录", systemImage: "person.circle")
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!module.enabled || invokingLoginId != nil)
                }
                Button(role: .destructive) {
                    pendingDelete = module
                } label: {
                    Label("卸载", systemImage: "trash")
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
            }
            // 源下方设置（修复轮 29 追加，用户定）：这个
            // 模块在首页怎么呈现——推荐流还是网格
            HStack(spacing: 8) {
                Text("首页展示")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                .frame(maxWidth: 200)
            }
        }
    }

    // MARK: - 模块登录（修复轮 20 条目 8）

    /// 唤起模块自己的登录流程：经既有 account 通道把清
    /// 单声明的命令交给模块，宿主不参与登录本身。日记
    /// 只记模块 id 与命令名（模块声明的公开约定），不记
    /// 返回内容
    private func invokeModuleLogin(_ module: InstalledModule) async {
        guard let provider = store.provider(for: module.id) else {
            message = "模块「\(module.name)」当前不可用，无法打开登录。"
            return
        }
        invokingLoginId = module.id
        defer { invokingLoginId = nil }
        DiaryStore.shared.add(
            "模块登录入口：唤起模块 \(module.id) 的登录流程（命令 \(provider.manifest.loginEntry)）"
        )
        do {
            let result = try await provider.login()
            handleLoginResult(result, module: module)
        } catch {
            message = "模块「\(module.name)」登录唤起失败：\(error)"
        }
    }

    /// 登录命令返回值的通用解读：字典带 url（http/https）
    /// → 打开模块自有登录页；带 message 或字符串 → 展示
    /// 文案；其余 → 视为流程已由模块接管
    private func handleLoginResult(_ result: Any?, module: InstalledModule) {
        if let dict = result as? [String: Any] {
            let urlText = JSON.nativeText(dict["url"])
            if let url = URL(string: urlText),
               let scheme = url.scheme?.lowercased(),
               scheme == "https" || scheme == "http" {
                lastLoginModuleId = module.id
                loginWebTarget = ModuleLoginWebTarget(url: url)
                return
            }
            let text = JSON.dictString(dict["message"])
            if !text.isEmpty {
                message = text
                return
            }
        }
        if let text = result as? String, !text.isEmpty {
            message = text
            return
        }
        message = "已唤起模块「\(module.name)」的登录流程，后续步骤由模块完成。"
    }

    /// 登录页关闭后（修复轮 39）：让模块经会话桥取
    /// 回登录会话（pullSession）；历史合并在「我
    /// 的」页的同步历史里做
    private func handleLoginSheetDismiss() {
        guard let moduleId = lastLoginModuleId else { return }
        lastLoginModuleId = nil
        Task {
            guard let provider = store.provider(for: moduleId) else {
                return
            }
            _ = await provider.pullSession()
        }
    }

    // MARK: - 安装

    /// 「添加站源模块」面板（修复轮 11 第 7 项）：两条
    /// 安装路与 Flutter 添加对话框一致——选择本地文件
    /// （文件导入 → installPackage，与 URL 安装同一条
    /// 安装链）/ 输入下载地址（installFromURL）
    private var addModuleSheet: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showAddModule = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            showModuleFilePicker = true
                        }
                    } label: {
                        Label("选择本地文件", systemImage: "doc.badge.plus")
                    }
                } footer: {
                    Text("从「文件」里选模块包（.zip），包根目录或唯一一层文件夹里要有 manifest.json 和 main.js。")
                }
                Section("输入下载地址") {
                    TextField("模块包 URL（https://…/module.zip）", text: $installURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote)
                    Button {
                        Task { await installFromURL() }
                    } label: {
                        if installing {
                            ProgressView()
                        } else {
                            Text("下载并安装")
                        }
                    }
                    .disabled(installURL.trimmingCharacters(in: .whitespaces).isEmpty || installing)
                }
                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("添加站源模块")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showAddModule = false }
                }
            }
        }
        // 旧 Material 背景已撤（修复轮 15，G1）：让 iOS 26
        // 系统玻璃接管 sheet 呈现
    }

    private func handleModuleFilePick(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let manifest = try store.installPackage(data: data)
                store.setCurrent(manifest.id)
                settings.homeFollowKind = "module"
                message = "模块「\(manifest.name)」安装成功，已设为当前。"
            } catch {
                message = "\(error)"
            }
        case .failure(let error):
            message = "读取文件失败：\(error.localizedDescription)"
        }
    }

    private func installFromURL() async {
        installing = true
        defer { installing = false }
        do {
            let manifest = try await store.installFromURL(installURL)
            store.setCurrent(manifest.id)
            settings.homeFollowKind = "module"
            message = "模块「\(manifest.name)」安装成功，已设为当前。"
            installURL = ""
            showAddModule = false
        } catch {
            message = "\(error)"
        }
    }
}

/// 模块登录页的呈现目标（修复轮 20 条目 8；修复轮
/// 35 起「我的」页登录区共用，去 private）
struct ModuleLoginWebTarget: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// 纯呈现的模块登录页（修复轮 20 条目 8；修复轮
/// 35 起「我的」页登录区共用，去 private）：默认配置的
/// WKWebView 只负责把模块自有页面打开，不读 Cookie、
/// 不注入脚本、不挂消息通道，宿主接触不到页面里的
/// 任何输入与凭据
struct ModuleLoginWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(
            frame: .zero, configuration: WKWebViewConfiguration()
        )
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
