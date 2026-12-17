import SwiftUI

/// 我的设备（153；156 口径）：未登录也上报（供
/// 空间后台显示）但列表不拉，登录后只显示同绿果
/// 账号设备（未绑定/其他账号/
/// 旧无字段过滤，过滤在 DiaryUploader.loadDevices）。
/// 数据来自日记仓设备注册表（按编号去重取最新、
/// 最近在线在前）。进页先节流上报本机再拉列表，
/// 本机不在列表时补报后重拉一次（首装/节流未到
/// 也能当场看见自己）。
struct MyDevicesView: View {
    @ObservedObject private var ownAccount = OwnAccountStore.shared
    @State private var devices: [DeviceInfo] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var loadedOnce = false

    var body: some View {
        SettingsGroupPage(title: "我的设备") {
            if !ownAccount.isLoggedIn {
                GlassSettingsCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("登录绿果账号后查看")
                            .font(.body.weight(.semibold))
                        Text("本机已上报供后台查看；"
                            + "登录后只显示同账号设备")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }
            } else if loading, devices.isEmpty {
                GlassSettingsCard {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在拉取设备列表…")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                }
            } else if let errorText, devices.isEmpty {
                GlassSettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("拉取失败")
                            .font(.body.weight(.semibold))
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        refreshButton(title: "重试")
                    }
                    .padding(16)
                }
            } else if devices.isEmpty {
                GlassSettingsCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有同账号设备记录")
                            .font(.body.weight(.semibold))
                        Text("各端登录同一绿果账号后会自动上报；"
                            + "需先在诊断里开启日记上报并填令牌")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }
            } else {
                GlassSettingsCard {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(devices.enumerated()),
                                id: \.element.id) { index, device in
                            if index > 0 {
                                SettingsRowDivider()
                            }
                            deviceRow(device)
                        }
                    }
                    .padding(.vertical, 6)
                }
                if let errorText {
                    SettingsNote(
                        text: "刷新失败：\(errorText)（显示上次结果）",
                        color: .red)
                }
                refreshButton(title: loading ? "刷新中…" : "刷新设备列表")
            }
            SettingsNote(text: DiaryUploader.deviceReportDisclosure)
        }
        .task {
            guard !loadedOnce else { return }
            loadedOnce = true
            await load()
        }
    }

    private func deviceRow(_ device: DeviceInfo) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: formIcon(device.form))
                .font(.title3)
                .foregroundStyle(
                    device.isSelf ? Color.green : Color.secondary)
                .frame(width: 28)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(titleText(device))
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(detailText(device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !device.modules.isEmpty {
                    Text(device.modules)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func refreshButton(title: String) -> some View {
        Button {
            Haptics.tap()
            Task { await load() }
        } label: {
            HStack(spacing: 6) {
                if loading {
                    ProgressView().controlSize(.small)
                }
                Text(title)
                    .font(.body.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                Color.primary.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .opacity(loading ? 0.6 : 1)
    }

    /// 进页/刷新：先上报本机（节流内自动跳过，账号
    /// 变化绕过节流），再拉列表；本机不在列表且本
    /// 轮还没补报过时，清节流补报后重拉一次
    private func load() async {
        guard !loading else { return }
        // 未登录也上报本机（156 口径），但不拉列表
        DiaryUploader.shared.reportDeviceBinding()
        guard ownAccount.isLoggedIn else { return }
        loading = true
        defer { loading = false }
        do {
            var list = try await DiaryUploader.shared.loadDevices()
            if !list.contains(where: { $0.isSelf }) {
                // 本机没登记上（首装节流/上报失败）：等
                // 上报单飞跑完再拉一次，仍没有就如实显
                // 示列表，不循环重试
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                list = try await DiaryUploader.shared.loadDevices()
            }
            devices = list
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func titleText(_ device: DeviceInfo) -> String {
        let name = device.alias.isEmpty
            ? device.model : device.alias
        let base = name.isEmpty ? "未知设备" : name
        return device.isSelf ? "\(base)（本机）" : base
    }

    private func detailText(_ device: DeviceInfo) -> String {
        var parts = [formLabel(device.form)]
        if !device.os.isEmpty { parts.append(device.os) }
        if !device.versionName.isEmpty {
            parts.append(
                "绿果 \(device.versionName)(\(device.versionCode))")
        }
        let ago = agoText(device.lastSeen)
        if !ago.isEmpty { parts.append(ago) }
        parts.append("绿果账号：\(device.account)")
        return parts.joined(separator: " · ")
    }

    private func formLabel(_ form: String) -> String {
        switch form {
        case "tv": return "电视"
        case "pad": return "平板"
        case "ios": return "iPhone/iPad"
        default: return "手机"
        }
    }

    private func formIcon(_ form: String) -> String {
        switch form {
        case "tv": return "tv"
        case "pad": return "ipad"
        case "ios": return "iphone"
        default: return "iphone"
        }
    }

    private func agoText(_ lastSeenMs: Int64) -> String {
        guard lastSeenMs > 0 else { return "" }
        let agoMin = (Int64(Date().timeIntervalSince1970 * 1000)
            - lastSeenMs) / 60_000
        switch agoMin {
        case ..<2: return "刚刚在线"
        case ..<60: return "\(agoMin) 分钟前"
        case ..<(60 * 24): return "\(agoMin / 60) 小时前"
        default: return "\(agoMin / (60 * 24)) 天前"
        }
    }
}
