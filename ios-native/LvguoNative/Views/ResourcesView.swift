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
    @EnvironmentObject private var settings: SettingsStore
    @State private var installURL = ""
    @State private var installing = false
    @State private var message: String?
    @State private var pendingDelete: InstalledModule?
    @State private var showAddFileSource = false
    @State private var pendingDeleteFileSource: FileSource?
    @State private var showAddModule = false
    @State private var showModuleFilePicker = false
    /// 正在唤起登录的模块 id（修复轮 20 条目 8）
    @State private var invokingLoginId: String?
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
                                            .frame(minHeight: 44)
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Button(role: .destructive) {
                                    pendingDeleteFileSource = source
                                } label: {
                                    Label("删除", systemImage: "trash")
                                        .lineLimit(1)
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.bordered)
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
                                .frame(maxWidth: 200, minHeight: 44)
                            }
                        }
                    }
                    Button {
                        showAddFileSource = true
                    } label: {
                        Label("添加文件源", systemImage: "plus.circle")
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
                    .onAppear { Haptics.tap() }
            }
            .sheet(isPresented: $showAddModule) {
                addModuleSheet
                    .presentationDetents([.medium, .large])
                    .onAppear { Haptics.tap() }
            }
            // 模块自有登录页（修复轮 20 条目 8）：页面归
            // 模块，UA 与取流对齐、关页 cookie 全量交模块，
            // 不留存页面里的任何输入
            .sheet(item: $loginWebTarget, onDismiss: handleLoginSheetDismiss) { target in
                NavigationStack {
                    ModuleLoginWebView(url: target.url, session: target.session)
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
                                // 内容层徽标不用玻璃（批次 B）
                                .background(
                                    Color.primary.opacity(0.08),
                                    in: Capsule()
                                )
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
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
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
                                    .frame(minHeight: 44)
                            } icon: {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        } else {
                            Label("模块登录", systemImage: "person.circle")
                                .lineLimit(1)
                                .frame(minHeight: 44)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!module.enabled || invokingLoginId != nil)
                }
                Button(role: .destructive) {
                    pendingDelete = module
                } label: {
                    Label("卸载", systemImage: "trash")
                        .lineLimit(1)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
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
                .frame(maxWidth: 200, minHeight: 44)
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
            Haptics.error()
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
            Haptics.error()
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
                let target = ModuleLoginWebTarget(
                    url: url, moduleId: module.id
                )
                lastLoginSession = target.session
                loginWebTarget = target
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
        let payload = lastLoginSession?.payload
        // payload 已取出（值拷贝），清登录页 cookie
        // 库与快照，不留旧会话给下次 pullSession
        lastLoginSession?.discard()
        lastLoginSession = nil
        Task {
            guard let provider = store.provider(for: moduleId) else {
                return
            }
            let session = await provider.pullSession(payload: payload)
            if (session?["loggedIn"] as? Bool) == true {
                Haptics.success()
            }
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
                catalogSection
                Section {
                    Button {
                        showAddModule = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            showModuleFilePicker = true
                        }
                    } label: {
                        Label("选择本地文件", systemImage: "doc.badge.plus")
                    }
                    // 与仓库/URL 安装互斥一致：任一条安
                    // 装链在跑时不许再开文件导入并发装
                    .disabled(installing || installingCatalogId != nil)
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
                    // 仓库正在装时手动这条也锁住：两条路
                    // 共用同一条安装链，并发装两个模块会
                    // 互相抢当前源
                    .disabled(installURL.trimmingCharacters(in: .whitespaces).isEmpty || installing || installingCatalogId != nil)
                }
                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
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
                Haptics.success()
                message = "模块「\(manifest.name)」安装成功，已设为当前。"
            } catch {
                Haptics.error()
                message = "\(error)"
            }
        case .failure(let error):
            Haptics.error()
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
            Haptics.success()
            message = "模块「\(manifest.name)」安装成功，已设为当前。"
            installURL = ""
            showAddModule = false
        } catch {
            Haptics.error()
            message = "\(error)"
        }
    }

    // MARK: - 模块仓库

    /// 「模块仓库」区：清单来自 GitHub 仓库的
    /// module-config，点安装即下载。状态四种——拉取
    /// 中 / 拉取失败（可重试）/ 仓库为空 / 模块列表；
    /// 已有旧清单时重拉不清空列表，避免面板闪一下
    /// 变空白，失败也保留旧列表能继续装
    private var catalogSection: some View {
        Section {
            if catalogModules.isEmpty,
               catalogLoading || !catalogLoadAttempted {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在拉取模块仓库…")
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .transition(.opacity)
            } else if catalogModules.isEmpty, let catalogError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(catalogError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await loadCatalog() }
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .lineLimit(1)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                .transition(.opacity)
            } else if catalogModules.isEmpty {
                // 真空（拉到了但清单为空）也带重试钮：
                // 关面板快速重开等竞态下不至于停在假
                // 空状态没处点
                VStack(alignment: .leading, spacing: 8) {
                    Text("仓库里暂时没有模块。")
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await loadCatalog() }
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .lineLimit(1)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                .transition(.opacity)
            } else {
                ForEach(catalogModules) { module in
                    catalogRow(module)
                }
            }
        } header: {
            Text("模块仓库")
        } footer: {
            Text("模块来自 GitHub 仓库 chengbut/lvguo-video 的 module-config 目录，点「安装」即下载安装；仓库更新后这里会出现「更新」。")
        }
    }

    /// 仓库里的一行：名字 + 版本（+ 成人徽标）/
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
                    if module.adult == true {
                        Text("成人")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            // 内容层徽标不用玻璃（与「当前」
                            // 徽标同口径，批次 B）
                            .background(
                                Color.orange.opacity(0.12),
                                in: Capsule()
                            )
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
                Task { await installFromCatalog(module) }
            } label: {
                if isInstallingThis {
                    ProgressView()
                        .controlSize(.small)
                        .frame(minHeight: 44)
                        .transition(.opacity)
                } else {
                    Text(installed == nil ? "安装" : (hasUpdate ? "更新" : "已安装"))
                        .lineLimit(1)
                        .frame(minHeight: 44)
                        .transition(.opacity)
                }
            }
            .buttonStyle(.bordered)
            .animation(GlassAnim.fade, value: isInstallingThis)
            .animation(
                GlassAnim.fade,
                value: installed == nil ? 0 : (hasUpdate ? 1 : 2)
            )
            // 已是最新、正在装别的行、或手动 URL 正在
            // 装时都禁用：同时只跑一条安装链
            .disabled(
                (installed != nil && !hasUpdate)
                    || installingCatalogId != nil
                    || installing
            )
        }
    }

    /// 拉仓库清单：直连与镜像的竞速在数据层
    /// ModuleCatalog.fetch 里，这里只管状态。关面板
    /// 触发的取消不算失败，不往界面上留假错误
    private func loadCatalog() async {
        // 关面板快速重开时上一轮可能还没收尾
        // （catalogLoading 仍 true）：等它收尾再重
        // 拉，不能直接 return 把面板停在假空状态；
        // 本任务被取消（又关了面板）就放弃
        while catalogLoading {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if Task.isCancelled { return }
        catalogLoadAttempted = true
        catalogLoading = true
        defer { catalogLoading = false }
        do {
            catalogModules = try await ModuleCatalog.fetch()
            catalogError = nil
        } catch is CancellationError {
            return
        } catch {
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
        defer { installingCatalogId = nil }
        var lastError: Error?
        for url in ModuleCatalog.packageURLs(for: module) {
            do {
                let manifest = try await store.installFromURL(
                    url, expectedSHA256: module.sha256
                )
                Haptics.success()
                if wasInstalled {
                    message = "模块「\(manifest.name)」更新成功。"
                } else {
                    store.setCurrent(manifest.id)
                    settings.homeFollowKind = "module"
                    message = "模块「\(manifest.name)」安装成功，已设为当前。"
                }
                return
            } catch {
                lastError = error
            }
        }
        Haptics.error()
        message = lastError.map { "\($0)" }
            ?? "下载失败：仓库没有给出可用的下载地址。"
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
    /// 登录页实际使用的 UA：与模块取流 UA 对齐——模
    /// 块 fetchText 未声明 UA 时宿主用的就是
    /// ModuleHostBridge.defaultUserAgent（红果模块
    /// webUserAgent 与之同值），登录页设同值，模块
    /// 拿到的会话与后续取流同指纹；payload 里一并
    /// 透传，模块可据此对齐自己声明的 UA
    let userAgent = ModuleHostBridge.defaultUserAgent
    private(set) var cookies: [[String: Any]] = []
    /// 登录页的非持久化数据存储（makeUIView 注入）：
    /// 关页交付 payload 后与退出登录时显式清 cookie，
    /// 不只靠 store 随 WebView 析构回收
    var dataStore: WKWebsiteDataStore?
    /// 已清理标记：清理后迟到的 harvest 回调不再把
    /// 旧 cookie 写回快照
    private var discarded = false

    init(moduleId: String) {
        self.moduleId = moduleId
        Self.register(self)
    }

    /// 清空快照 + 登录页 cookie 库（全类型数据）：
    /// 关页 payload 交付后调用一次，退出登录成功后
    /// 再按模块调用（幂等）。防下次 pullSession 交
    /// 回旧会话。只清本模块这一次登录的独立非持久
    /// 化 store，不影响其他源
    func discard() {
        discarded = true
        cookies = []
        guard let dataStore else { return }
        self.dataStore = nil
        let cookieStore = dataStore.httpCookieStore
        cookieStore.getAllCookies { all in
            for cookie in all {
                cookieStore.delete(cookie)
            }
        }
        dataStore.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {}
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
        guard let box = liveBoxes.removeValue(
            forKey: moduleId
        )?.box else { return false }
        box.discard()
        return true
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
            }
            return item
        }
    }

    /// 交给模块的 payload：cookies 结构化全量 +
    /// cookie 串（与模块 importCookie 约定一致）+
    /// userAgent
    var payload: [String: Any] {
        let header = cookies.compactMap { item -> String? in
            guard let name = item["name"] as? String,
                  let value = item["value"] as? String
            else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
        return [
            "cookies": cookies,
            "cookie": header,
            "userAgent": userAgent,
        ]
    }
}

/// 模块登录页的呈现目标（修复轮 20 条目 8；修复轮
/// 35 起「我的」页登录区共用，去 private）
struct ModuleLoginWebTarget: Identifiable {
    let url: URL
    let session: ModuleLoginSessionBox
    var id: String { url.absoluteString }

    init(url: URL, moduleId: String) {
        self.url = url
        session = ModuleLoginSessionBox(moduleId: moduleId)
    }
}

/// 模块登录页（修复轮 20 条目 8；登录 cookie 全量
/// 导出轮改造）：独立非持久化数据存储（与其它网页
/// 隔离，导出即本页全部 cookie，不串站），UA 与模
/// 块取流对齐；不注入脚本、不挂消息通道，页面输入
/// 宿主仍接触不到，只在关页时把 cookie 全量交模块
struct ModuleLoginWebView: UIViewRepresentable {
    let url: URL
    let session: ModuleLoginSessionBox

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        session.dataStore = configuration.websiteDataStore
        let webView = WKWebView(
            frame: .zero, configuration: configuration
        )
        webView.customUserAgent = session.userAgent
        webView.navigationDelegate = context.coordinator
        configuration.websiteDataStore.httpCookieStore
            .add(context.coordinator)
        context.coordinator.cookieStore =
            configuration.websiteDataStore.httpCookieStore
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(
        _ uiView: WKWebView, coordinator: Coordinator
    ) {
        coordinator.harvest()
        if let store = coordinator.cookieStore {
            store.remove(coordinator)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate,
        WKHTTPCookieStoreObserver {
        let session: ModuleLoginSessionBox
        var cookieStore: WKHTTPCookieStore?

        init(session: ModuleLoginSessionBox) {
            self.session = session
        }

        func harvest() {
            cookieStore?.getAllCookies { [session] all in
                session.update(all)
            }
        }

        func cookiesDidChange(
            in cookieStore: WKHTTPCookieStore
        ) {
            self.cookieStore = cookieStore
            harvest()
        }

        func webView(
            _ webView: WKWebView,
            didFinish navigation: WKNavigation!
        ) {
            harvest()
        }
    }
}
