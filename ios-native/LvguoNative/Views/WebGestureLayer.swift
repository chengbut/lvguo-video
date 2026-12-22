import SwiftUI
import UIKit

// MARK: - 网页播放手势层（223 G 路）
//
// 官方页网页播放补原生手势：双击快进退、横滑进度、
// 竖滑亮度/音量、长按倍速、锁屏、单击显隐控件。
// 手势口径逐项照原生 PlayerView.gestureSurface
// （三区双击、连点累加、拖动判向、长按序贯、单击
// 即时 toggle + 双击撤销第一拍），指示器同形态
// 玻璃胶囊；原生徽章是 PlayerView 的 private 方法、
// 抽不出来，这里同形小 struct 复刻。SystemVolumeView
// （隐藏 MPVolumeView 滑杆改系统音量）是 internal，
// 直接引用原生现成的。
//
// 命门是这层会挡官方页，所以纪律写死在接口里：
// 1. 只在 isMainFeature 为真时才渲染任何东西——
//    正片判定（起播 + 时长吻合 + 非试看）由挂载方
//    传入，本层不自己猜。广告/试看/付费墙/登录页/
//    报错页期间挂载方必须传 false，本层整层缺席、
//    官方页触摸原样直达；判定从真翻假时本层自动
//    复位（收倍速、清锁、退出网页操作模式）。
// 2. 网页操作逃生门：控件显示时右侧有「网页操作」
//    钮，点它整层手势面撤下，只留顶部中央一颗
//    小药丸（带倒计时），官方页的登录/选集/验证码/
//    画质全能点；点药丸手动切回，或 90 秒超时
//    自动切回并唤出控件。
// 3. 手势面不铺满：左缘留 28pt 给 coverSwipeBack
//    的边缘返回（系统窄区约 20pt），底部留安全区
//    + 8pt 给 Home 指示条，横屏指示条区域不吃手势。
//
// 本层不认识 lvguoCtl 字符串通道：seek/倍速/播停
// 全走类型化闭包，挂载方在闭包里映射到既有
// sendControl（seekBy/seekFrac/rate/toggle）并做
// 乐观位置更新。锁与网页操作模式收在一个 mode
// Binding 里，挂载方据它藏顶栏/底栏（锁后只剩
// 解锁钮、网页操作时把手不挡官方页）。

/// 手势层模式：正常手势 / 网页操作（逃生门，
/// 手势面撤下）/ 锁定（只剩解锁钮）。三者互斥，
/// 所以是一个枚举而不是两个 Bool
enum WebGestureMode: Equatable {
    case gestures
    case webInteraction
    case locked
}

struct WebGestureLayer: View {
    /// 正片判定（挂载方传入：起播 + 时长吻合 +
    /// 非试看，且无官方报错/付费墙/需重登）。
    /// 假 = 本层整层不渲染，官方页完全自由
    let isMainFeature: Bool
    /// 宿主侧已知位置/时长（秒，控件回报同源；
    /// 位置约 1 秒一跳，拖动以起手时刻快照为准）
    let position: Double
    let duration: Double
    let paused: Bool
    /// 当前倍速（长按倍速松手恢复到起手时的值，
    /// 不是写死 1.0——用户先选了 1.5 就回 1.5）
    let rate: Double
    /// 宿主控件是否显示（底栏口径）：单击显隐、
    /// 双击撤销第一拍、锁钮/逃生门钮显隐都看它
    let controlsVisible: Bool
    /// 二级面板开着（倍速面板等页内面板）：全屏
    /// 手势一律让行、锁钮/逃生门钮一并藏。原生
    /// secondaryPanel 守门同因——面板遮罩在上层
    /// 也挡不住 simultaneous 手势同时收到点按，
    /// 不守门点档位会顺带 toggle 控件/误播停
    let panelOpen: Bool
    @Binding var mode: WebGestureMode
    /// 相对 seek（双击 ±10，JS 侧按页内 currentTime
    /// 累加，连点不怕宿主位置回报滞后）
    let onSeekBy: (Double) -> Void
    /// 绝对 seek（横滑松手，目标秒数已钳到
    /// [0, duration]，挂载方换算 seekFrac）
    let onSeekTo: (Double) -> Void
    /// 中央双击播/停（原生同口径）
    let onTogglePlayPause: () -> Void
    /// 设倍速（长按开始/结束各一次；JS 的 wantRate
    /// 会钉住最后的值，结束那次绝不能漏）
    let onSetRate: (Double) -> Void
    /// 显隐控件（真 = 唤出并重新计时自动隐藏，
    /// 假 = 立即藏；控件区点按也走真，等于原生
    /// 的 noteControlsInteraction 续命）
    let onSetControlsVisible: (Bool) -> Void

    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.scenePhase) private var scenePhase

    // 手势状态（命名与原生 PlayerView 对齐）
    @State private var dragSeekTarget: Double?
    @State private var streakSeconds: Double = 0
    @State private var streakDirection: Double = 0
    @State private var streakWork: DispatchWorkItem?
    @State private var levelBadge:
        (icon: String, fraction: Double)?
    @State private var boostActive = false
    @State private var boostPressTracked = false
    @State private var boostEndedAt: Date?
    @State private var boostReturnRate: Double = 1
    @State private var lastDoubleTapAt: Date?
    @State private var controlsVisibleBeforeDoubleTap = false
    @State private var lockPeek = false
    @State private var hint: String?
    @State private var hintWork: DispatchWorkItem?
    @State private var webSecondsLeft = 0

    private enum DragKind: Equatable {
        case none
        case seek
        case level(brightness: Bool, start: Double)
        /// 竖滑但「滑动调节」设置关着：这次拖动
        /// 整段忽略，不许中途翻成横滑 seek（原生
        /// 有切集兜底、这里没有，钉死更可预期）
        case ignored
    }
    @State private var dragKind: DragKind = .none
    @State private var dragStartPosition: Double = 0

    /// 左缘留空（边缘返回约 20pt，留 28 宽裕些）
    private static let leadingGap: CGFloat = 28
    /// 网页操作模式超时（秒）：登录扫码/输验证码
    /// 要时间，给 90；药丸上实时倒计时，不搞突袭
    private static let webModeSeconds = 90

    var body: some View {
        Group {
            if isMainFeature {
                GeometryReader { proxy in
                    content(size: proxy.size)
                }
                .ignoresSafeArea()
            }
        }
        .onChange(of: isMainFeature) { _, main in
            // 正片判定翻假（进广告/付费墙/报错/换集
            // 重载）：倍速先还回去、锁和网页模式一并
            // 清，下次正片回来从干净的手势模式起
            if !main { teardown() }
        }
        .onChange(of: scenePhase) { _, phase in
            // 手势取消兜底（原生 resetGestureState
            // 同因）：退后台/来电横幅时 onEnded 可能
            // 不回调，倍速不许卡在 JS 的 wantRate 里
            if phase != .active { resetGestureState() }
        }
        .onDisappear { endBoost() }
        .task(id: mode) { await webModeCountdown() }
    }

    // MARK: 布局

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        let insets = windowSafeInsets
        ZStack {
            if mode != .webInteraction {
                gestureSurface(size: size, insets: insets)
            }
            badges(size: size, insets: insets)
            if mode == .gestures, controlsVisible, !panelOpen {
                lockButton(size: size, insets: insets)
                escapeButton(size: size, insets: insets)
            }
            if mode == .locked, lockPeek {
                lockButton(size: size, insets: insets)
                    // 锁定态锁钮淡入淡出（与原生
                    // 播放页 lockPeek 同口径）
                    .transition(.opacity)
            }
            if mode == .webInteraction {
                webModePill(size: size, insets: insets)
            }
            // 隐藏的系统音量视图（原生同款挂法）：
            // 没有它 SystemVolumeView.shared 是空的、
            // 竖滑音量改不动；1x1 近透明不吃手势
            SystemVolumeView()
                .allowsHitTesting(false)
                .frame(width: 1, height: 1)
                .opacity(0.02)
        }
        .frame(width: size.width, height: size.height)
    }

    /// 真实 window 安全区（照原生：GeometryReader
    /// 自带 ignoresSafeArea 后 proxy.safeAreaInsets
    /// 恒为 0，定位一律读 key window）
    private var windowSafeInsets: EdgeInsets {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first {
            $0.activationState == .foregroundActive
        } ?? scenes.first
        let ui = scene?.keyWindow?.safeAreaInsets ?? .zero
        return EdgeInsets(
            top: ui.top, leading: ui.left,
            bottom: ui.bottom, trailing: ui.right)
    }

    // MARK: 手势面

    private func gestureSurface(
        size: CGSize, insets: EdgeInsets
    ) -> some View {
        // 手势面内缩：左缘返回区 + 底部指示条区
        // 不在面内，触摸直接落到系统/页面；面内
        // 坐标加回偏移换算成全屏坐标再判区
        let origin = CGPoint(
            x: Self.leadingGap, y: 0)
        return Color.clear
            .contentShape(Rectangle())
            // 四个手势全 simultaneous（原生优化轮 ㉓
            // 的结论：独占双击会在仲裁里拖住/吞掉
            // 控件第一次点按）。但注意 simultaneous
            // 只管 SwiftUI 手势之间——本面盖在
            // WKWebView 上时，面内触摸不会再落到
            // 页面，这正是正片门控 + 逃生门存在
            // 的原因，别指望 simultaneous 放行网页
            .simultaneousGesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in
                        handleDoubleTap(
                            at: shifted(value.location, origin),
                            size: size, insets: insets)
                    })
            .simultaneousGesture(
                SpatialTapGesture(count: 1)
                    .onEnded { value in
                        handleSingleTap(
                            at: shifted(value.location, origin),
                            size: size, insets: insets)
                    })
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        handleDragChanged(
                            value, origin: origin,
                            size: size, insets: insets)
                    }
                    .onEnded { _ in handleDragEnded() })
            .simultaneousGesture(
                LongPressGesture(
                    minimumDuration: 0.45,
                    maximumDistance: 12)
                    .sequenced(before: DragGesture(
                        minimumDistance: 0,
                        coordinateSpace: .local))
                    .onChanged { value in
                        if case .second(_, let drag?) = value,
                           !boostPressTracked {
                            boostPressTracked = true
                            let point = shifted(
                                drag.startLocation, origin)
                            if boostZoneAllows(
                                at: point, size: size,
                                insets: insets) {
                                beginBoost()
                            }
                        }
                    }
                    .onEnded { _ in
                        boostPressTracked = false
                        endBoost()
                    })
            .padding(.leading, Self.leadingGap)
            .padding(.bottom, insets.bottom + 8)
    }

    private func shifted(
        _ point: CGPoint, _ origin: CGPoint
    ) -> CGPoint {
        CGPoint(
            x: point.x + origin.x,
            y: point.y + origin.y)
    }

    // MARK: 判区

    /// 控件区（顶栏/底栏/锁钮/逃生门钮）：手势面
    /// 与上层按钮同时收到点按时一律让按钮处理。
    /// 高度按 223 控件形态：顶栏安全区 + 64，
    /// 底栏玻璃胶囊（进度行 + 工具行）约 116
    /// + 底内边距，取 128 + 安全区底
    private func isControlsZone(
        _ location: CGPoint, size: CGSize,
        insets: EdgeInsets
    ) -> Bool {
        guard controlsVisible, mode == .gestures
        else { return false }
        if location.y < insets.top + 64 { return true }
        if location.y > size.height - insets.bottom - 128 {
            return true
        }
        return isLockZone(location, size: size, insets: insets)
            || isEscapeZone(
                location, size: size, insets: insets)
    }

    private func isLockZone(
        _ location: CGPoint, size: CGSize,
        insets: EdgeInsets
    ) -> Bool {
        location.x < insets.leading + 76
            && abs(location.y - size.height / 2) < 60
    }

    private func isEscapeZone(
        _ location: CGPoint, size: CGSize,
        insets: EdgeInsets
    ) -> Bool {
        location.x > size.width - insets.trailing - 150
            && abs(location.y - size.height / 2) < 60
    }

    /// 双击方向：-1 快退、+1 快进、nil 中央播/停。
    /// 网页页拿不到视频画幅（无 presentationSize），
    /// 原生三场景退化成按窗口方向分：横屏照原生
    /// 横版横屏（25/50/25、垂直 12%–88%），竖屏
    /// 照原生 generic（30/40/30）。网页播放有
    /// hints 时恒横屏，竖屏只是无边框缺失的兜底
    private func doubleTapSeekDirection(
        at location: CGPoint, size: CGSize
    ) -> Double? {
        guard size.width > 0, size.height > 0
        else { return nil }
        if size.width > size.height {
            guard location.y >= size.height * 0.12,
                  location.y <= size.height * 0.88
            else { return nil }
            if location.x < size.width * 0.25 { return -1 }
            if location.x > size.width * 0.75 { return 1 }
            return nil
        }
        if location.x < size.width * 0.3 { return -1 }
        if location.x > size.width * 0.7 { return 1 }
        return nil
    }

    /// 长按倍速区（原生设置口径：中央带/两侧条，
    /// 宽 = boostZoneWidth 占比；纵向横屏
    /// 20%–85%、竖屏 18%–82%，避顶/底栏）
    private func boostZoneAllows(
        at point: CGPoint, size: CGSize,
        insets: EdgeInsets
    ) -> Bool {
        guard size.width > 0, size.height > 0
        else { return false }
        if isControlsZone(point, size: size, insets: insets) {
            return false
        }
        if size.width > size.height {
            guard point.y >= size.height * 0.2,
                  point.y <= size.height * 0.85
            else { return false }
        } else {
            guard point.y >= size.height * 0.18,
                  point.y <= size.height * 0.82
            else { return false }
        }
        let fraction = CGFloat(
            min(max(settings.boostZoneWidth, 0.1), 0.8))
        if settings.boostZone == "sides" {
            return point.x <= size.width * fraction
                || point.x >= size.width * (1 - fraction)
        }
        let margin = size.width * (1 - fraction) / 2
        return point.x >= margin
            && point.x <= size.width - margin
    }

    // MARK: 点按

    private func handleSingleTap(
        at location: CGPoint, size: CGSize,
        insets: EdgeInsets
    ) {
        guard !panelOpen else { return }
        if boostActive { return }
        if let boostEndedAt,
           Date().timeIntervalSince(boostEndedAt) < 0.3 {
            return
        }
        if mode == .locked {
            // 解锁钮在场时它那块让按钮独占：面与
            // 按钮同时收到的话，这里再 toggle 一次
            // peek 会和解锁打架（顺序不定）
            if lockPeek,
               isLockZone(location, size: size, insets: insets) {
                return
            }
            let now = Date()
            if let lastDoubleTapAt,
               now.timeIntervalSince(lastDoubleTapAt) < 0.25 {
                return
            }
            withAnimation(GlassAnim.fade) {
                lockPeek.toggle()
            }
            if lockPeek { showHint("已锁定，点击锁图标解锁") }
            return
        }
        if isControlsZone(location, size: size, insets: insets) {
            onSetControlsVisible(true)
            return
        }
        let now = Date()
        // 双击已先行处理：本拍是它的第二拍，跳过
        // （原生修复轮 17，窗口 0.25 秒）
        if let lastDoubleTapAt,
           now.timeIntervalSince(lastDoubleTapAt) < 0.25 {
            return
        }
        // 单击即时 toggle、不猜双击第二拍；toggle
        // 前记下显隐，供双击确认后撤销第一拍
        controlsVisibleBeforeDoubleTap = controlsVisible
        onSetControlsVisible(!controlsVisible)
    }

    private func handleDoubleTap(
        at location: CGPoint, size: CGSize,
        insets: EdgeInsets
    ) {
        guard !panelOpen, !boostActive else { return }
        lastDoubleTapAt = Date()
        guard mode == .gestures else { return }
        if isControlsZone(location, size: size, insets: insets) {
            onSetControlsVisible(true)
            return
        }
        // 显隐恢复（原生修复轮 17）：双击已被识别器
        // 确认，第一拍单击的 toggle 在这里撤销
        if controlsVisibleBeforeDoubleTap != controlsVisible {
            onSetControlsVisible(
                controlsVisibleBeforeDoubleTap)
        }
        if settings.doubleTapSeek,
           let direction = doubleTapSeekDirection(
               at: location, size: size) {
            Haptics.tap()
            if streakDirection != direction {
                streakSeconds = 0
                streakDirection = direction
            }
            streakSeconds += 10
            // 立即相对 seek 不攒批：JS 按页内
            // currentTime 累加，连点三下就是 30 秒，
            // 宿主位置 1 秒一跳的滞后不进算式。
            // 气泡显示本轮累计，0.7 秒无新点清零
            // （原生同口径：换向清零重计）
            onSeekBy(direction * 10)
            scheduleStreakClear()
        } else {
            Haptics.tap()
            onTogglePlayPause()
            onSetControlsVisible(true)
        }
    }

    private func scheduleStreakClear() {
        streakWork?.cancel()
        let work = DispatchWorkItem {
            streakSeconds = 0
            streakDirection = 0
        }
        streakWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.7, execute: work)
    }

    // MARK: 拖动

    private func handleDragChanged(
        _ value: DragGesture.Value, origin: CGPoint,
        size: CGSize, insets: EdgeInsets
    ) {
        guard mode == .gestures, !panelOpen else { return }
        if dragKind == .none {
            let start = shifted(value.startLocation, origin)
            // 拖动起手在底栏/顶栏：进度滑杆在上层，
            // 但 simultaneous 拖动可能同时收到——
            // 原生没排除（滑杆实测能赢），网页页
            // 底栏是系统 Slider、保险起见整段让行，
            // 代价只是贴着底栏起手的横滑不 seek
            if controlsVisible,
               start.y > size.height - insets.bottom - 128
                   || start.y < insets.top + 64 {
                dragKind = .ignored
                return
            }
            let horizontal =
                abs(value.translation.width)
                    > abs(value.translation.height)
            if horizontal {
                dragKind = .seek
                dragStartPosition = position
            } else if settings.swipeLevels {
                // 网页页没有竖滑切集（官方页换集走
                // 逃生门），原生横屏中间切集带不搬：
                // 左半亮度、右半音量，整屏好摸
                let brightness = start.x < size.width / 2
                dragKind = .level(
                    brightness: brightness,
                    start: brightness
                        ? Double(UIScreen.main.brightness)
                        : Double(
                            SystemVolumeView.currentVolume))
            } else {
                dragKind = .ignored
                return
            }
            // 手指真拖动了就不再是原地长按
            if boostActive {
                boostPressTracked = false
                endBoost()
            }
        }
        switch dragKind {
        case .seek:
            // 全宽横滑 = min(时长, 120) 秒、0.5 秒
            // 量化（原生同参）；只更新预览气泡，
            // 松手才发 seek——页内 seek 一次要重新
            // 缓冲，拖动中连发会把播放器打卡
            let span = min(duration, 120)
            guard duration > 0, span > 0,
                  size.width > 0 else { return }
            let delta =
                Double(value.translation.width / size.width)
                    * span
            let raw = min(
                max(0, dragStartPosition + delta), duration)
            dragSeekTarget = (raw * 2).rounded() / 2
        case .level(let brightness, let start):
            guard size.height > 0 else { return }
            let fraction = min(max(
                0,
                start - Double(
                    value.translation.height / size.height)),
                1)
            if brightness {
                UIScreen.main.brightness = CGFloat(fraction)
                levelBadge = ("sun.max.fill", fraction)
            } else {
                SystemVolumeView.setVolume(Float(fraction))
                levelBadge = (
                    fraction == 0
                        ? "speaker.slash.fill"
                        : "speaker.wave.2.fill",
                    fraction)
            }
        case .none, .ignored:
            break
        }
    }

    private func handleDragEnded() {
        let kind = dragKind
        let target = dragSeekTarget
        dragKind = .none
        dragSeekTarget = nil
        levelBadge = nil
        guard mode == .gestures else { return }
        if kind == .seek, let target {
            onSeekTo(target)
        }
        // 真拖过（seek/亮度/音量）松手唤控件，
        // 原生同行为；被忽略的拖动不惊动控件
        if kind != .none, kind != .ignored {
            onSetControlsVisible(true)
        }
    }

    // MARK: 长按倍速

    private func beginBoost() {
        guard settings.longPressBoostEnabled,
              mode == .gestures, !panelOpen,
              !paused else { return }
        boostActive = true
        boostReturnRate = rate > 0 ? rate : 1
        Haptics.selection()
        onSetRate(settings.boostSpeed)
        onSetControlsVisible(true)
    }

    private func endBoost() {
        guard boostActive else { return }
        boostActive = false
        boostEndedAt = Date()
        // 必须显式还倍速：JS 的 wantRate 钉住最后
        // 的 rate 命令、每跳回报还重申，不还就
        // 一直 2 倍速播下去
        onSetRate(boostReturnRate)
    }

    private func resetGestureState() {
        boostPressTracked = false
        endBoost()
        dragKind = .none
        dragSeekTarget = nil
        levelBadge = nil
        streakWork?.cancel()
        streakSeconds = 0
        streakDirection = 0
    }

    private func teardown() {
        resetGestureState()
        lockPeek = false
        hintWork?.cancel()
        hint = nil
        if mode != .gestures { mode = .gestures }
    }

    // MARK: 锁与逃生门

    private func setLocked(_ value: Bool) {
        // 上锁/解锁动画与控件显隐同基线：锁钮
        // 图标替换、peek 收起跟这段走
        withAnimation(GlassAnim.fade) {
            lockPeek = false
            mode = value ? .locked : .gestures
        }
        if value {
            onSetControlsVisible(false)
            showHint("已锁定，点屏幕显示锁图标")
        } else {
            showHint("已解锁")
            onSetControlsVisible(true)
        }
    }

    private func enterWebMode() {
        resetGestureState()
        mode = .webInteraction
        // 宿主顶/底栏由挂载方按 mode 藏；这里
        // 顺手把显隐置假，超时切回时再唤出，
        // 不让旧的自动隐藏计时在切回瞬间到期
        onSetControlsVisible(false)
        Haptics.selection()
    }

    private func exitWebMode() {
        guard mode == .webInteraction else { return }
        mode = .gestures
        onSetControlsVisible(true)
        showHint("已恢复手势")
    }

    private func webModeCountdown() async {
        guard mode == .webInteraction else { return }
        webSecondsLeft = Self.webModeSeconds
        while webSecondsLeft > 0 {
            try? await Task.sleep(
                nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            webSecondsLeft -= 1
        }
        // 超时自动切回（手动切回走药丸，task 随
        // mode 变化被取消、不会走到这里）
        exitWebMode()
    }

    private func showHint(_ text: String) {
        hint = text
        hintWork?.cancel()
        let work = DispatchWorkItem { hint = nil }
        hintWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 1.6, execute: work)
    }

    // MARK: 按钮与指示器

    /// 锁钮：左侧居中（原生横屏同位；网页页恒
    /// 横屏为主，竖屏兜底也不搬原生竖屏右上角，
    /// 位置可预期优先）。锁定时它就是解锁钮
    private func lockButton(
        size: CGSize, insets: EdgeInsets
    ) -> some View {
        Button {
            setLocked(mode != .locked)
        } label: {
            Image(systemName: mode == .locked
                ? "lock.fill" : "lock.open")
                .contentTransition(
                    .symbolEffect(.replace))
                .font(.headline)
                .foregroundStyle(Color.white)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassEffect(.clear.interactive(), in: Circle())
        }
        .buttonStyle(WebPressButtonStyle())
        .accessibilityLabel(
            mode == .locked ? "解锁" : "锁定屏幕")
        .position(
            x: insets.leading + 32,
            y: size.height / 2)
    }

    /// 逃生门钮：右侧居中带字胶囊——这是救命钮，
    /// 不用纯图标让人猜。只在控件显示时在场，
    /// 单击唤控件就能看见它
    private func escapeButton(
        size: CGSize, insets: EdgeInsets
    ) -> some View {
        Button {
            enterWebMode()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "hand.tap")
                Text("网页操作")
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .contentShape(Capsule())
            .glassEffect(.clear.interactive(), in: Capsule())
        }
        .buttonStyle(WebPressButtonStyle())
        .accessibilityLabel(
            "网页操作模式，暂时撤下手势点官方页面")
        .position(
            x: size.width - insets.trailing - 66,
            y: size.height / 2)
    }

    /// 网页操作中的唯一宿主元素：顶部中央小药丸。
    /// 官方页标题在左上、登录在右上、播放控件在
    /// 底部、选集面板多在右侧，顶部中央最不挡事；
    /// 药丸带倒计时，点它立即恢复手势
    private func webModePill(
        size: CGSize, insets: EdgeInsets
    ) -> some View {
        Button {
            exitWebMode()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "hand.tap")
                Text("网页操作中 · \(webSecondsLeft) 秒后恢复手势")
                    .monospacedDigit()
                Image(systemName: "xmark.circle.fill")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .contentShape(Capsule())
            .background(
                Color.black.opacity(0.65), in: Capsule())
        }
        .buttonStyle(WebPressButtonStyle())
        .accessibilityLabel("退出网页操作，恢复手势")
        .position(
            x: size.width / 2,
            y: insets.top + 27)
    }

    /// 指示器（原生 badges 同布局同优先级）：
    /// 顶部倍速/提示，中央连点秒数 > 横滑预览 >
    /// 亮度音量。整层不吃手势
    private func badges(
        size: CGSize, insets: EdgeInsets
    ) -> some View {
        // 顶部徽章边距照原生：竖屏安全区顶 + 76，
        // 横屏 64
        let topPad: CGFloat =
            size.height > size.width ? insets.top + 76 : 64
        return VStack {
            if boostActive {
                WebGestureBadge(text: "倍速播放中")
                    .padding(.top, topPad)
            } else if let hint {
                WebGestureBadge(text: hint)
                    .padding(.top, topPad)
            }
            Spacer()
            if streakSeconds > 0 {
                WebGestureBadge(text: streakDirection > 0
                    ? "快进 \(Int(streakSeconds)) 秒"
                    : "快退 \(Int(streakSeconds)) 秒")
            } else if let target = dragSeekTarget {
                WebGestureBadge(
                    text: "\(clockText(target)) / "
                        + clockText(duration))
            } else if let levelBadge {
                WebGestureLevelBadge(
                    icon: levelBadge.icon,
                    fraction: levelBadge.fraction)
            }
            Spacer()
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

/// 玻璃胶囊指示器（原生 badgeCapsule 同形态：
/// subheadline medium、横 14 纵 8、clear 玻璃）
private struct WebGestureBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.clear, in: Capsule())
    }
}

/// 亮度/音量条（原生同形态：图标 + 120pt 白条）
private struct WebGestureLevelBadge: View {
    let icon: String
    let fraction: Double
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
            ProgressView(value: fraction)
                .frame(width: 120)
                .tint(Color.white)
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.clear, in: Capsule())
    }
}
