import SwiftUI
import UIKit

/// 内嵌网页无感播放页：全屏官方播放页（与登录共
/// 用模块持久化 cookie 库），自动播放、页面试图
/// 拉起官方 App 的深链一律拦下留在页内；顶部只
/// 留关闭/标题/刷新/官方 App 兜底。223 起宿主
/// 控件看齐原生：顶底玻璃胶囊、进度独占一行加
/// 拖动气泡、倍速面板、选集/上下集/自动连播、
/// 续播跳转、防误触锁加方向钉死；画质只有探针
/// 实测高度只读显示，官方菜单没证明不摆假钮
///
/// G 路手势层已挂上（223 缝合）：WebGestureLayer
/// 在 body 里 WebView 之后、错误遮罩之前，永远
/// 挂着但只在 isMainFeature 为真时渲染——不靠
/// 条件挂载，正片翻假时它自己的 onChange 才
/// 有机会收倍速、清锁、退网页操作模式。锁只
/// 留一套：WebGestureMode 管界面互斥（手势/
/// 网页操作/锁定，锁钮和解锁钮都在手势层），
/// 本视图 setLocked(_:) 只在 mode 变化时同步
/// 方向钉死/恢复与关面板，F 路原先自带的锁钮
/// 层已撤。命令一律走 sendControl(_:)（seek
/// 去重、userSeeked 记账、自动隐藏计时都在
/// 那里），显隐走 showBars()/hideBars()，长按
/// 倍速不写 settings.speed（那是面板的记忆档）
struct WebPlaybackView: View {
    /// 当前集 target（223 改 @State）：选集/上下
    /// 集/自动连播换 target 并按 id 重建 WebView，
    /// cookie 库按 moduleId 共用不变，旧集拆除时
    /// 照常补报最后进度
    @State private var target: WebPlaybackTarget
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings:
        SettingsStore
    @State private var loading = true
    /// 起播/切线慢提示（243 通用转圈处理）：旧版
    /// loading 是死状态从不渲染，起播前/切线中
    /// 宿主零指示、要等 16 秒看守才有 toast。
    /// loading 持续满 4 秒才亮底部小胶囊（不盖
    /// 官方页、不吃手势），播起来/报错即撤
    @State private var loadingHintVisible = false
    @State private var loadingHintToken = 0
    @State private var errorText: String?
    @State private var reloadToken = 0
    /// nativeHints 时顶部栏自动隐藏（只剩视频
    /// 画面），点顶部唤出；无 hints/需重登常显
    @State private var showChrome = true
    @State private var chromeToken = 0
    @State private var toast: String?
    @State private var toastToken = 0
    /// 宿主播放控件（203 官方源快进等正常操作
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
    /// 223 控件升级状态：倍速面板/选集/切集
    /// 在途/防误触锁/探针画质/正片与分段判定
    /// （协调器判完回报，手势层也吃这几份）/
    /// 本集最远位置（ended 位置被官方重置时
    /// 仍分得清真集尾）/续播与初始倍速账本
    @State private var showSpeedPanel = false
    @State private var showEpisodes = false
    @State private var switching = false
    @State private var switchToken = 0
    /// 手势层模式（223 缝合，锁的唯一账本）：
    /// 界面互斥归它管，locked 只是它的投影，
    /// 方向钉死在 onChange 里跟 setLocked 同步
    @State private var gestureMode: WebGestureMode =
        .gestures
    /// 裸开兜底在场（协调器透出来）：官方页
    /// 原样呈现要能滚能点，手势层不挂
    @State private var bareMode = false
    /// 正片回报过期令牌：每跳回报作废上一轮
    /// 过期检查，见 noteReportFreshness()
    @State private var mainReportToken = 0
    @State private var videoHeight = 0
    @State private var isMainContent = false
    @State private var segmentMode = false
    @State private var maxPosSeen = 0.0
    @State private var resumeScheduled = false
    @State private var userSeeked = false
    @State private var rateApplied = false
    /// 自动连播新集安静起播（原生口径：用户正
    /// 沉浸观看，控件不因切集弹出来）
    @State private var quietStart = false
    /// 方向请求代次：落定重试凭它作废——关页/
    /// 上锁后旧重试醒来不许再把方向拽回横屏
    @State private var orientationToken = 0

    init(target: WebPlaybackTarget) {
        _target = State(initialValue: target)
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
    // 网页播放默认横屏：竖屏 16:9 只能是中间
    // 一条+上下大黑边，横屏才铺满。build265
    // 设置真生效：播放方向选「竖屏」时网页
    // 播放不抢横屏（与原生播放同口径，旧版
    // 网页播放完全不读该设置）；横屏/自动
    // 保持原横屏请求。切集/解锁同认本判定
    private var wantsLandscape: Bool {
        autoHideChrome
            && settings.playbackOrientation != "portrait"
    }

    /// 页内播放（223）：与 WebView 的
    /// allowsInlineMediaPlayback 同一口径。选集/
    /// 连播/续播跳转只在这层开——系统全屏接管
    /// 时（官方源有 hints 且不截流）宿主在底下
    /// 换集/seek 只会跟系统播放器打架，它能播
    /// 的形态一项不动
    private var inlinePlayback: Bool {
        target.effectiveHints == nil
            || target.captureEnabled
            || target.needsRelogin
            || target.usesInlineHostControls
    }
    private var showsEpisodes: Bool {
        inlinePlayback && target.hasEpisodeTable
    }
    private var locked: Bool {
        gestureMode == .locked
    }
    /// 手势层正片门（223 缝合）：回报判定的
    /// isMainContent 还不够——叠已起播（加载期
    /// 页面要自由）、无官方报错/付费墙、无
    /// 宿主错误卡、非需重登（登录页要能点）、
    /// 非裸开（官方页原样呈现要能滚到播放器）。
    /// 任一不满足手势层整层缺席，官方页触摸
    /// 原样直达；广告/试看靠回报判假，中插
    /// 广告把回报打停时靠过期检查翻假
    private var isMainFeature: Bool {
        isMainContent && webPlaying
            && !officialErrorVisible
            && errorText == nil
            && !target.needsRelogin
            && !bareMode
    }
    private var canPrevious: Bool {
        target.episodeIndex > 0
    }
    private var canNext: Bool {
        target.episodeIndex
            < target.episodeLabels.count - 1
    }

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
            // 暂停/拖动/倍速面板开着不藏控件，
            // 用户正操作（原生面板守门同口径）
            if webPaused || scrubbing
                || showSpeedPanel {
                scheduleControlsHide()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    private func sendControl(_ command: String) {
        if command.hasPrefix("seek") {
            userSeeked = true
        }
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


    /// 方向请求（224 修横屏被拒）：请求写法与原生
    /// PlayerPage.toggleFullscreen 同一套
    /// requestGeometryUpdate，两页还共用同一个
    /// fullScreenCover，差别只在时机——原生是呈现
    /// 落定后用户点按才请求（真机能转横屏，修复轮
    /// 12 还治过「切换横屏后控件消失」），本页旧版
    /// 在 SwiftUI onAppear 里请求，那是转场刚开始、
    /// cover 还没接管方向判定，系统按底下竖屏的根
    /// 界面判，日记 #557 即「None of the requested
    /// orientations are supported... Supported:
    /// portrait」。所以进页请求改等呈现落定
    /// （handlePresentationSettled），这里请求前先
    /// 让根与顶层控制器重报支持方向，免得系统拿
    /// 转场期缓存的旧判定回绝。发起即记一行并带
    /// 顶层当下支持的方向（原生发起/失败成对同口
    /// 径）：有发起无失败 = 已请求成功，若顶层仍
    /// 只报 portrait 也当场看得见，不用猜
    private func requestOrientation(
        _ mask: UIInterfaceOrientationMask,
        reason: String
    ) {
        let scenes: [UIWindowScene] =
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
        let scene: UIWindowScene? =
            scenes.first {
                $0.activationState == .foregroundActive
            } ?? scenes.first
        guard let scene else { return }
        var top = scene.keyWindow?.rootViewController
        top?.setNeedsUpdateOfSupportedInterfaceOrientations()
        while let presented = top?.presentedViewController {
            top = presented
        }
        top?.setNeedsUpdateOfSupportedInterfaceOrientations()
        let supported = top.map {
            orientationMaskText(
                $0.supportedInterfaceOrientations)
        } ?? "无顶层控制器"
        DiaryStore.shared.add(
            "网页播放方向已请求（目标："
                + orientationTargetText(mask)
                + "，" + reason
                + "，顶层支持：" + supported + "）")
        scene.requestGeometryUpdate(
            UIWindowScene.GeometryPreferences.iOS(
                interfaceOrientations: mask)
        ) { error in
            // 系统拒绝（方向锁定等）进日记，
            // 锁方向没生效时分得清（原生同口径）
            DiaryStore.shared.add(
                "网页播放方向请求未生效（" + reason
                    + "）：" + error.localizedDescription)
        }
    }

    private func orientationMaskText(
        _ mask: UIInterfaceOrientationMask
    ) -> String {
        var parts: [String] = []
        if mask.contains(.portrait) {
            parts.append("portrait")
        }
        if mask.contains(.landscapeLeft) {
            parts.append("landscapeLeft")
        }
        if mask.contains(.landscapeRight) {
            parts.append("landscapeRight")
        }
        if mask.contains(.portraitUpsideDown) {
            parts.append("portraitUpsideDown")
        }
        return parts.isEmpty
            ? "空" : parts.joined(separator: ",")
    }

    private func orientationTargetText(
        _ mask: UIInterfaceOrientationMask
    ) -> String {
        switch mask {
        case .landscape: return "横屏"
        case .portrait: return "竖屏"
        case .allButUpsideDown: return "不限(除倒置)"
        default: return orientationMaskText(mask)
        }
    }

    /// 呈现落定才请求横屏（224）：WebPresentation-
    /// Settled 的子控制器 viewDidAppear 在 cover
    /// 转场结束时才回调，这时 cover 已是方向判定
    /// 的顶层，与原生点按请求处在同一状态。落定后
    /// 0.6 秒仍竖屏再请求一次且只一次——转场收尾
    /// 与方向判定交接若差一拍，第一次仍可能被旧
    /// 判定回绝；代次令牌管作废，关页/上锁/换了
    /// 新一轮落定，旧重试醒来直接放弃。需重登/无
    /// hints 的页 wantsLandscape 为假、照常竖屏，
    /// 锁定态也不抢（系统全屏播放器退回来会再走
    /// 一次落定，锁着的方向不许被它拽走；没锁时
    /// 这条正好把横屏要回来）
    private func handlePresentationSettled() {
        guard wantsLandscape, !locked else { return }
        orientationToken += 1
        let token = orientationToken
        requestOrientation(.landscape, reason: "呈现落定")
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 600_000_000)
            guard token == orientationToken,
                  wantsLandscape, !locked
            else { return }
            let now = currentOrientationMask()
            guard now == .portrait
                    || now == .portraitUpsideDown
            else { return }
            requestOrientation(
                .landscape, reason: "落定后仍竖屏重试")
        }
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
            // 208 官方源底栏接通：时长晚到时
            // 整行再亮4秒，不等把手被发现；
            // 自动连播/锁定态不弹（223）
            if firstDur, !quietStart, !locked {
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
        // 初始倍速跟原生设置走（223）：原生页
        // 选的倍速进网页也认，每集只申一次，
        // 之后 JS wantRate 每跳重申压官方重置
        if !rateApplied, dur > 60 {
            rateApplied = true
            if abs(settings.speed - 1) > 0.01 {
                webRate = settings.speed
                sendControl("rate:\(settings.speed)")
            }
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
        if quietStart {
            quietStart = false
        } else if !locked {
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = true
            }
            scheduleControlsHide()
        }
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


    // MARK: 223 回报：续播跳转 / 连播 / 切集 / 锁

    private func handleReport(
        _ report: WebPlaybackReport
    ) {
        if isMainContent != report.isMainContent {
            isMainContent = report.isMainContent
        }
        if segmentMode != report.segmentMode {
            segmentMode = report.segmentMode
        }
        if report.isMainContent,
           report.pos > maxPosSeen {
            maxPosSeen = report.pos
        }
        noteReportFreshness()
        if report.event == "ended" {
            handleEnded(report)
            return
        }
        maybeScheduleResume(report)
    }

    /// 正片状态过期（223 缝合补强）：回报约
    /// 1 秒一跳（900ms 节流 + 在播时每秒补跳，
    /// 缓冲卡住也照发），所以在播时 4 秒没
    /// 回报不是抖动，是正片 video 不在了——
    /// 中插广告同元素换 src 后时长 <=60、宿主
    /// 侧整段过滤不回报，或页面跳走/播放器被
    /// 拆。4 秒容得下 GC/切线的一两跳丢失，
    /// 广告最多被手势层盖 4 秒就撤。暂停不
    /// 过期：JS 暂停时本来就不发跳（interval
    /// 只喂在播、timeupdate 也停），拿暂停当
    /// 中断会在用户暂停 4 秒后把手势和锁一起
    /// 撤掉；暂停回报到场即作废本轮检查，检查
    /// 醒来时再看一次 webPaused，盖住乐观暂停
    /// 先于回报的那点窗口。已知盖不住的一种：
    /// 广告是独立 video 且正片元素暂停留在
    /// 页里，bestVideo 仍认正片、广告的
    /// timeupdate 会替正片继续发暂停回报，
    /// 那时手势层还在场，靠「网页操作」逃生
    /// 门和底栏，记为已知缺口不假装解决了
    private func noteReportFreshness() {
        mainReportToken += 1
        let token = mainReportToken
        guard !webPaused else { return }
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 4_000_000_000)
            guard token == mainReportToken,
                  !webPaused, isMainContent
            else { return }
            isMainContent = false
            DiaryStore.shared.add(
                "网页正片回报中断4秒，手势层撤下"
                    + "（中插广告/播放器被拆嫌疑）"
                    + " 平台=" + target.accountId)
        }
    }

    /// 正片状态清零（223 缝合）：retry/刷新/
    /// 换集时旧页的正片判定一秒都不许带进
    /// 新页，手势层等新页自己的回报再上场；
    /// 过期令牌一并作废，旧检查醒来不误撤
    private func clearMainContent() {
        mainReportToken += 1
        isMainContent = false
    }

    /// 网页续播跳转（223）：historyStart 以前只供
    /// 截流切原生，留网页播就从头或靠官方自己续。
    /// 正片确认后（协调器判定：时长吻合预期、非
    /// 试看嫌疑）等 2.5 秒让官方先续——官方已续
    /// 到接近历史位或更远就不跳，别来回打架；
    /// 还停在开头附近才 seek 一次并记日记。分段
    /// 下发（官方源）让开：seekFrac 只能跳本段，
    /// 跳了也不是整集位置。试看标记 + 中短时长
    /// 双保险不跳（试看不写进度也不续播）
    private func maybeScheduleResume(
        _ report: WebPlaybackReport
    ) {
        guard !resumeScheduled, inlinePlayback,
              target.historyStart > 1,
              report.isMainContent,
              !report.segmentMode,
              !(report.trial && report.dur < 900),
              report.dur > 100
        else { return }
        resumeScheduled = true
        let targetId = target.id
        let history = target.historyStart
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 2_500_000_000)
            // 已切集/用户自己拖过/正拖着：续播
            // 作废，用户的手比历史记录新
            guard target.id == targetId, !userSeeked,
                  !scrubbing, !segmentMode, webDur > 100
            else { return }
            let dur = webDur
            let pos = webPos
            var line: String = "网页续播 平台="
            line += target.accountId
            line += " 历史=\(Int(history))秒"
            line += " 当前=\(Int(pos))秒"
            line += " 时长=\(Int(dur))秒 "
            if history >= dur - 20 {
                DiaryStore.shared.add(
                    line + "不跳(历史贴片尾)")
                return
            }
            guard pos < history - 10 else {
                DiaryStore.shared.add(
                    line + "不跳(官方已续到附近或更远)")
                return
            }
            webPos = history
            maxPosSeen = max(maxPosSeen, history)
            sendControl("seekFrac:\(history / dur)")
            DiaryStore.shared.add(line + "已跳转一次")
            showToast(
                "已续播到 " + webTimeText(history))
        }
    }

    /// 集尾自动连播（223，照原生口径）：设置
    /// autoAdvance 开着才连，最后一集不弹失败
    /// 式提示只唤控件。试看 ended 不连播（进度
    /// 本就没写历史），分段 ended 是官方源段尾、
    /// 官方播放器自己接下一段，宿主不插手。
    /// 位置离片尾太远的 ended 按误报丢（页面
    /// 可伪造；官方重置位置时拿本集最远位置
    /// 对账，真看完的最远位置贴片尾）
    private func handleEnded(
        _ report: WebPlaybackReport
    ) {
        guard inlinePlayback else { return }
        if report.segmentMode { return }
        guard report.isMainContent,
              !(report.trial && report.dur < 900)
        else {
            DiaryStore.shared.add(
                "网页 ended 非正片(试看/广告)不连播"
                    + " 平台=" + target.accountId
                    + " dur=\(Int(report.dur))")
            return
        }
        let furthest = max(report.pos, maxPosSeen)
        guard report.dur > 100,
              furthest >= report.dur - 90
        else {
            DiaryStore.shared.add(
                "网页 ended 位置离片尾太远按误报丢"
                    + " 平台=" + target.accountId
                    + " pos=\(Int(furthest))"
                    + " dur=\(Int(report.dur))")
            return
        }
        guard settings.autoAdvance, showsEpisodes,
              canNext
        else {
            // 不连播也给出口：控件唤出来，选集/
            // 关闭都在手边，不留黑屏
            if !locked { showBars() }
            return
        }
        DiaryStore.shared.add(
            "网页自动连播 平台=" + target.accountId
                + " 第\(target.episodeIndex + 1)集播完"
                + " 接下一集")
        switchEpisode(
            to: target.episodeIndex + 1, auto: true)
    }

    /// 切集（223）：取址在途不并发第二集，旧集
    /// 照常播不先黑屏；失败原地 toast 留在旧集
    /// （原生取址失败回滚集号同口径），成功换
    /// target 重载。手动切集唤控件确认，自动
    /// 连播安静起播
    private func switchEpisode(to index: Int, auto: Bool) {
        guard let resolve = target.resolveEpisode,
              target.episodeLabels.indices
                  .contains(index),
              index != target.episodeIndex
        else { return }
        guard !switching else {
            if !auto { showToast("正在切换，请稍候") }
            return
        }
        switching = true
        switchToken += 1
        let token = switchToken
        let label = target.episodeLabels[index]
        if !auto {
            showToast("正在切换到 " + label + "…")
        }
        Task { @MainActor in
            let result = await resolve(index)
            guard token == switchToken else { return }
            switching = false
            switch result {
            case .failed(let message):
                DiaryStore.shared.add(
                    "网页切集失败留在本集 平台="
                        + target.accountId
                        + " 目标=" + label
                        + " 原因=" + message)
                showToast(message)
                if auto, !locked { showBars() }
            case .target(let next):
                applyEpisode(next, auto: auto)
            }
        }
    }

    private func applyEpisode(
        _ next: WebPlaybackTarget, auto: Bool
    ) {
        // 旧集关页原因记切集（拆除时补报进度
        // 照常），新集换新账本，不串原因
        closeTracker.note(auto ? "自动连播切集" : "切集")
        closeTracker = WebPlaybackCloseTracker()
        target = next
        loading = true
        errorText = nil
        officialErrorVisible = false
        webPos = 0
        webDur = 0
        webPaused = false
        webPlaying = false
        scrubbing = false
        scrubFrac = 0
        videoHeight = 0
        clearMainContent()
        // 新 WebView 裸开账本是新的，模式也回
        // 干净的手势态（锁/网页操作不跨集，
        // 方向钉子由 onChange 跟着拔）
        bareMode = false
        gestureMode = .gestures
        segmentMode = false
        maxPosSeen = 0
        resumeScheduled = false
        userSeeked = false
        rateApplied = false
        showSpeedPanel = false
        quietStart = auto
        DiaryStore.shared.add(
            "网页切集 平台=" + next.accountId
                + " 集=" + (next.episodeLabels.indices
                    .contains(next.episodeIndex)
                    ? next.episodeLabels[
                        next.episodeIndex] : "?")
                + " 方式=" + (auto ? "自动连播" : "手动"))
        if !auto {
            // 加载期顶栏在场（关闭/刷新出口），
            // 起播后 handlePlaying 自己藏
            withAnimation(.easeInOut(duration: 0.25)) {
                showChrome = true
                showControls = true
            }
            scheduleChromeHide()
        }
        if wantsLandscape, !locked {
            // 切集时呈现早已落定，与原生点按同一
            // 状态，直接请求不用等落定回调
            requestOrientation(.landscape, reason: "切集")
        }
    }

    /// 锁的方向同步（223 缝合后只剩这一半）：
    /// 锁钮、解锁钮、藏控件、提示都在手势层，
    /// mode 进出 .locked 时这里管方向——锁上
    /// 钉死当前朝向（躺着看翻身不转屏）并关
    /// 倍速面板，解锁恢复横屏请求。手势层
    /// teardown 清锁（进广告/报错/换集）走的
    /// 也是这条 onChange，方向钉子不会留残；
    /// 显隐不在这里做，teardown 解锁若顺手
    /// 唤控件会把底栏盖到广告上，只有用户
    /// 自己点解锁钮那次由手势层唤回控件。
    /// 边缘返回手势是 UIKit 层装的，锁定态
    /// 仍可能滑出，记为已知缺口
    private func setLocked(_ value: Bool) {
        // 锁的意图比在途的落定重试新，先作废重试
        orientationToken += 1
        if value {
            showSpeedPanel = false
            requestOrientation(
                currentOrientationMask(), reason: "上锁")
        } else {
            requestOrientation(
                wantsLandscape
                    ? .landscape : .allButUpsideDown,
                reason: "解锁")
        }
    }

    private func currentOrientationMask()
        -> UIInterfaceOrientationMask
    {
        let scenes: [UIWindowScene] =
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
        let scene: UIWindowScene? =
            scenes.first {
                $0.activationState == .foregroundActive
            } ?? scenes.first
        switch scene?.interfaceOrientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown:
            return .portraitUpsideDown
        default: return .portrait
        }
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
            onPlaybackReport: handleReport,
            onVideoHeight: { height in
                if videoHeight != height {
                    videoHeight = height
                }
            },
            onBareMode: { bare in
                if bareMode != bare { bareMode = bare }
            },
            closeTracker: closeTracker)
    }
    private func retry() {
        errorText = nil
        officialErrorVisible = false
        // 正片/裸开/模式全清（223 缝合）：
        // 协调器刷新时 bareMode 本就复位，这里
        // 同步视图侧，旧页判定不带进新页
        clearMainContent()
        bareMode = false
        gestureMode = .gestures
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
    /// 立即藏顶底栏（223，给 G 路单击显隐用）：
    /// 计时令牌一并作废，旧计时醒来不重复动画
    private func hideBars() {
        chromeToken += 1
        controlsToken += 1
        withAnimation(.easeInOut(duration: 0.25)) {
            showChrome = false
            showControls = false
        }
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
        // 横屏不在这里请求（224）：onAppear 是转场
        // 刚开始、cover 还没接管方向判定，#557 就
        // 是在这被按竖屏根界面回绝的。改等
        // WebPresentationSettled 的 viewDidAppear
        // （呈现落定），见 handlePresentationSettled
    }
    private func onDisappearAction() {
        // 先作废在途的落定重试，关页后旧重试不许
        // 把已恢复的方向再拽回横屏
        orientationToken += 1
        UIApplication.shared.isIdleTimerDisabled = false
        if wantsLandscape {
            // 竖屏根界面本就支持，退场转场期请求也
            // 不会被回绝；系统全屏播放器盖住本页时
            // onDisappear 同样会走这条，退回来时落定
            // 回调再把横屏要回来，两条不打架
            requestOrientation(.portrait, reason: "退场")
        } else if locked {
            // 锁定态被边缘手势滑出：方向钉子拔掉，
            // 不把整个 App 锁死在一个朝向
            requestOrientation(
                .allButUpsideDown, reason: "锁定态退场")
        }
    }

    /// 手势层装配（223 缝合，独立函数防 body
    /// type-check 超时，206 拆分同因）
    private func makeGestureLayer() -> WebGestureLayer {
        WebGestureLayer(
            isMainFeature: isMainFeature,
            position: webPos,
            duration: webDur,
            paused: webPaused,
            rate: webRate,
            controlsVisible: showControls,
            panelOpen: showSpeedPanel
                || showEpisodes,
            mode: $gestureMode,
            onSeekBy: { delta in
                if webDur > 0 {
                    webPos = min(
                        max(0, webPos + delta),
                        webDur)
                }
                sendControl("seekBy:\(delta)")
            },
            onSeekTo: { seconds in
                guard webDur > 0 else { return }
                webPos = min(
                    seconds,
                    max(0, webDur - 0.5))
                sendControl(
                    "seekFrac:\(seconds / webDur)")
            },
            onTogglePlayPause: {
                webPaused.toggle()
                sendControl("toggle")
            },
            onSetRate: { rate in
                webRate = rate
                sendControl("rate:\(rate)")
            },
            onSetControlsVisible: { visible in
                if visible {
                    showBars()
                } else {
                    hideBars()
                }
            })
    }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack {
                // 按集 id 重建（223）：换 target 即
                // 拆除旧 WebView（补报进度+停声）
                // 再载新集，数据存储同 moduleId
                makeWebView()
                    .id(target.id)
                // 手势层（223 缝合）：WebView 之上、
                // 错误遮罩与顶底胶囊之下。永远挂着、
                // 靠 isMainFeature 门控渲染，翻假时
                // 它自己收倍速清锁；面板开着时全屏
                // 手势让行（倍速面板和选集都算）。
                // 命令全走 sendControl 并乐观更新
                // 位置/暂停，回报滞后那 1 秒底栏
                // 不回跳；长按倍速只发 rate 命令、
                // 不写 settings.speed，松手手势层
                // 负责把起手倍速还回去
                makeGestureLayer()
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
            // 顶底栏连把手只在手势模式在场（223
            // 缝合）：锁后只剩解锁钮，网页操作时
            // 顶部把手正盖在倒计时药丸上、底部
            // 把手也挡官方控件，整组撤下才干净
            if gestureMode == .gestures {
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
                // 229 失败条在场时底栏让位：错误出
                // 口和底栏叠在一起两个都点不利索，
                // 顶栏保留给关闭/刷新
                if (webDur > 0 || webPlaying),
                   errorText == nil {
                    WebControlsBar(
                        paused: $webPaused, pos: $webPos,
                        dur: $webDur, rate: $webRate,
                        scrubbing: $scrubbing,
                        scrubFrac: $scrubFrac,
                        show: $showControls,
                        hasEpisodes: showsEpisodes,
                        canPrevious: canPrevious,
                        canNext: canNext,
                        switching: switching,
                        videoHeight: videoHeight,
                        onCommand: sendControl,
                        onShow: showControlsBar,
                        onPrevious: {
                            switchEpisode(
                                to: target.episodeIndex - 1,
                                auto: false)
                        },
                        onNext: {
                            switchEpisode(
                                to: target.episodeIndex + 1,
                                auto: false)
                        },
                        onEpisodes: {
                            showEpisodes = true
                        },
                        onSpeed: {
                            showSpeedPanel = true
                            scheduleControlsHide()
                        })
                }
            }
            if showSpeedPanel, gestureMode == .gestures,
               errorText == nil {
                WebSpeedPanel(
                    rate: webRate,
                    onSelect: { speed in
                        webRate = speed
                        // 倍速进原生设置（223）：原生
                        // 页与网页页共用一档记忆
                        settings.speed = speed
                        sendControl("rate:\(speed)")
                        showSpeedPanel = false
                    },
                    onClose: {
                        showSpeedPanel = false
                        scheduleControlsHide()
                    })
            }
        }
        .background(Color.black)
        .overlay {
            // 拖进度预览气泡居中（原生同位），
            // 松手才 seek，气泡只报目标
            if scrubbing, webDur > 0 {
                WebScrubBubble(
                    target: scrubFrac * webDur,
                    dur: webDur)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                WebToastView(text: toast)
                    .padding(.bottom, 84)
            } else if loadingHintVisible,
                      errorText == nil, !webPlaying {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("正在打开播放页，线路慢时会自动切换…")
                        .font(.footnote)
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(
                        Color.black.opacity(0.65)))
                .padding(.bottom, 84)
                .allowsHitTesting(false)
            }
        }
        .onChange(of: loading) { _, isLoading in
            loadingHintToken += 1
            let token = loadingHintToken
            if !isLoading {
                loadingHintVisible = false
                return
            }
            Task { @MainActor in
                try? await Task.sleep(
                    nanoseconds: 4_000_000_000)
                guard token == loadingHintToken,
                      loading, !webPlaying,
                      errorText == nil else { return }
                loadingHintVisible = true
            }
        }
        .onAppear {
            // 首载 loading 初值即真，onChange 不
            // 触发，手动武装一次 4 秒提示计时
            let token = loadingHintToken
            Task { @MainActor in
                try? await Task.sleep(
                    nanoseconds: 4_000_000_000)
                guard token == loadingHintToken,
                      loading, !webPlaying,
                      errorText == nil else { return }
                loadingHintVisible = true
            }
        }
        .sheet(isPresented: $showEpisodes) {
            // 选集面板直接复用原生（223）：打开
            // 即定位当前集，点选关面板再切集
            EpisodeGridSheet(
                labels: target.episodeLabels,
                current: target.episodeIndex
            ) { index in
                switchEpisode(to: index, auto: false)
            }
        }
        .coverSwipeBack(onDismiss: {
            closeTracker.note("边缘手势")
        })
        // 呈现落定信号（224）：零尺寸子控制器，
        // viewDidAppear 即 cover 转场结束，横屏
        // 请求等它，见 handlePresentationSettled
        .background(
            WebPresentationSettled(
                onSettled: handlePresentationSettled)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false))
        .onChange(of: gestureMode) { old, new in
            // 锁的方向同步（223 缝合）：界面互斥
            // 归手势层，进出锁定在这里钉/拔方向，
            // teardown 清锁同样走这条不留残
            if new == .locked {
                setLocked(true)
            } else if old == .locked {
                setLocked(false)
            }
        }
        .onAppear(perform: onAppearAction)
        .onDisappear(perform: onDisappearAction)
    }
}

/// 呈现落定信号（224）：SwiftUI onAppear 在 cover
/// 转场刚开始就回调，那时方向判定还在底下的竖屏
/// 根界面手里，横屏请求必被回绝（日记 #557）。
/// 零尺寸子控制器的 viewDidAppear 等转场结束才来，
/// 形态照 EdgeSwipeBackInstaller 的现成写法（它
/// 同样靠 viewDidAppear 装边缘手势），不发明新桥。
/// 系统全屏播放器（官方源系统接管那层）盖住本页
/// 再退回来也会再走一次 viewDidAppear，横屏顺势
/// 要回来；播放形态/线路/inline 一概不碰，这里
/// 只报「本页又成顶层了」这一件事
private struct WebPresentationSettled:
    UIViewControllerRepresentable
{
    var onSettled: () -> Void

    func makeUIViewController(context: Context)
        -> SettledVC
    {
        let vc = SettledVC()
        vc.onSettled = onSettled
        return vc
    }

    func updateUIViewController(
        _ vc: SettledVC, context: Context
    ) {
        vc.onSettled = onSettled
    }

    final class SettledVC: UIViewController {
        var onSettled: (() -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // 挪到下一拍再回调：viewDidAppear 还在
            // UIKit 转场收尾的调用栈里，方向请求和
            // @State 写入都不跟它挤同一拍
            DispatchQueue.main.async { [weak self] in
                self?.onSettled?()
            }
        }
    }
}
