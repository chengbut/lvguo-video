import SwiftUI
import UIKit

/// 内嵌网页无感播放页：全屏官方播放页（与登录共
/// 用模块持久化 cookie 库），自动播放、页面试图
/// 拉起官方 App 的深链一律拦下留在页内；顶部只
/// 留关闭/标题/刷新/官方 App 兜底，播放控件用
/// 官方页自己的（画质/选集/弹幕都在页内）
struct WebPlaybackView: View {
    let target: WebPlaybackTarget
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var errorText: String?
    @State private var reloadToken = 0
    /// nativeHints 时顶部栏自动隐藏（只剩视频
    /// 画面），点顶部唤出；无 hints/需重登常显
    @State private var showChrome = true
    @State private var chromeToken = 0
    @State private var toast: String?
    @State private var toastToken = 0
    /// 宿主播放控件（203 优酷快进等正常操作
    /// 没有）：官方控件被 hints 藏掉、截流切
    /// 不进原生时底栏驱动页内 video，暂停/
    /// 快进退/拖进度/倍速齐全；状态由进度
    /// 脚本回报，命令经 postMessage 到各 frame
    @State private var showControls = false
    @State private var controlsToken = 0
    @State private var webPos = 0.0
    @State private var webDur = 0.0
    @State private var webPaused = false
    @State private var webRate = 1.0
    @State private var scrubbing = false
    @State private var scrubFrac = 0.0
    @State private var controlToken = 0
    @State private var controlCommand = ""
    @State private var webPlaying = false
    @State private var lastSeekCommand = ""
    @State private var lastSeekAt = Date.distantPast
    /// 页内有官方报错/付费墙（222）：重试遮罩
    /// 降级底部小出口，不盖错误码和登录入口
    @State private var officialErrorVisible = false
    @State private var closeTracker =
        WebPlaybackCloseTracker()

    init(target: WebPlaybackTarget) {
        self.target = target
        // 有 hints/无边框的网页播放进页即只剩画面：
        // 顶栏初始就藏（顶部小把手可唤出关闭/刷新），
        // 不摆加载提示、不等开播才撤栏（178）
        _showChrome = State(initialValue:
            target.needsRelogin
                || (target.effectiveHints == nil
                    && !target.borderless))
    }

    private var autoHideChrome: Bool {
        // 需重登顶栏常显（181）：关闭/刷新/官方
        // App 出口不能藏，登录页也不是纯画面
        !target.needsRelogin
            && (target.effectiveHints != nil
                || target.borderless)
    }
    // 网页播放一律横屏：竖屏 16:9 只能是中间
    // 一条+上下大黑边，横屏才铺满；失效也一样
    private var wantsLandscape: Bool { autoHideChrome }

    private func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation(.easeInOut(duration: 0.2)) {
            toast = text
        }
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 2_200_000_000)
            if token == toastToken {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toast = nil
                }
            }
        }
    }

    private func scheduleChromeHide() {
        guard autoHideChrome else { return }
        chromeToken += 1
        let token = chromeToken
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 4_000_000_000)
            if token == chromeToken {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showChrome = false
                }
            }
        }
    }

    private func scheduleControlsHide() {
        controlsToken += 1
        let token = controlsToken
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 4_000_000_000)
            guard token == controlsToken else {
                return
            }
            // 暂停/拖动中不藏控件，用户正操作
            if webPaused || scrubbing {
                scheduleControlsHide()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    private func sendControl(_ command: String) {
        // 208 seek去重：同值500ms内只发一次，
        // toggle/rate连点不受影响
        if command.hasPrefix("seekFrac") {
            let now = Date()
            if command == lastSeekCommand,
               now.timeIntervalSince(lastSeekAt) < 0.5 {
                return
            }
            lastSeekCommand = command
            lastSeekAt = now
        }
        controlCommand = command
        controlToken += 1
        scheduleControlsHide()
    }


    private func requestOrientation(
        _ mask: UIInterfaceOrientationMask
    ) {
        let scenes: [UIWindowScene] =
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
        let scene: UIWindowScene? =
            scenes.first {
                $0.activationState == .foregroundActive
            } ?? scenes.first
        guard let scene else { return }
        scene.requestGeometryUpdate(
            UIWindowScene.GeometryPreferences.iOS(
                interfaceOrientations: mask)) { _ in }
    }

    private func handleControlState(
        _ pos: Double, _ dur: Double,
        _ paused: Bool, _ rate: Double
    ) {
        // 208 相等守卫：同值不写@State，
        // 断回报->重渲染->滑杆重投递回环
        let seekGrace = Date()
            .timeIntervalSince(lastSeekAt) < 0.6
        if !scrubbing, !seekGrace,
           abs(webPos - pos) >= 0.25 {
            webPos = pos
        }
        if dur > 0, abs(webDur - dur) >= 0.5 {
            let firstDur = webDur <= 0
            webDur = dur
            // 208 优酷底栏接通：时长晚到时
            // 整行再亮4秒，不等把手被发现
            if firstDur {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showControls = true
                }
                scheduleControlsHide()
            }
        }
        if webPaused != paused { webPaused = paused }
        if rate > 0, abs(webRate - rate) >= 0.01 {
            webRate = rate
        }
    }

    private func handlePlaying() {
        // 真开始播才撤转圈+藏顶栏，只剩画面；
        // 宿主底栏先亮 4 秒让用户知道快进/
        // 暂停在哪（203）
        loading = false
        errorText = nil
        webPlaying = true
        if autoHideChrome {
            withAnimation(.easeInOut(duration: 0.25)) {
                showChrome = false
            }
        }
        withAnimation(.easeInOut(duration: 0.25)) {
            showControls = true
        }
        scheduleControlsHide()
    }

    private func handleStalled() {
        // 卡住给出口（181）：唤出顶栏（关闭/
        // 刷新/官方 App）+ 轻提示，顶栏不自动
        // 藏，播起来 handlePlaying 会藏
        loading = false
        withAnimation(.easeInOut(duration: 0.25)) {
            showChrome = true
        }
        showToast("加载较慢，可刷新或打开官方 App")
    }


    private func makeWebView() -> WebPlaybackWebView {
        WebPlaybackWebView(
            target: target,
            reloadToken: reloadToken,
            controlToken: controlToken,
            controlCommand: controlCommand,
            onLoading: { loading = $0 },
            onError: { errorText = $0 },
            onControlState: handleControlState,
            onBlockedScheme: {},
            onFallback: {},
            onPlaying: handlePlaying,
            onStalled: handleStalled,
            onOfficialError: {
                officialErrorVisible = $0
            },
            closeTracker: closeTracker)
    }
    private func retry() {
        errorText = nil
        officialErrorVisible = false
        loading = true
        reloadToken += 1
    }
    private func refresh() {
        retry()
        scheduleChromeHide()
    }
    private func openApp() {
        guard let app = target.appURL else { return }
        scheduleChromeHide()
        Task { @MainActor in
            let opened: Bool =
                await UIApplication.shared.open(app)
            if !opened {
                showToast("未检测到官方 App，继续页内播放")
            }
        }
    }
    private func showBars() {
        withAnimation(.easeInOut(duration: 0.25)) {
            showChrome = true
            showControls = true
        }
        scheduleChromeHide()
        scheduleControlsHide()
    }
    private func showControlsBar() {
        withAnimation(.easeInOut(duration: 0.25)) {
            showControls = true
        }
        scheduleControlsHide()
    }
    private func onAppearAction() {
        if target.needsRelogin {
            showToast("登录已失效，画质受限，请在资源页重新登录")
        }
        UIApplication.shared.isIdleTimerDisabled = true
        scheduleChromeHide()
        if wantsLandscape {
            requestOrientation(.landscape)
        }
    }
    private func onDisappearAction() {
        UIApplication.shared.isIdleTimerDisabled = false
        if wantsLandscape {
            requestOrientation(.portrait)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack {
                makeWebView()
                if let errorText {
                    if officialErrorVisible {
                        WebErrorExitBar(
                            errorText: errorText,
                            onRetry: retry,
                            onWait: {
                                self.errorText = nil
                            })
                    } else {
                        WebErrorOverlay(
                            errorText: errorText,
                            onRetry: retry,
                            onWait: {
                                self.errorText = nil
                            })
                    }
                }
            }
            WebChromeOverlay(
                title: target.title,
                platform: target.platform,
                hasApp: target.appURL != nil,
                showChrome: showChrome,
                onClose: {
                    closeTracker.note("顶栏关闭")
                    dismiss()
                },
                onRefresh: refresh,
                onOpenApp: openApp,
                onShow: showBars,
                onTapBar: scheduleChromeHide)
            if webDur > 0 || webPlaying {
                WebControlsBar(
                    paused: $webPaused, pos: $webPos,
                    dur: $webDur, rate: $webRate,
                    scrubbing: $scrubbing,
                    scrubFrac: $scrubFrac,
                    show: $showControls,
                    onCommand: sendControl,
                    onShow: showControlsBar)
            }
        }
        .background(Color.black)
        .overlay(alignment: .bottom) {
            if let toast {
                WebToastView(text: toast)
            }
        }
        .coverSwipeBack(onDismiss: {
            closeTracker.note("边缘手势")
        })
        .onAppear(perform: onAppearAction)
        .onDisappear(perform: onDisappearAction)
    }
}
