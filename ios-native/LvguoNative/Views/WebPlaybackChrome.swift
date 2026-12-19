import SwiftUI

// 206 彻底拆：独立 struct 类型边界
struct WebChromeOverlay: View {
    let title: String
    let platform: String
    let hasApp: Bool
    let showChrome: Bool
    let onClose: () -> Void
    let onRefresh: () -> Void
    let onOpenApp: () -> Void
    let onShow: () -> Void
    let onTapBar: () -> Void

    var body: some View {
        if showChrome {
            WebTopChromeBar(
                title: title, platform: platform,
                hasApp: hasApp, onClose: onClose,
                onRefresh: onRefresh,
                onOpenApp: onOpenApp, onTapBar: onTapBar)
        } else {
            WebChromeHandle(onShow: onShow)
        }
    }
}

private struct WebChromeHandle: View {
    let onShow: () -> Void
    var body: some View {
        Button(action: onShow) {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 44, height: 5)
                .frame(width: 180, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("显示工具栏")
    }
}

private struct WebChromeIconButton: View {
    let systemName: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 32, height: 32)
                .background(
                    Color.white.opacity(0.12),
                    in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct WebChromeTitle: View {
    let title: String
    let platform: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.white)
                .lineLimit(1)
            if !platform.isEmpty {
                Text(platform)
                    .font(.caption)
                    .foregroundStyle(
                        Color.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
    }
}

private struct WebTopChromeBar: View {
    let title: String
    let platform: String
    let hasApp: Bool
    let onClose: () -> Void
    let onRefresh: () -> Void
    let onOpenApp: () -> Void
    let onTapBar: () -> Void

    private static let gradient: LinearGradient =
        LinearGradient(
            colors: [Color.black.opacity(0.72),
                     Color.black.opacity(0)],
            startPoint: .top, endPoint: .bottom)

    var body: some View {
        HStack(spacing: 12) {
            WebChromeIconButton(
                systemName: "xmark", label: "关闭",
                action: onClose)
            WebChromeTitle(
                title: title, platform: platform)
            Spacer()
            WebChromeIconButton(
                systemName: "arrow.clockwise",
                label: "刷新", action: onRefresh)
            if hasApp {
                Button("官方App", action: onOpenApp)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Color.accentColor, in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(Self.gradient)
        .simultaneousGesture(
            TapGesture().onEnded { onTapBar() })
    }
}

struct WebErrorOverlay: View {
    let errorText: String
    let onRetry: () -> Void
    let onWait: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Text("播放页加载失败")
                .font(.headline)
                .foregroundStyle(Color.white)
            Text(errorText)
                .font(.footnote)
                .foregroundStyle(Color.white.opacity(0.6))
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                WebPillButton(
                    title: "重试", filled: true,
                    action: onRetry)
                WebPillButton(
                    title: "继续等待", filled: false,
                    action: onWait)
            }
        }
        .padding(24)
        .background(
            Color.black.opacity(0.82),
            in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 24)
    }
}

private struct WebPillButton: View {
    let title: String
    let filled: Bool
    let action: () -> Void
    var body: some View {
        Button(title, action: action)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
            .background(
                filled ? Color.accentColor
                    : Color.white.opacity(0.15),
                in: Capsule())
            .buttonStyle(.plain)
    }
}

struct WebToastView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Color.black.opacity(0.65),
                in: Capsule())
            .padding(.bottom, 36)
            .allowsHitTesting(false)
    }
}

/// 官方报错在场时的底部小出口（222）：25 秒
/// 没起播但页上有官方错误码/付费墙时，居中重试
/// 卡会把证据和登录入口一起盖住。降级成贴底一
/// 小条，页面原文整幅可见，重试/继续等待还在
struct WebErrorExitBar: View {
    let errorText: String
    let onRetry: () -> Void
    let onWait: () -> Void
    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(
                        Color.white.opacity(0.85))
                    .lineLimit(2)
                Spacer(minLength: 8)
                WebPillButton(
                    title: "重试", filled: true,
                    action: onRetry)
                WebPillButton(
                    title: "继续等待", filled: false,
                    action: onWait)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.82))
        }
    }
}
