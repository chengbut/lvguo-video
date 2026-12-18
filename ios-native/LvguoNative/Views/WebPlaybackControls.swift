import SwiftUI

// 206 彻底拆：独立 struct 类型边界，防 type-check 超时
struct WebControlsBar: View {
    @Binding var paused: Bool
    @Binding var pos: Double
    @Binding var dur: Double
    @Binding var rate: Double
    @Binding var scrubbing: Bool
    @Binding var scrubFrac: Double
    @Binding var show: Bool
    let onCommand: (String) -> Void
    let onShow: () -> Void

    var body: some View {
        VStack {
            Spacer()
            if show {
                WebControlsRow(
                    paused: $paused, pos: $pos,
                    dur: $dur, rate: $rate,
                    scrubbing: $scrubbing,
                    scrubFrac: $scrubFrac,
                    onCommand: onCommand)
            } else {
                WebControlsHandle(onShow: onShow)
            }
        }
    }
}

private struct WebControlsHandle: View {
    let onShow: () -> Void
    var body: some View {
        Button(action: onShow) {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 44, height: 5)
                .frame(width: 220, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("显示播放控件")
    }
}

private struct WebIconButton: View {
    let systemName: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 20))
                .foregroundStyle(Color.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct WebTimeLabel: View {
    let seconds: Double
    var body: some View {
        Text(WebControlsRow.format(seconds))
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color.white)
    }
}

private struct WebScrubSlider: View {
    @Binding var pos: Double
    @Binding var dur: Double
    @Binding var scrubbing: Bool
    @Binding var scrubFrac: Double
    let onCommand: (String) -> Void

    private var fraction: Double {
        if scrubbing { return scrubFrac }
        guard dur > 0 else { return 0 }
        return min(1.0, max(0.0, pos / dur))
    }
    private var binding: Binding<Double> {
        Binding<Double>(
            get: { fraction },
            set: { scrubFrac = $0 })
    }
    var body: some View {
        Slider(value: binding, in: 0...1) { editing in
            if editing {
                // 208 防重入：重渲染重投递不重置
                guard !scrubbing else { return }
                let frac: Double = fraction
                scrubbing = true
                scrubFrac = frac
            } else {
                // 208 seek风暴根治：松手幂等，
                // 伪投递 editing=false 直接丢；
                // pos先与JS钳位对齐再发命令，
                // 最后切值源，滑杆不被顶回
                guard scrubbing else { return }
                let f: Double = scrubFrac
                pos = min(f * dur, max(0, dur - 0.5))
                onCommand("seekFrac:\(f)")
                scrubbing = false
            }
        }
        .tint(Color.white)
    }
}

private struct WebRateButton: View {
    @Binding var rate: Double
    let onCommand: (String) -> Void
    private var label: String {
        if rate == 1 { return "倍速" }
        return String(format: "%.2gx", rate)
    }
    private func cycle() {
        let rates: [Double] = [1.0, 1.25, 1.5, 2.0, 0.5]
        let idx: Int = rates.firstIndex(
            where: { abs($0 - rate) < 0.01 }) ?? 0
        let next: Double = rates[(idx + 1) % rates.count]
        rate = next
        onCommand("rate:\(next)")
    }
    var body: some View {
        Button(action: cycle) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.white)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("倍速")
    }
}

private struct WebControlsRow: View {
    @Binding var paused: Bool
    @Binding var pos: Double
    @Binding var dur: Double
    @Binding var rate: Double
    @Binding var scrubbing: Bool
    @Binding var scrubFrac: Double
    let onCommand: (String) -> Void

    static func format(_ seconds: Double) -> String {
        let total: Int = max(0, Int(seconds.rounded()))
        if total >= 3600 {
            return String(
                format: "%d:%02d:%02d",
                total / 3600, (total % 3600) / 60,
                total % 60)
        }
        return String(
            format: "%d:%02d", total / 60, total % 60)
    }
    private var currentSeconds: Double {
        scrubbing ? scrubFrac * dur : pos
    }
    private var playIcon: String {
        paused ? "play.fill" : "pause.fill"
    }
    private var playLabel: String {
        paused ? "播放" : "暂停"
    }
    private static let gradient: LinearGradient =
        LinearGradient(
            colors: [Color.black.opacity(0),
                     Color.black.opacity(0.72)],
            startPoint: .top, endPoint: .bottom)

    var body: some View {
        HStack(spacing: 14) {
            WebIconButton(
                systemName: playIcon, label: playLabel
            ) {
                paused.toggle()
                onCommand("toggle")
            }
            WebIconButton(
                systemName: "gobackward.15",
                label: "快退15秒"
            ) {
                pos = max(0, pos - 15)
                onCommand("seekBy:-15")
            }
            WebIconButton(
                systemName: "goforward.15",
                label: "快进15秒"
            ) {
                pos = min(dur, pos + 15)
                onCommand("seekBy:15")
            }
            WebTimeLabel(seconds: currentSeconds)
            WebScrubSlider(
                pos: $pos, dur: $dur,
                scrubbing: $scrubbing,
                scrubFrac: $scrubFrac,
                onCommand: onCommand)
            WebTimeLabel(seconds: dur)
            WebRateButton(
                rate: $rate, onCommand: onCommand)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 10)
        .background(Self.gradient)
    }
}
