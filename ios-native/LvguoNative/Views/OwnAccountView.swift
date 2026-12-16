import SwiftUI

/// 绿果账号页（我的页预备）：自有账号登录/注册/
/// 手机号绑定/手动同步/服务地址配置。同步服务
/// 未部署前无默认地址，用户在页内填 https 地址
/// 并探活；所有按钮点了都有反馈（校验/转圈/
/// 结果文案），不摆死控件。
struct OwnAccountView: View {
    @EnvironmentObject private var historyStore: HistoryStore
    @ObservedObject private var account = OwnAccountStore.shared

    @State private var mode = "login"
    @State private var username = ""
    @State private var password = ""
    @State private var inviteCode = ""
    @State private var phone = ""
    @State private var bindPhoneText = ""
    @State private var endpointText = ""
    @State private var showPassword = false
    @State private var endpointBusy = false
    @State private var notice: String?
    @State private var noticeIsError = false
    @State private var confirmLogout = false
    @State private var confirmUnbind = false

    private var busy: Bool {
        account.busyAction != nil || endpointBusy
    }

    var body: some View {
        SettingsGroupPage(title: "绿果账号") {
            statusCard
            if let notice {
                SettingsNote(
                    text: notice,
                    color: noticeIsError ? .red : .green)
            }
            if account.isLoggedIn {
                syncCard
                phoneCard
                logoutCard
            } else {
                authCard
            }
            endpointCard
            SettingsNote(
                text: "绿果账号同步所有源的观看历史、收藏和进度，"
                    + "按源隔离（同剧不同源互不合并），安卓/iOS/TV "
                    + "同账号互通。各源官方登录保持原样，与本账号互不干扰。"
                    + "密码不保存，登录令牌只存本机钥匙串。"
                    + "手机号为登记式绑定（不发短信），绑定后可用手机号登录。")
        }
        .onAppear {
            account.reload()
            endpointText = account.state.endpoint
            if username.isEmpty {
                username = account.state.username
            }
            bindPhoneText = account.state.phone
            if account.state.sessionExpired, notice == nil {
                showNotice("登录已过期，请重新登录", isError: true)
            }
        }
        .confirmationDialog(
            "退出绿果账号？",
            isPresented: $confirmLogout, titleVisibility: .visible
        ) {
            Button("退出登录", role: .destructive) {
                account.logout()
                password = ""
                showNotice("已退出，本机历史和收藏保留", isError: false)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清本机登录状态，本地历史和收藏保留；"
                + "服务端令牌无吊销接口，其他设备不受影响。")
        }
        .confirmationDialog(
            "解绑手机号？",
            isPresented: $confirmUnbind, titleVisibility: .visible
        ) {
            Button("解绑", role: .destructive) {
                Task { await bindPhone("") }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("解绑后不能再用该手机号登录，用户名登录不受影响。")
        }
    }

    // MARK: 状态卡

    private var statusCard: some View {
        GlassSettingsCard {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(
                        account.isLoggedIn ? Color.green : Color.secondary)
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.isLoggedIn
                        ? account.state.username : "未登录")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var statusSubtitle: String {
        if !account.hasEndpoint {
            return "同步服务还没配置，先在下方填服务地址"
        }
        if account.isLoggedIn {
            var parts = ["已登录"]
            if !account.state.phone.isEmpty {
                parts.append("手机号 \(account.state.phone)")
            }
            if let last = account.state.lastSyncAt {
                parts.append("上次同步 \(Self.timeText(last))")
            } else {
                parts.append("还没同步过")
            }
            if let issued = account.state.tokenIssuedAt,
               Date().timeIntervalSince(issued) > 170 * 24 * 3600 {
                parts.append("登录即将过期，重新登录可续期")
            }
            return parts.joined(separator: " · ")
        }
        if account.state.sessionExpired {
            return "登录已过期，请重新登录"
        }
        return "登录后同步所有源历史、收藏和进度"
    }

    // MARK: 登录 / 注册

    private var authCard: some View {
        GlassSettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Picker("方式", selection: $mode) {
                    Text("登录").tag("login")
                    Text("注册").tag("register")
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, _ in
                    Haptics.selection()
                    notice = nil
                }

                field(
                    mode == "login" ? "用户名或手机号" : "用户名",
                    text: $username,
                    contentType: .username)
                passwordField
                if mode == "register" {
                    field(
                        "邀请码（注册必填）", text: $inviteCode,
                        contentType: nil)
                    field(
                        "手机号（可选，绑定后可手机号登录）",
                        text: $phone, contentType: .telephoneNumber,
                        keyboard: .phonePad)
                }

                primaryButton(
                    mode == "login" ? "登录" : "注册并登录",
                    busyTitle: mode == "login" ? "登录中…" : "注册中…",
                    isBusy: account.busyAction
                        == (mode == "login" ? "登录" : "注册")
                ) {
                    Task { await submitAuth() }
                }
                if mode == "register" {
                    Text("注册需管理员发出的邀请码，一码一次、用过即失效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .disabled(busy)
        }
    }

    private func submitAuth() async {
        notice = nil
        do {
            if mode == "login" {
                try await account.login(
                    usernameOrPhone: username, password: password)
            } else {
                try await account.register(
                    username: username, password: password,
                    inviteCode: inviteCode, phone: phone)
            }
            password = ""
            inviteCode = ""
            bindPhoneText = account.state.phone
            Haptics.success()
            showNotice(
                mode == "login" ? "登录成功，正在同步…" : "注册成功，正在同步…",
                isError: false)
            await sync()
        } catch {
            Haptics.tap()
            showNotice(error.localizedDescription, isError: true)
        }
    }

    // MARK: 同步 / 手机号 / 退出

    private var syncCard: some View {
        GlassSettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("跨设备同步")
                    .font(.body.weight(.semibold))
                Text("把本机全部源的历史、收藏、进度与云端合并"
                    + "（新者胜），删除也会同步到其他设备。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                primaryButton(
                    "立即同步", busyTitle: "同步中…",
                    isBusy: account.busyAction == "同步"
                ) {
                    Task { await sync() }
                }
            }
            .padding(16)
        }
    }

    private func sync() async {
        do {
            let summary = try await account.syncNow(
                historyStore: historyStore)
            Haptics.success()
            var text = "同步完成：并入 \(summary.pulledApplied) 条、"
                + "删除 \(summary.pulledDeleted) 条、"
                + "推送生效 \(summary.pushedApplied) 条"
            if summary.pushedSkipped > 0 {
                text += "、服务端跳过 \(summary.pushedSkipped) 条"
            }
            if summary.invalidSkipped > 0 {
                text += "、本机 \(summary.invalidSkipped) 条格式不合规未发"
            }
            showNotice(text, isError: false)
        } catch {
            showNotice(error.localizedDescription, isError: true)
        }
    }

    private var phoneCard: some View {
        GlassSettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Text(account.state.phone.isEmpty
                    ? "绑定手机号" : "手机号")
                    .font(.body.weight(.semibold))
                if !account.state.phone.isEmpty {
                    Text("已绑定 \(account.state.phone)，可用手机号登录。"
                        + "换绑直接填新号保存，旧号立即失效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                field(
                    "手机号", text: $bindPhoneText,
                    contentType: .telephoneNumber, keyboard: .phonePad)
                HStack(spacing: 10) {
                    primaryButton(
                        account.state.phone.isEmpty ? "绑定" : "换绑",
                        busyTitle: "处理中…",
                        isBusy: account.busyAction == "绑定手机号"
                    ) {
                        // 空框点换绑不能直达解绑：已绑定
                        // 走确认弹窗，未绑定明说请输入
                        if bindPhoneText.trimmingCharacters(
                            in: .whitespaces).isEmpty {
                            if account.state.phone.isEmpty {
                                showNotice("请输入手机号", isError: true)
                            } else {
                                confirmUnbind = true
                            }
                        } else {
                            Task { await bindPhone(bindPhoneText) }
                        }
                    }
                    if !account.state.phone.isEmpty {
                        secondaryButton("解绑", destructive: true) {
                            confirmUnbind = true
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func bindPhone(_ value: String) async {
        notice = nil
        do {
            try await account.bindPhone(value)
            bindPhoneText = account.state.phone
            Haptics.success()
            showNotice(
                value.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "已解绑手机号" : "手机号已绑定",
                isError: false)
        } catch {
            showNotice(error.localizedDescription, isError: true)
        }
    }

    private var logoutCard: some View {
        GlassSettingsCard {
            Button(role: .destructive) {
                Haptics.tap()
                confirmLogout = true
            } label: {
                Text("退出登录")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .opacity(busy ? 0.5 : 1)
        }
    }

    // MARK: 服务地址

    private var endpointCard: some View {
        GlassSettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("同步服务地址")
                    .font(.body.weight(.semibold))
                Text(account.hasEndpoint
                    ? "已配置。改地址后重新保存并检测。"
                    : "服务部署后把 https 地址填进来，保存时会自动检测连通。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                field(
                    "https://…", text: $endpointText,
                    contentType: nil, keyboard: .URL)
                primaryButton(
                    "保存并检测", busyTitle: "检测中…",
                    isBusy: endpointBusy
                ) {
                    Task { await saveEndpoint() }
                }
            }
            .padding(16)
        }
    }

    private func saveEndpoint() async {
        notice = nil
        endpointBusy = true
        defer { endpointBusy = false }
        do {
            let didLogout = try await account.saveEndpoint(endpointText)
            endpointText = account.state.endpoint
            Haptics.success()
            showNotice(didLogout
                ? "服务连通；地址已变更，已退出旧登录，请重新登录"
                : "服务连通，可以登录了", isError: false)
        } catch {
            // 探活先行：失败不落盘、原地址保留，
            // 文案说清没存上
            endpointText = account.state.endpoint
            showNotice(
                "没保存（原地址保留）：\(error.localizedDescription)",
                isError: true)
        }
    }

    // MARK: 通用件

    private func field(
        _ placeholder: String, text: Binding<String>,
        contentType: UITextContentType?,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        TextField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(keyboard)
            .textContentType(contentType)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(
                Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 12))
    }

    private var passwordField: some View {
        HStack(spacing: 8) {
            Group {
                if showPassword {
                    TextField("密码", text: $password)
                } else {
                    SecureField("密码", text: $password)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textContentType(
                mode == "login" ? .password : .newPassword)
            Button {
                Haptics.tap()
                showPassword.toggle()
            } label: {
                Image(systemName: showPassword
                    ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
        }
        .padding(.leading, 12)
        .frame(minHeight: 44)
        .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 12))
    }

    private func primaryButton(
        _ title: String, busyTitle: String, isBusy: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color(.systemBackground))
                }
                Text(isBusy ? busyTitle : title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color(.systemBackground))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.primary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .opacity(busy && !isBusy ? 0.5 : 1)
    }

    private func secondaryButton(
        _ title: String, destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .frame(minWidth: 88, minHeight: 44)
                .background(
                    (destructive
                        ? Color.red.opacity(0.10)
                        : Color.primary.opacity(0.08)),
                    in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .opacity(busy ? 0.5 : 1)
    }

    private func showNotice(_ text: String, isError: Bool) {
        notice = text
        noticeIsError = isError
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
