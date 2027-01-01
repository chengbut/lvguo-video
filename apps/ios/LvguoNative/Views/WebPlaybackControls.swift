import SwiftUI

/// 网页控件时间文案：与原生 clockText 同形
/// （超一小时出时分秒），胶囊/气泡/续播提示共用
func webTimeText(_ seconds: Double) -> String {
    let total: Int = max(0, Int(seconds.rounded()))
    if total >= 3600 {
        return String(
            format: "%d:%02d:%02d",
            total / 3600, (total % 3600) / 60, total % 60)
    }
    return String(
        format: "%d:%02d", total / 60, total % 60)
}

// 206 彻底拆：独立 struct 类型边界，防 type-check 超时
// 223 控件升级：形态看齐原生 PlayerPage 横屏胶囊
// （进度行独占一行 + 工具行，一个玻璃胶囊），
// 选集面板与倍速档位直接复用原生的
// EpisodeGridSheet / PlayerPage.speedOptions；
// 滑杆、二级面板在原生里是绑着 engine/
// session 的 private 计算属性，硬抽要动六千行
// PlayerView 且有 type-check 超时前科，这里按
// 同形态复刻小 struct，不碰原生短剧长剧
struct WebControlsBar: View {
    @Binding var paused: Bool
    @Binding var pos: Double
    @Binding var dur: Double
    @Binding var rate: Double
    @Binding var scrubbing: Bool
    @Binding var scrubFrac: Double
    @Binding var show: Bool
    /// 集表状态（223）：hasEpisodes 为假时上下集/
    /// 选集钮一概不出，不摆点了没反应的钮
    let hasEpisodes: Bool
    let canPrevious: Bool
    let canNext: Bool
    let switching: Bool
    /// 画质探针实测 videoHeight（只读显示）：
    /// 官方菜单存不存在没证明前不摆画质钮
    let videoHeight: Int
    let onCommand: (String) -> Void
    let onShow: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onEpisodes: () -> Void
    let onSpeed: () -> Void

    var body: some View {
        VStack {
            Spacer()
            if show {
                GeometryReader { proxy in
                    // 窄屏（竖屏无 hints/需重登）收掉
                    // ±15 秒钮防工具行溢出，横屏正
                    // 常全出；宽度先落本地量防复合
                    // 表达式进实参（CI 超时同形状）
                    let wide: Bool = proxy.size.width > 560
                    VStack {
                        Spacer()
                        WebControlsCapsule(
                            paused: $paused, pos: $pos,
                            dur: $dur, rate: $rate,
                            scrubbing: $scrubbing,
                            scrubFrac: $scrubFrac,
                            wide: wide,
                            hasEpisodes: hasEpisodes,
                            canPrevious: canPrevious,
                            canNext: canNext,
                            switching: switching,
                            videoHeight: videoHeight,
                            onCommand: onCommand,
                            onPrevious: onPrevious,
                            onNext: onNext,
                            onEpisodes: onEpisodes,
                            onSpeed: onSpeed)
                    }
                }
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

/// 底部胶囊本体（223，看齐原生 bottomControls）：
/// 进度条独占一行，工具行左 = 上下集/播放/±15/
/// 时间，竖线分开，右 = 画质只读档位/倍速/选集
private struct WebControlsCapsule: View {
    @Binding var paused: Bool
    @Binding var pos: Double
    @Binding var dur: Double
    @Binding var rate: Double
    @Binding var scrubbing: Bool
    @Binding var scrubFrac: Double
    let wide: Bool
    let hasEpisodes: Bool
    let canPrevious: Bool
    let canNext: Bool
    let switching: Bool
    let videoHeight: Int
    let onCommand: (String) -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onEpisodes: () -> Void
    let onSpeed: () -> Void

    static func format(_ seconds: Double) -> String {
        webTimeText(seconds)
    }
    private var currentSeconds: Double {
        scrubbing ? scrubFrac * dur : pos
    }
    private var timeText: String {
        Self.format(currentSeconds)
            + " / " + Self.format(dur)
    }
    private var playIcon: String {
        paused ? "play.fill" : "pause.fill"
    }
    private var playLabel: String {
        paused ? "播放" : "暂停"
    }

    var body: some View {
        VStack(spacing: 2) {
            WebScrubRow(
                pos: $pos, dur: $dur,
                scrubbing: $scrubbing,
                scrubFrac: $scrubFrac,
                onCommand: onCommand)
            HStack(spacing: 4) {
                if hasEpisodes {
                    WebIconButton(
                        systemName: "backward.end.fill",
                        label: "上一集",
                        enabled: canPrevious
                            && !switching,
                        action: onPrevious)
                }
                Button {
                    Haptics.tap()
                    paused.toggle()
                    onCommand("toggle")
                } label: {
                    Image(systemName: playIcon)
                        .font(.system(size: 30))
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WebPressButtonStyle())
                .accessibilityLabel(playLabel)
                if hasEpisodes {
                    WebIconButton(
                        systemName: "forward.end.fill",
                        label: "下一集",
                        enabled: canNext && !switching,
                        action: onNext)
                }
                if wide {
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
                }
                Text(timeText)
                    .font(
                        .system(size: 13)
                            .monospacedDigit())
                    .foregroundStyle(
                        Color.white.opacity(0.86))
                    .padding(.leading, 8)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Rectangle()
                    .fill(Color.white.opacity(0.25))
                    .frame(width: 1, height: 24)
                    .padding(.horizontal, 4)
                if videoHeight >= 240 {
                    // 只读档位：探针实测高度，不是
                    // 可点钮（菜单没证明不摆假钮）
                    Text("\(videoHeight)P")
                        .font(
                            .subheadline
                                .weight(.medium))
                        .foregroundStyle(
                            Color.white.opacity(0.75))
                        .frame(minWidth: 44, minHeight: 48)
                        .accessibilityLabel(
                            "当前画质 \(videoHeight)P")
                }
                Button(action: onSpeed) {
                    Text(speedLabel(rate))
                        .font(.subheadline.weight(.bold))
                        .frame(minWidth: 44, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WebPressButtonStyle())
                .accessibilityLabel("倍速")
                if hasEpisodes {
                    WebIconButton(
                        systemName: "list.number",
                        label: "选集",
                        enabled: !switching,
                        action: onEpisodes)
                }
            }
            .foregroundStyle(Color.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .glassEffect(
            .clear,
            in: RoundedRectangle(cornerRadius: 24))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}

private struct WebIconButton: View {
    let systemName: String
    let label: String
    var enabled: Bool = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18))
                .foregroundStyle(Color.white)
                .frame(width: 44, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(WebPressButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/// 按压反馈（复刻原生 PlayerPressButtonStyle，
/// 原生那份是 private）：按下缩 0.9 + 淡 0.75，
/// 禁用降 0.35 一眼可辨不可点
struct WebPressButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(
        configuration: Configuration
    ) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(
                isEnabled && configuration.isPressed
                    ? 0.9 : 1)
            .opacity(
                isEnabled
                    ? (configuration.isPressed
                       ? 0.75 : 1)
                    : 0.35)
            .animation(
                .easeInOut(duration: 0.15),
                value: configuration.isPressed)
    }
}

/// 进度行（223 独占一行）：拖动口径照原生——
/// 拖动中只写本地 scrubFrac（滑块、时间标签、
/// 居中气泡跟手），松手才发一次 seekFrac；轨道
/// 轻点按落点比例跳（系统 Slider 点轨道不跳转，
/// 原生同口径补的 SpatialTapGesture）。官方源分段
/// 时 pos/dur 本就是本段口径，这里不换算
private struct WebScrubRow: View {
    @Binding var pos: Double
    @Binding var dur: Double
    @Binding var scrubbing: Bool
    @Binding var scrubFrac: Double
    let onCommand: (String) -> Void
    @EnvironmentObject private var appearance:
        AppearanceStore
    /// 本轮拖动滑块真动过：轨道轻点时 Slider 也
    /// 投递 editing 起止，没动过就不许松手 seek
    /// 回旧位置，把轻点跳转顶掉（原生靠
    /// scrubValue 为 nil 判，这里显式记账）
    @State private var scrubMoved = false
    @State private var trackWidth: CGFloat = 0

    private var fraction: Double {
        if scrubbing { return scrubFrac }
        guard dur > 0 else { return 0 }
        return min(1.0, max(0.0, pos / dur))
    }
    private var binding: Binding<Double> {
        Binding<Double>(
            get: { fraction },
            set: { value in
                if abs(value - scrubFrac) > 0.0005 {
                    scrubMoved = true
                }
                scrubFrac = value
            })
    }
    private func seek(toFrac f: Double) {
        // pos 先与 JS 钳位对齐再发命令（208），
        // 滑杆不被旧回报顶回
        pos = min(f * dur, max(0, dur - 0.5))
        onCommand("seekFrac:\(f)")
    }

    var body: some View {
        ZStack(alignment: .leading) {
            GeometryReader { geometry in
                Color.clear
                    .allowsHitTesting(false)
                    .onAppear {
                        trackWidth = geometry.size.width
                    }
                    .onChange(
                        of: geometry.size.width
                    ) { _, width in
                        trackWidth = width
                    }
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: 4)
                    .position(
                        x: geometry.size.width / 2,
                        y: 22)
            }
            .frame(height: 44)
            Slider(value: binding, in: 0...1) { editing in
                if editing {
                    // 208 防重入：重渲染重投递不重置
                    guard !scrubbing else { return }
                    let frac: Double = fraction
                    scrubbing = true
                    scrubMoved = false
                    scrubFrac = frac
                } else {
                    // 208 seek 风暴根治：松手幂等，
                    // 伪投递 editing=false 直接丢；
                    // 223 没拖动过（轨道轻点）不发
                    guard scrubbing else { return }
                    let f: Double = scrubFrac
                    let moved: Bool = scrubMoved
                    scrubbing = false
                    scrubMoved = false
                    if moved { seek(toFrac: f) }
                }
            }
            .tint(appearance.themeColor.seed)
            .frame(height: 44)
            .disabled(dur <= 0)
            .opacity(dur <= 0 ? 0.35 : 1)
        }
        .frame(height: 44)
        .simultaneousGesture(
            SpatialTapGesture().onEnded { value in
                guard dur > 0, trackWidth > 0,
                      !scrubMoved else { return }
                // thumb 中心行程内缩约 14pt（原生
                // 同参），落点与当前差不足 1.5 秒
                // 不重 seek 同一位置白转缓冲
                let travel: CGFloat =
                    max(trackWidth - 28, 1)
                let frac: Double = Double(min(
                    max(0, (value.location.x - 14)
                        / travel), 1))
                guard abs(frac * dur - pos) >= 1.5
                else { return }
                seek(toFrac: frac)
            })
    }
}

/// 拖动预览气泡（223，复刻原生 badgeCapsule）：
/// 「目标 / 总时长」居中玻璃胶囊，不挡触摸
struct WebScrubBubble: View {
    let target: Double
    let dur: Double
    var body: some View {
        Text(WebControlsCapsule.format(target)
             + " / " + WebControlsCapsule.format(dur))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.clear, in: Capsule())
            .allowsHitTesting(false)
    }
}

/// 倍速面板（223 代替循环点，复刻原生二级面板
/// 形态）：档位直接用 PlayerPage.speedOptions、
/// 标签用原生 speedLabel，遮罩拦截点按不漏给
/// 页面，点选立即执行并关闭。命令仍走现有
/// lvguoCtl rate 通道（JS 记 wantRate 每跳重申，
/// 官方播放器重置倍速也压得住）
struct WebSpeedPanel: View {
    let rate: Double
    let onSelect: (Double) -> Void
    let onClose: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let portrait: Bool =
                proxy.size.height > proxy.size.width
            let rowsMax: CGFloat = portrait
                ? 52 * 6 : 52 * 3
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onClose() }
                VStack(spacing: 0) {
                    Text("倍速")
                        .font(.headline)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: 48)
                    Divider()
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(
                                Array(
                                    PlayerPage
                                        .speedOptions
                                        .reversed()),
                                id: \.self
                            ) { speed in
                                WebSpeedRow(
                                    speed: speed,
                                    selected:
                                        abs(speed - rate)
                                            < 0.01
                                ) {
                                    onSelect(speed)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: rowsMax)
                }
                .frame(maxWidth: 380)
                .glassEffect(
                    .regular,
                    in: RoundedRectangle(
                        cornerRadius: 24))
                .padding(.horizontal, 16)
                // 贴底栏胶囊上方（胶囊约 116 高），
                // 不被底栏遮挡，同原生 134 口径
                .padding(
                    .bottom, portrait ? 160 : 128)
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: .bottom)
            }
            .foregroundStyle(Color.white)
        }
    }
}

private struct WebSpeedRow: View {
    let speed: Double
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(speedLabel(speed))
                    .font(.body.weight(
                        selected ? .semibold : .regular))
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
